



local NPCState = require("scripts.ProceduralChatter.State.NPCState")

local ActivityLifecycle = {}


local busyNpcs = {}
local busyRuns = {}

function ActivityLifecycle.isBusy(npc)
    if not npc or not npc.id then return false end
    if ActivityLifecycle.getBusyReason(npc.id) then return true end
    if NPCState.isSleeping(npc.id) or NPCState.isPendingSleep(npc.id) then return true end
    if NPCState.isInTransit(npc.id) then return true end
    return false
end

function ActivityLifecycle.getBusyReason(npcId)
    return busyNpcs[npcId]
end

function ActivityLifecycle.setBusyReason(npcId, reason)
    busyNpcs[npcId] = reason
    busyRuns[npcId] = nil
end



function ActivityLifecycle.setBusyRun(npcId, reason, runId)
    busyNpcs[npcId] = reason
    busyRuns[npcId] = tostring(runId)
end

function ActivityLifecycle.clearActivityTracking(npcId)
    ActivityLifecycle.setBusyReason(npcId, nil)
end

function ActivityLifecycle.onSetBusy(data)

    if not data then return end
    local npcId = data.npcId or (data.npc and data.npc.id)
    if not npcId then return end
    if data.busy then
        ActivityLifecycle.setBusyReason(npcId, "conversation")
    else
        ActivityLifecycle.setBusyReason(npcId, nil)
    end
end

function ActivityLifecycle.resetRuntimeState()
    busyNpcs = {}
    busyRuns = {}
end


function ActivityLifecycle.onRoleReleased(run, npcId)
    if busyRuns[npcId] == tostring(run.runId) then ActivityLifecycle.clearActivityTracking(npcId) end
end



function ActivityLifecycle.onSequenceRunFinished(ev)
    if not ev or ev.source ~= "activity" then return end
    for _, participant in ipairs(ev.participants or {}) do
        local npcId = tostring(participant.npcId or participant)
        if busyRuns[npcId] == tostring(ev.runId) then
            ActivityLifecycle.clearActivityTracking(npcId)
        end
    end
end

return ActivityLifecycle
