

local core = require("openmw.core")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local Scheduler = require("scripts.ProceduralChatter.Schedule.Scheduler")
local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")
local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SleepManager = require("scripts.ProceduralChatter.Managers.SleepManager")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")

local StaleStateCleanup = {}

local activeConversationHeartbeats = {}
local firstBeatGrace = {}
local STALE_CONVERSATION_TIMEOUT = 45.0


local STALE_CLEANUP_MAX_ACTORS_PER_TICK = 50
local _cleanupList = nil
local _cleanupIndex = 1
local _cleanupCellKey = nil

local function cellKey(cell)
    if not cell then return nil end
    if cell.isExterior then
        local gx = cell.gridX or 0
        local gy = cell.gridY or 0
        return string.format("ext_%d_%d", gx, gy)
    end
    local name = cell.name or ""
    return name ~= "" and name or nil
end

function StaleStateCleanup.resetForCellChange()
    _cleanupList = nil
    _cleanupIndex = 1
    _cleanupCellKey = nil
end


function StaleStateCleanup.resetRuntimeState()
    activeConversationHeartbeats = {}
    firstBeatGrace = {}
    StaleStateCleanup.resetForCellChange()
end

local function hasFreshConversationHeartbeat(npcId, now)
    local lastHeartbeat = activeConversationHeartbeats[npcId]
    if lastHeartbeat then return (now - lastHeartbeat) <= STALE_CONVERSATION_TIMEOUT end
    local partner = PCIntentStore.getKey(npcId, "convPartner")
    local returning = PCIntentStore.getKey(npcId, "convReturn")
    local owner = partner or returning
    if not owner then firstBeatGrace[npcId] = nil; return false end
    local token = tostring(owner.sessionId) .. ":" .. tostring(owner.timestamp or owner.createdAt)
    local grace = firstBeatGrace[npcId]
    if not grace or grace.token ~= token then
        grace = { token = token, since = now }
        firstBeatGrace[npcId] = grace
    end
    return now - grace.since <= STALE_CONVERSATION_TIMEOUT
end

function StaleStateCleanup.dropOrphanedConversation(npc, npcId, state, skipReturn)
    local intent = PCIntentStore.get(npcId)
    local partner = intent.convPartner
    local blocked = skipReturn or NPCState.isHostile(npcId)
        or require('scripts.ProceduralChatter.State.BehaviorBlock').isBlocked(npcId)
        or require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').owns(npcId)
    for _, key in ipairs({ 'assignedSeat', 'assignedBed', 'wakeRequest', 'hostile',
        'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk', 'pendingExteriorTravel',
        'sequenceAction', 'seatedSequence', 'sequenceReturn' }) do
        if intent[key] then blocked = true end
    end
    if not blocked and partner and not intent.convReturn then
        PCIntentStore.set(npcId, 'convReturn', {
            sessionId = partner.sessionId,
            returnMode = partner.returnMode or 'native',
            timestamp = core.getSimulationTime(),
        })
    elseif blocked then
        PCIntentStore.clearKey(npcId, 'convReturn')
    end
    PCIntentStore.clearKey(npcId, "convPartner")
    if state == "conversation" or state == "pending_conversation" then
        NPCState.clear(npcId)
    end
    StaleStateCleanup.clearConversationHeartbeat(npcId)
    if npc then SittingGlobal.onConversationReset({ npc = npc }) end
end

function StaleStateCleanup.cleanupStaleConversationIntents(npc, npcId, state, now, dialogueMenuActive)
    if dialogueMenuActive or not npc or not npcId then return end
    now = now or core.getSimulationTime()

    local hasPartner = PCIntentStore.hasKey(npcId, "convPartner")
    local hasReturn = PCIntentStore.hasKey(npcId, "convReturn")
    if not hasPartner and not hasReturn then return end



    local heartbeatFresh = hasFreshConversationHeartbeat(npcId, now)
    local dirty = false

    if hasPartner and not heartbeatFresh then
        Utils.log("[global] cleanupStaleStates: clearing stale convPartner for %s", npc.recordId)
        StaleStateCleanup.dropOrphanedConversation(npc, npcId, state)
        dirty = true
    end

    if dirty then
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
end

