

local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ConversationLibrary = require("scripts.ProceduralChatter.Data.Libraries.ConversationLibrary")
local Requirements = require("scripts.ProceduralChatter.Conversation.Requirements")
local ActorClassifier = require("scripts.ProceduralChatter.Conversation.ActorClassifier")
local LineResolver = require("scripts.ProceduralChatter.Conversation.LineResolver")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local LibraryQuery = {}

local _guardSnippetIndex = nil
local _guardScanIndex = nil

function LibraryQuery.resetRuntimeState()
    _guardSnippetIndex = nil
    _guardScanIndex = nil
end


local function selectedSnippet(source, id, priority)
    local result = {}
    for key, value in pairs(source) do result[key] = value end
    result.id = id
    if priority ~= nil then result.effectivePriority = priority end
    return result
end

local function getConversationLibrary()
    return ConversationLibrary
end

local function buildGuardSnippetIndex()
    local index = { anyGuardSmallTalk = false, allowedIds = {} }
    local lib = getConversationLibrary()
    local function scanCategory(category)
        local catData = lib and lib[category]
        local snippets = catData and (catData.Snippets or catData) or {}
        for id, snippet in pairs(snippets) do
            local isGuardAllowed = snippet.guardOnly == true
            local reqs = snippet.conditions or snippet.requirements
            if not isGuardAllowed and reqs then
                if reqs.guard == true or (type(reqs.class) == "string" and string.lower(reqs.class) == "guard") then
                    isGuardAllowed = true
                elseif type(reqs.class) == "table" then
                    for _, c in ipairs(reqs.class) do
                        if string.lower(tostring(c)) == "guard" then
                            isGuardAllowed = true
                            break
                        end
                    end
                end
            end
            if isGuardAllowed then
                if category == "SmallTalk" then index.anyGuardSmallTalk = true end
                index.allowedIds[id] = true
            end
        end
    end
    scanCategory("SmallTalk")
    scanCategory("Rumor")
    scanCategory("Rumors")
    scanCategory("GenericRumors")
    scanCategory("Greetings")
    scanCategory("Goodbyes")
    _guardSnippetIndex = index
end

function LibraryQuery.isGuardSnippetAllowed(snippetId)
    if not _guardSnippetIndex then buildGuardSnippetIndex() end
    return _guardSnippetIndex.allowedIds[snippetId] == true
end

function LibraryQuery.hasUniqueConversationBetween(actor1, actor2)
    if not actor1 or not actor2 then return false end
    local id1 = string.lower(actor1.recordId or "")
    local id2 = string.lower(actor2.recordId or "")
    if ConversationLibrary.UniqueConversations[id1] and ConversationLibrary.UniqueConversations[id1][id2] then return true end
    if ConversationLibrary.UniqueConversations[id2] and ConversationLibrary.UniqueConversations[id2][id1] then return true end
    return false
end



local function allowedBetween(snippetId, guardInvolved)
    return not guardInvolved or ConversationLibrary.UniqueSnippets[snippetId] ~= nil
        or LibraryQuery.isGuardSnippetAllowed(snippetId)
end

function LibraryQuery.getSnippetStartChunk(snippet)
    if not snippet or type(snippet.chunks) ~= "table" then return nil end
    local preferred = { "Intro", "Opener", "Line_1" }
    for _, name in ipairs(preferred) do
        if snippet.chunks[name] then
            return snippet.chunks[name], name
        end
    end
    for name, chunk in pairs(snippet.chunks) do
        return chunk, name
    end
    return nil
end





