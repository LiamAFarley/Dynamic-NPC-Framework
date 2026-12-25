

local nearby = require("openmw.nearby")
local types = require("openmw.types")
local ConversationManager = require("scripts.ProceduralChatter.Managers.ConversationManager")
local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local ConversationDistance = require("scripts.ProceduralChatter.Conversation.Distance")
local ActorClassifier = require("scripts.ProceduralChatter.Conversation.ActorClassifier")
local LibraryQuery = require("scripts.ProceduralChatter.Conversation.LibraryQuery")
local ChooserConfig = require("scripts.ProceduralChatter.Data.Config.ChooserConfig")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local Urges = require("scripts.ProceduralChatter.Chooser.Urges")
local Free = require("scripts.ProceduralChatter.Chooser.Free")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")

local MAX_NPCS_TO_SCAN = 10

local MAX_DETOUR = 1.5




local function slicePoint(ctx)
    local slice = ctx and ctx._slice
    if not slice then return end
    slice.used = slice.used + 1
    if slice.used >= slice.budget then
        coroutine.yield()
    end
end

local function isActorSitting(actor)
    return SittingGlobal.isSitting(actor)
end

local function isActorStatic(isSitting, isWalkBlacklisted)
    if isSitting then return true end
    if isWalkBlacklisted then return true end
    return false
end



local function insertBoundedNearest(entries, actor, distance, encounterOrder)
    local entry = { actor = actor, distance = distance, encounterOrder = encounterOrder }
    local n = #entries
    if n < MAX_NPCS_TO_SCAN then
        local insertAt = n + 1
        for i = 1, n do
            local e = entries[i]
            if distance < e.distance
                or (distance == e.distance and encounterOrder < e.encounterOrder) then
                insertAt = i
                break
            end
        end
        table.insert(entries, insertAt, entry)
        return
    end
    local farthest = entries[n]
    if distance > farthest.distance then
        return
    end
    if distance == farthest.distance and encounterOrder >= farthest.encounterOrder then
        return
    end
    entries[n] = nil
    local insertAt = n
    for i = 1, n - 1 do
        local e = entries[i]
        if distance < e.distance
            or (distance == e.distance and encounterOrder < e.encounterOrder) then
            insertAt = i
            break
        end
    end
    table.insert(entries, insertAt, entry)
end