function StaleStateCleanup.cleanupStaleStates(cell, dialogueMenuActive)
    if not cell then
        StaleStateCleanup.resetForCellChange()
        return
    end
    local key = cellKey(cell)
    if _cleanupCellKey and key and _cleanupCellKey ~= key then
        _cleanupList = nil
        _cleanupIndex = 1
    end
    _cleanupCellKey = key
    local isNight = TimeService.getPeriod() == "night"
    local now = core.getSimulationTime()

    if not _cleanupList then
        _cleanupList = Utils.collectCellNpcs(cell, { useActiveActors = false })
        _cleanupIndex = 1
    end

    local endIndex = math.min(_cleanupIndex + STALE_CLEANUP_MAX_ACTORS_PER_TICK - 1, #_cleanupList)
    for i = _cleanupIndex, endIndex do
        local npc = _cleanupList[i]
        if npc and not require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').owns(npc.id) then
            local npcId = npc.id
            local state = NPCState.get(npcId)


            if (state == "traveling_to_destination" or state == "at_destination"
                    or state == "traveling_home" or state == "at_home") then
                local assignment = Scheduler.getAssignment(npcId)



                local hasExteriorTravelOwner = state == "traveling_to_destination"
                    and Relocator.hasCorrelatedExteriorTravel(npcId)
                if not assignment and not hasExteriorTravelOwner and not Relocator.hasCurrentArrivalWalk(npcId, npc) then
                    Utils.log("[global] cleanupStaleStates: clearing stale schedule state '%s' for %s", state, npc.recordId)
                    NPCState.clear(npcId)
                    PCIntentStore.clearKeys(npcId, {
                        "scheduleDeparture",
                        "pendingTransitionWalk",
                        "pendingArrivalWalk",
                        "pendingExteriorTravel",
                    })
                    npc:sendEvent("PC_HTNIntentDirty", {})
                elseif hasExteriorTravelOwner then
                    Utils.log("[global] cleanupStaleStates: preserving exterior travel owner for %s", npc.recordId)
                end
            end



            if not dialogueMenuActive and state == "conversation" then
                if not hasFreshConversationHeartbeat(npcId, now) then
                    Utils.log("[global] cleanupStaleStates: clearing stale 'conversation' for %s", npc.recordId)
                    NPCState.clear(npcId)
                end
            end

            if not dialogueMenuActive and state == "pending_conversation" then
                local intent = PCIntentStore.get(npcId)
                local hasConvIntent = intent and intent.convPartner
                local pendingAge = now - (intent and intent.updatedAt or 0)
                if not hasConvIntent and not hasFreshConversationHeartbeat(npcId, now) and pendingAge > 5.0 then
                    Utils.log("[global] cleanupStaleStates: clearing stale 'pending_conversation' for %s", npc.recordId)
                    NPCState.clear(npcId)
                end
            end



            if state == "sequence" then
                if not SequenceManager.isNpcActive(npcId) then
                    Utils.log("[global] cleanupStaleStates: clearing orphaned 'sequence' for %s", npc.recordId)
                    SequenceManager.cancelForNpc(npcId, "stale_sequence")
                    PCIntentStore.clearKey(npcId, "sequenceAction")
                    PCIntentStore.clearKey(npcId, "seatedSequence")
                    NPCState.clear(npcId)
                    npc:sendEvent("PC_HTNIntentDirty", {})
                end
            end


            if state == "sitting" then
                if not SittingGlobal.isSitting(npc) then
                    Utils.log("[global] cleanupStaleStates: clearing stale 'sitting' for %s", npc.recordId)
                    NPCState.clear(npcId)
                end
            end

            StaleStateCleanup.cleanupStaleConversationIntents(npc, npcId, state, now, dialogueMenuActive)


            local seatIntent = PCIntentStore.getKey(npcId, "assignedSeat")
            if seatIntent and seatIntent.conversationAngle then
                local hasConvIntent = PCIntentStore.hasKey(npcId, "convPartner")
                if not hasConvIntent and not hasFreshConversationHeartbeat(npcId, now) then
                    Utils.log("[global] cleanupStaleStates: clearing stale conversationAngle for %s", npc.recordId)
                    seatIntent.conversationAngle = nil
                    seatIntent.conversationSessionId = nil
                    PCIntentStore.setSilent(npcId, "assignedSeat", seatIntent)
                end
            end


            if state == "traveling_to_seat" then
                if not SittingGlobal.isSeatingInProgress(npcId) then
                    Utils.log("[global] cleanupStaleStates: clearing stale 'traveling_to_seat' for %s", npc.recordId)
                    NPCState.clear(npcId)
                end
            end

            if state == "arriving" or state == "departing"
                or state == "transitioning" or state == "returning" then
                if not Relocator.isInTransit(npcId) then
                    Utils.log("[global] cleanupStaleStates: clearing stale '%s' for %s",
                        state, tostring(npc.recordId))
                    NPCState.clear(npcId)
                    PCIntentStore.clearKeys(npcId, {
                        "scheduleDeparture",
                        "pendingTransitionWalk",
                        "pendingArrivalWalk",
                    })
                    npc:sendEvent("PC_HTNIntentDirty", {})
                end
            end


            if state == "sleeping" then
                if not SleepManager.isInBed(npcId) and not isNight then
                    Utils.log("[global] cleanupStaleStates: clearing stale 'sleeping' for %s", npc.recordId)
                    NPCState.clear(npcId)
                    PCIntentStore.clearKey(npcId, "assignedBed")
                    npc:sendEvent("PC_HTNIntentDirty", {})
                end
            end
        end
    end

    _cleanupIndex = endIndex + 1
    if _cleanupIndex > #_cleanupList then
        _cleanupList = nil
    end
end

function StaleStateCleanup.onConversationHeartbeat(ev)
    if not ev then return end
    local now = core.getSimulationTime()
    if ev.initiatorId then activeConversationHeartbeats[ev.initiatorId] = now end
    if ev.targetId then activeConversationHeartbeats[ev.targetId] = now end
end

function StaleStateCleanup.onConversationEnded(ev)
    if not ev then return end
    local now = core.getSimulationTime()


    if ev.initiatorId then activeConversationHeartbeats[ev.initiatorId] = now end
    if ev.targetId then activeConversationHeartbeats[ev.targetId] = now end
end

function StaleStateCleanup.clearConversationHeartbeat(npcId)
    if npcId then
        activeConversationHeartbeats[npcId] = nil
        firstBeatGrace[npcId] = nil
    end
end

return StaleStateCleanup