local function splitRoleRequirements(reqs, roles, role, hasTarget)
    if not reqs then return end
    local own = {}
    for key, value in pairs(reqs) do
        if key ~= "target" and key ~= "initiator" then own[key] = value end
    end
    roles[role][#roles[role] + 1] = own
    if reqs.target then
        if hasTarget then
            splitRoleRequirements(reqs.target, roles, 3 - role, false)
        else

            roles.impossible = true
        end
    end
    if reqs.initiator then
        splitRoleRequirements(reqs.initiator, roles, role, hasTarget)
    end
end

local function buildGuardScanIndex()
    local index = {}
    for id, snippet in pairs(ConversationLibrary.SmallTalk.Snippets) do
        if LibraryQuery.isGuardSnippetAllowed(id) then
            local chunk = LibraryQuery.getSnippetStartChunk(snippet)
            for _, line in ipairs(chunk and chunk.lines or {}) do
                local generic = line.type == "Generic"
                local pool = generic and ConversationLibrary.Generics[line.pool]
                if not generic or (pool and #pool > 0) then
                    local roles = { {}, {} }
                    splitRoleRequirements(snippet.conditions, roles, 1, true)
                    if not generic then

                        splitRoleRequirements(line, roles, chunk.speaker == 1 and 1 or 2, true)
                    end
                    if not roles.impossible then index[#index + 1] = roles end
                end
            end
        end
    end
    _guardScanIndex = index
end

function LibraryQuery.getGuardScanProfile(actor, isGuard)
    if not _guardScanIndex then buildGuardScanIndex() end
    local profile = { actor = actor, isGuard = isGuard, roles = { {}, {} } }
    for id, roles in ipairs(_guardScanIndex) do
        for role = 1, 2 do
            local matches = true
            for _, reqs in ipairs(roles[role]) do
                if not Requirements.check(actor, nil, reqs, nil, false, true) then
                    matches = false
                    break
                end
            end
            if matches then profile.roles[role][id] = true end
        end
    end
    return profile
end

local function rolesOverlap(first, second)
    for id in pairs(first) do
        if second[id] then return true end
    end
    return false
end

function LibraryQuery.guardScanPairAllowed(first, second)
    if not (first.isGuard or second.isGuard) then return true end
    if rolesOverlap(first.roles[1], second.roles[2])
        or rolesOverlap(second.roles[1], first.roles[2]) then return true end


    if not LibraryQuery.hasUniqueConversationBetween(first.actor, second.actor) then return false end
    return LibraryQuery.findPlayableUniqueForScan(first.actor, second.actor)
        or LibraryQuery.findPlayableUniqueForScan(second.actor, first.actor)
end

function LibraryQuery.findPlayableUniqueForScan(speaker, listener)
    local pairsById = ConversationLibrary.UniqueConversations or {}
    local snippets = ConversationLibrary.UniqueSnippets or {}
    local sId = string.lower(speaker.recordId or "")
    local lId = string.lower(listener.recordId or "")
    local ids = {
        (pairsById[sId] or {})[lId] or false,
        (pairsById[lId] or {})[sId] or false,
    }
    for _, id in ipairs(ids) do
        local snippet = snippets[id]
        if snippet and Requirements.check(speaker, listener, snippet.conditions, nil, false, true) then

            local first, second = speaker, listener
            if snippet.initiator and string.lower(tostring(snippet.initiator)) == lId and lId ~= sId then
                first, second = listener, speaker
            end
            local chunk = LibraryQuery.getSnippetStartChunk(snippet)
            local actor = chunk and chunk.speaker == 1 and first or second
            local target = chunk and chunk.speaker == 1 and second or first
            for _, line in ipairs(chunk and chunk.lines or {}) do
                if line.type == "Generic" then
                    local pool = ConversationLibrary.Generics[line.pool]
                    if pool and #pool > 0 then return true end
                elseif Requirements.check(actor, target, line, nil, false, true) then
                    return true
                end
            end
        end
    end
    return false
end





function LibraryQuery.linePoolHasAvailableLine(pool, speaker, listener)
    if type(pool) ~= "table" then return false, {} end
    local blockedLines = {}
    for i, line in ipairs(pool) do
        if line.type == "Generic" then
            local genericPool = ConversationLibrary.Generics and ConversationLibrary.Generics[line.pool]
            if type(genericPool) == "table" and #genericPool > 0 then
                return true, {}
            end
        elseif Requirements.check(speaker, listener, line, "Line " .. i) then
            if not LineResolver.isLineOnCooldown(line) then
                return true, {}
            end
            blockedLines[#blockedLines + 1] = line
        end
    end
    if #blockedLines > 0 then

        return true, blockedLines
    end
    return false, {}
end

function LibraryQuery.uniqueSnippetCanStart(snippet, actor1, actor2)
    local startChunk, startChunkId = LibraryQuery.getSnippetStartChunk(snippet)
    if not startChunk then return false end

    local initiator = actor1
    local target = actor2
    if snippet.initiator then
        local expected = string.lower(tostring(snippet.initiator))
        local id1 = string.lower(actor1 and actor1.recordId or "")
        local id2 = string.lower(actor2 and actor2.recordId or "")
        if expected == id2 and expected ~= id1 then
            initiator = actor2
            target = actor1
        end
    end

    local speaker = (startChunk.speaker == 1) and initiator or target
    local listener = (startChunk.speaker == 1) and target or initiator
    local canStart, blockedLines = LibraryQuery.linePoolHasAvailableLine(startChunk.lines, speaker, listener)
    if not canStart then
        PCLog.debug(
            "[ConversationManager] Unique snippet '%s' unavailable: starting chunk '%s' has no playable lines",
            tostring(snippet.id or "unknown"),
            tostring(startChunkId))
    end
    return canStart, blockedLines
end



local SNIPPET_CATEGORIES = {
    "Greetings", "SmallTalk", "GenericRumors", "Goodbyes",
    "DjangoRumors", "Rumor", "Rumors", "Tidbits",
    "Cheers",
}

function LibraryQuery.getSnippetById(snippetId)
    if not snippetId then return nil end
    local id = tostring(snippetId)
    local unique = ConversationLibrary.UniqueSnippets and ConversationLibrary.UniqueSnippets[id]
    if unique then
        return selectedSnippet(unique, id), "Unique"
    end
    for _, category in ipairs(SNIPPET_CATEGORIES) do
        local lib = ConversationLibrary[category]
        if lib then


            local snippet = (lib.Snippets and lib.Snippets[id]) or lib[id]
            if snippet then
                return selectedSnippet(snippet, id), category
            end
        end
    end
    return nil
end




function LibraryQuery.pickLineForSequence(snippet, chunkId, lineId, speaker, listener, opts)
    if not snippet then return nil, "no_snippet" end

    if not snippet.chunks and snippet.text then
        if lineId ~= nil and tonumber(lineId) ~= 1 and tostring(lineId) ~= tostring(snippet.id) then
            return nil, "pinned_line_not_found"
        end
        return snippet, "line"
    end
    local chunk
    local chunkName = chunkId
    if chunkId and snippet.chunks then
        chunk = snippet.chunks[chunkId]
        if not chunk then return nil, "chunk_not_found:" .. tostring(chunkId) end
    end
    if not chunk then
        chunk, chunkName = LibraryQuery.getSnippetStartChunk(snippet)
    end
    if not chunk or type(chunk.lines) ~= "table" or #chunk.lines == 0 then
        return nil, "no_lines"
    end
    if lineId ~= nil then
        local pinned
        local numeric = tonumber(lineId)
        if numeric then
            pinned = chunk.lines[numeric]
        end
        if not pinned then
            for _, line in ipairs(chunk.lines) do
                if tostring(line.id) == tostring(lineId) then
                    pinned = line
                    break
                end
            end
        end
        if not pinned then return nil, "pinned_line_not_found" end
        return pinned, chunkName
    end
    local candidates = {}
    for i, line in ipairs(chunk.lines) do
        if line.type == "Generic" then
            local genericPool = ConversationLibrary.Generics and ConversationLibrary.Generics[line.pool]
            if type(genericPool) == "table" then
                for _, generic in ipairs(genericPool) do
                    candidates[#candidates + 1] = generic
                end
            end
        elseif Requirements.check(speaker, listener, line, "Line " .. i) then
            candidates[#candidates + 1] = line
        end
    end
    local picked = nil
    if opts and opts.exclude then


        local filtered = {}
        for _, line in ipairs(candidates) do
            if line.id == nil or not opts.exclude[tostring(line.id)] then
                filtered[#filtered + 1] = line
            end
        end
        if #filtered > 0 then
            picked = LineResolver.pickAvailableLine(filtered, opts)
        end
    end
    picked = picked or LineResolver.pickAvailableLine(candidates, opts)
    if not picked then



        local parts = {}
        for _, line in ipairs(chunk.lines) do
            local state = "avail"
            if line.type ~= "Generic"
                and not Requirements.check(speaker, listener, line, "diag", false, true) then
                state = "req_fail"
            elseif LineResolver.peekLineOnCooldown(line) then
                state = "cooldown"
            end
            parts[#parts + 1] = tostring(line.id) .. ":" .. state
        end
        return nil, "no_available_line [" .. table.concat(parts, " ") .. "]"
    end
    return picked, chunkName
end







function LibraryQuery.snippetStartAvailability(snippet, initiator, target)
    if type(snippet) ~= "table" then return "none" end
    local chunk = LibraryQuery.getSnippetStartChunk(snippet)
    if not chunk or type(chunk.lines) ~= "table" or #chunk.lines == 0 then return "none" end

    local speaker = (chunk.speaker == 1) and initiator or target
    local listener = (chunk.speaker == 1) and target or initiator
    local available, blockedLines = LibraryQuery.linePoolHasAvailableLine(chunk.lines, speaker, listener)
    if available then return "available" end
    if blockedLines and #blockedLines > 0 then return "cooldown", blockedLines end
    return "none"
end

function LibraryQuery.findBestSnippet(speaker, listener, category, usedSnippets, allowCooldownOverride)
    local sId = string.lower(speaker.recordId or "")
    local lId = string.lower(listener.recordId or "")

    local function tryUnique(uniqueId)
        if not uniqueId then return nil end
        if usedSnippets and usedSnippets[uniqueId] then return nil end
        local snippet = ConversationLibrary.UniqueSnippets[uniqueId]
        if not snippet then return nil end
        snippet = selectedSnippet(snippet, uniqueId)

        if not Requirements.check(speaker, listener, snippet.conditions or {}, uniqueId) then return nil end
        local canStart, blockedLines = LibraryQuery.uniqueSnippetCanStart(snippet, speaker, listener)
        if not canStart and allowCooldownOverride and blockedLines and #blockedLines > 0 then


            LineResolver.clearLineCooldowns(blockedLines)
            canStart = LibraryQuery.uniqueSnippetCanStart(snippet, speaker, listener)
        end
        if canStart then return snippet end
        return nil
    end


    if ConversationLibrary.UniqueConversations and ConversationLibrary.UniqueSnippets then
        if ConversationLibrary.UniqueConversations[sId] and ConversationLibrary.UniqueConversations[sId][lId] then
            local unique = tryUnique(ConversationLibrary.UniqueConversations[sId][lId])
            if unique then return unique end
        end
    end


    if ConversationLibrary.UniqueConversations and ConversationLibrary.UniqueSnippets then
        if ConversationLibrary.UniqueConversations[lId] and ConversationLibrary.UniqueConversations[lId][sId] then
            local unique = tryUnique(ConversationLibrary.UniqueConversations[lId][sId])
            if unique then return unique end
        end
    end


    if category == "SmallTalk" then
        if Blacklist.isConversationBlacklisted(speaker) or Blacklist.isConversationBlacklisted(listener) then
            return nil
        end
    end

    local libraries = {}


    if category == "SmallTalk" then
        table.insert(libraries, ConversationLibrary.SmallTalk)
    elseif category == "DjangoRumors" or category == "Django" then
        table.insert(libraries, ConversationLibrary.DjangoRumors)
    elseif category == "GenericRumors" or category == "Rumor" or category == "Rumors" or category == "Tidbits" then
        table.insert(libraries, ConversationLibrary.GenericRumors)
    end

    if #libraries == 0 then
        return nil
    end

    local guardInvolved = ActorClassifier.isGuardActor(speaker) or ActorClassifier.isGuardActor(listener)
    local candidates = {}
    local checkedCount = 0
    local usedCount = 0
    local rejectedCount = 0
    local cooldownBlockedCount = 0
    local cooldownBlockedLines = {}
    local overrideApplied = false

    local function collectCandidates()
        candidates = {}
        checkedCount = 0
        usedCount = 0
        rejectedCount = 0
        cooldownBlockedCount = 0
        cooldownBlockedLines = {}
        for _, library in ipairs(libraries) do
            for id, snippet in pairs(library.Snippets) do
                checkedCount = checkedCount + 1
                local isUsed = usedSnippets and usedSnippets[id]
                if isUsed then
                    usedCount = usedCount + 1
                elseif allowedBetween(id, guardInvolved) and Requirements.check(speaker, listener, snippet.conditions, id) then




                    local availability, blockedLines = LibraryQuery.snippetStartAvailability(snippet, speaker, listener)
                    if availability == "available" then
                        snippet = selectedSnippet(snippet, id)
                        snippet.effectivePriority = snippet.priority or 1
                        table.insert(candidates, snippet)
                    elseif availability == "cooldown" then
                        cooldownBlockedCount = cooldownBlockedCount + 1
                        for _, line in ipairs(blockedLines or {}) do
                            cooldownBlockedLines[#cooldownBlockedLines + 1] = line
                        end
                    else
                        rejectedCount = rejectedCount + 1
                    end
                else
                    rejectedCount = rejectedCount + 1
                end
            end
        end
    end

    collectCandidates()




    if #candidates == 0 and allowCooldownOverride and #cooldownBlockedLines > 0 then
        LineResolver.clearLineCooldowns(cooldownBlockedLines)
        collectCandidates()
        overrideApplied = true
    end

    PCLog.debug("[DEBUG findBestSnippet] category=%s checked=%d used=%d rejected=%d cooldownBlocked=%d candidates=%d override=%s",
        category, checkedCount, usedCount, rejectedCount, cooldownBlockedCount, #candidates, tostring(overrideApplied))


    if #candidates > 0 then
        local totalWeight = 0
        for _, c in ipairs(candidates) do
            totalWeight = totalWeight + (c.effectivePriority or 1)
        end

        local pick = math.random() * totalWeight
        local current = 0
        for _, c in ipairs(candidates) do
            current = current + (c.effectivePriority or 1)
            if current >= pick then
                return c
            end
        end
        return candidates[#candidates]
    end

    return nil
end

function LibraryQuery.selectLine(pool, speaker, listener)
    local validLines = {}
    local genericEntry = nil

    for i, line in ipairs(pool) do
        if line.type == "Generic" then
            genericEntry = line
        else
            if Requirements.check(speaker, listener, line, "Line " .. i, true) then
                table.insert(validLines, line)
            end
        end
    end

    if #validLines > 0 then
        local picked = LineResolver.pickAvailableLine(validLines)
        if not picked then



            picked = LineResolver.pickAvailableLine(validLines, { force = true })
        end
        if picked then
            PCLog.debug("[DEBUG] Selected Specific Line: %s", picked.id or "Unknown")
            return picked
        end
        PCLog.debug("[DEBUG] All specific lines in pool are on cooldown; checking generic fallback.")
    end

    local function resolveGeneric(entry)
        local genericPool = ConversationLibrary.Generics[entry.pool]
        if type(genericPool) == "table" and #genericPool > 0 then
            local resolved = genericPool[math.random(#genericPool)]
            return resolved
        else
            PCLog.warn("[ProceduralChatter] Generic pool '%s' missing or empty!", entry.pool)
            return nil
        end
    end

    if genericEntry then
        PCLog.debug("[DEBUG] Selected Generic Fallback")
        return resolveGeneric(genericEntry)
    end

    PCLog.debug("[DEBUG] No valid lines found.")
    return nil
end

return LibraryQuery