local function scan(ctx)
    local player = ctx.player
    local settingsGeneral = ctx.settingsGeneral
    if not settingsGeneral:get("01_ChatterEnabled") then
        return { started = false, exhausted = true, disabled = true }
    end
    local conversationHistory = ctx.conversationHistory
    local globalCooldown = ctx.globalCooldown
    local debugEnabled = PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4)


    if Blacklist.isCellBlacklistedObj(player.cell, "conversation") then
        PCLog.debug("[ProceduralChatter] Player scan skipped: conversation-blacklisted cell '%s'",
            tostring(player.cell and player.cell.name or ""))
        return { started = false, exhausted = true }
    end

    local actors = ctx.actors or nearby.actors
    local retained = {}
    local candidates = {}
    local guardProfiles = {}
    local hasGuards = false
    local eligibleCount = 0
    local encounterOrder = 0
    local notFree = {}
    local scanRadius = ScheduleConfig.CONVERSATION_RANGE
    for _, actor in ipairs(actors) do
        slicePoint(ctx)

        if Utils.isObjValid(actor) and actor.type == types.NPC
            and actor ~= player and not types.Actor.isDead(actor) then
            local d = (actor.position - player.position):length()
            if d <= scanRadius then

                local free, owner = Free.check(actor)
                if not free then
                    if debugEnabled then
                        notFree[#notFree + 1] = string.format("%s=%s", tostring(actor.recordId), tostring(owner))
                    end
                elseif not ConversationManager.isActive(actor) and not Blacklist.isConversationBlacklisted(actor) then
                    eligibleCount = eligibleCount + 1
                    encounterOrder = encounterOrder + 1
                    local isGuard = ActorClassifier.isGuardActor(actor)
                    hasGuards = hasGuards or isGuard
                    candidates[#candidates + 1] = {
                        actor = actor, distance = d, encounterOrder = encounterOrder, isGuard = isGuard,
                    }
                end
            end
        end
    end

    if debugEnabled and #notFree > 0 then
        PCLog.debug("[ProceduralChatter] Scan not free: %s", table.concat(notFree, " "))
    end
    if eligibleCount < 2 then
        PCLog.debug("[ProceduralChatter] Scan: %d free in range; nothing to pair.", eligibleCount)
        return { started = false, exhausted = true }
    end

    if hasGuards then
        for _, entry in ipairs(candidates) do
            slicePoint(ctx)
            if Utils.isObjValid(entry.actor) then
                guardProfiles[entry.actor] = LibraryQuery.getGuardScanProfile(entry.actor, entry.isGuard)
            end
        end
    end
    for _, entry in ipairs(candidates) do
        slicePoint(ctx)
        local hasPartner = not entry.isGuard
        if entry.isGuard and guardProfiles[entry.actor] then
            for _, partner in ipairs(candidates) do
                slicePoint(ctx)
                if partner.actor.id ~= entry.actor.id and guardProfiles[partner.actor]
                    and Utils.isObjValid(entry.actor) and Utils.isObjValid(partner.actor)
                    and LibraryQuery.guardScanPairAllowed(guardProfiles[entry.actor], guardProfiles[partner.actor]) then
                    hasPartner = true
                    break
                end
            end
        end
        if hasPartner and Utils.isObjValid(entry.actor) then
            insertBoundedNearest(retained, entry.actor, entry.distance, entry.encounterOrder)
        end
    end

    local npcs = {}
    local npcDistToPlayer = {}
    for i, entry in ipairs(retained) do
        npcs[i] = entry.actor
        npcDistToPlayer[entry.actor] = entry.distance
    end

    PCLog.debug("[ProceduralChatter] Scan: Found %d NPCs. Cooldown: %.1f", eligibleCount,
        math.max(0, globalCooldown or 0))

    PCLog.debug("[ProceduralChatter] Scanning %d NPCs...", #npcs)

    local walkArrivalDist = ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST
    local staticDist = ScheduleConfig.CONVERSATION_STATIC_ARRIVAL_DIST




    local facts = {}
    local validNpcs = {}

    local companyBonus = ChooserConfig.POLICY == "urges" and UrgeConfig.COMPANY_PAIR_BONUS or 0
    for _, npc in ipairs(npcs) do
        slicePoint(ctx)
        if Utils.isObjValid(npc) then
            validNpcs[#validNpcs + 1] = npc
            local npcId = npc.id
            local isGuardNpc = guardProfiles[npc] and guardProfiles[npc].isGuard or false
            local isSitting = isActorSitting(npc)
            local canStart, blockReason, snapshot = ConversationManager.canStartConversation(npc)
            local isWalkBlacklisted = canStart and ConversationManager.isWalkBlacklisted(npc, snapshot.policy)


            facts[npc] = {
                isGuard = isGuardNpc,
                isSitting = isSitting,
                isWalkBlacklisted = isWalkBlacklisted,
                isStatic = isActorStatic(isSitting, isWalkBlacklisted),
                canStart = canStart,
                blockReason = blockReason,
                isActive = ConversationManager.isActive(npc),
                company = companyBonus > 0 and Urges.level(npcId, "company") or 0,
            }
        end
    end
    npcs = validNpcs

    if debugEnabled then
        local parts = {}
        for _, npc in ipairs(npcs) do
            local f = facts[npc]
            local why = f.isActive and "in_conversation" or (not f.canStart and f.blockReason) or "free"
            parts[#parts + 1] = string.format("%s=%s", tostring(npc.recordId), tostring(why))
        end
        PCLog.debug("[ProceduralChatter] Scan candidates: %s", table.concat(parts, " "))
    end

    local makePairKey = require("scripts.ProceduralChatter.Shared.ConversationHistory").getPairKey

    local function pairAllowed(f1, f2, skipKey, npc1, npc2, skipSet)
        if skipSet and skipKey and skipSet[skipKey] then return false end
        if f1.isActive or f2.isActive then return false end
        if not f1.canStart or not f2.canStart then return false end




        if (f1.isGuard or f2.isGuard) and npc1 and npc2 then
            if not LibraryQuery.guardScanPairAllowed(guardProfiles[npc1], guardProfiles[npc2]) then
                return false
            end
        end
        return true
    end

    local function candidateAllowed(f)
        return not f.isActive and f.canStart
    end

    local pairNotes = {}
    local function note(npc1, npc2, why)
        if debugEnabled then
            pairNotes[#pairNotes + 1] = string.format("%s~%s=%s", tostring(npc1.recordId), tostring(npc2.recordId), why)
        end
    end

    local function findBestPairs(applyHistoryFilter, skipSet)
        local bestNormal = nil
        local bestSeated = nil
        local validCount = 0
        for i, npc1 in ipairs(npcs) do
            local f1 = facts[npc1]
            if Utils.isObjValid(npc1) and f1 and candidateAllowed(f1) then
                for j = i + 1, #npcs do
                    slicePoint(ctx)
                    local npc2 = npcs[j]
                    local f2 = facts[npc2]
                    if Utils.isObjValid(npc1) and Utils.isObjValid(npc2)
                        and f2 then
                        local pairKey = makePairKey(npc1.id, npc2.id)
                        if not pairAllowed(f1, f2, pairKey, npc1, npc2, skipSet) then
                            note(npc1, npc2, "not_allowed")
                            goto continuePair
                        end
                        local isStatic1 = f1.isStatic
                        local isStatic2 = f2.isStatic
                        local isSitting1 = f1.isSitting
                        local isSitting2 = f2.isSitting
                        local isValid = false
                        local isSeatedFallback = false

                        local apart = ConversationDistance.between(npc1.position, npc2.position)
                        if apart > scanRadius then
                            note(npc1, npc2, string.format("apart:%d", math.floor(apart)))
                            goto continuePair
                        end
                        local dist = 0
                        local score = 0
                        if isStatic1 and isStatic2 then

                            dist = apart
                            score = dist

                            if dist < staticDist then
                                isValid = true
                            elseif (isSitting1 and not f1.isWalkBlacklisted)
                                or (isSitting2 and not f2.isWalkBlacklisted) then
                                isValid = true
                                isSeatedFallback = true
                            else
                                note(npc1, npc2, string.format("static_far:%d%s%s", math.floor(dist),
                                    isSitting1 and ":s1" or (f1.isWalkBlacklisted and ":w1" or ""),
                                    isSitting2 and ":s2" or (f2.isWalkBlacklisted and ":w2" or "")))
                            end
                        else

                            isValid = true
                            local d1 = npcDistToPlayer[npc1] or 0
                            local d2 = npcDistToPlayer[npc2] or 0
                            score = (d1 + d2) * 0.5
                        end

                        if isValid then
                            score = score - companyBonus * (f1.company + f2.company)
                            validCount = validCount + 1
                            local inHistory = applyHistoryFilter and conversationHistory.isRecent(npc1.id, npc2.id)
                            if inHistory then
                                if debugEnabled then
                                    PCLog.debug(
                                        "[ProceduralChatter] SKIP recent pair: %s <-> %s (inHistory=true)",
                                        npc1.recordId, npc2.recordId)
                                end
                            else
                                local pair = {
                                    npc1 = npc1,
                                    npc2 = npc2,
                                    isStatic1 = isStatic1,
                                    isStatic2 = isStatic2,
                                    dist = dist,
                                    score = score,
                                    inHistory = false,
                                    seatedFallback = isSeatedFallback
                                }
                                if isSeatedFallback then
                                    if not bestSeated or score < bestSeated.score then
                                        bestSeated = pair
                                    end
                                else
                                    if not bestNormal or score < bestNormal.score then
                                        bestNormal = pair
                                    end
                                end
                            end
                        end
                        ::continuePair::
                    end
                end
            end
        end
        return bestNormal, bestSeated, validCount
    end

    local skipSet = {}

    local MAX_ADDITIONAL_RETRIES = 2
    local MAX_TOTAL_ATTEMPTS = 1 + MAX_ADDITIONAL_RETRIES
    local attempts = 0

    local function findNextBestPairs()
        local bn, bs, vpc = findBestPairs(true, skipSet)
        if not bn and not bs and vpc > 0 then
            PCLog.debug("[ProceduralChatter] All %d valid nearby pairs in history; resetting.", vpc)
            conversationHistory.clear()
            bn, bs = findBestPairs(false, skipSet)
        end
        return bn, bs
    end

    local bestNormal, bestSeated = findNextBestPairs()
    if debugEnabled and #pairNotes > 0 then
        PCLog.debug("[ProceduralChatter] Scan pairs left out: %s", table.concat(pairNotes, " "))
    end

    while attempts < MAX_TOTAL_ATTEMPTS do
        attempts = attempts + 1
        local best = bestNormal
        local usingSeatedFallback = false
        if not best and bestSeated then
            best = bestSeated
            usingSeatedFallback = true
            PCLog.debug("[ProceduralChatter] Normal conversation candidates exhausted; allowing seated fallback.")
        end

        if not best then break end

        local npc1 = best.npc1
        local npc2 = best.npc2
        if not Utils.isObjValid(npc1) or not Utils.isObjValid(npc2) then
            return { started = false, exhausted = true }
        end
        local isStatic1 = best.isStatic1
        local isStatic2 = best.isStatic2

        PCLog.debug("[ProceduralChatter] Starting conversation: %s <-> %s (score=%.1f, inHistory=%s)",
            npc1.recordId, npc2.recordId, best.score, tostring(best.inHistory))

        local started = false


        if not settingsGeneral:get("01_ChatterEnabled") then
            return { started = false, exhausted = true, disabled = true }
        end

        local seated = usingSeatedFallback or best.seatedFallback
        local meetAt, reachable = nil, true
        if (seated or not (isStatic1 and isStatic2))
            and ConversationDistance.between(npc1.position, npc2.position) > walkArrivalDist then
            local walker, other = npc1, npc2
            if isStatic1 then walker, other = npc2, npc1 end
            local length, middle = NavPath.halfway(walker, other.position, walkArrivalDist)
            reachable = length == nil or (length ~= false and length <= scanRadius * MAX_DETOUR)
            meetAt = middle
            if not reachable then
                PCLog.debug("[ProceduralChatter] No way between %s and %s (route=%s).", npc1.recordId, npc2.recordId,
                    tostring(length))
            end
        end
        if not reachable then
            started = false
        elseif seated then
            started = ConversationManager.startConversation(npc1, npc2, walkArrivalDist, {
                allowSeatedMover = true, staticDistance = staticDist,
            })
        elseif isStatic1 and isStatic2 then
            started = ConversationManager.startConversation(npc1, npc2, nil, { staticDistance = staticDist })
        elseif isStatic1 then
            started = ConversationManager.startConversation(npc2, npc1, walkArrivalDist, { staticDistance = staticDist })
        else
            started = ConversationManager.startConversation(npc1, npc2, walkArrivalDist, { staticDistance = staticDist,
                meetAt = meetAt })
        end

        if started then
            return { started = true, npc1 = npc1, npc2 = npc2 }
        end


        local pairKey = makePairKey(npc1.id, npc2.id)
        skipSet[pairKey] = true
        if attempts < MAX_TOTAL_ATTEMPTS then
            PCLog.debug("[ProceduralChatter] Pair rejected by ConversationManager; retrying (%d/%d).",
                attempts, MAX_TOTAL_ATTEMPTS)
            bestNormal, bestSeated = findNextBestPairs()
        end
    end


    if not ConversationManager.hasActive() then
        return { started = false, cooldown = 5.0, exhausted = true }
    end
    return { started = false, exhausted = true }
end



local function beginScan(ctx)
    ctx = ctx or {}
    local slice = { used = 0, budget = 1 }
    ctx._slice = slice
    local co = coroutine.create(function()
        return scan(ctx)
    end)
    return { coroutine = co, context = ctx, slice = slice }
end

local function stepScan(state, budget)
    if not state or not state.coroutine then return true, nil end
    state.slice.budget = math.max(1, math.floor(tonumber(budget) or 24))
    state.slice.used = 0
    local ok, result = coroutine.resume(state.coroutine)
    if not ok then
        state.context._slice = nil
        state.coroutine = nil
        error(result, 0)
    end
    if coroutine.status(state.coroutine) == "dead" then
        state.context._slice = nil
        state.coroutine = nil
        return true, result or { started = false, exhausted = true }
    end
    return false, nil
end

return {
    scan = scan,
    beginScan = beginScan,
    stepScan = stepScan,
}
