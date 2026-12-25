




local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")

local PoseSetup = {}

function PoseSetup.matches(current, reported)
    if not current or not reported then return current == reported end
    return current.runId == reported.runId and current.roleId == reported.roleId
        and current.generation == reported.generation
end

function PoseSetup.reply(owner, npcId, ok, reason)
    if type(owner) ~= "table" then return end
    if owner.runId then
        return require("scripts.ProceduralChatter.Managers.SequenceManager").onPoseSetupResult(owner, npcId, ok, reason)
    end
end


function PoseSetup.isWaitingForSeat(npcId, owner)
    local run = require("scripts.ProceduralChatter.Sequences.SequenceRunStore").get(owner.runId)
    local row = run and run.awaitingPose and run.awaitingPose[owner.roleId]
    return row ~= nil and row.op == "seat" and row.generation == owner.generation
        and tostring(row.npcId) == tostring(npcId)
end



function PoseSetup.onSeated(ev)
    if not (ev and ev.npcId) then return end
    local owner = { runId = ev.runId, roleId = ev.roleId, generation = ev.generation }
    local seat = PCIntentStore.getKey(ev.npcId, "assignedSeat")
    local setup = seat and seat.setup
    if not setup or not PoseSetup.matches(setup, owner) or tostring(seat.stoolId) ~= tostring(ev.stoolId)
        or tonumber(seat.slotIndex) ~= tonumber(ev.slotIndex) then return end
    if PoseSetup.isWaitingForSeat(ev.npcId, owner) then
        PoseSetup.reply(owner, ev.npcId, true, "seated")
    else
        require("scripts.ProceduralChatter.Managers.SittingGlobal").clearSeatSetup(ev.npcId)
    end
end

return PoseSetup
