



local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")

local types = require('openmw.types')

local Free = {}




function Free.check(npc, claim)
    local id = npc.id
    local talking = claim == "conversation"
    if types.Player.objectIsInstance(npc) then return false, "player" end
    if not npc.enabled then return false, "disabled" end
    if types.Actor.isDead(npc) then return false, "dead" end
    if Block.isBlocked(id) then return false, "takeover" end
    if not talking and not TrackPolicy.serves('activity', id) then return false, "schedule_row" end
    if SequenceRoutineHold.isHeld(id) then return false, "routine_hold" end

    if SequenceRunQuery.playsIn(id) and not (talking and SequenceRunQuery.allowsConversation(id)) then
        return false, "sequence"
    end


    if Context.isGlobal and not talking
        and (SittingState.clipExits[id] or SittingState.pendingStandTeleports[id]) then
        return false, "standing_up"
    end

    local owner
    if talking then
        owner = PCIntentStore.firstStoredOwnerKey(id, "assignedSeat", "leanHold", "convPartner", "convReturn")
    else
        owner = PCIntentStore.firstStoredOwnerKey(id, "assignedSeat", "leanHold")
    end
    if owner then return false, owner end
    local label = NPCState.get(id)
    if not talking then
        if PCIntentStore.hasKey(id, "leanHold") and PCIntentStore.field(id, "leanHold", "phase") ~= "settled" then
            return false, "lean_walk"
        end
        local seat = PCIntentStore.hasKey(id, "assignedSeat")
        if seat and label ~= "sitting" then return false, "seat_walk" end
        if not seat and TrackPolicy.seatWanted(id) then return false, "seat_first" end
        if label == "conversation" or label == "pending_conversation" then return false, "conversation" end
    end
    if label == "sleeping" or label == "pending_sleep" or label == "waking" then return false, "sleep" end
    if NPCState.isInTransit(id) then return false, "transit" end
    if NPCState.hasScheduleHandoff(id) then return false, "schedule_handoff" end
    return true
end

return Free
