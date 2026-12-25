
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Identity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local core = require('openmw.core')
local SleepPoseGuard = {}
function SleepPoseGuard.movementOwns(npcId, acceptingBed)
    if Block.isBlocked(npcId) or NPCState.isHostile(npcId) then return true end
    for _, key in ipairs({ 'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk',
        'pendingExteriorTravel', 'sequenceReturn', 'convReturn' }) do
        if Intents.hasKey(npcId, key) then return true end
    end
    local action = Intents.getKey(npcId, 'sequenceAction')
    if action then
        local lean = acceptingBed and Intents.getKey(npcId, 'leanHold')
        return not (lean and lean.runId == action.runId)
    end
    return false
end
function SleepPoseGuard.wake(npc, data, queued)
    if SleepPoseGuard.movementOwns(npc.id) then return false end
    if data.cellKey and Identity.normalizeCellKey(npc.cell) ~= data.cellKey then return false end
    if data.deadline and core.getSimulationTime() > data.deadline then return false end
    local req = Intents.getKey(npc.id, 'wakeRequest')
    local bed = Intents.getKey(npc.id, 'assignedBed')
    if data.reason == 'bed_abort' then
        if req then return false end
        if bed then return tostring(bed.bedId) == tostring(data.bedId) and bed.gameTime == data.claimGameTime end
        return queued == true
    end
    if req then return req.token == data.wakeToken end


    return queued == true and not bed and data.reason ~= 'wake_lerp'
end
return SleepPoseGuard
