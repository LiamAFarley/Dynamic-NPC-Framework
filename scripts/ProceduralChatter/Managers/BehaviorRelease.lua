
local world = require('openmw.world')
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ActivityManager = require("scripts.ProceduralChatter.Managers.ActivityManager")
local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SleepManager = require("scripts.ProceduralChatter.Managers.SleepManager")
local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")
local Scheduler = require("scripts.ProceduralChatter.Schedule.Scheduler")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local SermonAudience = require("scripts.ProceduralChatter.Managers.SermonAudience")


local BEHAVIOR_INTENT_KEYS = {
    "assignedSeat",
    "assignedBed",
    "wakeRequest",
    "waitWrapUp",
    "hostile",
    "scheduleDeparture",
    "pendingArrivalWalk",
    "pendingTransitionWalk",
    "pendingExteriorTravel",
    "journeyWalk",
    "preActivityPos",
    "convPartner",
    "convReturn",
    "nativeWander",
    "scheduleWander",
    "sequenceReturn",
    "attend",
    "floorSleep",
}

local PC_STATES = {
    idle = true,
    walking = true,
    sitting = true,
    sleeping = true,
    waking = true,
    conversation = true,
    pending_conversation = true,
    returning = true,
    departing = true,
    transitioning = true,
    arriving = true,
    traveling_to_destination = true,
    at_destination = true,
    traveling_home = true,
    at_home = true,
    traveling_to_seat = true,
    pending_sleep = true,
    combat = true,
    hostile = true,
    sermon_attending = true,
}


local BehaviorRelease = {}

function BehaviorRelease.endConversation(npcId, source)
    local player = world.players[1]
    if player then
        player:sendEvent("PC_SequenceEndConversation", {
            npcIds = { npcId }, reason = source,
        })
    end
end



function BehaviorRelease.releaseAll(npcId, actor, source)

    require("scripts.ProceduralChatter.Managers.LeanGlobal").drop(npcId, source or "takeover")
    if source ~= 'journey_departure' then
        require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').cancel(npcId, source)
    end
    SequenceManager.cancelForNpc(npcId, source)
    SermonAudience.releaseListener(npcId, source)
    SittingGlobal.cancelSeatQuestion(npcId)
    SequenceManager.releaseHoldForReturnIntent(npcId, source)
    BehaviorRelease.endConversation(npcId, source)

    ActivityManager.clearForNpc(npcId, source)
    SittingGlobal.forceRelease(npcId, true)
    SleepManager.clearResolvedIntent(npcId, source)
    Scheduler.clearAssignment(npcId, source)
    Relocator.releaseNpc(npcId)
    require("scripts.ProceduralChatter.Schedule.Background.BackgroundLane").releaseNpc(npcId)
    require("scripts.ProceduralChatter.Schedule.Track.TrackDirector").abandonNpc(npcId)
    PCIntentStore.clearKeys(npcId, BEHAVIOR_INTENT_KEYS)
    if PC_STATES[NPCState.get(npcId)] then NPCState.clear(npcId) end
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_ClearMovementState", {
            reason = source, resetHTN = true, preserveAiPackages = true,

            preserveSchedule = source == 'journey_departure' or nil,
        })
        actor:sendEvent("PC_HTNIntentDirty", {})
        actor:sendEvent("PC_RestoreHello", {})
        return true
    end
    return false
end

return BehaviorRelease
