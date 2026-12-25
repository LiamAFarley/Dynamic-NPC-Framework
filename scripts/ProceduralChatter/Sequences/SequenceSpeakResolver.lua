







local LibraryQuery = require("scripts.ProceduralChatter.Conversation.LibraryQuery")
local LineResolver = require("scripts.ProceduralChatter.Conversation.LineResolver")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local SequenceSpeakResolver = {}











local bags = {}

local function bagStore(cycleState)
    if type(cycleState) == "table" then return cycleState end
    return bags
end

local function bagKey(speaker, snippet)
    return tostring(speaker.id) .. ":" .. tostring(snippet.id)
end

local function chunkLineIds(snippet, chunkId)
    local chunk
    if chunkId and snippet.chunks then chunk = snippet.chunks[chunkId] end
    if not chunk then chunk = LibraryQuery.getSnippetStartChunk(snippet) end
    local ids = {}
    if chunk and type(chunk.lines) == "table" then
        for _, line in ipairs(chunk.lines) do
            if line.id ~= nil then ids[#ids + 1] = tostring(line.id) end
        end
    end
    return ids
end




local function prepareCycle(key, snippet, chunkId, cycleState)
    local store = bagStore(cycleState)
    local bag = store[key]
    if not bag then
        bag = { played = {}, last = nil }
        store[key] = bag
        PCLog.debug("[SequenceSpeakResolver] cycle key=%s new", tostring(key))
        return bag.played
    end
    local ids = chunkLineIds(snippet, chunkId)
    local available, playedCount = 0, 0
    for _, id in ipairs(ids) do
        if bag.played[id] then playedCount = playedCount + 1 else available = available + 1 end
    end
    if #ids > 0 and available == 0 then
        bag.played = bag.last and { [bag.last] = true } or {}
    end
    PCLog.debug("[SequenceSpeakResolver] cycle key=%s played=%d available=%d ids=%d",
        tostring(key), playedCount, available, #ids)
    return bag.played
end

local function markCycled(key, lineId, cycleState)
    local bag = bagStore(cycleState)[key]
    if not bag or lineId == nil then return end
    bag.played[tostring(lineId)] = true
    bag.last = tostring(lineId)
end








function SequenceSpeakResolver.resolve(speaker, listener, spec, cycleState)
    if type(spec) ~= "table" then return nil, "missing_spec" end
    if not spec.snippet then
        if spec.pool then return nil, "pool_speak_reserved" end
        return nil, "missing_snippet"
    end
    local snippet, category = LibraryQuery.getSnippetById(spec.snippet)
    if not snippet then
        return nil, "snippet_not_found:" .. tostring(spec.snippet)
    end
    local cycleKey = nil
    local exclusions = nil
    if spec.pick == "cycle" then



        cycleKey = spec.cycleKey or bagKey(speaker, snippet)
        exclusions = prepareCycle(cycleKey, snippet, spec.chunk, cycleState)
    end








    local pickOpts = { force = true }
    if exclusions then pickOpts.exclude = exclusions end
    if spec.cooldown == "session" then pickOpts.cooldown = "session" end
    local line, chunkName = LibraryQuery.pickLineForSequence(
        snippet, spec.chunk, spec.line, speaker, listener or speaker,
        pickOpts)
    if not line then
        return nil, "line_unresolved:" .. tostring(chunkName)
    end
    if cycleKey then
        markCycled(cycleKey, line.id, cycleState)
    end
    local lineData = LineResolver.buildConversationLineData(
        { initiator = speaker, receiver = listener or speaker }, speaker, line, chunkName)
    if not lineData then
        return nil, "line_build_failed"
    end
    local excludedCount = 0
    if exclusions then
        for _ in pairs(exclusions) do excludedCount = excludedCount + 1 end
    end
    PCLog.debug("[SequenceSpeakResolver] speaker=%s snippet=%s chunk=%s line=%s audio=%s pick=%s excluded=%d",
        tostring(speaker.recordId), tostring(snippet.id), tostring(chunkName),
        tostring(line.id), tostring(lineData.audioId), tostring(spec.pick), excludedCount)
    return {
        audioId = lineData.audioId,
        text = lineData.subtitleText or lineData.text,
        duration = lineData.duration,
        file = lineData.file,
        voicePathResolved = lineData.voicePathResolved == true,
        snippetId = snippet.id,
        category = category,
        chunk = chunkName,
        lineId = line.id,
    }
end

return SequenceSpeakResolver
