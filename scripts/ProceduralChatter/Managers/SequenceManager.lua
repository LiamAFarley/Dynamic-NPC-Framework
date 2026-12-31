
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local Returns = require("scripts.ProceduralChatter.Chooser.Returns")







local core = require('openmw.core')
local world = require('openmw.world')
local storage = require('openmw.storage')
local util = require('openmw.util')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ListenerActivity = require("scripts.ProceduralChatter.Managers.ListenerActivity")
local AudienceFocus = require("scripts.ProceduralChatter.Managers.AudienceFocus")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SequenceHeldAssets = require("scripts.ProceduralChatter.Sequences.SequenceHeldAssets")
local SequenceTeardown = require("scripts.ProceduralChatter.Sequences.SequenceTeardown")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local SequenceClipHold = require("scripts.ProceduralChatter.Sequences.SequenceClipHold")
local SequenceEntryFit = require("scripts.ProceduralChatter.Sequences.SequenceEntryFit")
local SequenceConsumption = require("scripts.ProceduralChatter.Sequences.SequenceConsumption")
local EquipmentFit = require("scripts.ProceduralChatter.Shared.EquipmentFit")
local ClosedHelmets = require("scripts.ProceduralChatter.Shared.ClosedHelmets")
local TargetResolver = require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")

local SequenceManager = {}

local runCounter = 0

local ACTION_TIMEOUTS = {
    moveTo = 90, orient = 5, pose = 8, animate = 30, wait = 60, wander = 60,
    ["prop.attach"] = 3, ["prop.clear"] = 3,
    ["prop.equip"] = 10, ["prop.unequip"] = 10, stance = 4, speak = 12,
    parallel = 30, group = 60,
}





local SEAT_OCCUPY_TIMEOUT = 120

local LOCAL_ACTIONS = {
    animate = true, wait = true, wander = true, speak = true,
    moveTo = true, orient = true, pose = true, stance = true, seatLean = true,
    ["prop.attach"] = true, ["prop.clear"] = true,
    ["prop.equip"] = true, ["prop.unequip"] = true,
    parallel = true, group = true,
}


local SEATED_ACTIONS = {
    animate = true, wait = true, speak = true, orient = true, seatLean = true,
    ["prop.attach"] = true, ["prop.clear"] = true,
    ["prop.equip"] = true, ["prop.unequip"] = true,
}
local COORD_ACTIONS = {
    barrier = true, branch = true, release = true, ["target.resolve"] = true, ["object.disable"] = true,
    ["object.enable"] = true, ["object.restock"] = true,
    ["inventory.grant"] = true, ["inventory.remove"] = true, ["inventory.transfer"] = true,
}

local function log(fmt, ...)
    PCLog.info("[SequenceManager] " .. string.format(fmt, ...))
end

local function stringList(value)
    if type(value) == "string" then return true end
    if type(value) ~= "table" then return false end
    for _, item in ipairs(value) do
        if type(item) ~= "string" then return false end
    end
    return true
end

local function validateRequirementsPayload(payload, depth)
    depth = depth or 0
    if depth > 8 or type(payload) ~= "table" then return false, "not_table" end
    for _, key in ipairs({ "blacklist", "race", "class", "faction", "location", "region", "offersAny" }) do
        if payload[key] ~= nil and not stringList(payload[key]) then return false, key end
    end
    if payload.gender ~= nil and payload.gender ~= "m" and payload.gender ~= "f" then
        return false, "gender"
    end
    if payload.raceSexPairs ~= nil then
        if type(payload.raceSexPairs) ~= "table" then return false, "raceSexPairs" end
        for _, pair in ipairs(payload.raceSexPairs) do
            if type(pair) ~= "table" then return false, "raceSexPairs" end
        end
    end
    if payload.weather ~= nil and type(payload.weather) ~= "string" then return false, "weather" end
    if payload.beast ~= nil and type(payload.beast) ~= "boolean" then return false, "beast" end
    if payload.time ~= nil then
        if type(payload.time) ~= "table" or type(payload.time.min) ~= "number"
            or type(payload.time.max) ~= "number" then return false, "time" end
    end
    if payload.quest ~= nil then
        local quests = payload.quest
        if type(quests) == "table" and quests.id then quests = { quests } end
        if type(quests) ~= "table" then return false, "quest" end
        for _, quest in ipairs(quests) do
            if type(quest) ~= "table" or type(quest.id) ~= "string" then return false, "quest" end
        end
    end
    for _, key in ipairs({ "target", "initiator" }) do
        if payload[key] ~= nil then
            local ok, reason = validateRequirementsPayload(payload[key], depth + 1)
            if not ok then return false, key .. ":" .. tostring(reason) end
        end
    end
    return true
end



local focusSection = storage.globalSection("PC_SequenceFocus")



local stepContainsSpeak

local function focusKey(run, step)
    return tostring(run.runId) .. ":" .. tostring(step.id) .. ":" .. tostring(step.role)
end







local function payloadSpeakSeconds(payload, depth)
    depth = tonumber(depth) or 0
    if depth > 4 or type(payload) ~= "table" then return nil end
    if type(payload.line) == "table" and tonumber(payload.line.duration) then
        return tonumber(payload.line.duration)
    end
    if type(payload.cues) == "table" then
        for _, cue in ipairs(payload.cues) do
            if type(cue.line) == "table" and tonumber(cue.line.duration) then
                return tonumber(cue.line.duration)
            end
        end
    end
    for _, key in ipairs({ "group", "parallel" }) do
        local composite = payload[key]
        if type(composite) == "table" and type(composite.items) == "table" then
            local total, longest = nil, nil
            for _, item in ipairs(composite.items) do
                local seconds = payloadSpeakSeconds(item.payload, depth + 1)
                if seconds then
                    if key == "group" then
                        total = (total or 0) + seconds
                    elseif not longest or seconds > longest then
                        longest = seconds
                    end
                end
            end
            local result = key == "group" and total or longest
            if result then return result end
        end
    end
    return nil
end

local function setSpeakFocus(run, step, payload)
    if not stepContainsSpeak(step) or step.focus == false then return end
    local speaker = step.role and run.participants and run.participants[step.role]
    if not speaker then return end
    local focus = focusSection:getCopy("focus")
    if type(focus) ~= "table" then focus = {} end




    local reaction = type(step.reaction) == "table" and step.reaction or nil
    local speakSeconds = payloadSpeakSeconds(payload)
    if not reaction and type(step.steps) == "table" then
        local composite = payload and (payload.group or payload.parallel) or nil
        local items = type(composite) == "table" and composite.items or nil
        for idx, child in ipairs(step.steps) do
            if type(child.reaction) == "table" then
                reaction = child.reaction
                local childPayload = items and items[idx] and items[idx].payload or nil
                speakSeconds = payloadSpeakSeconds(childPayload) or speakSeconds
                break
            end
        end
    end
    local radius = tonumber(step.focusRadius) or 1500
    if reaction and reaction.radius then
        radius = tonumber(reaction.radius) or radius
    end
    local now = core.getSimulationTime()





    focus[focusKey(run, step)] = {
        runId = run.runId,
        actionId = step.id,
        dispatchGeneration = payload.generation,
        speakerNpcId = speaker.npcId,
        radius = radius,



        expiresAt = now + (speakSeconds or tonumber(payload.timeout) or 12) + 10,



        endsAt = now + (speakSeconds or tonumber(payload.timeout) or 12),
        updatedAt = now,
        reaction = reaction,
        speakSeconds = speakSeconds,
    }
    focusSection:set("focus", focus)
    core.sendGlobalEvent("PC_SequenceFocusChanged", { runId = run.runId, active = true })
    log("focus set run=%s action=%s speaker=%s radius=%.0f expiry=+%.0fs", tostring(run.runId),
        tostring(step.id), tostring(speaker.npcId), radius, (tonumber(payload.timeout) or 12) + 3)
end


local function clearSpeakFocus(run, step)
    local focus = focusSection:getCopy("focus")
    if type(focus) ~= "table" then return end
    local key = focusKey(run, step)
    local record = focus[key]
    if type(record) == "table" and type(record.reaction) == "table" then






        log("defer reaction focus clear run=%s action=%s until run teardown",
            tostring(run.runId), tostring(step.id))
        return
    end
    if record then
        focus[key] = nil
        focusSection:set("focus", focus)
        core.sendGlobalEvent("PC_SequenceFocusChanged", { runId = run.runId, active = false })
    end
end


