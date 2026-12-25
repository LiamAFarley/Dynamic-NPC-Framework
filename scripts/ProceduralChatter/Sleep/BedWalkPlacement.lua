


local core = require('openmw.core')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local SleepPoseGuard = require('scripts.ProceduralChatter.Sleep.SleepPoseGuard')
local TrackPolicy = require('scripts.ProceduralChatter.Shared.TrackPolicy')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')

local BedWalkPlacement = {}


function BedWalkPlacement.place(npc, reason)
    local bed = Intents.getKey(npc.id, 'assignedBed')
    if not bed or bed.teleport == true or NPCState.get(npc.id) ~= 'pending_sleep'
        or Intents.hasKey(npc.id, 'wakeRequest') or SleepPoseGuard.movementOwns(npc.id)
        or (bed.returnUntil and core.getSimulationTime() < bed.returnUntil) then
        return false
    end
    bed.teleport = true
    Intents.set(npc.id, 'assignedBed', bed)
    npc:sendEvent('PC_HTNIntentDirty', {})
    print(string.format('[SleepManager] bed walk placed npc=%s bed=%s reason=%s',
        tostring(npc.recordId), tostring(bed.bedId), tostring(reason)))
    return true
end




function BedWalkPlacement.afterWindow(npc, timeoutMinutes)
    local bed = Intents.getKey(npc.id, 'assignedBed')
    if not bed or bed.teleport == true then return false end
    if bed.gameTime and (core.getGameTime() - bed.gameTime) / 60 < timeoutMinutes
        and require('scripts.ProceduralChatter.Shared.ScheduleObservation').isObserved(npc) then
        return false
    end
    return BedWalkPlacement.place(npc, 'bed_walk_overdue')
end



function BedWalkPlacement.onWalkStalled(ev)
    local npc = ev and Utils.resolveActorHandle(ev.actor, ev.npcId)
    if not npc then return end
    local bed = Intents.getKey(npc.id, 'assignedBed')
    if not bed or tostring(bed.bedId) ~= tostring(ev.bedId) or bed.gameTime ~= ev.claimGameTime then return end
    local row = TrackPolicy.goal(npc.id)
    if row and row.allowInstant == false then return end
    BedWalkPlacement.place(npc, ev.reason)
end

return BedWalkPlacement
