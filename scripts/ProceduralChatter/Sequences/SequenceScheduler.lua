


local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Requirements = require("scripts.ProceduralChatter.Conversation.Requirements")
local SequenceInventoryOps = require("scripts.ProceduralChatter.Sequences.SequenceInventoryOps")
local SequenceHeldAssets = require("scripts.ProceduralChatter.Sequences.SequenceHeldAssets")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local TargetResolver = require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")
local SequenceBranchFit = require("scripts.ProceduralChatter.Sequences.SequenceBranchFit")
local SequenceConsumption = require("scripts.ProceduralChatter.Sequences.SequenceConsumption")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local core = require('openmw.core')
local storage = require('openmw.storage')

local M = {}

local function reachableSteps(run, def)
    local seen, queue = {}, {}
    local first = def.stepOrder[run.cursor or 1]
    if first then queue[1] = first end
    for _, current in pairs(run.currents or {}) do
        for _, nxt in ipairs(def.successors[current.actionId] or {}) do
            queue[#queue + 1] = nxt
        end
    end
    while #queue > 0 do
        local sid = table.remove(queue)
        if not seen[sid] then
            seen[sid] = true
            for _, nxt in ipairs(def.successors[sid] or {}) do
                queue[#queue + 1] = nxt
            end
        end
    end
    return seen
end

function M.new(deps)
    local COORD_ACTIONS = deps.COORD_ACTIONS
    local LOCAL_ACTIONS = deps.LOCAL_ACTIONS
    local SEATED_ACTIONS = deps.SEATED_ACTIONS
    local actorFor = deps.actorFor
    local anyCurrent = deps.anyCurrent
    local barrierSatisfied = deps.barrierSatisfied
    local cancelRun = deps.cancelRun
    local clearRoleCurrent = deps.clearRoleCurrent
    local dispatchStep = deps.dispatchStep
    local failRun = deps.failRun
    local finishRun = deps.finishRun
    local heldSeatFor = deps.heldSeatFor
    local log = deps.log
    local releaseParticipant = deps.releaseParticipant
    local requestReturn = deps.requestReturn
    local roleCurrent = deps.roleCurrent
    local sendCleanup = deps.sendCleanup
    local setRoleCurrent = deps.setRoleCurrent
    local stepIndexOf = deps.stepIndexOf
    local validateRequirementsPayload = deps.validateRequirementsPayload
    local runtime = {}

    local applyFailurePolicy
    local function applyRepeatOnDispatch(run, step)
        local repeatSpec = step["repeat"]
        run.repeats = run.repeats or {}
        if run.repeats[step.id] then return end
        if type(repeatSpec) ~= "table" then
            run.repeats[step.id] = nil
            return
        end
        if repeatSpec["until"] then
            if repeatSpec["until"] == "scheduleBlockEnd" then



                local rep = { ["until"] = "scheduleBlockEnd" }
                local before = tonumber(repeatSpec.endBeforeMinutes)
                local participant = before and run.participants and run.participants[step.role]
                local row = participant and TrackPolicy.goal(participant.npcId)
                if row and row.blockEnd and tostring(row.token) == tostring(run.sourceToken) then
                    rep.endsAtGameMinute = row.blockEnd - before
                end
                run.repeats[step.id] = rep
            else
                run.repeats[step.id] = nil
            end
            return
        end
        local duration = tonumber(repeatSpec.duration)
        if duration and duration > 0 then

            run.repeats[step.id] = { endsAt = core.getSimulationTime() + duration }
            return
        end
        local count = tonumber(repeatSpec.count)

        local countMax = tonumber(repeatSpec.countMax)
        if count and countMax and countMax > count then count = math.random(count, countMax) end
        if count and count > 1 then
            run.repeats[step.id] = { remaining = count - 1 }
        else
            run.repeats[step.id] = nil
        end
    end

    local advance




    applyFailurePolicy = function(run, def, step, reason, retryViaAdvance)
        local policy = step and step.onFailure or "abort"
        if def and step and def.stepById[policy] then
            run.failureBranches = run.failureBranches or {}
            if run.failureBranches[step.id] then
                failRun(run, step, "failure_branch_cycle")
                return
            end
            run.failureBranches[step.id] = true
            SequenceRunStore.update(run.runId, { failureBranches = run.failureBranches })
        end
        if policy == "skip" then
            log("run %s step '%s' failed (%s); policy=skip", tostring(run.runId), tostring(step and step.id), reason)



            local nextCursor = step and step.next and stepIndexOf(def, step.next) or nil
            local failedIndex = step and stepIndexOf(def, step.id) or nil
            if nextCursor then
                run.cursor = nextCursor
            elseif failedIndex then
                run.cursor = failedIndex + 1
            else
                run.cursor = (run.cursor or 1) + 1
            end
            if step then
                clearRoleCurrent(run, step.role)


                run.completed = run.completed or {}
                run.completed[step.id] = true
            end
            if step and run.repeats then run.repeats[step.id] = nil end
            SequenceRunStore.update(run.runId, {
                cursor = run.cursor, currents = run.currents, repeats = run.repeats,
                completed = run.completed,
            })
            run.retryAt = core.getSimulationTime()
            SequenceRunStore.update(run.runId, { retryAt = run.retryAt })
        elseif policy == "retry" and def and step then
            clearRoleCurrent(run, step.role)
            local used = (run.retries and run.retries[step.id]) or 0
            local maxRetries = tonumber(step.maxRetries) or 0
            if used < maxRetries then
                run.retries = run.retries or {}
                run.retries[step.id] = used + 1
                run.cursor = stepIndexOf(def, step.id) or run.cursor
                run.retryAt = core.getSimulationTime() + math.max(0, tonumber(step.backoff) or 0)
                SequenceRunStore.update(run.runId, {
                    retries = run.retries, retryAt = run.retryAt,
                    currents = run.currents, cursor = run.cursor,
                })
                log("run %s step '%s' retry %d/%d after %s", tostring(run.runId),
                    tostring(step.id), used + 1, maxRetries, reason)
            else
                failRun(run, step, "retries_exhausted")
            end
        elseif policy ~= "abort" and def and step and def.stepById[policy] then
            log("run %s step '%s' failed (%s); branch to '%s'", tostring(run.runId), tostring(step and step.id), reason, tostring(policy))
            run.cursor = stepIndexOf(def, policy)
            if step then clearRoleCurrent(run, step.role) end
            if step and run.repeats then run.repeats[step.id] = nil end
            SequenceRunStore.update(run.runId, {
                cursor = run.cursor, currents = run.currents, repeats = run.repeats,
            })
            run.retryAt = core.getSimulationTime()
            SequenceRunStore.update(run.runId, { retryAt = run.retryAt })
        else
            failRun(run, step, reason)
        end
    end







    local function resolveStepTarget(run, def, step, policyStep)
        if not step.target then return true end
        if type(step.target) == "table" and step.target.heldSeat == true then


            return true
        end
        local policy = policyStep or step
        local targetId = tostring(step.target):match("^([^%.]+)") or tostring(step.target)
        local slot = tostring(step.target):match("^[^%.]+%.(.+)$")
        local cached = run.targets and run.targets[targetId]



        if (slot == "pose" or slot == "approach") and cached and cached.queue and cached.slots
                and cached.slots[slot] then
            local targetDef = def.targets and def.targets[targetId]
            if targetDef and targetDef.reserve == true
                and not TargetResolver.reclaimCached(run, targetId) then
                applyFailurePolicy(run, def, policy, "target_unresolved:reservation_full", true)
                return false
            end
            return true
        end
        local participant = step.role and run.participants and run.participants[step.role] or nil
        local anchor = participant and actorFor(participant.npcId) or nil
        if not anchor then
            for _, p in pairs(run.participants or {}) do
                anchor = actorFor(p.npcId)
                if anchor then break end
            end
        end
        if not anchor or not Utils.isObjValid(anchor) then
            applyFailurePolicy(run, def, policy, "target_anchor_not_loaded", true)
            return false
        end
        local descriptor, terr = TargetResolver.resolve(run, def, targetId, anchor)
        if not descriptor then
            log("run %s target '%s' unresolved (%s)", tostring(run.runId), tostring(targetId), tostring(terr))
            applyFailurePolicy(run, def, policy, "target_unresolved:" .. tostring(terr), true)
            return false
        end
        run.targets = run.targets or {}
        run.targets[targetId] = descriptor
        run.updatedAt = core.getSimulationTime()
        SequenceRunStore.update(run.runId, { targets = run.targets, updatedAt = run.updatedAt })
        return true
    end





    local resolveCompositeTargets
    resolveCompositeTargets = function(run, def, step, depth, root)
        depth = tonumber(depth) or 0
        if step.action ~= "parallel" and step.action ~= "group" then return true end
        local policyRoot = root or step
        if depth > 4 then
            applyFailurePolicy(run, def, policyRoot, "composite_too_deep", true)
            return false
        end
        for _, sub in ipairs(step.steps or {}) do
            if sub.action == "parallel" or sub.action == "group" then
                if not resolveCompositeTargets(run, def, sub, depth + 1, policyRoot) then return false end
            elseif not resolveStepTarget(run, def, sub, policyRoot) then
                return false
            end
        end
        return true
    end



    local function seatEntryOverlay(run, def, step)
        if not (step.mask and step.animation) then return nil end
        local overlay = { group = step.animation, mask = step.mask }
        local bands = type(step.seatOverlay) == "table" and step.seatOverlay.bands or nil
        local fitStep = type(bands) == "table" and def.stepById[bands.fitStep] or nil
        if fitStep and fitStep.fitVariants then
            overlay.bands = { fit = fitStep.fitVariants, groups = bands.groups }
        end
        return overlay
    end


    local function branchOpen(run, def, br, step)
        if type(br.consumes) == "table" and run.source == "activity"
            and not SequenceConsumption.kindsOpen(SequenceConsumption.consumerId(def, run.participants), br.consumes) then
            return false
        end
        if type(br.whenTarget) == "string" then
            local participant = step.role and run.participants and run.participants[step.role]
            if not participant then
                for _, other in pairs(run.participants or {}) do participant = other break end
            end
            local anchor = participant and actorFor(participant.npcId)
            if not (anchor and Utils.isObjValid(anchor)
                and TargetResolver.hasFreePlacement(run, def, br.whenTarget, anchor)) then
                return false
            end
        end
        return SequenceBranchFit.seatFitOpen(def, br, run.seatSurfaces)
    end


    local function takePlacement(run, roleId)
        if not (run.placeFirstMove and run.placeFirstMove[roleId]) then return nil end
        run.placeFirstMove[roleId] = nil
        SequenceRunStore.update(run.runId, { placeFirstMove = run.placeFirstMove })
        return true
    end

    local function requestSeatStage(run, def, step)
        local participant = run.participants and run.participants[step.role]
        if not participant then
            applyFailurePolicy(run, def, step, "role_unfilled", true)
            return
        end
        if step.seat == "held" then


            local held = heldSeatFor(participant.npcId)
            if not held or not held.objectId then


                local keys = {}
                for k in pairs(storage.globalSection("PC_SeatHolds"):asTable() or {}) do
                    keys[#keys + 1] = tostring(k)
                end
                log("take_seat hold lookup npc=%s keys=[%s] assignedSeat=%s sitting=%s",
                    tostring(participant.npcId), table.concat(keys, ","),
                    tostring(PCIntentStore.getKey(participant.npcId, "assignedSeat") ~= nil),
                    tostring(NPCState.isSitting(participant.npcId)))
                applyFailurePolicy(run, def, step, "seat_hold_missing", true)
                return
            end
            run.generation = (run.generation or 0) + 1
            setRoleCurrent(run, step.role, {
                npcId = participant.npcId,
                roleId = step.role,
                actionId = step.id,
                dispatchGeneration = run.generation,
                kind = "seatClaim",
                objectId = held.objectId,


                actorSeat = true,
                deadline = core.getSimulationTime() + (tonumber(step.timeout) or 60) + 15,
            })
            SequenceRunStore.update(run.runId, {
                currents = run.currents, generation = run.generation, updatedAt = core.getSimulationTime(),
            })
            log("run %s seat re-claim step '%s' npc=%s object=%s gen=%d", tostring(run.runId), tostring(step.id),
                tostring(participant.npcId), tostring(held.objectId), run.generation)
            core.sendGlobalEvent("PC_SequenceSeatRequest", {
                runId = run.runId,
                roleId = step.role,
                actionId = step.id,
                dispatchGeneration = run.generation,
                npcId = participant.npcId,
                objectId = held.objectId,
                slotIndex = tonumber(held.slotIndex),
                evict = false,
                held = true,
                placed = takePlacement(run, step.role),
                overlay = seatEntryOverlay(run, def, step),
            })
            return
        end
        if step.target and not resolveStepTarget(run, def, step) then return end
        local targetId = tostring(step.target or ""):match("^([^%.]+)")
        local descriptor = targetId and run.targets and run.targets[targetId]
        if not descriptor or not descriptor.objectId then
            applyFailurePolicy(run, def, step, "seat_target_unresolved", true)
            return
        end
        run.generation = (run.generation or 0) + 1
        setRoleCurrent(run, step.role, {
            npcId = participant.npcId,
            roleId = step.role,
            actionId = step.id,
            dispatchGeneration = run.generation,
            kind = "seatClaim",
            objectId = descriptor.objectId,
            actorSeat = step.hold == "routine" or nil,
            routineHold = step.hold == "routine" or nil,
            deadline = core.getSimulationTime() + (tonumber(step.timeout) or 60) + 15,
        })
        SequenceRunStore.update(run.runId, {
            currents = run.currents, generation = run.generation, updatedAt = core.getSimulationTime(),
        })
        log("run %s seat claim step '%s' npc=%s object=%s gen=%d", tostring(run.runId), tostring(step.id),
            tostring(participant.npcId), tostring(descriptor.objectId), run.generation)
        core.sendGlobalEvent("PC_SequenceSeatRequest", {
            runId = run.runId,
            roleId = step.role,
            actionId = step.id,
            dispatchGeneration = run.generation,
            npcId = participant.npcId,
            objectId = descriptor.objectId,
            evict = (def.targets and def.targets[targetId] and def.targets[targetId].evict == true) or false,
            placed = takePlacement(run, step.role),
            overlay = seatEntryOverlay(run, def, step),
        })
    end

    local function requestSeatRelease(run, def, step)
        local participant = run.participants and run.participants[step.role]
        if not participant then
            applyFailurePolicy(run, def, step, "role_unfilled", true)
            return
        end
        run.generation = (run.generation or 0) + 1
        setRoleCurrent(run, step.role, {
            npcId = participant.npcId,
            roleId = step.role,
            actionId = step.id,
            dispatchGeneration = run.generation,
            kind = "seatRelease",
        })
        SequenceRunStore.update(run.runId, {
            currents = run.currents, generation = run.generation, updatedAt = core.getSimulationTime(),
        })
        core.sendGlobalEvent("PC_SequenceSeatRelease", {
            runId = run.runId,
            roleId = step.role,
            actionId = step.id,
            dispatchGeneration = run.generation,
            npcId = participant.npcId,
            reason = "sequence_stand",
            holdSeat = step.keepSeat == true,
        })
    end

    advance = function(run)
        if run.retryAt or run.status == "suspended" or run.awaitingPose then return end


        local visited = {}
        local budget = 256
        while true do
            if not SequenceRunStore.contains(run.runId) then return end
            if visited[run.cursor or 1] then
                failRun(run, nil, "control_flow_cycle")
                return
            end
            if budget == 0 then
                run.retryAt = core.getSimulationTime()
                SequenceRunStore.update(run.runId, { retryAt = run.retryAt })
                return
            end
            budget = budget - 1
            visited[run.cursor or 1] = true
            local def = SequenceLibrary[run.definitionId]
            if not def then
                log("run %s definition missing '%s'; canceling", tostring(run.runId), tostring(run.definitionId))
                cancelRun(run, "definition_missing")
                return
            end






            local reachable
            for roleId, participant in pairs(run.participants or {}) do
                if not (run.releasedRoles and run.releasedRoles[roleId]) then
                    local done = roleCurrent(run, roleId) == nil
                    if done and not reachable then
                        reachable = reachableSteps(run, def)
                    end
                    if done then
                        for _, stepId in ipairs(def.stepOrder) do
                            local roleStep = reachable[stepId] and def.stepById[stepId]
                            if roleStep and roleStep.role == roleId then
                                local repeating = run.repeats and run.repeats[stepId]
                                local completed = run.completed and run.completed[stepId]
                                if not completed or repeating then
                                    done = false
                                    break
                                end
                            end
                        end
                    end
                    if done and PCIntentStore.getKey(participant.npcId, "assignedSeat") == nil then
                        run.releasedRoles = run.releasedRoles or {}
                        run.releasedRoles[roleId] = true
                        SequenceRunStore.update(run.runId, { releasedRoles = run.releasedRoles })
                        releaseParticipant(run, roleId, participant.npcId)

                        requestReturn(run, "role_finished", roleId, nil, true)
                        require('scripts.ProceduralChatter.Chooser.Endings').ended(participant.npcId, "role_released")
                        log("run %s role '%s' finished early; npc=%s released", tostring(run.runId),
                            tostring(roleId), tostring(participant.npcId))
                    end
                end
            end
            if run.coordPending then

                return
            end
            if run.barrier then
                local barrierStep = def.stepById[run.barrier.stepId]
                if barrierStep and barrierSatisfied(run, barrierStep) then
                    run.completed = run.completed or {}
                    run.completed[barrierStep.id] = true
                    run.barrier = nil
                    run.cursor = (barrierStep.next and stepIndexOf(def, barrierStep.next)) or (run.cursor or 1) + 1
                    SequenceRunStore.update(run.runId, {
                        cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                    }, { "barrier" })
                else
                    return
                end
            end
            local cursor = run.cursor or 1
            if cursor > #def.stepOrder then
                if anyCurrent(run) then

                    return
                end


                finishRun(run, "completed")
                return
            end
            local step = def.stepById[def.stepOrder[cursor]]
            if not step then
                failRun(run, nil, "step_missing")
                return
            end

            if step.role and ((run.droppedRoles and run.droppedRoles[step.role])
                or (not (run.participants and run.participants[step.role])
                    and def.roles[step.role] and def.roles[step.role].required == false
                    and step.onFailure ~= "abort")) then



                run.completed = run.completed or {}
                run.completed[step.id] = true
                run.cursor = cursor + 1
                SequenceRunStore.update(run.runId, {
                    cursor = run.cursor, completed = run.completed,
                    updatedAt = core.getSimulationTime(),
                })
            elseif run.completed and run.completed[step.id] and not (run.repeats and run.repeats[step.id]) then

                run.cursor = cursor + 1
                SequenceRunStore.update(run.runId, { cursor = run.cursor, updatedAt = core.getSimulationTime() })
            elseif step.skipWhenSeatHeld and step.role and ((run.heldSeatRoles and run.heldSeatRoles[step.role])
                or (run.placeFirstMove and run.placeFirstMove[step.role])) then


                run.completed = run.completed or {}
                run.completed[step.id] = true
                run.cursor = cursor + 1
                SequenceRunStore.update(run.runId, {
                    cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                })
                log("run %s step '%s' skipped: role '%s' holds the seat or is put in it", tostring(run.runId),
                    tostring(step.id), tostring(step.role))
            elseif LOCAL_ACTIONS[step.action] then
                local roleId = step.role
                if roleCurrent(run, roleId) then


                    return
                end


                local posture = step.action == "pose" and (step.posture or step.pose) or nil
                local isSeatStep = (step.action == "pose" and posture == "sit")
                local isStandStep = (step.action == "pose" and (posture == "stand" or posture == "standing"))
                local seated = run.seatedRoles and run.seatedRoles[roleId]
                local gate = step.startAfter
                if gate and ((gate == 'seated') ~= (seated == true)) then
                    local wait = run.layerWait
                    if not wait or wait.stepId ~= step.id then
                        run.layerWait = { stepId = step.id, deadline = core.getSimulationTime() + (step.timeout or 30) }
                        SequenceRunStore.update(run.runId, { layerWait = run.layerWait })
                    elseif core.getSimulationTime() >= wait.deadline then
                        run.layerWait = nil
                        SequenceRunStore.update(run.runId, {}, { 'layerWait' })
                        applyFailurePolicy(run, def, step, 'layer_gate_timeout', true)
                    end
                    return
                elseif run.layerWait then
                    run.layerWait = nil
                    SequenceRunStore.update(run.runId, {}, { 'layerWait' })
                end
                local heldSeat = run.heldSeatRoles and run.heldSeatRoles[roleId]
                if isSeatStep and seated and not heldSeat then

                    run.generation = (run.generation or 0) + 1
                    setRoleCurrent(run, roleId, {
                        npcId = run.participants[roleId].npcId, roleId = roleId,
                        actionId = step.id, dispatchGeneration = run.generation,
                        kind = "seatHold",
                        deadline = core.getSimulationTime() + math.max(0, tonumber(step.duration) or 0),
                    })
                    run.cursor = cursor + 1
                    SequenceRunStore.update(run.runId, { currents = run.currents,
                        generation = run.generation, cursor = run.cursor })
                    return
                end
                if isSeatStep and (heldSeat or not seated) then

                    if not resolveStepTarget(run, def, step) then return end
                    requestSeatStage(run, def, step)
                    return
                end
                if isStandStep and seated then
                    requestSeatRelease(run, def, step)
                    return
                end
                if isStandStep and step.target == nil then

                    run.completed = run.completed or {}
                    run.completed[step.id] = true
                    run.cursor = cursor + 1
                    SequenceRunStore.update(run.runId, {
                        cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                    })
                else
                    if seated and not SEATED_ACTIONS[step.action] and step.seatedSafe ~= true then
                        applyFailurePolicy(run, def, step, "seated_action_unsupported:" .. tostring(step.action), true)
                        return
                    end
                    if not resolveStepTarget(run, def, step) then return end
                    if not resolveCompositeTargets(run, def, step) then return end
                    applyRepeatOnDispatch(run, step)
                    run.cursor = cursor + 1
                    if not dispatchStep(run, def, step) then return end
                end

            elseif COORD_ACTIONS[step.action] then
                if anyCurrent(run) and step.action ~= "barrier" then


                    return
                end
                local action = step.action
                if action == "release" then
                    finishRun(run, "released")
                    return
                elseif action == "barrier" then
                    if barrierSatisfied(run, step) then
                        run.completed = run.completed or {}
                        run.completed[step.id] = true
                        run.cursor = (step.next and stepIndexOf(def, step.next)) or cursor + 1
                        SequenceRunStore.update(run.runId, {
                            cursor = run.cursor, completed = run.completed, updatedAt = core.getSimulationTime(),
                        })
                    else
                        run.barrier = {
                            stepId = step.id,
                            deadline = core.getSimulationTime() + (tonumber(step.timeout) or 30),
                        }
                        SequenceRunStore.update(run.runId, {
                            barrier = run.barrier, updatedAt = core.getSimulationTime(),
                        })
                        return
                    end
                elseif action == "target.resolve" then
                    if not resolveStepTarget(run, def, step) then return end
                    run.completed = run.completed or {}
                    run.completed[step.id] = true
                    run.cursor = cursor + 1
                    SequenceRunStore.update(run.runId, { cursor = run.cursor, completed = run.completed,
                        updatedAt = core.getSimulationTime() })
                elseif action == "object.disable" then
                    local participant = run.participants and run.participants[step.role]
                    if not participant then
                        applyFailurePolicy(run, def, step, "role_unfilled", true)
                        return
                    end
                    if not resolveStepTarget(run, def, step) then return end
                    local targetId = tostring(step.target):match("^([^%.]+)")
                    local descriptor = run.targets and run.targets[targetId]
                    local disabled, reason = false, "object_target_unresolved"
                    if descriptor and descriptor.objectId then
                        disabled, reason = SequenceHeldAssets.disable(participant.npcId, run.runId, step.hold,
                            descriptor.objectId, descriptor.recordId)
                    end
                    if not disabled then
                        applyFailurePolicy(run, def, step, reason, true)
                        return
                    end
                    run.completed = run.completed or {}
                    run.completed[step.id] = true
                    run.cursor = cursor + 1
                    SequenceRunStore.update(run.runId, { cursor = run.cursor, completed = run.completed,
                        updatedAt = core.getSimulationTime() })
                elseif action == "object.enable" or action == "object.restock" then


                    local targetId = tostring(step.target):match("^([^%.]+)")
                    local descriptor = run.targets and run.targets[targetId]
                    local done, reason = false, "object_target_unresolved"
                    if descriptor and descriptor.objectId then
                        if action == "object.enable" then
                            done, reason = SequenceHeldAssets.enableHeld(run.runId, descriptor.objectId)
                        else
                            done, reason = SequenceHeldAssets.restockLater(run.runId, descriptor.objectId,
                                tonumber(step.hours) or 24)
                        end
                    end
                    if not done then
                        applyFailurePolicy(run, def, step, reason, true)
                        return
                    end
                    run.completed = run.completed or {}
                    run.completed[step.id] = true
                    run.cursor = cursor + 1
                    SequenceRunStore.update(run.runId, { cursor = run.cursor, completed = run.completed,
                        updatedAt = core.getSimulationTime() })
                elseif action == "branch" then
                    local choose = step.choose
                    local branches = choose and choose.branches or {}

                    local nextId = run.choices and run.choices[step.id] or nil
                    if not nextId and choose and (choose.type == nil or choose.type == "weighted") then


                        local open = {}
                        for _, br in ipairs(branches) do
                            if branchOpen(run, def, br, step) then open[#open + 1] = br end
                        end
                        if #open == 0 then
                            applyFailurePolicy(run, def, step, "weighted_choose_no_open_branch", true)
                            return
                        end
                        local avoid = choose.noRepeat == true and #open > 1
                            and run.branchMemory and run.branchMemory[step.id] or nil
                        local total = 0
                        for _, br in ipairs(open) do
                            if br.next ~= avoid then total = total + (tonumber(br.weight) or 1) end
                        end
                        local roll = math.random() * total
                        local acc = 0
                        local selected
                        for _, br in ipairs(open) do
                            if br.next ~= avoid then
                                selected = br
                                acc = acc + (tonumber(br.weight) or 1)
                                if roll <= acc then break end
                            end
                        end
                        if selected then
                            nextId = selected.next
                            if def.consumes then
                                run.branchConsumes = run.branchConsumes or {}
                                run.branchConsumes[step.id] = selected.consumes or {}
                                SequenceConsumption.stamp(SequenceConsumption.consumerId(def, run.participants),
                                    selected.consumes)
                            end
                        end
                        if choose.noRepeat == true and nextId then
                            run.branchMemory = run.branchMemory or {}
                            run.branchMemory[step.id] = nextId
                            SequenceRunStore.update(run.runId, { branchMemory = run.branchMemory })
                        end
                    elseif not nextId and choose and choose.type == "condition" then
                        local speaker = step.role and run.participants and run.participants[step.role]
                        local speakerActor = speaker and actorFor(speaker.npcId) or nil
                        local listenerActor = nil
                        for _, other in pairs(run.participants or {}) do
                            if not speaker or tostring(other.npcId) ~= tostring(speaker.npcId) then
                                local candidate = actorFor(other.npcId)
                                if candidate and Utils.isObjValid(candidate) then
                                    listenerActor = candidate
                                    break
                                end
                            end
                        end
                        speakerActor = speakerActor or listenerActor
                        if not (speakerActor and Utils.isObjValid(speakerActor)) then
                            applyFailurePolicy(run, def, step, "condition_choose_no_actor", true)
                            return
                        end
                        for _, br in ipairs(branches) do
                            local condition = br.condition
                            if condition == nil then
                                nextId = br.next
                                break
                            end
                            if type(condition) == "table" then




                                local valid, validationReason = validateRequirementsPayload(condition)
                                if not valid then
                                    applyFailurePolicy(run, def, step,
                                        "condition_payload_invalid:" .. tostring(validationReason), true)
                                    return
                                end
                                local matched = Requirements.check(speakerActor,
                                    listenerActor or speakerActor, condition, "Branch " .. tostring(step.id))
                                if matched then
                                    nextId = br.next
                                    break
                                end
                            end
                        end
                        if not nextId then
                            applyFailurePolicy(run, def, step, "condition_choose_no_match", true)
                            return
                        end
                    elseif not nextId and choose and choose.type == "target" then

                        local descriptor = run.targets and run.targets[choose.target]
                        local kind = descriptor and descriptor.kind
                        for _, br in ipairs(branches) do
                            if br.kind == nil or br.kind == kind then
                                nextId = br.next
                                break
                            end
                        end
                        if not nextId then
                            applyFailurePolicy(run, def, step, "target_choose_no_match", true)
                            return
                        end
                    elseif not nextId and choose and choose.type == "form" then


                        local br = require("scripts.ProceduralChatter.Sequences.SequenceForms").formCase(choose,
                            run.forms and run.forms[step.role] or "standing")
                        nextId = br and br.next
                        if not nextId then
                            applyFailurePolicy(run, def, step, "form_choose_no_match", true)
                            return
                        end
                    elseif not nextId and choose and choose.type == "posture" then
                        local participant = step.role and run.participants and run.participants[step.role]
                        local seated = participant ~= nil and ((run.seatedRoles and run.seatedRoles[step.role])
                            or PCIntentStore.getKey(participant.npcId, "assignedSeat") ~= nil)
                        local posture = seated and "sit" or "stand"

                        local leaning = not seated and participant ~= nil
                            and require("scripts.ProceduralChatter.Managers.LeanGlobal").isSettled(participant.npcId)
                        if leaning then
                            for _, br in ipairs(branches) do
                                if br.posture == "lean" then
                                    nextId = br.next
                                    break
                                end
                            end
                        end
                        for _, br in ipairs(branches) do
                            if nextId then break end
                            if br.posture == nil or br.posture == posture then
                                nextId = br.next
                                break
                            end
                        end
                        if not nextId then
                            applyFailurePolicy(run, def, step, "posture_choose_no_match", true)
                            return
                        end
                    elseif not nextId then
                        applyFailurePolicy(run, def, step, "unsupported_choose", true)
                        return
                    end
                    local idx = nextId and stepIndexOf(def, nextId)
                    if not idx then
                        applyFailurePolicy(run, def, step, "branch_target_missing", true)
                        return
                    end
                    run.choices = run.choices or {}
                    run.choices[step.id] = nextId
                    run.cursor = idx
                    SequenceRunStore.update(run.runId, {
                        cursor = run.cursor, choices = run.choices, branchConsumes = run.branchConsumes,
                        updatedAt = core.getSimulationTime(),
                    })
                elseif action == "inventory.grant" or action == "inventory.remove"
                    or action == "inventory.transfer" then
                    local status, reason, choicesChanged =
                        SequenceInventoryOps.apply(run, def, step, run.participants or {})
                    if status == "failed" then
                        applyFailurePolicy(run, def, step, reason or "inventory_failed", true)
                        return
                    end
                    local patch = { updatedAt = core.getSimulationTime() }
                    if choicesChanged then patch.choices = run.choices end
                    if status == "committed" or status == "skipped" then
                        log("run %s step '%s' inventory resolved", tostring(run.runId), tostring(step.id))


                        run.completed = run.completed or {}
                        run.completed[step.id] = true
                        patch.completed = run.completed
                    end
                    if status == "committed" or status == "skipped" then
                        run.cursor = cursor + 1
                        patch.cursor = run.cursor
                    else

                        run.coordPending = {
                            kind = "inventory",
                            actionId = step.id,
                            deadline = core.getSimulationTime() + 0.5,
                        }
                        patch.coordPending = run.coordPending
                        patch.pendingInventory = run.pendingInventory
                    end
                    SequenceRunStore.update(run.runId, patch)
                    if status ~= "committed" and status ~= "skipped" then return end
                end
            else
                failRun(run, step, "unknown_action")
                return
            end
        end
    end


    runtime.advance = advance
    runtime.applyFailurePolicy = applyFailurePolicy
    runtime.resolveStepTarget = resolveStepTarget
    runtime.resolveCompositeTargets = resolveCompositeTargets
    runtime.requestSeatStage = requestSeatStage
    runtime.requestSeatRelease = requestSeatRelease
    return runtime
end

return M
