



local core = require('openmw.core')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local types = require('openmw.types')
local world = require('openmw.world')

local ActivityLifecycle = require("scripts.ProceduralChatter.Managers.ActivityLifecycle")
local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local Chooser = require("scripts.ProceduralChatter.Chooser.Chooser")
local Endings = require("scripts.ProceduralChatter.Chooser.Endings")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local TrackCursor = require("scripts.ProceduralChatter.Schedule.Track.TrackCursor")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local WaitRuntime = require("scripts.ProceduralChatter.Shared.WaitRuntime")

local WaitWrapUp = {}

local function dbg(fmt, ...) ActivityNpcUtils.dbg(fmt, ...) end

local function scheduleOwnsRun(run)
    if run.status ~= "active" then return false end
    for _, participant in pairs(run.participants or {}) do
        local goal = TrackPolicy.goal(participant.npcId)
        if goal and goal.runId == run.runId then return true end
    end
    return false
end



local function onlyInScheduleRuns(npcId)
    local runs = SequenceRunStore.listPlaying(npcId)
    if #runs == 0 then return false end
    for _, run in ipairs(runs) do
        if not scheduleOwnsRun(run) then return false end
    end
    return true
end


function WaitWrapUp.wrapUpInstantForWait()
    local player = world.players[1]
    if not player or not player.cell then return end

    Chooser.clearAll()

    local affected = {}
    local seen = {}
    local function involve(npc)
        if not npc or not npc.id then return end
        local key = tostring(npc.id)
        if seen[key] then return end





        local wrapped = 0
        wrapped = SequenceManager.wrapRoutineCycleForWait(npc.id, "wait_wrap_up") or 0
        if wrapped > 0 then
            seen[key] = true
            return
        end
        if SequenceRoutineHold.isHeld(npc.id) then return end






        local goal = TrackPolicy.goal(npc.id)
        local run = goal and goal.runId and SequenceRunStore.get(goal.runId)
        local row = TrackCursor.get(npc.id)
        local wrapRunId = row and row.runId
            and not require("scripts.ProceduralChatter.Schedule.Track.TrackDirector").pastTeardownWindow(npc)
            and row.runId
        if wrapRunId and SequenceManager.resumeWrapUpAfterWait(wrapRunId, row.blockEnd) then
            seen[key] = true
            dbg("wrapUpInstantForWait: keep wrap-up run %s npc=%s", tostring(wrapRunId), tostring(npc.id))
            return
        end
        if run and run.status == "active" then
            seen[key] = true
            dbg("wrapUpInstantForWait: keep schedule run %s npc=%s (segment still current)",
                tostring(goal.runId), tostring(npc.id))
            return
        end
        if onlyInScheduleRuns(npc.id) then
            seen[key] = true
            dbg("wrapUpInstantForWait: keep npc=%s (participant of a current schedule run)", tostring(npc.id))
            return
        end
        seen[key] = true
        table.insert(affected, npc)


        SequenceManager.cancelForNpc(npc.id, "wait_wrap_up")
        ActivityLifecycle.clearActivityTracking(npc.id)
        local state = NPCState.get(npc.id)
        if state ~= "sitting" and state ~= "traveling_to_seat" then NPCState.clear(npc.id) end
    end



    local tWalk = FrameTiming.mark()
    local cellNpcs = player.cell:getAll(types.NPC)
    FrameTiming.part("walk.WaitWrapUp.wrapUpInstantForWait", tWalk)
    if WorkCounters.on then WorkCounters.walk("WaitWrapUp.wrapUpInstantForWait", player.cell, "NPC", #cellNpcs) end
    for _, npc in ipairs(cellNpcs) do
        local state = NPCState.get(npc.id)
        if ActivityLifecycle.getBusyReason(npc.id)
            or (state == "sequence" and #SequenceRunStore.listPlaying(npc.id) > 0) then
            involve(npc)
        end
    end




    for _, actor in ipairs(SequenceManager.activeParticipantActorsInCell(player.cell)) do
        involve(actor)
    end

    if #affected > 0 then
        dbg("wrapUpInstantForWait: stopped %d activity/activities", #affected)
    end

    for _, npc in ipairs(affected) do
        PCIntentStore.set(npc.id, "waitWrapUp", true)
        npc:sendEvent("PC_HTNIntentDirty", {})
    end


end



local CLEANUP_REQUESTABLE_KEYS = {
    pendingArrivalWalk = true,
    pendingTransitionWalk = true,
    pendingExteriorTravel = true,

    scheduleDeparture = true,
}




function WaitWrapUp.onCleanupRequest(data)
    if not data or not data.npcId then
        PCLog.warn("[ActivityManager] PC_HTNActivityCleanupRequest rejected: missing npcId")
        return
    end
    local npcId = data.npcId

    local intent = PCIntentStore.get(npcId) or {}
    local cleared = {}


    local function matches(key)
        if not data.expectedKeys then return true end
        return WaitRuntime.sameValue(intent[key], data.expectedKeys[key])
    end
    if type(data.clearKeys) == "table" then
        for _, key in ipairs(data.clearKeys) do
            if CLEANUP_REQUESTABLE_KEYS[key] and intent[key] ~= nil and matches(key) then
                PCIntentStore.clearKey(npcId, key)
                cleared[#cleared + 1] = key
            end
        end
    end


    if intent.waitWrapUp ~= nil and matches("waitWrapUp") then
        PCIntentStore.clearKey(npcId, "waitWrapUp")
        cleared[#cleared + 1] = "waitWrapUp"
        Endings.ended(npcId, "wait_cleanup")
    end



    local npc = Utils.resolveActorHandle(data.npc, npcId)
    if not npc or not Utils.isObjValid(npc) then
        dbg("cleanup cleared npc=%s keys=%s (actor not loaded)",
            tostring(npcId), table.concat(cleared, ","))
        return
    end
    local held = WaitRuntime.isHolding(npcId)
    if held then
        core.sendGlobalEvent('PC_WaitCleanupCommitted', {
            npcId = npcId, waitToken = data.waitToken, restoreWander = data.restoreWander == true,
        })
    end
    npc:sendEvent("PC_HTNActivityCleanupCommitted", { restoreWander = not held and data.restoreWander == true })
    npc:sendEvent("PC_HTNIntentDirty", { key = "waitWrapUp", reason = "activity_cleanup_committed" })
    dbg("cleanup committed npc=%s keys=%s restoreWander=%s",
        tostring(npcId), table.concat(cleared, ","), tostring(data.restoreWander == true))
end

return WaitWrapUp