local function clearRunSpeakFocus(run)


    ListenerActivity.clearRun(run.runId)
    AudienceFocus.clearRun(run.runId)
    local focus = focusSection:getCopy("focus")
    if type(focus) ~= "table" then return end
    local prefix = tostring(run.runId) .. ":"
    local changed = false
    for key in pairs(focus) do
        if tostring(key):sub(1, #prefix) == prefix then
            focus[key] = nil
            changed = true
        end
    end
    if changed then
        focusSection:set("focus", focus)
        core.sendGlobalEvent("PC_SequenceFocusChanged", { runId = run.runId, active = false })
    end
end

local function newRunId()
    runCounter = runCounter + 1
    return string.format("seq_%d_%d_%d", math.floor(core.getSimulationTime() * 1000), runCounter, math.random(1000, 9999))
end

local function stepIndexOf(def, stepId)
    for i, sid in ipairs(def.stepOrder) do
        if sid == stepId then return i end
    end
    return nil
end




local function roleCurrent(run, roleId)
    return run.currents and roleId and run.currents[roleId] or nil
end

local function setRoleCurrent(run, roleId, value)
    run.currents = run.currents or {}
    run.currents[roleId] = value
end

local function clearRoleCurrent(run, roleId)
    if run.currents and roleId then run.currents[roleId] = nil end
end

local function findCurrentByEvent(run, roleId, actionId, generation)
    local byRole = roleId and roleCurrent(run, roleId) or nil
    if byRole and tostring(byRole.actionId) == tostring(actionId)
        and tonumber(byRole.dispatchGeneration) == tonumber(generation) then
        return byRole, roleId
    end
    if roleId ~= nil then return nil end
    for role, current in pairs(run.currents or {}) do
        if tostring(current.actionId) == tostring(actionId)
            and tonumber(current.dispatchGeneration) == tonumber(generation) then
            return current, role
        end
    end
    return nil
end



local function sameObjectId(a, b)
    if a == nil or b == nil then return true end
    if tostring(a) == tostring(b) then return true end
    local idA = tostring(a):match("0x%x+")
    local idB = tostring(b):match("0x%x+")
    return idA ~= nil and idA == idB
end

local function anyCurrent(run)
    return next(run.currents or {}) ~= nil
end

local function anySeated(run)
    return next(run.seatedRoles or {}) ~= nil
end


local function barrierSatisfied(run, step)
    local waitFor = step.waitFor or {}
    local total = #waitFor
    if total == 0 then return true end
    local def = SequenceLibrary[run.definitionId]
    local done = 0
    for _, sid in ipairs(waitFor) do
        local counted = run.completed and run.completed[sid]
        if not counted and run.droppedRoles and def then


            local refStep = def.stepById and def.stepById[sid]
            counted = refStep and refStep.role and run.droppedRoles[refStep.role]
        end
        if counted then done = done + 1 end
    end
    local quorum = step.quorum
    if quorum == nil then return done == total end
    if type(quorum) == "number" then return done >= quorum end
    if type(quorum) == "table" then
        if quorum.count ~= nil then return done >= (tonumber(quorum.count) or 1) end
        if quorum.percent ~= nil then return total > 0 and (done / total) * 100 >= (tonumber(quorum.percent) or 100) end
    end
    return done == total
end

local function vfxIdFor(runId, step, run)
    if step.hold == "routine" then



        local participant = step.role and run and run.participants and run.participants[step.role]
        local who = participant and tostring(participant.npcId) or "actor"
        return string.format("PC_ROUTINE_%s_%s", who, tostring(step.ref or "prop"))
    end
    local suffix = step.vfxIdSuffix and ("_" .. tostring(step.vfxIdSuffix)) or ""
    return string.format("PC_SEQ_%s_%s_%s%s", runId, tostring(step.id), tostring(step.ref or "prop"), suffix)
end

local function cueVfxIdFor(runId, step, cue)
    return string.format("PC_SEQ_%s_%s_cue_%s", tostring(runId), tostring(step.id), tostring(cue.ref))
end

local function collectRunVfxIds(def, run)
    local ids = {}
    local runId = run and run.runId
    local function scanSteps(steps, depth)
        depth = tonumber(depth) or 0
        if depth > 4 then return end
        for _, step in ipairs(steps or {}) do
            if step.action == "prop.attach" then
                if step.hold ~= "routine" then
                    ids[#ids + 1] = vfxIdFor(runId, step, run)
                end
            elseif step.action == "animate" and type(step.cues) == "table" then



                for _, cue in ipairs(step.cues) do
                    if cue.action == "prop.attach" and cue.hold ~= "routine" then
                        ids[#ids + 1] = cueVfxIdFor(runId, step, cue)
                    end
                end
            elseif (step.action == "parallel" or step.action == "group") and type(step.steps) == "table" then


                scanSteps(step.steps, depth + 1)
            end
        end
    end
    scanSteps(def.steps)
    return ids
end


stepContainsSpeak = function(step, depth)
    depth = tonumber(depth) or 0
    if depth > 4 then return false end
    if step.action == "speak" then return true end
    if (step.action == "parallel" or step.action == "group") and type(step.steps) == "table" then
        for _, sub in ipairs(step.steps) do
            if stepContainsSpeak(sub, depth + 1) then return true end
        end
    end
    return false
end

local function actorFor(npcId)
    return Utils.resolveActorHandle(nil, npcId)
end

local function activeActorIds()
    local ids = {}
    for _, actor in ipairs(world.activeActors) do
        ids[tostring(actor.id)] = true
    end
    return ids
end




local function scheduleBlockStillOwns(run)
    if run.source ~= "schedule" or not run.sourceToken
        or (run.routinePolicy or {}).atBlockEnd == "allow_completion" then
        return true
    end


    if run.waitWrapUpLive and run.sourceNpcId
        and not require("scripts.ProceduralChatter.Schedule.Track.TrackCursor")
            .pastSmoothWindow(run.sourceNpcId) then
        return true
    end
    local role = run.routinePolicy and run.routinePolicy.role
    local participant = role and run.participants and run.participants[role]
    if not participant then
        local firstRole = next(run.participants or {})
        participant = firstRole and run.participants[firstRole]
    end
    local actor = actorFor(run.sourceNpcId or (participant and participant.npcId))
    if not (actor and Utils.isObjValid(actor)) then return true end
    local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
    local Schedules = require("scripts.ProceduralChatter.Schedule.JSONScheduleManager")
    local TrackDirector = require("scripts.ProceduralChatter.Schedule.Track.TrackDirector")
    local _, _, details = Schedules.getCurrentAssignment(actor.recordId,
        TimeService.getDayIndex(), TimeService.getHour())
    local row = TrackDirector.describe(details)
    local token = row and (row.blockToken .. ":" .. row.segmentIndex .. ":" .. row.revision)
    return token == tostring(run.sourceToken)
end

local anchors = require("scripts.ProceduralChatter.Sequences.SequenceAnchors").new({
})
local resolveReturnAnchor = anchors.resolveReturnAnchor
local resolveTeardownAnchor = anchors.resolveTeardownAnchor
local cellsEqual = require("scripts.ProceduralChatter.Shared.CellIdentity").same

local function dirtyActor(npcId, key)
    local actor = actorFor(npcId)
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_HTNIntentDirty", { key = key or "sequenceAction" })
    end
end



local function clearOneIntent(run, current)
    local key = current.lane or "sequenceAction"
    local stored = PCIntentStore.getKey(current.npcId, key)
    if stored and tostring(stored.runId) == tostring(run.runId)
        and tonumber(stored.dispatchGeneration) == tonumber(current.dispatchGeneration) then
        PCIntentStore.clearKey(current.npcId, key)
        dirtyActor(current.npcId, key)
    end
end

local function clearActionIntent(run, reason)
    if run.coordPending and run.coordPending.npcId then
        clearOneIntent(run, run.coordPending)
    end
    for _, current in pairs(run.currents or {}) do
        clearOneIntent(run, current)
    end
end

local function requestSeatReleaseFromRun(run, reason)
    local claimed = run.claimedSeats or {}
    if next(claimed) == nil then return end
    for roleId in pairs(claimed) do
        local participant = run.participants and run.participants[roleId]
        local current = roleCurrent(run, roleId)
        if participant then
            core.sendGlobalEvent("PC_SequenceSeatRelease", {
                runId = run.runId,
                npcId = participant.npcId,
                roleId = roleId,
                actionId = current and current.actionId or nil,
                dispatchGeneration = current and current.dispatchGeneration or nil,
                reason = reason or "sequence_cleanup",
            })
        end
    end
end


local function filterRecords(recordIds, others, shared)
    if not (recordIds and others) then return not shared and recordIds or nil end
    local known, out = {}, {}
    for _, recordId in ipairs(others) do known[string.lower(recordId)] = true end
    for _, recordId in ipairs(recordIds) do
        if (known[string.lower(recordId)] == true) == shared then out[#out + 1] = recordId end
    end
    return out[1] and out or nil
end
local function sharedRecords(recordIds, others) return filterRecords(recordIds, others, true) end
local function withoutKept(recordIds, kept) return filterRecords(recordIds, kept, false) end


local function sendCleanup(run, def, reason, keptBy)
    if not def then return end
    local seen = {}
    local released = run.releasedRoles or {}
    for roleId, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId
        if npcId and not seen[npcId] then
            seen[npcId] = true

            for _, lane in ipairs({ "sequenceAction", "seatedSequence" }) do
                local stored = PCIntentStore.getKey(npcId, lane)
                if stored == nil or tostring(stored.runId) == tostring(run.runId) then
                    PCIntentStore.clearKey(npcId, lane)
                    dirtyActor(npcId, lane)
                end
            end
            local actor = actorFor(npcId)
            if actor and Utils.isObjValid(actor) then


                local releasedEarlier = released[roleId] == true
                actor:sendEvent("PC_SequenceCleanup", {
                    runId = run.runId,
                    reason = reason,
                    vfxIds = collectRunVfxIds(def, run),
                    equipmentRecordIds = not releasedEarlier and withoutKept(def.cleanupEquipment, keptBy and keptBy[npcId])
                        or nil,
                    visualsOnly = releasedEarlier or nil,
                })
            end


            require("scripts.ProceduralChatter.Managers.SeatRoutes").cancel(npcId, run.runId)
        end
    end




    requestSeatReleaseFromRun(run, reason)
end

local function participantActiveElsewhere(npcId, excludeRunId)
    for _, other in ipairs(SequenceRunStore.listByNpc(npcId, excludeRunId)) do
        if SequenceRunStore.playsIn(other, npcId) then return true end
    end
    return false
end





function SequenceManager.activeParticipantActorsInCell(cell)
    local out = {}
    if not cell then return out end
    local seen = {}
    for _, run in ipairs(SequenceRunStore.list()) do
        if run.status == "active" then
            local released = run.releasedRoles or {}
            for roleId, participant in pairs(run.participants or {}) do
                local npcId = participant.npcId

                if npcId and not seen[npcId] and not released[roleId] then
                    local actor = actorFor(npcId)
                    if actor and Utils.isObjValid(actor) and cellsEqual(actor.cell, cell) then
                        seen[npcId] = true
                        out[#out + 1] = actor
                    end
                end
            end
        end
    end
    return out
end



local RETURN_SKIP_REASONS = {
    hostility = true,

    conversation_successor = true,
    sleep_successor = true,
    lean_cleared = true,
    follower_takeover = true,
    compatibility_takeover = true,
    external_ai_takeover = true,
    external_ai_schedule_abandon = true,
}






local heldSeatFor

local function hasScheduleMovementIntent(npcId)
    return NPCState.scheduleMovementIntent(npcId) ~= nil
end




local function trackSuccessorOwns(run, npcId)
    if run.source ~= "schedule" then return false end
    local TrackDirector = require("scripts.ProceduralChatter.Schedule.Track.TrackDirector")


    if TrackDirector.handsOffAtRunEnd(npcId, run.sourceToken) then return true end
    if not SequenceTeardown.fromStep(SequenceLibrary[run.definitionId]) then return false end
    local actor = actorFor(npcId)
    if not (actor and Utils.isObjValid(actor)) then return false end
    local row = TrackDirector.describe(TrackDirector.assignment(actor))
    if not row or row.kind == "free" then return false end
    return (row.blockToken .. ":" .. row.segmentIndex .. ":" .. row.revision) ~= tostring(run.sourceToken)
end















local function requestReturn(run, reason, onlyRoleId, takenNpcId, finished)
    local carried = {}
    local skipTaken = RETURN_SKIP_REASONS[reason] or (takenNpcId ~= nil
        and (reason == "journey_departure" or reason == "schedule_departure" or reason == "actor_moved_or_gone"))
    if skipTaken and takenNpcId == nil then return carried end
    if not SequenceLibrary[run.definitionId] then return carried end
    local waitWrap = reason == "wait_wrap_up"
    local seen = {}
    local wroteAny = false
    for roleId, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId


        local releasedEarlier = onlyRoleId == nil and run.releasedRoles and run.releasedRoles[roleId]
        if npcId and not seen[npcId] and (onlyRoleId == nil or roleId == onlyRoleId) and not releasedEarlier
            and not (skipTaken and tostring(npcId) == tostring(takenNpcId)) then
            seen[npcId] = true
            if not (run.returnRequestedRoles and run.returnRequestedRoles[roleId]) then
                if not Block.isBlocked(npcId) and not participantActiveElsewhere(npcId, run.runId)
                    and not SequenceRoutineHold.isHeld(npcId)
                    and PCIntentStore.getKey(npcId, "assignedSeat") == nil
                    and PCIntentStore.getKey(npcId, "assignedBed") == nil
                    and PCIntentStore.getKey(npcId, "floorSleep") == nil
                    and PCIntentStore.getKey(npcId, "convPartner") == nil

                    and not require("scripts.ProceduralChatter.Managers.LeanGlobal").isSettled(npcId)
                    and not hasScheduleMovementIntent(npcId)
                    and not trackSuccessorOwns(run, npcId)

                    and not (waitWrap and require("scripts.ProceduralChatter.Managers.SittingGlobal")
                        .reseatHeld(npcId, run.runId)) then
                    local anchor = nil
                    if run.teardownAnchors then
                        anchor = run.teardownAnchors[roleId]
                    end
                    local canDecide = finished and not waitWrap and Returns.isOpen()
                        and TrackPolicy.serves("activity", npcId)



                    local instant = not canDecide and (
                        (waitWrap and not require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding())
                        or require('scripts.ProceduralChatter.Schedule.Track.TrackCursor').pastSmoothWindow(npcId))
                    if instant and anchor and tonumber(anchor.x) then
                        local actor = actorFor(npcId)
                        if actor and Utils.isObjValid(actor)
                            and (anchor.cellKey == nil
                                or string.lower(tostring(anchor.cellKey))
                                    == string.lower(tostring(NPCState.currentCellNameForProfile(actor)))) then
                            local rot = anchor.yaw and util.transform.rotateZ(anchor.yaw) or actor.rotation
                            if PCIntentStore.getKey(npcId, "leanHold") then
                                require("scripts.ProceduralChatter.Managers.LeanGlobal").drop(npcId,
                                    "sequence_return_placement", run.runId)
                            end


                            local placed = Utils.tryTeleport(actor, actor.cell,
                                util.vector3(anchor.x, anchor.y, anchor.z), { rotation = rot })
                            if placed then anchor = nil end
                        end
                    end



                    local seatReturn = nil

                    local hold = not waitWrap and heldSeatFor(npcId) or nil
                    if type(hold) == "table" and hold.objectId and not hold.baked
                        and tostring(hold.runId) == tostring(run.runId)
                        and core.getSimulationTime() < (tonumber(hold.expiresAt) or 0) then
                        seatReturn = {
                            objectId = hold.objectId,
                            slotIndex = hold.slotIndex,
                            cellKey = hold.cellKey,
                            expiresAt = hold.expiresAt,
                            runId = run.runId,
                            roleId = roleId,
                        }
                        carried[tostring(npcId)] = true
                    end
                    local deferred = anchor == nil and seatReturn == nil
                        and require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding()
                    local heldBack = false
                    if deferred then



                        require('scripts.ProceduralChatter.Managers.WaitCleanup').deferWanderRestore(npcId)
                    else
                        local payload = {
                            runId = run.runId,
                            anchor = anchor,
                            seatReturn = seatReturn,
                            restoreWander = true,
                            waitResolved = waitWrap,
                            waitToken = waitWrap and require('scripts.ProceduralChatter.Shared.WaitRuntime').token() or nil,
                            createdAt = core.getSimulationTime(),


                            deadlineGameTime = core.getGameTime() + require('scripts.ProceduralChatter.Schedule.RelocatorState').DEFAULT_GRACE_DURATION * 3600,
                        }
                        local runId = run.runId
                        local function giveUpSeat()
                            core.sendGlobalEvent("PC_SeatHoldRelease", {
                                npcId = npcId, reason = "return_not_made", runId = runId,
                            })
                        end
                        heldBack = canDecide and Returns.hold(npcId, {
                                seat = seatReturn ~= nil,
                                release = seatReturn and giveUpSeat or nil,

                                write = function(npc)


                                    local actor = npc or actorFor(npcId)
                                    if not (actor and Utils.isObjValid(actor))
                                        or not require("scripts.ProceduralChatter.Chooser.Free").check(actor)
                                        or PCIntentStore.getKey(npcId, "assignedSeat") ~= nil
                                        or require("scripts.ProceduralChatter.Managers.LeanGlobal").isSettled(npcId)
                                        or hasScheduleMovementIntent(npcId) then
                                        if seatReturn then giveUpSeat() end
                                        return false
                                    end
                                    PCIntentStore.set(npcId, "sequenceReturn", payload)
                                    actor:sendEvent("PC_HTNIntentDirty", { key = "sequenceReturn" })
                                    return true
                                end,
                            })
                        if not heldBack then
                            PCIntentStore.set(npcId, "sequenceReturn", payload)
                            dirtyActor(npcId, "sequenceReturn")
                        end
                    end
                    run.returnRequestedRoles = run.returnRequestedRoles or {}
                    run.returnRequestedRoles[roleId] = true
                    wroteAny = true
                    log("run %s requested return npc=%s anchor=%s seatReturn=%s reason=%s held=%s",
                        tostring(run.runId), tostring(npcId),
                        anchor and tostring(anchor.source) or "none",
                        seatReturn and tostring(seatReturn.objectId) or "none", tostring(reason),
                        tostring(heldBack == true))
                end
            end
        end
    end


    if wroteAny and onlyRoleId ~= nil then
        SequenceRunStore.update(run.runId, { returnRequestedRoles = run.returnRequestedRoles })
    end
    return carried
end






local HELD_ASSETS_DELAY = 5
local heldAssetsAt = 0

local function heldAssetsOwed()
    local at = core.getSimulationTime() + HELD_ASSETS_DELAY
    if not heldAssetsAt or at < heldAssetsAt then heldAssetsAt = at end
end

local function dropRoutineHold(npcId)
    SequenceRoutineHold.clear(npcId)
    heldAssetsOwed()
end

local pendingCycles = {}
local ROUTINE_GAP_HOLD_SECONDS = 45
local finishAudienceWalk



local function releaseSeatHeldByRoutine(npcId, seat)
    core.sendGlobalEvent("PC_SequenceSeatRelease", {
        runId = seat.runId, npcId = npcId, reason = "routine_end",
    })
end

local function endRoutineAssets(npcId)
    local seat = SequenceHeldAssets.releaseOwner(npcId)
    if seat then releaseSeatHeldByRoutine(npcId, seat) end
end



local function intermissionVisit(policy)
    local def = policy and policy.intermission and SequenceLibrary[policy.intermission]
    return def and def.visit
end

local function handoffVisitorId(pending)
    return pending.tipHandoff.participants[intermissionVisit(pending.policy).visitor].npcId
end

local function releasePreparedTip(pending, reason)
    local walker = pending and pending.tipHandoff
    if not walker then return end
    dropRoutineHold(handoffVisitorId(pending))
    requestReturn(walker, reason or "tip_handoff_failed")
    pending.tipHandoff = nil
end


local function returnKept(npcId, pending)
    if not (pending and pending.kept) then return end
    local actor = actorFor(npcId)
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_SequenceCleanup", { runId = pending.kept.runId, reason = "routine_end",
            equipmentRecordIds = pending.kept.recordIds })
    end
end


local function keepForNextCycle(run, def)
    for _, participant in pairs(run.participants or {}) do
        local pending = pendingCycles[participant.npcId]
        local following = pending and pending.previousRun == run and SequenceLibrary[pending.definitionId]
        local recordIds = following and sharedRecords(def.cleanupEquipment, following.cleanupEquipment)
        if recordIds then
            pending.kept = { runId = run.runId, recordIds = recordIds }
            return { [participant.npcId] = recordIds }
        end
    end
    return nil
end


local function scheduleNextCycle(run)
    if not run or run.source ~= "schedule" then return end
    local policy = run.routinePolicy
    if not (policy and policy.cycle) then return end



    local participants = run.participants or {}
    local routineRole = policy.role
    local participant = routineRole and participants[routineRole] or nil
    if not participant then
        local firstRole = next(participants)
        participant = firstRole and participants[firstRole] or nil
    end
    local npcId = participant and participant.npcId
    if not npcId then return end

    local cycleCount = tonumber(run.cycleCount) or 1
    local intermission = policy.intermission
    local routineId = policy.routineId
    if not routineId and run.definitionId ~= intermission then routineId = run.definitionId end
    local songCount = tonumber(run.songCount) or 0
    local finishedSong = run.definitionId ~= intermission and tonumber(run.cycleCount) ~= 0
    if finishedSong then songCount = songCount + 1 end


    local nextDefinition = routineId or run.definitionId
    if tonumber(run.cycleCount) == 0 then

        nextDefinition = routineId or run.definitionId
    elseif intermission and routineId then
        local every = tonumber(policy.every) or 0
        if finishedSong then
            if every > 0 and (songCount % every == 0) then
                nextDefinition = intermission
            end
        else
            nextDefinition = routineId
        end
    end





    local delay = tonumber(policy.cycleDelay) or 0


    if AudienceFocus.hasPendingReaction(npcId) then delay = math.max(delay, 0.15) end
    pendingCycles[npcId] = {
        dueAt = core.getSimulationTime() + delay,
        token = run.sourceToken,
        definitionId = nextDefinition,
        policy = policy,
        cycleCount = cycleCount + 1,
        songCount = finishedSong and songCount or (tonumber(run.songCount) or 0),
        speakBags = run.speakBags,
        branchMemory = run.branchMemory,
        previousRun = run,
        tipHandoff = run.tipHandoff,
        tipPrepared = run.tipPrepared,
    }
    local policyCopy = {}
    for k, v in pairs(policy) do policyCopy[k] = v end
    policyCopy.routineId = routineId or nextDefinition
    pendingCycles[npcId].policy = policyCopy
    SequenceRoutineHold.set(npcId, {
        token = run.sourceToken,
        definitionId = nextDefinition,
        expiresAt = core.getSimulationTime() + delay + ROUTINE_GAP_HOLD_SECONDS,
    })
    log("routine cycle %d for npc=%s next=%s in %.1fs", cycleCount, tostring(npcId),
        tostring(nextDefinition), delay)
end


local function servicePendingCycle(npcId, pending, now)
    if now < (pending.dueAt or 0) then return end
    local beatUntil = AudienceFocus.beatUntil(npcId)
    if beatUntil and beatUntil > now then
        pending.dueAt = beatUntil
        SequenceRoutineHold.set(npcId, {
            token = pending.token, definitionId = pending.definitionId,
            expiresAt = beatUntil + ROUTINE_GAP_HOLD_SECONDS,
        })
        if pending.tipHandoff then
            SequenceRoutineHold.set(handoffVisitorId(pending), {
                token = pending.token, definitionId = pending.policy.intermission,
                expiresAt = beatUntil + ROUTINE_GAP_HOLD_SECONDS,
            })
        end
        return
    end
    local existing
    local runs = SequenceRunStore.listOwning(npcId)
    for _, run in ipairs(runs) do
        if run.source == "schedule" and tostring(run.sourceToken) == tostring(pending.token)
            and tostring(run.definitionId) == tostring(pending.definitionId) then
            existing = run.runId
        end
    end
    if not existing then
        for _, run in ipairs(runs) do
            if run.source == "schedule" and (run.routinePolicy or {}).atBlockEnd == "allow_completion" then
                pending.dueAt = now + 1
                SequenceRoutineHold.set(npcId, {
                    token = pending.token, definitionId = pending.definitionId,
                    expiresAt = now + ROUTINE_GAP_HOLD_SECONDS,
                })
                log("routine cycle %d for npc=%s keeps block ownership (allow_completion)", pending.cycleCount, tostring(npcId))
                return
            end
        end
    end
    AudienceFocus.clearBeat(npcId)
    if pending.previousRun then clearRunSpeakFocus(pending.previousRun) end
    pendingCycles[npcId] = nil
    local runId, err = existing, nil
    local visit = intermissionVisit(pending.policy)
    local isTip = pending.tipPrepared and visit ~= nil and pending.definitionId == pending.policy.intermission
    local handoff = pending.tipHandoff
    local tipper = handoff and handoff.participants[visit.visitor]
    if not runId then
        if isTip and not tipper then
            err = "unfilled_roles:" .. visit.visitor
        else
            runId, err = SequenceManager.startRun({
                definitionId = pending.definitionId, npcId = npcId,
                role = pending.policy.role, source = "schedule", sourceToken = pending.token,
                routinePolicy = pending.policy, cycleCount = pending.cycleCount,
                songCount = pending.songCount, speakBags = pending.speakBags,
                branchMemory = pending.branchMemory,
                participants = isTip and { [visit.host] = npcId, [visit.visitor] = tipper.npcId } or nil,
                tipHandoff = isTip and handoff or nil,
            })
        end
    end
    if handoff then
        if runId then
            dropRoutineHold(tipper.npcId)
        else
            releasePreparedTip(pending)
        end
    end
    if runId then
        SequenceRoutineHold.set(npcId, {
            token = pending.token, definitionId = pending.definitionId,
            expiresAt = now + 6 * 3600,
        })
        log("routine cycle %d started run=%s npc=%s", pending.cycleCount, tostring(runId), tostring(npcId))
        return
    end
    log("routine cycle %d for npc=%s failed: %s", pending.cycleCount, tostring(npcId), tostring(err))
    if pending.policy.intermission == pending.definitionId and pending.policy.routineId
        and pending.policy.routineId ~= pending.definitionId then
        pending.definitionId = pending.policy.routineId
        pending.cycleCount = pending.cycleCount + 1
        pending.dueAt = now + (tonumber(pending.policy.cycleDelay) or 0)
        pending.tipHandoff, pending.tipPrepared, pending.previousRun = nil, nil, nil
        pendingCycles[npcId] = pending
        log("intermission skipped for npc=%s; routine resumes", tostring(npcId))
        servicePendingCycle(npcId, pending, now)
    else
        local stillOwned = false
        for _, run in ipairs(SequenceRunStore.listOwning(npcId)) do
            if run.source == "schedule" then stillOwned = true break end
        end
        if not stillOwned then
            returnKept(npcId, pending)
            dropRoutineHold(npcId)
            endRoutineAssets(npcId)

            require("scripts.ProceduralChatter.Managers.SermonAudience").clearAudience(
                tostring(npcId) .. "|" .. tostring(pending.token))
        end
    end
end

local function servicePendingCycles(now, onlyNpcId)
    if onlyNpcId then
        local pending = pendingCycles[onlyNpcId]
        if pending then servicePendingCycle(onlyNpcId, pending, now) end
        return
    end
    local due = nil
    for npcId, pending in pairs(pendingCycles) do
        if now >= (pending.dueAt or 0) then
            due = due or {}
            due[#due + 1] = npcId
        end
    end
    if not due then return end
    for _, npcId in ipairs(due) do
        local pending = pendingCycles[npcId]
        if pending then servicePendingCycle(npcId, pending, now) end
    end
end


SequenceManager.updatePendingCycles = servicePendingCycles

local function clearPendingCycle(npcId, reason)
    if npcId then
        local pending = pendingCycles[npcId]
        releasePreparedTip(pending, reason or "schedule_block_change")
        if pending and pending.previousRun then clearRunSpeakFocus(pending.previousRun) end
        returnKept(npcId, pending)
        AudienceFocus.clearBeat(npcId)
        pendingCycles[npcId] = nil
        dropRoutineHold(npcId)
    end
end




local routineDoneSection = storage.globalSection("PC_SequenceRoutineDone")


local function routineDoneKey(npcId, token, definitionId)
    return tostring(npcId) .. ":" .. tostring(token) .. ":" .. tostring(definitionId)
end

local function routineAlreadyDone(npcId, token, definitionId)
    local done = routineDoneSection:getCopy("done")
    if type(done) ~= "table" then return false end
    return done[routineDoneKey(npcId, token, definitionId)] ~= nil
end

local function markRoutineDone(npcId, token, definitionId)
    if not (npcId and token and definitionId) then return end
    local done = routineDoneSection:getCopy("done")
    if type(done) ~= "table" then done = {} end

    local prefix = tostring(npcId) .. ":"
    local tokenPart = ":" .. tostring(token) .. ":"
    for key in pairs(done) do
        if tostring(key):sub(1, #prefix) == prefix and not tostring(key):find(tokenPart, 1, true) then
            done[key] = nil
        end
    end
    done[routineDoneKey(npcId, token, definitionId)] = core.getSimulationTime()
    routineDoneSection:set("done", done)
end



local function definitionPriority(def)
    local best = tonumber(def and def.priority) or 0
    for _, step in pairs((def and def.stepById) or {}) do
        local p = tonumber(step.priority)
        if p and p > best then best = p end
    end
    return best
end

local function participantList(run)
    local out = {}
    for roleId, participant in pairs(run.participants or {}) do
        out[#out + 1] = { roleId = roleId, npcId = participant.npcId }
    end
    return out
end

local function emitRunFinished(run, reason)
    local ev = {
        runId = run.runId,
        definitionId = run.definitionId,
        source = run.source,
        sourceToken = run.sourceToken,
        reason = reason,
        participants = participantList(run),
        credit = run.credit,
        choices = run.choices,
        branchConsumes = run.branchConsumes,
    }


    require("scripts.ProceduralChatter.Managers.ActivityLifecycle").onSequenceRunFinished(ev)
    require("scripts.ProceduralChatter.Chooser.Credit").onRunFinished(ev)
    core.sendGlobalEvent("PC_SequenceRunFinished", ev)
end





local function sendHelloEvent(npcId, suppress)
    local actor = actorFor(npcId)
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent(suppress and "PC_SuppressHello" or "PC_RestoreHello", {})
        return true
    end
    return false
end




local function sendUnawareEvent(npcId, on)
    local actor = actorFor(npcId)
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_SequenceUnaware", { on = on })
        return true
    end
    return false
end

local function acquireHelloSuppression(run)
    run.helloSuppressed = run.helloSuppressed or {}
    local def = SequenceLibrary[run.definitionId]
    local unaware = def and def.unaware == true
    if unaware then run.unaware = run.unaware or {} end
    for _, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId
        if npcId and not run.helloSuppressed[npcId] and sendHelloEvent(npcId, true) then
            run.helloSuppressed[npcId] = true
        end
        if unaware and npcId and not run.unaware[npcId] and sendUnawareEvent(npcId, true) then
            run.unaware[npcId] = true
        end
    end
end



local function reacquireHelloSuppression(run)
    for npcId in pairs(run.helloSuppressed or {}) do
        sendHelloEvent(npcId, true)
    end
    for npcId in pairs(run.unaware or {}) do
        sendUnawareEvent(npcId, true)
    end
end

local function releaseHelloSuppression(run)
    for npcId in pairs(run.helloSuppressed or {}) do
        sendHelloEvent(npcId, false)
    end
    run.helloSuppressed = nil
    for npcId in pairs(run.unaware or {}) do
        sendUnawareEvent(npcId, false)
    end
    run.unaware = nil
end




local function releaseParticipant(run, roleId, npcId)
    local changed = {}
    if run.heldProps and run.heldProps[tostring(roleId)] then
        run.heldProps[tostring(roleId)] = nil
        changed.heldProps = run.heldProps
    end
    if run.helloSuppressed and run.helloSuppressed[npcId] then
        sendHelloEvent(npcId, false)
        run.helloSuppressed[npcId] = nil
        changed.helloSuppressed = run.helloSuppressed
    end
    if run.unaware and run.unaware[npcId] then
        sendUnawareEvent(npcId, false)
        run.unaware[npcId] = nil
        changed.unaware = run.unaware
    end
    if next(changed) ~= nil then SequenceRunStore.update(run.runId, changed) end
    local def = SequenceLibrary[run.definitionId]
    local actor = actorFor(npcId)
    if def and actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_SequenceCleanup", {
            runId = run.runId,
            reason = "role_released",
            vfxIds = collectRunVfxIds(def, run),
            equipmentRecordIds = def.cleanupEquipment,
        })
    end
    require("scripts.ProceduralChatter.Managers.ActivityLifecycle").onRoleReleased(run, npcId)
    require("scripts.ProceduralChatter.Managers.LeanGlobal").onRoleReleased(run, npcId)
end







local function holdCarriedByReturn(npcId, runId)
    local heldBack = Returns.held(npcId)
    if heldBack and heldBack.seat then return true end
    local sr = PCIntentStore.getKey(npcId, "sequenceReturn")
    return type(sr) == "table" and type(sr.seatReturn) == "table"
        and tostring(sr.seatReturn.runId) == tostring(runId)
end

local function releaseRunSeatHolds(run, carried)
    for _, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId
        if npcId and not (carried and carried[tostring(npcId)])
            and not holdCarriedByReturn(npcId, run.runId)
            and not participantActiveElsewhere(npcId, run.runId) then
            core.sendGlobalEvent("PC_SeatHoldRelease", { npcId = npcId, reason = "run_end", runId = run.runId })
        end
    end
end


local resumeWindDown

local function finishRun(run, reason)
    if run.windDown then return resumeWindDown(run) end
    if run.audienceWalkId then run.tipHandoff = finishAudienceWalk(run) end
    local def = SequenceLibrary[run.definitionId]


    if run.source == "schedule" and run.sourceToken then
        local firstParticipant = next(run.participants or {})
        if firstParticipant then
            local participant = run.participants[firstParticipant]


            local cyclePolicy = run.routinePolicy or {}
            if not cyclePolicy.cycle then
                markRoutineDone(participant and participant.npcId, run.sourceToken, run.definitionId)
                if participant then endRoutineAssets(participant.npcId) end
            end
        end
    end
    clearActionIntent(run, reason)
    for _, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId
        if npcId and not participantActiveElsewhere(npcId, run.runId) then
            if NPCState.get(npcId) == "sequence" then




                if PCIntentStore.getKey(npcId, "assignedSeat") ~= nil then
                    NPCState.set(npcId, "sitting")
                elseif require("scripts.ProceduralChatter.Managers.LeanGlobal").isSettled(npcId) then
                    NPCState.set(npcId, "leaning")
                else
                    NPCState.clear(npcId)
                end
            end
        end
    end
    if not (run.source == "schedule" and run.routinePolicy and run.routinePolicy.cycle) then
        clearRunSpeakFocus(run)


        require("scripts.ProceduralChatter.Managers.SermonAudience").clearAudience(run, reason)
    end
    releaseHelloSuppression(run)




    scheduleNextCycle(run)


    sendCleanup(run, def, "finished", def and keepForNextCycle(run, def))
    require("scripts.ProceduralChatter.Managers.LeanGlobal").onRunEnded(run, true)
    local carriedHolds = requestReturn(run, reason, nil, nil, true)
    releaseRunSeatHolds(run, carriedHolds)
    SequenceHeldAssets.releaseRun(run.runId)
    SequenceRunStore.remove(run.runId)
    TargetResolver.releaseRun(run.runId)
    SequenceRunQuery.invalidate()
    require('scripts.ProceduralChatter.Chooser.Endings').run(run, "sequence_finished")
    emitRunFinished(run, reason)
    log("run %s finished (%s) definition=%s", tostring(run.runId), tostring(reason), tostring(run.definitionId))




    if run.source == "schedule" then require("scripts.ProceduralChatter.Schedule.Track.TrackDirector").poke() end
    local owner = run.routinePolicy and run.routinePolicy.role
    local participant = run.participants and run.participants[owner or next(run.participants)]
    if participant then servicePendingCycles(core.getSimulationTime(), participant.npcId) end
end

local releasePoseSetup

local function cancelRun(run, reason, takenNpcId)
    if run.windDown then

        if tostring(reason):sub(1, 7) == "failed:" then return resumeWindDown(run) end
        run.windDown = nil
    end
    if run.audienceWalkId then finishAudienceWalk(run, reason) end
    if run.awaitingPose then releasePoseSetup(run) end
    local def = SequenceLibrary[run.definitionId]
    clearActionIntent(run, reason)
    sendCleanup(run, def, reason)
    clearRunSpeakFocus(run)


    require("scripts.ProceduralChatter.Managers.SermonAudience").clearAudience(run, reason)
    releaseHelloSuppression(run)
    for _, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId
        if npcId and not participantActiveElsewhere(npcId, run.runId) then
            if NPCState.get(npcId) == "sequence" then


                if PCIntentStore.getKey(npcId, "assignedSeat") ~= nil then
                    NPCState.set(npcId, "sitting")
                else
                    NPCState.clear(npcId)
                end
            end
        end
    end




    if run.source == "schedule" then



        local participants = run.participants or {}
        local roleId = run.routinePolicy and run.routinePolicy.role
        local owner = roleId and participants[roleId] or nil
        if not owner then
            local firstRole = next(participants)
            owner = firstRole and participants[firstRole] or nil
        end
        local ownerId = owner and owner.npcId
        if ownerId then
            clearPendingCycle(ownerId, reason)


            local actor = Utils.resolveActorHandle(nil, ownerId)
            if actor and actor:isValid() then
                actor:sendEvent("PC_SequenceRoutinePropsClear", {})
            end
            endRoutineAssets(ownerId)
        end
    end

    require("scripts.ProceduralChatter.Managers.LeanGlobal").onRunEnded(run, false)


    local carriedHolds = requestReturn(run, reason, nil, takenNpcId)
    releaseRunSeatHolds(run, carriedHolds)
    SequenceHeldAssets.releaseRun(run.runId)
    SequenceRunStore.remove(run.runId)
    TargetResolver.releaseRun(run.runId)
    SequenceRunQuery.invalidate()
    require('scripts.ProceduralChatter.Chooser.Endings').run(run, "sequence_cancelled")
    emitRunFinished(run, reason)
    log("run %s canceled (%s) definition=%s", tostring(run.runId), tostring(reason), tostring(run.definitionId))



end



finishAudienceWalk = function(song, cancelReason)
    local walker = SequenceRunStore.get(song.audienceWalkId)
    if not walker then return nil end
    local visit = intermissionVisit(song.routinePolicy)
    local tipper = walker.participants[visit.visitor]
    local actor = tipper and actorFor(tipper.npcId)
    local stage = walker.targets and walker.targets[visit.target]
    local point = stage and stage.slots[visit.slot]
    local ready = not cancelReason and walker.completed and walker.completed[visit.step]
        and actor and Utils.isObjValid(actor) and point
        and NPCState.currentCellNameForProfile(actor) == stage.cellName
        and (actor.position - util.vector3(point.x, point.y, point.z)):length() <= 180
    if ready then
        SequenceRoutineHold.set(tipper.npcId, {
            token = song.sourceToken, definitionId = song.routinePolicy.intermission,
            expiresAt = core.getSimulationTime() + ROUTINE_GAP_HOLD_SECONDS,
        })
    end
    cancelRun(walker, cancelReason or (ready and "tip_handoff" or "tip_not_ready"))
    return ready and walker or nil
end

local function failRun(run, step, reason)
    log("run %s step '%s' failed: %s", tostring(run.runId), tostring(step and step.id), tostring(reason))
    cancelRun(run, "failed:" .. tostring(reason))
end

local applyFailurePolicy

local payload = require("scripts.ProceduralChatter.Sequences.SequencePayload").new({
    ACTION_TIMEOUTS = ACTION_TIMEOUTS,
    actorFor = actorFor,
    cueVfxIdFor = cueVfxIdFor,
    log = log,
    vfxIdFor = vfxIdFor,
})
local buildPayload = payload.buildPayload
local effectivePropSpec = payload.effectivePropSpec
heldSeatFor = payload.heldSeatFor





local PLACEMENT_ROLLOVER_SECONDS = 2
local pendingPlacements = {}

local function placementKey(runId, roleId)
    return tostring(runId) .. "|" .. tostring(roleId)
end

local function deferPlacement(run, step, npcId)
    local key = placementKey(run.runId, step.role)
    local current = roleCurrent(run, step.role)
    local deadline = pendingPlacements[key] and current and current.kind == "placement" and current.deadline
        or core.getSimulationTime() + PLACEMENT_ROLLOVER_SECONDS
    setRoleCurrent(run, step.role, {
        kind = "placement", npcId = npcId, roleId = step.role, actionId = step.id, deadline = deadline,
    })
    SequenceRunStore.update(run.runId, { currents = run.currents, cursor = run.cursor })
    pendingPlacements[key] = { runId = run.runId, roleId = step.role, actionId = step.id }
    log("run %s step '%s' placement rolls over to the next frame role=%s (teleport already in flight)",
        tostring(run.runId), tostring(step.id), tostring(step.role))
    return true
end

local function repeatsAgain(run, step)
    local rep = run.repeats and run.repeats[step.id]
    return rep ~= nil and ((rep.remaining or 0) > 0 or rep["until"] ~= nil
        or (rep.endsAt ~= nil and rep.endsAt > core.getSimulationTime()))
end

local function dispatchStep(run, def, step)

    for roleId, participant in pairs(run.participants or {}) do
        if Block.isBlocked(participant.npcId) and not (run.releasedRoles and run.releasedRoles[roleId]) then
            SequenceManager.cancelForNpc(participant.npcId, "compatibility_takeover")
            return false
        end
    end
    local action = step.action
    local participant = run.participants and run.participants[step.role]
    if not participant then
        local roleSpec = step.role and def.roles and def.roles[step.role]
        if roleSpec and roleSpec.required == false then
            if step.onFailure == "abort" then
                failRun(run, step, "role_unfilled:" .. tostring(step.role))
                return false
            end





            local synthetic = {}
            for k, v in pairs(step) do synthetic[k] = v end
            synthetic.onFailure = "skip"
            applyFailurePolicy(run, def, synthetic, "optional_role_unfilled", true)
            return false
        end
        failRun(run, step, "role_unfilled:" .. tostring(step.role))
        return false
    end
    local npcId = participant.npcId
    local actor = actorFor(npcId)
    if not actor or not Utils.isObjValid(actor) then
        failRun(run, step, "actor_not_loaded")
        return false
    end

    local tDispatch = FrameTiming.mark()
    local payload, payloadErr = buildPayload(run, def, step)
    tDispatch = FrameTiming.part("dispatch.payload", tDispatch)
    if not payload then
        log("run %s step '%s' payload unresolved (%s)", tostring(run.runId), tostring(step.id), tostring(payloadErr))
        applyFailurePolicy(run, def, step, "payload_unresolved:" .. tostring(payloadErr), true)
        return false
    end




    if action == "moveTo" and run.placeFirstMove and run.placeFirstMove[step.role] then
        local point = payload.position
        if type(point) == "table" and tonumber(point.x) and not payload.noop
            and (payload.standPoint or not payload.standNear) then
            local rot = payload.faceYaw and util.transform.rotateZ(payload.faceYaw) or actor.rotation
            local ok, err = Utils.tryTeleport(actor, actor.cell, util.vector3(point.x, point.y, point.z),
                { rotation = rot })
            if not ok and Utils.isTeleportInFlight(err) then
                return deferPlacement(run, step, npcId)
            end
            if not ok then
                pendingPlacements[placementKey(run.runId, step.role)] = nil
                run.placeFirstMove[step.role] = nil
                SequenceRunStore.update(run.runId, { placeFirstMove = run.placeFirstMove })
                log("run %s step '%s' placement failed role=%s: %s", tostring(run.runId), tostring(step.id),
                    tostring(step.role), tostring(err))
                applyFailurePolicy(run, def, step, "placement_failed", true)
                return false
            end
            log("run %s step '%s' placed role=%s past smooth window", tostring(run.runId),
                tostring(step.id), tostring(step.role))
        end
        pendingPlacements[placementKey(run.runId, step.role)] = nil
        run.placeFirstMove[step.role] = nil
        SequenceRunStore.update(run.runId, { placeFirstMove = run.placeFirstMove })
    end

    if def.consumes and def.consumes.role == step.role and not run.headBared then
        run.headBared = true
        payload.bareHead = ClosedHelmets.worn(actor)
        if payload.bareHead then payload.timeout = payload.timeout + payload.bareHead.seconds end
    end
    run.generation = (run.generation or 0) + 1
    local lane = (run.seatedRoles and run.seatedRoles[step.role]) and "seatedSequence" or "sequenceAction"
    local current = {
        npcId = npcId,
        roleId = step.role,
        actionId = step.id,
        dispatchGeneration = run.generation,
        deadline = core.getSimulationTime() + payload.timeout + 10,
        lane = lane,
    }
    setRoleCurrent(run, step.role, current)
    payload.runId = run.runId
    payload.actionId = step.id
    payload.roleId = step.role
    payload.dispatchGeneration = current.dispatchGeneration
    payload.allowConversation = run.allowConversation == true
    payload.holdForNext = SequenceClipHold.holds(def, step, repeatsAgain(run, step)) or nil



    if type(payload.parallel) == "table" or type(payload.group) == "table" then
        local function stampItems(container, prefix, depth)
            depth = tonumber(depth) or 0
            if depth > 4 then return end
            for _, item in ipairs(container.items or {}) do
                local childPayload = item.payload
                if type(childPayload) == "table" then
                    local itemId = prefix .. tostring(item.id)
                    childPayload.runId = childPayload.runId or payload.runId
                    childPayload.roleId = childPayload.roleId or payload.roleId
                    childPayload.actionId = childPayload.actionId or itemId
                    childPayload.stepActionId = step.id
                    childPayload.dispatchGeneration = childPayload.dispatchGeneration or payload.dispatchGeneration
                    if type(childPayload.parallel) == "table" then
                        stampItems(childPayload.parallel, itemId .. ":", depth + 1)
                    end
                    if type(childPayload.group) == "table" then
                        stampItems(childPayload.group, itemId .. ":", depth + 1)
                    end
                end
            end
        end
        if type(payload.parallel) == "table" then stampItems(payload.parallel, step.id .. ":", 0) end
        if type(payload.group) == "table" then stampItems(payload.group, step.id .. ":", 0) end
    end
    local intent = {
        runId = run.runId,
        definitionId = run.definitionId,
        roleId = step.role,
        actionId = step.id,
        dispatchGeneration = current.dispatchGeneration,
        action = action,
        payload = payload,
        issuedAt = core.getSimulationTime(),
        expiry = core.getSimulationTime() + payload.timeout,
    }
    run.updatedAt = core.getSimulationTime()
    tDispatch = FrameTiming.mark()
    SequenceRunStore.update(run.runId, {
        currents = run.currents,
        generation = run.generation,
        updatedAt = run.updatedAt,
        repeats = run.repeats,
        cursor = run.cursor,
        headBared = run.headBared,
    })
    tDispatch = FrameTiming.part("dispatch.store", tDispatch)
    log("run %s dispatch step '%s' (%s) role=%s gen=%d lane=%s", tostring(run.runId), tostring(step.id),
        tostring(action), tostring(step.role), current.dispatchGeneration, tostring(lane))
    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = npcId,
        npc = actor,
        key = lane,
        value = intent,
    })
    tDispatch = FrameTiming.part("dispatch.event", tDispatch)
    setSpeakFocus(run, step, payload)
    FrameTiming.part("dispatch.focus", tDispatch)
    return true
end

local function servicePendingPlacements(now)
    if next(pendingPlacements) == nil then return end
    local due = {}
    for key, pending in pairs(pendingPlacements) do due[key] = pending end
    for key, pending in pairs(due) do
        local run = SequenceRunStore.get(pending.runId)
        local current = run and roleCurrent(run, pending.roleId)
        local def = run and SequenceLibrary[run.definitionId]
        local step = def and def.stepById[pending.actionId]
        if not (current and current.kind == "placement" and current.actionId == pending.actionId and step) then
            pendingPlacements[key] = nil
        elseif now > current.deadline then
            pendingPlacements[key] = nil
            clearRoleCurrent(run, pending.roleId)
            if run.placeFirstMove then run.placeFirstMove[pending.roleId] = nil end
            SequenceRunStore.update(run.runId, { currents = run.currents, placeFirstMove = run.placeFirstMove })
            log("run %s step '%s' placement timed out role=%s", tostring(run.runId),
                tostring(step.id), tostring(pending.roleId))
            applyFailurePolicy(run, def, step, "placement_timeout", true)
        else
            dispatchStep(run, def, step)
        end
    end
end

SequenceManager.updatePendingCycles = function(now, onlyNpcId)
    servicePendingCycles(now, onlyNpcId)
    if not onlyNpcId then servicePendingPlacements(now) end
end

local scheduler = require("scripts.ProceduralChatter.Sequences.SequenceScheduler").new({
    COORD_ACTIONS = COORD_ACTIONS,
    LOCAL_ACTIONS = LOCAL_ACTIONS,
    SEATED_ACTIONS = SEATED_ACTIONS,
    actorFor = actorFor,
    anyCurrent = anyCurrent,
    barrierSatisfied = barrierSatisfied,
    cancelRun = cancelRun,
    clearRoleCurrent = clearRoleCurrent,
    dispatchStep = dispatchStep,
    failRun = failRun,
    finishRun = finishRun,
    heldSeatFor = heldSeatFor,
    log = log,
    releaseParticipant = releaseParticipant,
    requestReturn = requestReturn,
    roleCurrent = roleCurrent,
    sendCleanup = sendCleanup,
    setRoleCurrent = setRoleCurrent,
    stepIndexOf = stepIndexOf,
    validateRequirementsPayload = validateRequirementsPayload,
})
local advance = scheduler.advance
applyFailurePolicy = scheduler.applyFailurePolicy
local resolveStepTarget = scheduler.resolveStepTarget
local resolveCompositeTargets = scheduler.resolveCompositeTargets
local requestSeatStage = scheduler.requestSeatStage
local requestSeatRelease = scheduler.requestSeatRelease




function SequenceManager.definitionAllowsSeated(definitionId)
    local def = SequenceLibrary[definitionId]
    return def ~= nil and def.posture == "both"
end


function SequenceManager.definitionSeatHeldBy(definitionId, npcId)
    return require("scripts.ProceduralChatter.Sequences.SequenceHeldSeat").holds(SequenceLibrary[definitionId], npcId)
end




function SequenceManager.definitionEntryFits(definitionId, sitting)
    local def = SequenceLibrary[definitionId]
    if sitting and def and def.needsTable then return SequenceEntryFit.laterTableChains(def) end
    return SequenceEntryFit.chains(def, sitting)
end


function SequenceManager.definitionTargetsPresent(definitionId, actor)
    local def = SequenceLibrary[definitionId]
    for targetId, targetDef in pairs(def and def.targets or {}) do
        if not TargetResolver.keyedTargetPresent(targetDef, actor) then return false, targetId end
    end
    return true
end


function SequenceManager.definitionEquipmentFits(definitionId, actor)
    return EquipmentFit.definitionFits(SequenceLibrary[definitionId], actor)
end



function SequenceManager.definitionTableForm(definitionId, actor, surface, sxy)
    local def = SequenceLibrary[definitionId]
    local formId = def and def.tableForm
    if formId and SequenceEntryFit.fitsSeat(SequenceLibrary[formId], actor, surface, sxy) then return formId end
    return nil
end



local farthestTableEdge, farthestRevision, preparedRevision = {}, nil, nil



function SequenceManager.definitionBlockedAtTable(definitionId, surface)
    local def = SequenceLibrary[definitionId]
    if not (def and def.avoidSurface == true and surface) then return false end
    local formId = def.tableForm or ""
    local libraryRevision = SequenceLibrary.getRevision()
    if farthestRevision ~= libraryRevision then
        farthestTableEdge, farthestRevision = {}, libraryRevision
    end
    if farthestTableEdge[formId] == nil then
        local t = FrameTiming.mark()
        farthestTableEdge[formId] = SequenceEntryFit.farthestTableEdge(
            formId ~= "" and { SequenceLibrary[formId] } or SequenceLibrary)
        FrameTiming.part("edges.build", t)
    end
    return SequenceEntryFit.blockedAtTable(def, surface, farthestTableEdge[formId])
end



function SequenceManager.prepareTableEdges()
    local libraryRevision = SequenceLibrary.getRevision()
    if preparedRevision == libraryRevision then return end
    local t = FrameTiming.mark()
    local byId = {}
    local edges = { [""] = SequenceEntryFit.farthestTableEdge(SequenceLibrary, byId) }
    for _, def in pairs(SequenceLibrary) do
        local formId = type(def) == "table" and def.tableForm or nil
        if formId and edges[formId] == nil then edges[formId] = byId[formId] or 0 end
    end
    farthestTableEdge, farthestRevision, preparedRevision = edges, libraryRevision, libraryRevision
    FrameTiming.part("edges.build", t)
end



function SequenceManager.definitionConsumptionOpen(definitionId, npcId, sitting, exterior)
    return SequenceConsumption.definitionOpen(SequenceLibrary[definitionId], npcId, function(br)
        return br.seatFit == nil or sitting == true
    end, exterior)
end



function SequenceManager.definitionConsumption(definitionId)
    local def = SequenceLibrary[definitionId]
    if SequenceConsumption.served(def) then return "served" end
    if SequenceConsumption.selfServed(def) then return "self" end
    return nil
end


function SequenceManager.definitionConsumesKinds(definitionId)
    return SequenceConsumption.kinds(SequenceLibrary[definitionId])
end


function SequenceManager.definitionConsumeShare(definitionId, kind)
    return SequenceConsumption.share(SequenceLibrary[definitionId], kind)
end


function SequenceManager.definitionConsumesInPart(definitionId)
    local def = SequenceLibrary[definitionId]
    return def ~= nil and def.consumes ~= nil and def.consumes.shares ~= nil
end

function SequenceManager.runConsumesKinds(definitionId, choices, branchConsumes, waitSkipped)
    return SequenceConsumption.runKinds(SequenceLibrary[definitionId], choices, branchConsumes, waitSkipped)
end


function SequenceManager.definitionConsumerId(definitionId, participants)
    return SequenceConsumption.consumerId(SequenceLibrary[definitionId], participants)
end


function SequenceManager.definitionReclaimsSeat(definitionId)
    return SequenceTeardown.reclaimsSeat(SequenceLibrary[definitionId])
end




function SequenceManager.definitionTags(definitionId)
    local def = SequenceLibrary[definitionId]
    return def and def.tags or {}
end


function SequenceManager.definitionIsFiller(definitionId)
    local def = SequenceLibrary[definitionId]
    return def ~= nil and def.filler == true
end

function SequenceManager.definitionLeadsWithWalk(definitionId)
    local def = SequenceLibrary[definitionId]
    local step = def and def.steps and def.steps[1]
    while step do
        if step.action == "moveTo" then return true end
        step = step.steps and step.steps[1]
    end
    return false
end






local admission = require("scripts.ProceduralChatter.Sequences.SequenceAdmission").new({
    COORD_ACTIONS = COORD_ACTIONS,
    LOCAL_ACTIONS = LOCAL_ACTIONS,
    SequenceManager = SequenceManager,
    acquireHelloSuppression = acquireHelloSuppression,
    actorFor = actorFor,
    advance = advance,
    cancelRun = cancelRun,
    definitionPriority = definitionPriority,
    dirtyActor = dirtyActor,
    hasScheduleMovementIntent = hasScheduleMovementIntent,
    log = log,
    newRunId = newRunId,
    resolveReturnAnchor = resolveReturnAnchor,
    resolveTeardownAnchor = resolveTeardownAnchor,
    setSpeakFocus = setSpeakFocus,
})
SequenceManager.resolveTeardownAnchor = resolveTeardownAnchor



function SequenceManager.stampSkippedConsumption(definitionId, participants)
    local def = SequenceLibrary[definitionId]
    if not SequenceConsumption.rolled(def) then return end
    SequenceConsumption.stamp(SequenceConsumption.consumerId(def, participants), SequenceConsumption.kinds(def))
end
releasePoseSetup = admission.releasePoseSetup


function SequenceManager.onPoseSetupResult(owner, npcId, ok, reason)
    admission.onPoseResult(owner, npcId, ok, reason)
end

SequenceManager.startRun = admission.startRun
SequenceManager.prepareRun = admission.prepareRun
SequenceManager.commitRun = admission.commitRun
SequenceManager.castPool = admission.castPool


function SequenceManager.definitionServices(definitionId)
    local def = SequenceLibrary[definitionId]
    local out = {}
    for _, roleSpec in pairs(def and def.roles or {}) do
        local service = type(roleSpec.resolve) == "table" and roleSpec.resolve.service or nil
        for _, name in ipairs(type(service) == "table" and service or { service }) do
            out[#out + 1] = tostring(name):lower()
        end
    end
    return out
end
local findRoleCandidate = admission.findRoleCandidate

function SequenceManager.prepareAudienceWalk(run)
    local policy = run.routinePolicy
    local every = policy and tonumber(policy.every) or 0
    local visit = intermissionVisit(policy)
    if run.source ~= "schedule" or not (policy and policy.cycle)
        or not visit or every <= 0
        or run.cycleCount == 0 or run.definitionId == policy.intermission
        or ((run.songCount or 0) + 1) % every ~= 0 then return end
    SequenceRunStore.update(run.runId, { tipPrepared = true })
    local bard = run.participants[policy.role or visit.host]
    local actor = bard and actorFor(bard.npcId)
    local tipDef = SequenceLibrary[policy.intermission]
    if not actor then return end


    local resolve = {}
    for k, v in pairs(tipDef.roles[visit.visitor].resolve) do resolve[k] = v end
    resolve.requireStanding = true
    local tipper = findRoleCandidate(run.participants, { resolve = resolve }, actor)
    if not tipper or SequenceRoutineHold.isHeld(tipper.id) or hasScheduleMovementIntent(tipper.id) then return end
    local targetRun = { runId = run.runId, participants = { [visit.host] = bard }, targets = {} }
    local stage = TargetResolver.resolve(targetRun, tipDef, visit.target, actor)
    if not stage then return end
    local walkId = SequenceManager.startRun({
        definitionId = visit.definition, npcId = tipper.id, role = visit.visitor,
        source = "audience", sourceToken = run.runId, targets = { [visit.target] = stage },
    })
    if walkId and SequenceRunStore.get(walkId) then
        SequenceRunStore.update(run.runId, { audienceWalkId = walkId })
        local hours = tonumber(resolve.cooldownGameHours) or 0
        if hours > 0 then
            NPCState.setRoleCooldown(tipper.id, tostring(resolve.cooldownKey or resolve.meta or "role"),
                core.getGameTime() + hours * 3600)
        end
        log("song %s audience tip walk=%s npc=%s", tostring(run.runId), tostring(walkId), tostring(tipper.id))
    end
end



function SequenceManager.onHoldProp(ev)
    if not ev or not ev.runId or not ev.vfxId or not ev.roleId then return end
    local run = SequenceRunStore.get(ev.runId)
    if not run then return end
    local def = SequenceLibrary[run.definitionId]
    if not def then return end
    local current = roleCurrent(run, ev.roleId)
    if not current or tonumber(current.dispatchGeneration) ~= tonumber(ev.dispatchGeneration) then return end
    local actionId = tostring(ev.actionId or "")
    local rootId = tostring(current.actionId or "")
    if actionId ~= rootId and actionId:sub(1, #rootId + 1) ~= rootId .. ":" then return end
    run.heldProps = run.heldProps or {}
    local roleKey = tostring(ev.roleId or "")
    local held = run.heldProps[roleKey]
    if type(held) ~= "table" then
        held = {}
        run.heldProps[roleKey] = held
    end
    if ev.clear == true then
        for ref, entry in pairs(held) do
            if type(entry) == "table" and entry.vfxId == ev.vfxId then
                held[ref] = nil
            end
        end
        SequenceRunStore.update(run.runId, { heldProps = run.heldProps })
        return
    end
    if not ev.ref then return end
    held[ev.ref] = {
        vfxId = ev.vfxId,
        spec = type(ev.spec) == "table" and ev.spec
            or effectivePropSpec(def, { role = ev.roleId, ref = ev.ref }),
    }
    SequenceRunStore.update(run.runId, { heldProps = run.heldProps })
    log("run %s hold prop ref=%s vfx=%s", tostring(run.runId), tostring(ev.ref), tostring(ev.vfxId))
end



local function clearEndedRunIntent(ev)
    if not ev.npcId then return end
    for _, lane in ipairs({ "sequenceAction", "seatedSequence" }) do
        local intent = PCIntentStore.getKey(ev.npcId, lane)
        if intent and tostring(intent.runId) == tostring(ev.runId) then
            PCIntentStore.clearKey(ev.npcId, lane)
            dirtyActor(ev.npcId, lane)
        end
    end
end

function SequenceManager.onActionCompleted(ev)
    if not ev or not ev.runId then return end
    local tDone = FrameTiming.mark()
    local run = SequenceRunStore.get(ev.runId)
    if not run then
        log("completed for unknown run %s (stale)", tostring(ev.runId))
        clearEndedRunIntent(ev)
        return
    end
    local current, roleKey = findCurrentByEvent(run, ev.roleId, ev.actionId, ev.dispatchGeneration)
    if not current then
        log("stale completion ignored run=%s role=%s action=%s gen=%s", tostring(ev.runId),
            tostring(ev.roleId), tostring(ev.actionId), tostring(ev.dispatchGeneration))
        return
    end
    if ev.npcId and tostring(ev.npcId) ~= tostring(current.npcId) then return end
    tDone = FrameTiming.part("done.lookup", tDone)
    local def = SequenceLibrary[run.definitionId]
    local step = def and def.stepById[current.actionId]
    if step and stepContainsSpeak(step)
        and not (run.source == "schedule" and run.routinePolicy and run.routinePolicy.cycle) then
        clearSpeakFocus(run, step)
    end
    clearOneIntent(run, current)
    if run.failureBranches ~= nil then
        run.failureBranches = nil
        SequenceRunStore.update(run.runId, {}, { "failureBranches" })
    end
    tDone = FrameTiming.part("done.clear", tDone)



    if step and (step.action == "prop.attach" or step.action == "prop.clear") then



        run.heldProps = run.heldProps or {}
        if step.action == "prop.attach" then
            if step.ref then
                local roleKey = tostring(step.role or "")
                local held = run.heldProps[roleKey]
                if type(held) ~= "table" then
                    held = {}
                    run.heldProps[roleKey] = held
                end
                held[step.ref] = {
                    vfxId = vfxIdFor(run.runId, step, run),
                    spec = effectivePropSpec(def, step),
                }
            end
        else
            local targetStep = step
            if step.clearStep then
                for _, candidate in ipairs(def.steps) do
                    if candidate.id == step.clearStep then
                        targetStep = candidate
                        break
                    end
                end
            end
            if targetStep.ref then
                local held = run.heldProps[tostring(targetStep.role or step.role or "")]
                if type(held) == "table" then held[targetStep.ref] = nil end
            end
        end
        SequenceRunStore.update(run.runId, { heldProps = run.heldProps })
    end

    local rep = run.repeats and run.repeats[current.actionId]
    if rep and ((rep["until"] == "scheduleBlockEnd"
                and (rep.endsAtGameMinute == nil or core.getGameTime() / 60 < rep.endsAtGameMinute))
            or (rep.remaining or 0) > 0
            or (rep.endsAt ~= nil and core.getSimulationTime() < rep.endsAt)) then
        if rep.remaining then
            rep.remaining = rep.remaining - 1
        end
        log("run %s repeat step '%s' %s", tostring(run.runId), tostring(current.actionId),
            rep["until"] or (rep.endsAt and ("until " .. string.format("%.1f", rep.endsAt))
                or ("remaining=" .. tostring(rep.remaining))))
        clearRoleCurrent(run, roleKey)
        SequenceRunStore.update(run.runId, { currents = run.currents })
        if run.status == "suspended" then


            run.cursor = step and stepIndexOf(def, step.id) or run.cursor
            run.retryAt = core.getSimulationTime()
            SequenceRunStore.update(run.runId, { cursor = run.cursor,
                retryAt = run.retryAt, repeats = run.repeats })
            return
        end



        if def and step then
            if step.target and not resolveStepTarget(run, def, step) then return end
            if not resolveCompositeTargets(run, def, step) then return end
        end
        if def and step and dispatchStep(run, def, step) then
            FrameTiming.part("done.repeat", tDone)
            return
        end
        FrameTiming.part("done.repeat", tDone)
        return
    end

    tDone = FrameTiming.part("done.props", tDone)
    run.repeats = run.repeats or {}
    run.repeats[current.actionId] = nil
    run.completed = run.completed or {}
    run.completed[current.actionId] = true
    clearRoleCurrent(run, roleKey)
    local nextCursor
    if step and step.next then
        nextCursor = def and stepIndexOf(def, step.next) or nil
    end
    if nextCursor then
        run.cursor = nextCursor
    end
    SequenceRunStore.update(run.runId, {
        cursor = run.cursor, currents = run.currents, completed = run.completed,
        repeats = run.repeats, updatedAt = core.getSimulationTime(),
    })
    tDone = FrameTiming.part("done.progress", tDone)
    advance(run)
    FrameTiming.part("done.advance", tDone)
end

function SequenceManager.onActionFailed(ev)
    if not ev or not ev.runId then return end
    local run = SequenceRunStore.get(ev.runId)
    if not run then
        clearEndedRunIntent(ev)
        return
    end
    local current, roleKey = findCurrentByEvent(run, ev.roleId, ev.actionId, ev.dispatchGeneration)
    if not current then
        log("stale failure ignored run=%s action=%s", tostring(ev.runId), tostring(ev.actionId))
        return
    end
    if ev.npcId and tostring(ev.npcId) ~= tostring(current.npcId) then return end
    local def = SequenceLibrary[run.definitionId]
    local step = def and def.stepById[current.actionId]
    if step and stepContainsSpeak(step) then clearSpeakFocus(run, step) end
    if step and step.action == "prop.clear" then



        local targetStep = step
        if step.clearStep then
            for _, candidate in ipairs(def.steps) do
                if candidate.id == step.clearStep then
                    targetStep = candidate
                    break
                end
            end
        end
        if run.heldProps and targetStep.ref then
            local held = run.heldProps[tostring(targetStep.role or step.role or "")]
            if type(held) == "table" then
                held[targetStep.ref] = nil
                SequenceRunStore.update(run.runId, { heldProps = run.heldProps })
            end
        end
    end
    clearOneIntent(run, current)
    clearRoleCurrent(run, roleKey)
    applyFailurePolicy(run, def, step, tostring(ev.reason or "unknown"), true)
end






function SequenceManager.onSeatClaimed(ev)
    if not (ev and ev.runId) then return end
    local run = SequenceRunStore.get(ev.runId)
    if not run then return end
    local current, roleKey = findCurrentByEvent(run, ev.roleId, ev.actionId, ev.dispatchGeneration)
    if not current or current.kind ~= "seatClaim" then
        log("stale seat claim ignored run=%s action=%s gen=%s", tostring(ev.runId),
            tostring(ev.actionId), tostring(ev.dispatchGeneration))
        return
    end
    current.kind = "seatOccupy"
    current.stoolId = ev.stoolId
    current.slotIndex = ev.slotIndex
    current.deadline = core.getSimulationTime() + SEAT_OCCUPY_TIMEOUT




    if not current.actorSeat then
        run.claimedSeats = run.claimedSeats or {}
        run.claimedSeats[roleKey] = true
    end
    if current.routineHold then SequenceHeldAssets.holdSeat(current.npcId, run.runId) end
    SequenceRunStore.update(run.runId, {
        currents = run.currents, claimedSeats = run.claimedSeats,
        updatedAt = core.getSimulationTime(),
    })
    log("run %s seat claimed role=%s stool=%s slot=%s; awaiting occupancy", tostring(run.runId),
        tostring(roleKey), tostring(ev.stoolId), tostring(ev.slotIndex))
end





local function releaseSeatStageClaim(run, current, reason)
    if not current then return end
    if current.kind ~= "seatOccupy" and current.kind ~= "seatClaim" then return end
    core.sendGlobalEvent("PC_SequenceSeatRelease", {
        runId = run.runId,
        roleId = current.roleId,
        actionId = current.actionId,
        dispatchGeneration = current.dispatchGeneration,
        npcId = current.npcId,
        reason = reason or "seat_stage_failed",
    })
end




function SequenceManager.onSeatOccupied(ev)
    if not (ev and ev.runId) then return end
    local run = SequenceRunStore.get(ev.runId)
    if not run then return end
    local current, roleKey = findCurrentByEvent(run, ev.roleId, ev.actionId, ev.dispatchGeneration)
    if not current or current.kind ~= "seatOccupy" then
        log("stale seat occupancy ignored run=%s action=%s gen=%s", tostring(ev.runId),
            tostring(ev.actionId), tostring(ev.dispatchGeneration))
        return
    end
    if ev.npcId and tostring(ev.npcId) ~= tostring(current.npcId) then
        log("seat occupancy npc mismatch run=%s action=%s expected=%s got=%s", tostring(ev.runId),
            tostring(ev.actionId), tostring(current.npcId), tostring(ev.npcId))
        return
    end
    if ev.stoolId and current.objectId and not sameObjectId(ev.stoolId, current.objectId) then
        log("seat occupancy stool mismatch run=%s action=%s expected=%s got=%s", tostring(ev.runId),
            tostring(ev.actionId), tostring(current.objectId), tostring(ev.stoolId))
        return
    end
    run.seatedRoles = run.seatedRoles or {}
    run.seatedRoles[roleKey] = true
    if not current.actorSeat then
        run.claimedSeats = run.claimedSeats or {}
        run.claimedSeats[roleKey] = true
    end
    local def = SequenceLibrary[run.definitionId]
    local step = def and def.stepById[current.actionId]
    local holdSeconds = step and tonumber(step.duration) or 0
    if holdSeconds and holdSeconds > 0 then
        current.kind = "seatHold"
        current.deadline = core.getSimulationTime() + holdSeconds
        run.cursor = (run.cursor or 1) + 1
        SequenceRunStore.update(run.runId, {
            seatedRoles = run.seatedRoles, claimedSeats = run.claimedSeats,
            currents = run.currents, cursor = run.cursor,
            })
        advance(run)
        return
    end
    run.completed = run.completed or {}
    run.completed[current.actionId] = true
    clearRoleCurrent(run, roleKey)
    run.cursor = (run.cursor or 1) + 1
    SequenceRunStore.update(run.runId, {
        seatedRoles = run.seatedRoles, claimedSeats = run.claimedSeats,
        currents = run.currents, cursor = run.cursor,
        completed = run.completed, updatedAt = core.getSimulationTime(),
    })
    log("run %s seat occupied role=%s stool=%s slot=%s; advancing", tostring(run.runId),
        tostring(roleKey), tostring(ev.stoolId), tostring(ev.slotIndex))
    advance(run)
end

function SequenceManager.onSeatFailed(ev)
    if not (ev and ev.runId) then return end
    local run = SequenceRunStore.get(ev.runId)
    if not run then return end
    local current, roleKey = findCurrentByEvent(run, ev.roleId, ev.actionId, ev.dispatchGeneration)
    if not current or (current.kind ~= "seatClaim" and current.kind ~= "seatOccupy") then
        return
    end
    local def = SequenceLibrary[run.definitionId]
    local step = def and def.stepById[current.actionId]
    releaseSeatStageClaim(run, current, "seat_claim_failed")
    if run.claimedSeats then run.claimedSeats[roleKey] = nil end
    clearRoleCurrent(run, roleKey)
    SequenceRunStore.update(run.runId, { currents = run.currents, claimedSeats = run.claimedSeats })
    log("run %s seat claim failed (%s)", tostring(run.runId), tostring(ev.reason))
    applyFailurePolicy(run, def, step, "seat_claim_failed:" .. tostring(ev.reason), true)
end

local function currentSeatRelease(ev)
    if not (ev and ev.runId and ev.npcId) then return nil end
    local run = SequenceRunStore.get(ev.runId)
    if not run then return nil end
    local current, roleKey = findCurrentByEvent(run, ev.roleId, ev.actionId, ev.dispatchGeneration)
    if current and current.kind == "seatRelease" and tostring(current.npcId) == tostring(ev.npcId) then
        return run, current, roleKey
    end
    return nil
end

function SequenceManager.isCurrentSeatRelease(ev)
    return currentSeatRelease(ev) ~= nil
end

function SequenceManager.onSeatReleased(ev)
    local run, current, roleKey = currentSeatRelease(ev)
    if not (run and current) then return end
    if ev.ok == false then
        local def = SequenceLibrary[run.definitionId]
        local step = def and def.stepById[current.actionId]
        clearRoleCurrent(run, roleKey)
        SequenceRunStore.update(run.runId, { currents = run.currents })
        log("run %s stand step failed role=%s (%s)", tostring(run.runId), tostring(roleKey), tostring(ev.reason))
        applyFailurePolicy(run, def, step, "stand_failed:" .. tostring(ev.reason), true)
        return
    end
    if run.seatedRoles then run.seatedRoles[roleKey] = nil end
    if run.claimedSeats then run.claimedSeats[roleKey] = nil end
    run.completed = run.completed or {}
    run.completed[current.actionId] = true
    clearRoleCurrent(run, roleKey)
    run.cursor = (run.cursor or 1) + 1
    SequenceRunStore.update(run.runId, {
        seatedRoles = run.seatedRoles, claimedSeats = run.claimedSeats,
        currents = run.currents, cursor = run.cursor,
        completed = run.completed, updatedAt = core.getSimulationTime(),
    })
    log("run %s stood up role=%s; advancing", tostring(run.runId), tostring(roleKey))
    advance(run)
end





function SequenceManager.wrapRoutineCycleForWait(npcId, reason)
    if not npcId then return 0 end
    local runs = SequenceRunStore.listOwning(npcId)
    local wrapped = 0
    for _, run in ipairs(runs or {}) do
        if run.source == "schedule" and run.routinePolicy and run.routinePolicy.cycle then
            finishRun(run, reason or "wait_wrap_up")
            wrapped = wrapped + 1
        end
    end
    return wrapped
end



local WAIT_WRAP_REASONS = {
    schedule_segment_end = true, schedule_track_end = true, schedule_departure = true,
}

local function wrapsForWait(run, reason)
    local def = SequenceLibrary[run.definitionId]
    if not SequenceTeardown.fromStep(def) then return false end
    return reason == "wait_wrap_up"
        or (WAIT_WRAP_REASONS[reason] == true and require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding())
end






local function wrapForWait(run)
    if run.awaitingPose then releasePoseSetup(run) end
    local def = SequenceLibrary[run.definitionId]
    local steps = def.steps or {}
    local fromId = SequenceTeardown.fromStep(def)
    local from = #steps + 1
    for i, step in ipairs(steps) do
        if step.id == fromId then from = i; break end
    end
    for roleId, participant in pairs(run.participants or {}) do

        local releasedRole = run.releasedRoles and run.releasedRoles[roleId]
        local actor = not releasedRole and actorFor(participant.npcId) or nil
        local point
        for i = from, #steps do
            local step = steps[i]
            if actor and step.role == roleId and step.target
                and (step.action == "pose" or step.action == "moveTo") then
                local tname, slot = tostring(step.target):match("^([^%.]+)%.(.+)$")
                local descriptor = TargetResolver.resolve(run, def, tname or tostring(step.target), actor)
                point = descriptor and descriptor.slots and descriptor.slots[slot or "approach"] or point
            end
        end
        if point and actor and Utils.isObjValid(actor) then
            if PCIntentStore.getKey(participant.npcId, "leanHold") then
                require("scripts.ProceduralChatter.Managers.LeanGlobal").drop(participant.npcId, "wait_wrap_up", run.runId)
            end
            local rot = point.yaw and util.transform.rotateZ(point.yaw) or actor.rotation
            require('scripts.ProceduralChatter.Shared.TeleportRollover').place(actor, actor.cell,
                util.vector3(point.x, point.y, point.z), { rotation = rot }, { label = 'sequenceWaitWrap' })
        end
        if not releasedRole and run.teardownAnchors then run.teardownAnchors[roleId] = nil end
    end
    log("run %s wrapped for wait from step %s", tostring(run.runId), tostring(fromId))
    finishRun(run, "wait_wrap_up")
end

local function endRun(run, reason, takenNpcId)
    if wrapsForWait(run, reason) then wrapForWait(run) else cancelRun(run, reason, takenNpcId) end
end


function SequenceManager.hasTeardownPhase(runId)
    local run = runId and SequenceRunStore.get(runId)
    return run ~= nil and SequenceTeardown.fromStep(SequenceLibrary[run.definitionId]) ~= nil
end

local function teardownIndex(def)
    local fromId = SequenceTeardown.fromStep(def)
    return fromId and stepIndexOf(def, fromId), fromId
end



local function inTeardownPhase(run, def, from)
    if (run.cursor or 1) < from then return false end
    for _, current in pairs(run.currents or {}) do
        local index = type(current) == "table" and stepIndexOf(def, current.actionId)
        if index and index < from then return false end
    end
    return true
end








function SequenceManager.beginTeardown(runId, reason)
    local run = runId and SequenceRunStore.get(runId)
    if not (run and run.status == "active") then return false end
    local def = SequenceLibrary[run.definitionId]
    local from, fromId = teardownIndex(def)
    if not from then return false end
    if inTeardownPhase(run, def, from) then
        if not run.waitWrapUpLive then SequenceRunStore.update(run.runId, { waitWrapUpLive = true }) end
        return true
    end
    clearActionIntent(run, reason or "schedule_block_end")
    run.currents, run.repeats, run.cursor = {}, {}, from
    run.waitWrapUpLive = true
    SequenceRunStore.update(run.runId, { currents = run.currents, repeats = run.repeats,
        cursor = run.cursor, waitWrapUpLive = true, updatedAt = core.getSimulationTime() },
        { "coordPending", "failureBranches" })
    run.coordPending, run.failureBranches = nil, nil
    log("run %s begins teardown at step %s (%s)", tostring(run.runId), tostring(fromId), tostring(reason))
    advance(run)
    return true
end







function SequenceManager.windDown(npcId, reason, resume)
    local runId = SequenceRunQuery.owningRunIdForNpc(npcId)
    local run = runId and SequenceRunStore.get(runId)
    if not (run and run.status == "active") then return false end
    if run.windDown then return true end
    local def = SequenceLibrary[run.definitionId]
    local roleId
    for id, participant in pairs(run.participants or {}) do
        if tostring(participant.npcId) == tostring(npcId) then roleId = id end
    end
    local current = roleId and run.currents and run.currents[roleId]
    local stepId = type(current) == "table" and tostring(current.actionId):match("^([^:]+)")

    stepId = stepId or (def and def.stepOrder[(run.cursor or 1) - 1])
    local toId = SequenceTeardown.sectionFor(def, stepId)
    if not toId then return false end
    clearActionIntent(run, reason)
    run.windDown = { npcId = npcId, reason = reason, resume = resume }
    run.currents, run.repeats, run.cursor = {}, {}, stepIndexOf(def, toId)
    SequenceRunStore.update(run.runId, { currents = run.currents, repeats = run.repeats, cursor = run.cursor,
        windDown = run.windDown, updatedAt = core.getSimulationTime() }, { "coordPending", "failureBranches" })
    run.coordPending, run.failureBranches = nil, nil
    log("run %s winds down from step %s to %s (%s)", tostring(run.runId), tostring(stepId), tostring(toId),
        tostring(reason))
    advance(run)
    return true
end

resumeWindDown = function(run)
    local wound = run.windDown
    run.windDown = nil
    SequenceRunStore.update(run.runId, {}, { "windDown" })
    local actor = actorFor(wound.npcId)
    if actor and Utils.isObjValid(actor) and wound.resume == "evict" then
        require("scripts.ProceduralChatter.Managers.SittingEviction").evict(actor, wound.reason, { now = true })
    elseif actor and Utils.isObjValid(actor) and wound.resume == "schedule" then
        require("scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper")
            .preemptNpcForSchedule(actor, wound.reason)
    end
    if SequenceRunStore.get(run.runId) then cancelRun(run, wound.reason) end
end




function SequenceManager.wrapTeardown(runId)
    local run = runId and SequenceRunStore.get(runId)
    if not (run and (run.status == "active" or run.status == "suspended")) then return false end
    if not SequenceTeardown.fromStep(SequenceLibrary[run.definitionId]) then return false end
    wrapForWait(run)
    return true
end








function SequenceManager.resumeWrapUpAfterWait(runId, blockEnd)
    local run = runId and SequenceRunStore.get(runId)
    if not (run and run.status == "active") then return false end
    local def = SequenceLibrary[run.definitionId]
    local from = teardownIndex(def)
    if not from then return false end
    if inTeardownPhase(run, def, from) then
        return SequenceManager.beginTeardown(runId, "wait_wrap_up")
    end
    local now = core.getGameTime() / 60
    local closed = blockEnd ~= nil and now >= blockEnd
    for _, step in ipairs(def.steps or {}) do
        local rep = step["repeat"]
        if blockEnd and type(rep) == "table" and rep["until"] == "scheduleBlockEnd"
            and now >= blockEnd - (tonumber(rep.endBeforeMinutes) or 0) then
            closed = true
        end
    end
    if not closed then return true end
    return SequenceManager.beginTeardown(runId, "wait_wrap_up")
end


function SequenceManager.cancelForNpc(npcId, reason)
    if not npcId then return 0 end


    if pendingCycles[npcId] then
        clearPendingCycle(npcId, reason)
        local actor = actorFor(npcId)
        if actor and Utils.isObjValid(actor) then actor:sendEvent("PC_SequenceRoutinePropsClear", {}) end
        endRoutineAssets(npcId)
    end
    for _, pending in pairs(pendingCycles) do
        local walker = pending.tipHandoff
        if walker and tostring(handoffVisitorId(pending)) == tostring(npcId) then
            releasePreparedTip(pending, reason)
        end
    end


    local runs = SequenceRunStore.listPlaying(npcId)
    for _, run in ipairs(runs) do
        endRun(run, reason or "cancel_for_npc", npcId)
    end
    return #runs
end



function SequenceManager.writePoseReturn(npcId, runId, anchor)
    local actor = actorFor(npcId)
    if not (actor and Utils.isObjValid(actor)) or not require("scripts.ProceduralChatter.Chooser.Free").check(actor)
        or PCIntentStore.getKey(npcId, "sequenceReturn") ~= nil then
        return false
    end
    if anchor and anchor.cellKey and string.lower(tostring(anchor.cellKey))
        ~= string.lower(tostring(NPCState.currentCellNameForProfile(actor))) then
        anchor = nil
    end
    PCIntentStore.set(npcId, "sequenceReturn", {
        runId = runId,
        anchor = anchor,
        restoreWander = true,
        createdAt = core.getSimulationTime(),
        deadlineGameTime = core.getGameTime()
            + require('scripts.ProceduralChatter.Schedule.RelocatorState').DEFAULT_GRACE_DURATION * 3600,
    })
    dirtyActor(npcId, "sequenceReturn")
    return true
end

function SequenceManager.writeLeanReturn(npcId, hold)
    return SequenceManager.writePoseReturn(npcId, hold.lastRunId, hold.returnAnchor)
end


function SequenceManager.roleTeardownAnchor(npcId)
    for _, run in ipairs(SequenceRunStore.listPlaying(npcId)) do
        for roleId, participant in pairs(run.participants or {}) do
            if tostring(participant.npcId) == tostring(npcId) then
                return run.runId, run.teardownAnchors and run.teardownAnchors[roleId]
            end
        end
    end
    return nil
end





function SequenceManager.releaseHoldForReturnIntent(npcId, reason)
    if not npcId then return end
    local sr = PCIntentStore.getKey(npcId, "sequenceReturn")
    if type(sr) ~= "table" or type(sr.seatReturn) ~= "table" then return end
    core.sendGlobalEvent("PC_SeatHoldRelease", {
        npcId = npcId,
        reason = reason or "sequence_return_transfer",
        runId = sr.seatReturn.runId,
    })
end

function SequenceManager.cancelRun(runId, reason, takenNpcId)
    local run = SequenceRunStore.get(runId)
    if not run then return false end
    endRun(run, reason or "cancel_run", takenNpcId)
    return true
end

function SequenceManager.isNpcActive(npcId)
    if not npcId then return false end
    return #SequenceRunStore.listByNpc(npcId) > 0
end




local recovery = require("scripts.ProceduralChatter.Sequences.SequenceRecovery").new({
    LOCAL_ACTIONS = LOCAL_ACTIONS,
    SEAT_OCCUPY_TIMEOUT = SEAT_OCCUPY_TIMEOUT,
    SequenceManager = SequenceManager,
    activeActorIds = activeActorIds,
    actorFor = actorFor,
    advance = admission.advanceStartedRun,
    applyFailurePolicy = applyFailurePolicy,
    cancelRun = cancelRun,
    clearRoleCurrent = clearRoleCurrent,
    dirtyActor = dirtyActor,
    dispatchStep = dispatchStep,
    failRun = failRun,
    log = log,
    reacquireHelloSuppression = reacquireHelloSuppression,
    releaseSeatStageClaim = releaseSeatStageClaim,
    requestSeatRelease = requestSeatRelease,
    requestSeatStage = requestSeatStage,
    setupPoses = admission.setupPoses,
    checkPoses = admission.checkPoses,
    scheduleBlockStillOwns = scheduleBlockStillOwns,
    servicePendingCycles = servicePendingCycles,
    stepIndexOf = stepIndexOf,
})
local orphanSuspected = recovery.orphanSuspected

local lastQuarter = nil

local function reconcileHeldAssets()
    SequenceHeldAssets.reconcile(releaseSeatHeldByRoutine)
end

SequenceRunStore.observe(function(runId, removed)
    if removed then
        recovery.forget(runId)
        heldAssetsOwed()
    else
        recovery.touch(runId)
    end
end)

PCIntentStore.observe("assignedSeat", recovery.touchNpc)
PCIntentStore.observe("leanHold", recovery.touchNpc)

local lastRestockHour = nil


function SequenceManager.restockWares()
    local player = world.players[1]
    local now = world.getGameTime()
    lastRestockHour = math.floor(now / 3600)
    SequenceHeldAssets.restockDue(now, player and player.cell and NPCState.currentCellNameForProfile(player) or nil)
end

function SequenceManager.recoverRuns()
    recovery.recoverRuns()
    reconcileHeldAssets()
    SequenceManager.restockWares()
end


function SequenceManager.onActorPresence(npcId)
    if npcId then recovery.touchNpc(npcId) end
end



function SequenceManager.onPlayerCell()
    recovery.touchAll()
    heldAssetsAt = 0
end

function SequenceManager.onUpdate(now)
    now = now or core.getSimulationTime()

    local quarter = math.floor(world.getGameTime() / 900)
    if quarter ~= lastQuarter then
        lastQuarter = quarter
        recovery.touchAll()
        heldAssetsAt = 0
        if math.floor(quarter / 4) ~= lastRestockHour then SequenceManager.restockWares() end
    end
    recovery.onUpdate(now)
    if heldAssetsAt and now >= heldAssetsAt then
        heldAssetsAt = nil
        reconcileHeldAssets()
    end
end



function SequenceManager.cancelScheduleRuns(npcId, reason, opts)
    if not npcId then return 0 end
    local respect = opts and opts.respectAllowCompletion == true
    local canceled = 0

    for _, run in ipairs(SequenceRunStore.listOwning(npcId)) do
        if run.source == "schedule" then
            local policy = run.routinePolicy or {}
            if not (respect and policy.atBlockEnd == "allow_completion") then
                cancelRun(run, reason or "schedule_block_change")
                canceled = canceled + 1
            end
        end
    end
    clearPendingCycle(npcId)
    local routineOwned = false
    for _, run in ipairs(SequenceRunStore.listOwning(npcId)) do
        if run.source == "schedule" then routineOwned = true end
    end
    if not routineOwned then endRoutineAssets(npcId) end



    return canceled
end






function SequenceManager.startRoutineIfNeeded(npcId, blockToken, routineId, policy, lateByHours, placeOnStart)
    if not (npcId and routineId) then return nil end
    policy = policy or {}
    local token = tostring(blockToken or routineId)
    for _, run in ipairs(SequenceRunStore.listOwning(npcId)) do
        if run.source == "schedule" and tostring(run.sourceToken) == token
            and tostring(run.definitionId) == tostring(routineId) then
            return run.runId
        end
    end

    for _, run in ipairs(SequenceRunStore.listOwning(npcId)) do
        if run.source == "schedule" then
            local oldPolicy = run.routinePolicy or {}
            if oldPolicy.atBlockEnd == "allow_completion" then
                log("run %s keeps block ownership (allow_completion)", tostring(run.runId))
                return nil, "allow_completion"
            end
        end
    end
    if routineAlreadyDone(npcId, token, routineId) then
        log("routine %s for npc=%s already completed for block %s; not restarting",
            tostring(routineId), tostring(npcId), tostring(blockToken))
        return nil, "already_completed"
    end
    if policy.onLateArrival == "cancel" and (tonumber(lateByHours) or 0) > 0 then
        log("routine %s for npc=%s skipped (late by %.2fh)", tostring(routineId), tostring(npcId),
            tonumber(lateByHours) or 0)
        return nil, "late_arrival"
    end


    local firstDefinition = routineId
    local firstCycleCount = 1
    if policy.intro and policy.intro ~= "" then
        firstDefinition = policy.intro
        firstCycleCount = 0



        local copy = {}
        for k, v in pairs(policy) do copy[k] = v end
        copy.routineId = routineId
        policy = copy
    end
    local runId, err = SequenceManager.startRun({
        definitionId = firstDefinition,
        npcId = npcId,
        role = policy.role,
        source = "schedule",
        sourceToken = token,
        routinePolicy = policy,
        cycleCount = firstCycleCount,
        placeFirstMove = (placeOnStart and policy.role) and { [policy.role] = true } or nil,
    })
    if not runId then
        log("routine %s for npc=%s failed to start: %s", tostring(routineId), tostring(npcId), tostring(err))
    end
    return runId, err
end

function SequenceManager.diagnostics()
    local runs = SequenceRunStore.list()
    local summary = {}
    local orphanCount = 0
    local orphanSuspectedCount = 0
    for _, run in ipairs(runs) do
        local def = SequenceLibrary[run.definitionId]
        if not def or not next(run.participants or {}) then
            orphanCount = orphanCount + 1
        end
        if orphanSuspected(run) then
            orphanSuspectedCount = orphanSuspectedCount + 1
        end
        local currentSummary = nil
        local kind, lane = nil, nil
        local currentsOut = nil
        if next(run.currents or {}) ~= nil then
            currentsOut = {}
            for role, current in pairs(run.currents) do
                currentsOut[#currentsOut + 1] = {
                    role = role,
                    actionId = current.actionId,
                    kind = current.kind,
                    lane = current.lane,
                    generation = current.dispatchGeneration,
                }
                if not currentSummary then
                    currentSummary = tostring(current.actionId) .. ":" .. tostring(role)
                        .. ":" .. tostring(current.dispatchGeneration)
                    kind = current.kind
                    lane = current.lane
                end
            end
        end
        summary[#summary + 1] = {
            runId = run.runId,
            definitionId = run.definitionId,
            source = run.source,
            cursor = run.cursor,
            current = currentSummary,
            currents = currentsOut,
            participants = run.participants,
            targets = run.targets,
            revision = run.revision,
            definitionLoaded = def ~= nil,
            stepCount = def and #def.stepOrder or 0,
            seated = anySeated(run),
            kind = kind,
            lane = lane,
            barrier = run.barrier and run.barrier.stepId or nil,
            coordPending = run.coordPending and run.coordPending.kind or nil,
        }
    end
    table.sort(summary, function(a, b) return a.runId < b.runId end)
    return {
        count = #summary,
        runs = summary,
        storedRuns = #runs,
        storedOrphans = orphanCount,
        orphanSuspected = orphanSuspectedCount,
        reservations = TargetResolver.snapshot(),
        heldAssets = SequenceHeldAssets.list(),
    }
end




function SequenceManager.resetRuntimeState()
    farthestTableEdge, farthestRevision, preparedRevision = {}, nil, nil
    heldAssetsAt, lastQuarter = 0, nil
    lastRestockHour = nil
    pendingCycles = {}
    pendingPlacements = {}
    recovery.resetRuntimeState()
end

return SequenceManager
