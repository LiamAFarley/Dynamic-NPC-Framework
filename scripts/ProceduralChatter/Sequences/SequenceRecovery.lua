


local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceInventoryLedger = require("scripts.ProceduralChatter.Sequences.SequenceInventoryLedger")
local SequenceInventoryOps = require("scripts.ProceduralChatter.Sequences.SequenceInventoryOps")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local TargetResolver = require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local core = require('openmw.core')
local types = require('openmw.types')
local world = require('openmw.world')

local M = {}



local function frozenByEngine(npcId)
    local player = world.players[1]
    local actor = player and Utils.resolveActorHandle(nil, npcId)
    return actor ~= nil and player.cell:isInSameSpace(actor) and not types.Actor.isInActorsProcessingRange(actor)
end

function M.new(deps)
    local LOCAL_ACTIONS = deps.LOCAL_ACTIONS
    local SEAT_OCCUPY_TIMEOUT = deps.SEAT_OCCUPY_TIMEOUT
    local SequenceManager = deps.SequenceManager
    local activeActorIds = deps.activeActorIds
    local actorFor = deps.actorFor
    local advance = deps.advance
    local applyFailurePolicy = deps.applyFailurePolicy
    local cancelRun = deps.cancelRun
    local clearRoleCurrent = deps.clearRoleCurrent
    local dirtyActor = deps.dirtyActor
    local dispatchStep = deps.dispatchStep
    local failRun = deps.failRun
    local log = deps.log
    local reacquireHelloSuppression = deps.reacquireHelloSuppression
    local releaseSeatStageClaim = deps.releaseSeatStageClaim
    local requestSeatRelease = deps.requestSeatRelease
    local requestSeatStage = deps.requestSeatStage
    local scheduleBlockStillOwns = deps.scheduleBlockStillOwns
    local servicePendingCycles = deps.servicePendingCycles
    local setupPoses = deps.setupPoses
    local checkPoses = deps.checkPoses
    local stepIndexOf = deps.stepIndexOf
    local runtime = {}

    local function resumeRun(run, activeIds, fromCell)
        local def = SequenceLibrary[run.definitionId]
        if not def then
            cancelRun(run, "definition_missing")
            return false
        end
        if def.revision ~= run.revision then
            log("run %s revision drift (stored=%s current=%s); canceling", tostring(run.runId),
                tostring(run.revision), tostring(def.revision))
            cancelRun(run, "revision_drift")
            return false
        end
        reacquireHelloSuppression(run)
        local recovery = def.recovery or {}
        if recovery.onReload == "cancel" then
            log("run %s canceled by recovery.onReload", tostring(run.runId))
            cancelRun(run, "onReload_cancel")
            return false
        end
        activeIds = activeIds or activeActorIds()
        for roleId, roleSpec in pairs(def.roles) do
            if not (run.droppedRoles and run.droppedRoles[roleId])
                and not (run.releasedRoles and run.releasedRoles[roleId])
                and (roleSpec.required ~= false or (run.participants and run.participants[roleId])) then
                local participant = run.participants and run.participants[roleId]
                local actor = participant and actorFor(participant.npcId)
                if actor and Utils.isObjValid(actor)
                    and not activeIds[tostring(participant.npcId)] then
                    if run.source ~= "schedule" then
                        cancelRun(run, "cell_unloaded")
                        return false
                    end
                    if run.status ~= "suspended" then
                        SequenceRunStore.update(run.runId, { status = "suspended" })
                        log("run %s suspended (participant for role '%s' inactive)",
                            tostring(run.runId), tostring(roleId))
                    end
                    return false
                end
                if not (actor and Utils.isObjValid(actor)) then
                    if run.awaitingPose and run.awaitingPose[roleId] then
                        cancelRun(run, "pose_setup_failed")
                        return false
                    end
                    if recovery.onParticipantMissing == "cancel" then
                        log("run %s canceled by recovery.onParticipantMissing", tostring(run.runId))
                        cancelRun(run, "onParticipantMissing_cancel")
                        return false
                    end
                    if recovery.onParticipantMissing == "dropParticipant" then



                        run.droppedRoles = run.droppedRoles or {}
                        run.droppedRoles[roleId] = true

                        local droppedCurrent = run.currents and run.currents[roleId]
                        if droppedCurrent then
                            for _, lane in ipairs({ "sequenceAction", "seatedSequence" }) do
                                local stored = PCIntentStore.getKey(droppedCurrent.npcId, lane)
                                if stored and tostring(stored.runId) == tostring(run.runId) then
                                    PCIntentStore.clearKey(droppedCurrent.npcId, lane)
                                    dirtyActor(droppedCurrent.npcId, lane)
                                end
                            end
                            clearRoleCurrent(run, roleId)
                        end
                        if participant and ((run.claimedSeats and run.claimedSeats[roleId])
                            or (droppedCurrent and droppedCurrent.kind == "seatClaim")) then
                            releaseSeatStageClaim(run, { kind = "seatClaim", npcId = participant.npcId,
                                roleId = roleId, actionId = droppedCurrent and droppedCurrent.actionId,
                                dispatchGeneration = droppedCurrent and droppedCurrent.dispatchGeneration },
                                "participant_dropped")
                        end
                        if run.seatedRoles then run.seatedRoles[roleId] = nil end
                        if run.claimedSeats then run.claimedSeats[roleId] = nil end
                        SequenceRunStore.update(run.runId, {
                            participants = run.participants or {},
                            currents = run.currents or {},
                            droppedRoles = run.droppedRoles,
                            seatedRoles = run.seatedRoles, claimedSeats = run.claimedSeats,
                        })
                        log("run %s dropped participant role '%s' (not loaded)", tostring(run.runId),
                            tostring(roleId))
                        local remaining = 0
                        for remainingRole, remainingParticipant in pairs(run.participants or {}) do
                            if not run.droppedRoles[remainingRole] and actorFor(remainingParticipant.npcId) then
                                remaining = remaining + 1
                            end
                        end
                        if remaining == 0 then
                            log("run %s canceled: every participant was dropped", tostring(run.runId))
                            cancelRun(run, "all_participants_dropped")
                            return false
                        end
                    else
                        if run.status ~= "suspended" then
                            SequenceRunStore.update(run.runId, { status = "suspended" })
                            log("run %s suspended (participant for role '%s' not loaded)", tostring(run.runId), tostring(roleId))
                        end
                        return false
                    end
                end
            end
        end
        for roleId, participant in pairs(run.participants or {}) do
            if not (run.droppedRoles and run.droppedRoles[roleId])
                and not (run.releasedRoles and run.releasedRoles[roleId]) then
                NPCState.set(participant.npcId, "sequence")
            end
        end
        if run.awaitingPose then


            run.status = "active"
            SequenceRunStore.update(run.runId, { status = "active" })
            setupPoses(run, true)
            return SequenceRunStore.get(run.runId) ~= nil
        end
        for roleId, pose in pairs(run.poses or {}) do
            if pose.lean and not (run.droppedRoles and run.droppedRoles[roleId])
                and not (run.releasedRoles and run.releasedRoles[roleId]) then
                local hold = PCIntentStore.getKey(run.participants[roleId].npcId, "leanHold")
                if not (hold and hold.phase == "settled" and hold.token == pose.lean.token and hold.runId == run.runId) then
                    cancelRun(run, "resume_lean_missing")
                    return false
                end
            end
        end
        if fromCell then



            for _, current in pairs(run.currents or {}) do
                if current.lane then
                    local intent = PCIntentStore.getKey(current.npcId, current.lane)
                    if not intent or tostring(intent.runId) ~= tostring(run.runId)
                        or tonumber(intent.dispatchGeneration) ~= tonumber(current.dispatchGeneration) then
                        cancelRun(run, "resume_intent_missing")
                        return false
                    end
                    current.deadline = core.getSimulationTime()
                        + (tonumber(intent.payload and intent.payload.timeout) or 30) + 10
                elseif current.kind == "seatRelease" then
                    current.deadline = nil
                elseif current.kind ~= "seatHold" then
                    current.deadline = core.getSimulationTime() + SEAT_OCCUPY_TIMEOUT
                end
            end
            run.status = "active"
            SequenceRunStore.update(run.runId, { status = "active", currents = run.currents })
            if not next(run.currents or {}) and not run.coordPending then advance(run) end
            return true
        end


        local generation = run.generation or 0
        for _, current in pairs(run.currents or {}) do
            generation = math.max(generation, current.dispatchGeneration or 0)
        end
        run.generation = generation

        run.targets = run.targets or {}
        for _, current in pairs(run.currents or {}) do
            for _, lane in ipairs({ "sequenceAction", "seatedSequence" }) do
                local stored = PCIntentStore.getKey(current.npcId, lane)
                if stored and tostring(stored.runId) == tostring(run.runId) then
                    PCIntentStore.clearKey(current.npcId, lane)
                    dirtyActor(current.npcId, lane)
                end
            end
        end
        run.status = "active"
        SequenceRunStore.update(run.runId, { status = "active" })
        if run.coordPending then

            return true
        end
        local resumedAny = false
        for roleKey, current in pairs(run.currents or {}) do
            local currentStep = def.stepById[current.actionId]
            if current.kind == "seatClaim" and currentStep then
                requestSeatStage(run, def, currentStep)
                resumedAny = true
            elseif current.kind == "seatOccupy" and currentStep then




                current.deadline = core.getSimulationTime() + SEAT_OCCUPY_TIMEOUT
                resumedAny = true
            elseif current.kind == "seatHold" and currentStep then

                resumedAny = true
            elseif current.kind == "seatRelease" and currentStep then
                requestSeatRelease(run, def, currentStep)
                resumedAny = true
            elseif currentStep and LOCAL_ACTIONS[currentStep.action] then
                if currentStep.replayable == false then
                    cancelRun(run, "nonreplayable_interrupted")
                    return false
                end
                if not dispatchStep(run, def, currentStep) then return false end
                resumedAny = true
            else
                clearRoleCurrent(run, roleKey)
            end
        end
        if resumedAny then
            SequenceRunStore.update(run.runId, { currents = run.currents })
            return true
        end
        advance(run)
        return true
    end








    local function orphanSuspected(run)
        if run.status ~= "active" then return false end
        if next(run.currents or {}) ~= nil then return false end
        if run.coordPending ~= nil or run.barrier ~= nil or run.retryAt ~= nil then return false end
        local def = SequenceLibrary[run.definitionId]
        if not def then return false end
        return (run.cursor or 1) <= #def.stepOrder
    end

    local orphanProbes = {}
    local ORPHAN_PROBE_INTERVAL = 30


    local function probeOrphan(run, now)
        if not orphanSuspected(run) then return end
        if now - (orphanProbes[run.runId] or -math.huge) < ORPHAN_PROBE_INTERVAL then return end
        orphanProbes[run.runId] = now
        local def = SequenceLibrary[run.definitionId]
        log("orphan probe: run %s active with no work (cursor=%d/%d next=%s)",
            tostring(run.runId), run.cursor or 1, def and #def.stepOrder or 0,
            tostring(def and def.stepOrder[run.cursor or 1]))
    end



    local due = {}
    local soonest, lastSweep = 0, -math.huge
    local wasHolding, nextHeldCycles = false, 0


    local REPEAT = 1

    function runtime.touch(runId)
        due[tostring(runId)] = 0
        soonest = 0
    end

    function runtime.forget(runId)
        due[tostring(runId)] = nil
        orphanProbes[runId] = nil
    end

    function runtime.touchNpc(npcId)
        SequenceRunStore.eachIdOf(npcId, runtime.touch)
    end

    function runtime.touchAll()
        SequenceRunStore.eachId(runtime.touch)
    end



    function runtime.recoverRuns()
        local runs = SequenceRunStore.list()
        local active = {}
        for _, run in ipairs(runs) do
            active[tostring(run.runId)] = true
        end
        TargetResolver.pruneRuns(active)
        SequenceInventoryLedger.prune(active)
        if #runs == 0 then return end
        log("recovering %d stored run(s)", #runs)
        for _, run in ipairs(runs) do
            runtime.touch(run.runId)
            resumeRun(run)
        end
    end



    local function check(run, now, activeIds)
        local at, acted = math.huge, false
        if run.waitWrapUpLive then at = now + REPEAT end
        if run.barrier and run.barrier.deadline and run.barrier.deadline < at then at = run.barrier.deadline end
        if run.retryAt and run.retryAt < at then at = run.retryAt end
        local pending = run.coordPending
        local localParticipantInactive = false
        local participantMissing = false
        for roleId, participant in pairs(run.participants or {}) do
            if not (run.releasedRoles and run.releasedRoles[roleId])
                and not (run.droppedRoles and run.droppedRoles[roleId])
                and not activeIds[tostring(participant.npcId)] then
                localParticipantInactive = true
                local actor = actorFor(participant.npcId)
                if not (actor and Utils.isObjValid(actor)) then participantMissing = true end
            end
        end
        if localParticipantInactive then
            if run.source == "schedule" and participantMissing then

                resumeRun(run, activeIds, true)
            elseif run.source == "schedule" then
                if run.status ~= "suspended" then
                    SequenceRunStore.update(run.runId, { status = "suspended" })
                    log("run %s suspended (scheduled participant inactive)", tostring(run.runId))
                end
            else
                cancelRun(run, "cell_unloaded")
            end
            return math.huge
        elseif run.status == "suspended" then
            resumeRun(run, activeIds, true)
            return now + REPEAT
        elseif run.awaitingPose then
            checkPoses(run, now)
            return now + REPEAT
        elseif pending and pending.kind == "inventory" then
            if now < (pending.deadline or 0) then return pending.deadline end
            do
                local status = SequenceInventoryOps.verify(run)
                if status == "committed" then
                    run.coordPending = nil
                    run.pendingInventory = nil
                    run.completed = run.completed or {}
                    run.completed[pending.actionId] = true
                    run.cursor = (run.cursor or 1) + 1
                    SequenceRunStore.update(run.runId, {
                        cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                    }, { "coordPending", "pendingInventory" })
                    advance(run)
                elseif status == "unverified" or status == "idle" then
                    local pdef = SequenceLibrary[run.definitionId]
                    local pstep = pdef and pending.actionId and pdef.stepById[pending.actionId]
                    run.coordPending = nil
                    run.pendingInventory = nil
                    SequenceRunStore.update(run.runId, { updatedAt = core.getSimulationTime() },
                        { "coordPending", "pendingInventory" })
                    applyFailurePolicy(run, pdef, pstep, "inventory_commit_unknown", true)
                else
                    pending.deadline = now + 1



                    local patch = { coordPending = pending }
                    if run.pendingInventory then
                        patch.pendingInventory = run.pendingInventory
                    end
                    SequenceRunStore.update(run.runId, patch)
                end
            end
            return now + REPEAT
        elseif run.barrier and now >= (run.barrier.deadline or 0) then
            local bdef = SequenceLibrary[run.definitionId]
            local bstep = bdef and bdef.stepById[run.barrier.stepId]
            local policy = bstep and bstep.onTimeout or "abort"
            run.barrier = nil
            if policy == "skip" then
                run.completed = run.completed or {}
                if bstep then run.completed[bstep.id] = true end
                run.cursor = (bstep and bstep.next and stepIndexOf(bdef, bstep.next)) or (run.cursor or 1) + 1
                SequenceRunStore.update(run.runId, {
                    cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                }, { "barrier" })
                advance(run)
            elseif bdef and policy ~= "abort" and bdef.stepById[policy] then
                run.cursor = stepIndexOf(bdef, policy)
                SequenceRunStore.update(run.runId, {
                    cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                }, { "barrier" })
                advance(run)
            else
                SequenceRunStore.update(run.runId, { updatedAt = core.getSimulationTime() }, { "barrier" })
                log("run %s barrier '%s' timed out", tostring(run.runId),
                    tostring(bstep and bstep.id))
                failRun(run, bstep, "barrier_timeout")
            end
            return now + REPEAT
        elseif run.retryAt and now >= run.retryAt then
            run.retryAt = nil
            SequenceRunStore.update(run.runId, {}, { "retryAt" })
            advance(run)
            return now + REPEAT
        elseif run.layerWait then
            advance(run)
            return now + REPEAT
        else
            for roleKey, current in pairs(run.currents or {}) do
                if current.deadline and current.kind ~= "seatRelease" and current.deadline < at then
                    at = current.deadline
                end
                if current.kind == "seatHold" then
                    local event = { runId = run.runId, roleId = roleKey,
                        actionId = current.actionId, dispatchGeneration = current.dispatchGeneration }
                    if PCIntentStore.getKey(current.npcId, "assignedSeat") == nil then
                        event.reason = "seat_hold_lost"
                        SequenceManager.onActionFailed(event)
                        acted = true
                        break
                    elseif now >= current.deadline then
                        SequenceManager.onActionCompleted(event)
                        acted = true
                        break
                    end
                elseif (current.kind == "seatClaim" or current.kind == "seatOccupy")
                    and current.deadline and now > current.deadline then





                    local sdef = SequenceLibrary[run.definitionId]
                    local sstep = sdef and sdef.stepById[current.actionId]
                    log("run %s seat stage timeout step '%s' npc=%s kind=%s", tostring(run.runId),
                        tostring(current.actionId), tostring(current.npcId), tostring(current.kind))
                    releaseSeatStageClaim(run, current, "seat_stage_timeout")
                    if run.claimedSeats then run.claimedSeats[roleKey] = nil end
                    clearRoleCurrent(run, roleKey)
                    SequenceRunStore.update(run.runId, {
                        currents = run.currents, claimedSeats = run.claimedSeats,
                    })
                    applyFailurePolicy(run, sdef, sstep, "seat_stage_timeout", true)
                    acted = true
                    break
                elseif current.kind ~= "seatRelease" and current.deadline and now > current.deadline then




                    if current.lane == "seatedSequence"
                        and PCIntentStore.getKey(current.npcId, "assignedSeat") ~= nil
                        and now < (current.hardDeadline or (now + 120)) then


                        current.hardDeadline = current.hardDeadline or (now + 120)
                        current.deadline = now + 10
                        SequenceRunStore.update(run.runId, { currents = run.currents })
                    elseif run.allowConversation
                        and PCIntentStore.getKey(current.npcId, "convPartner") then



                        current.deadline = now + 10
                        SequenceRunStore.update(run.runId, { currents = run.currents })
                    elseif frozenByEngine(current.npcId) then
                        current.deadline = now + 10
                        SequenceRunStore.update(run.runId, { currents = run.currents })
                    else
                        log("run %s dispatch timeout step '%s' npc=%s", tostring(run.runId),
                            tostring(current.actionId), tostring(current.npcId))
                        SequenceManager.onActionFailed({
                            runId = run.runId,
                            roleId = current.roleId,
                            actionId = current.actionId,
                            dispatchGeneration = current.dispatchGeneration,
                            reason = "dispatch_timeout",
                        })
                        acted = true
                        break
                    end
                end
            end
            probeOrphan(run, now)
        end
        if acted then return now + REPEAT end
        return math.max(at, now + REPEAT)
    end



    function runtime.onUpdate(now)
        now = now or core.getSimulationTime()
        local holding = require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding()
        if wasHolding and not holding then runtime.touchAll() end
        wasHolding = holding

        if holding and now >= nextHeldCycles then
            nextHeldCycles = now + REPEAT
            servicePendingCycles(now)
        end
        if now < soonest or now - lastSweep < REPEAT then return end
        lastSweep = now
        local owed = {}
        for runId, at in pairs(due) do
            if at <= now then owed[#owed + 1] = runId end
        end
        local live = {}
        for _, runId in ipairs(owed) do
            due[runId] = nil
            local run = SequenceRunStore.get(runId)


            if run and (holding or scheduleBlockStillOwns(run)) then
                live[#live + 1] = runId
            elseif run then
                cancelRun(run, "schedule_block_change")
            end
        end
        local activeIds = #live > 0 and activeActorIds()
        for _, runId in ipairs(live) do

            local run = SequenceRunStore.get(runId)
            if run then
                local at = check(run, now, activeIds)
                if not due[runId] and at < math.huge and SequenceRunStore.contains(runId) then due[runId] = at end
            end
        end
        soonest = math.huge
        for _, at in pairs(due) do
            if at < soonest then soonest = at end
        end
    end


    runtime.orphanSuspected = orphanSuspected
    function runtime.resetRuntimeState()
        orphanProbes = {}
        due = {}
        soonest, lastSweep = 0, -math.huge
        wasHolding, nextHeldCycles = false, 0
    end
    return runtime
end

return M
