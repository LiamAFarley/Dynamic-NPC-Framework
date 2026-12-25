


return function(Relocator, C)
    local Block = C.Block
    local world = C.world
    local Config = C.Config
    local NPCState = C.NPCState
    local OccupancyTracker = C.OccupancyTracker
    local PCIntentStore = C.PCIntentStore
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
    local SmoothDeparture = C.SmoothDeparture
    local SmoothArrival = C.SmoothArrival
    local AdmissionPacer = C.AdmissionPacer
    local DistanceArrivalGate = C.DistanceArrivalGate
    local ArrivalDiagnostics = C.ArrivalDiagnostics
    local pendingStandDepartures = C.pendingStandDepartures
    local dbg = C.dbg

    local function releaseAdmissionOwnership(entry, reason)
        if not entry then return end
        if entry.admissionKind == "interior" and entry.destinationIdentity then
            OccupancyTracker.release(entry.destinationIdentity, entry.npcId)
        end
        local Scheduler = ScheduleUtils.getScheduler()
        local assignment = Scheduler.getAssignment(entry.npcId)
        if assignment and assignment.dest
            and ScheduleUtils.sameCellIdentity(assignment.dest.destCellName, entry.destinationIdentity) then
            Scheduler.clearAssignment(entry.npcId, reason or "admission_cancel")
        end
    end

    function Relocator.cancelAdmission(npcId, reason, preserveScheduleAssignment)
        pendingStandDepartures[npcId] = nil
        local entry = AdmissionPacer.cancel(RelocatorState, npcId, reason)
        if entry and not preserveScheduleAssignment then releaseAdmissionOwnership(entry, reason) end
        return entry ~= nil
    end

    local function clearIntentForOperation(npcId, key, operationId)
        local current = PCIntentStore.getKey(npcId, key)
        if current and (operationId == nil or current.operationId == operationId) then
            PCIntentStore.clearKey(npcId, key)
        end
    end

    local function activeOperation(npcId)
        local dep = RelocatorState.activeDepartures[npcId]
        local departureIntent = PCIntentStore.getKey(npcId, "scheduleDeparture")
        if dep and (dep.operationId == nil
            or (departureIntent and departureIntent.operationId == dep.operationId)) then
            local raw = dep.mode == "dispatch" and dep.dest and dep.dest.destCellName or dep.cellName
            return "departure", dep, ScheduleUtils.canonicalIdentityString(raw)
        end
        local trans = RelocatorState.activeTransitions[npcId]
        local transitionIntent = PCIntentStore.getKey(npcId, "pendingTransitionWalk")
        if trans and (trans.operationId == nil
            or (transitionIntent and transitionIntent.operationId == trans.operationId)) then
            return "transition", trans,
                ScheduleUtils.canonicalIdentityString(trans.dest and trans.dest.destCellName)
        end
        local travel = RelocatorState.activeExteriorTravels[npcId]
        local travelIntent = PCIntentStore.getKey(npcId, "pendingExteriorTravel")
        if travel and (travel.operationId == nil
            or (travelIntent and travelIntent.operationId == travel.operationId)) then
            return "exterior_travel", travel, ScheduleUtils.canonicalIdentityString(travel.targetCell)
        end
        return nil, nil, nil
    end

    local function releaseQueuedOwner(npcId, reason)
        local cancelStart = ArrivalDiagnostics.start()
        local hadQueuedOwner = RelocatorState.graceTable[npcId] ~= nil
            or RelocatorState.pendingInstantArrivals[npcId] ~= nil
            or RelocatorState.pendingExteriorReturns[npcId] ~= nil
            or RelocatorState.arrivingNpcs[npcId] ~= nil
            or RelocatorState.pendingAdmissions[npcId] ~= nil
        local entry = RelocatorState.graceTable[npcId]
        if entry then
            if entry.dest and entry.dest.destCellName and not entry.dest.isReturn then
                OccupancyTracker.release(entry.dest.destCellName, npcId)
            end
            RelocatorState.graceTable[npcId] = nil
            dbg("retire queued owner npc=%s reason=%s", tostring(npcId), tostring(reason))
        end
        RelocatorState.setPendingInstantArrival(npcId, nil)
        RelocatorState.pendingExteriorReturns[npcId] = nil
        if RelocatorState.arrivingNpcs[npcId] then
            RelocatorState.arrivingNpcs[npcId] = nil
            PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
        end
        if RelocatorState.pendingAdmissions[npcId] then
            Relocator.cancelAdmission(npcId, reason or "owner_replaced", true)
        end
        DistanceArrivalGate.clear(RelocatorState, npcId, nil, reason or "owner_replaced")
        RelocatorState.cancelPendingNavmeshForNpc(npcId)
        if hadQueuedOwner then
            ArrivalDiagnostics.cancel(cancelStart, npcId, "cancelled")
        end
    end




    function Relocator.retireSupersededOwners(npcId, destinationIdentity, reason)
        if not npcId then return end
        pendingStandDepartures[npcId] = nil
        releaseQueuedOwner(npcId, reason or "owner_replaced")

        local departure = RelocatorState.activeDepartures[npcId]
        if departure then
            if departure.mode == "dispatch" and departure.dest and departure.dest.destCellName then
                OccupancyTracker.release(departure.dest.destCellName, npcId)
            end
            RelocatorState.activeDepartures[npcId] = nil
            clearIntentForOperation(npcId, "scheduleDeparture", departure.operationId)
        end
        local transition = RelocatorState.activeTransitions[npcId]
        if transition then
            if transition.dest and transition.dest.destCellName then
                OccupancyTracker.release(transition.dest.destCellName, npcId)
            end
            RelocatorState.activeTransitions[npcId] = nil
            clearIntentForOperation(npcId, "pendingTransitionWalk", transition.operationId)
        end
        local exteriorTravel = RelocatorState.activeExteriorTravels[npcId]
        if exteriorTravel then
            RelocatorState.activeExteriorTravels[npcId] = nil
            clearIntentForOperation(npcId, "pendingExteriorTravel", exteriorTravel.operationId)
        end
        dbg("retired superseded owner npc=%s newDest=%s reason=%s",
            tostring(npcId), tostring(destinationIdentity), tostring(reason))
    end

    function Relocator.getActiveOperationDestination(npcId)
        if pendingStandDepartures[npcId] then return pendingStandDepartures[npcId].destination end
        local _, _, destination = activeOperation(npcId)
        return destination
    end




    function Relocator.getDirectTeleportDestination(npcId)
        local Scheduler = ScheduleUtils.getScheduler()
        local assignment = Scheduler.getAssignment(npcId)
        if assignment and assignment.directTeleport and assignment.dest then
            return assignment.dest.destCellName
        end
        return nil
    end



    function Relocator.retainActiveOwner(npcId, destinationIdentity, reason)
        local kind, _, activeDest = activeOperation(npcId)
        if not kind or not activeDest or not destinationIdentity
            or not ScheduleUtils.sameCellIdentity(activeDest, destinationIdentity) then
            return false
        end
        local otherDeparture = kind ~= "departure" and RelocatorState.activeDepartures[npcId]
        if otherDeparture then
            if otherDeparture.mode == "dispatch" and otherDeparture.dest
                and otherDeparture.dest.destCellName then
                OccupancyTracker.release(otherDeparture.dest.destCellName, npcId)
            end
            RelocatorState.activeDepartures[npcId] = nil
            clearIntentForOperation(npcId, "scheduleDeparture", otherDeparture.operationId)
        end
        local otherTransition = kind ~= "transition" and RelocatorState.activeTransitions[npcId]
        if otherTransition then
            if otherTransition.dest and otherTransition.dest.destCellName then
                OccupancyTracker.release(otherTransition.dest.destCellName, npcId)
            end
            RelocatorState.activeTransitions[npcId] = nil
            clearIntentForOperation(npcId, "pendingTransitionWalk", otherTransition.operationId)
        end
        local otherTravel = kind ~= "exterior_travel" and RelocatorState.activeExteriorTravels[npcId]
        if otherTravel then
            RelocatorState.activeExteriorTravels[npcId] = nil
            clearIntentForOperation(npcId, "pendingExteriorTravel", otherTravel.operationId)
        end
        releaseQueuedOwner(npcId, reason or "active_owner")
        return true
    end




    function Relocator.requestAdmission(npc, dest, moduleName, opts)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        opts = opts or {}
        if not npc or not dest or not npc.id then return false end
        local npcId = npc.id
        local destinationIdentity = ScheduleUtils.canonicalIdentityString(dest.destCellName)
        if not destinationIdentity then return false end

        local activeKind, _, activeDest = activeOperation(npcId)
        if activeKind and activeDest and ScheduleUtils.sameCellIdentity(activeDest, destinationIdentity) then
            Relocator.retainActiveOwner(npcId, destinationIdentity, "active_movement_authoritative")





            local liveOp = RelocatorState.activeDepartures[npcId]
                or RelocatorState.activeTransitions[npcId]
            if liveOp then
                liveOp._pcAdmissionMode = opts.admissionMode
                liveOp._pcRecordId = opts.recordId
            end
            if activeKind == "exterior_travel" then return true end
            return DistanceArrivalGate.create(RelocatorState, npcId, destinationIdentity,
                activeKind == "transition" and "transition" or "departure")
        elseif activeKind then
            Relocator.retireSupersededOwners(npcId, destinationIdentity, "admission_replaced_active")
        end

        local queued = RelocatorState.graceTable[npcId]
        if queued and queued.dest
            and ScheduleUtils.sameCellIdentity(queued.dest.destCellName, destinationIdentity) then
            if ScheduleUtils.playerIsInCell(destinationIdentity) then
                Relocator.materialiseSingleNpc(npcId, destinationIdentity)
            end
            return true
        end
        if queued or RelocatorState.pendingInstantArrivals[npcId]
            or RelocatorState.pendingExteriorReturns[npcId]
            or RelocatorState.arrivingNpcs[npcId] then
            releaseQueuedOwner(npcId, "admission_replaced_queued")
        end

        local sourceIdentity = ScheduleUtils.cellIdentity(npc.cell)
        local entry = {
            npcId = npcId,
            destination = dest,
            destinationIdentity = destinationIdentity,
            sourceIdentity = sourceIdentity,
            moduleName = moduleName or "JSONSchedule",
            slotIndex = opts.slotIndex,
            blockToken = opts.blockToken,
            recordId = opts.recordId,
            operationId = opts.operationId,
            dayIndex = opts.dayIndex,
            timeBlock = opts.timeBlock,
            admissionKind = opts.admissionKind or "interior",
            channelKey = opts.channelKey or ("interior:" .. destinationIdentity),
            forceInstant = opts.forceInstant == true,
            admissionMode = opts.admissionMode or (opts.forceInstant and "forced" or "natural_boundary"),
            targetCell = opts.targetCell,
            targetType = opts.targetType,
            targetPos = opts.targetPos,
            targetRot = opts.targetRot,
            originCell = opts.originCell,
            returnOptions = opts.returnOptions,
            graceDestinationIdentity = opts.graceDestinationIdentity,
            endpointProjection = opts.endpointProjection == true,
            allowInstant = opts.allowInstant,
            endpointReturnDest = opts.endpointReturnDest,
        }
        local existing = RelocatorState.pendingAdmissions[npcId]
        if existing and (existing.destinationIdentity ~= destinationIdentity
            or tostring(existing.blockToken or "") ~= tostring(entry.blockToken or "")) then
            Relocator.cancelAdmission(npcId, "admission_replaced")
        elseif existing and entry.forceInstant then
            AdmissionPacer.cancel(RelocatorState, npcId, "wait_reconcile")
        end
        local status = AdmissionPacer.request(RelocatorState, entry)
        if status == "immediate" then
            if RelocatorState.pendingAdmissions[npcId] then
                AdmissionPacer.cancel(RelocatorState, npcId, "pacing_disabled_or_forced")
            end
            local arrivalId = ArrivalDiagnostics.ensureTrace(entry, npcId, entry.recordId,
                entry.operationId, entry.destinationIdentity, entry.admissionMode)
            local dueStart = ArrivalDiagnostics.start()
            local result = Relocator.executeAdmission(entry)
            if result == "retry" then
                entry.readyAt = ScheduleUtils.nowSeconds() + 1.0
                RelocatorState.pendingAdmissions[npcId] = entry
            end
            ArrivalDiagnostics.emit(dueStart, "admission_due",
                result == "retry" and "retry"
                    or (result == "cancel" and "cancelled" or "executed"),
                npcId, entry.recordId, entry.operationId, arrivalId,
                entry.destinationIdentity, entry.admissionMode)
            return result ~= "cancel"
        end
        return status == "queued" or status == "retained"
    end

    function Relocator.executeAdmission(entry)
        if not entry or not entry.npcId then return "cancel" end
        local npcId = entry.npcId
        entry.attempts = (entry.attempts or 0) + 1
        if entry.attempts > 10 then
            releaseAdmissionOwnership(entry, "admission_retry_exhausted")
            return "cancel"
        end
        if Block.isBlocked(npcId) or not Config.SCHEDULE_MOVEMENT_ENABLED or NPCState.isHostile(npcId)
            or C.Block.isBlocked(npcId) then
            releaseAdmissionOwnership(entry, "admission_preempted")
            return "cancel"
        end
        if not Observation.isCellLoaded(entry.destinationIdentity) then
            return "retry"
        end




        local arrivalId = ArrivalDiagnostics.ensureTrace(entry, npcId, entry.recordId,
            entry.operationId, entry.destinationIdentity, entry.admissionMode)
        local resolveStart = ArrivalDiagnostics.start()
        local npc = ScheduleUtils.findNpcByFormId(npcId)
        local npcValid = ScheduleUtils.isValidNpc(npc)
        local resolveOutcome = npcValid and "formid_hit" or "world_fallback"
        if not npcValid then


            npc = ScheduleUtils.findNpcById(npcId)
            npcValid = ScheduleUtils.isValidNpc(npc)
            resolveOutcome = npcValid and "world_fallback" or "retry"
        end
        ArrivalDiagnostics.emit(resolveStart, "admission_actor_resolve",
            resolveOutcome, npcId, entry.recordId,
            entry.operationId, arrivalId, entry.destinationIdentity, entry.admissionMode)
        if not npcValid then return "retry" end

        if entry.admissionKind == "exterior_return" then
            local placed = nil
            if entry.endpointReturnDest and entry.endpointProjection then
                placed = Relocator.queueEndpointReturn(npc, entry.endpointReturnDest, entry.moduleName)
            else
                if entry.allowInstant == false then
                    return "cancel"
                end
                local returnOptions = entry.returnOptions or {}
                returnOptions.allowInstant = entry.allowInstant
                placed = Relocator.dispatchInstantExterior(npc, entry.originCell or entry.destinationIdentity,
                    entry.targetPos, entry.targetRot, returnOptions, entry.moduleName)
            end
            if placed == false then return "retry" end
            RelocatorState.clearScheduleGraceFor(npcId,
                entry.graceDestinationIdentity or entry.destinationIdentity, "paced_exterior_admit")
            return "executed"
        end

        local Scheduler = ScheduleUtils.getScheduler()
        local assignment = Scheduler.getAssignment(npcId)
        if not assignment or not assignment.dest then
            releaseAdmissionOwnership(entry, "admission_assignment_missing")
            return "cancel"
        end
        if not ScheduleUtils.sameCellIdentity(assignment.dest.destCellName, entry.destinationIdentity) then
            releaseAdmissionOwnership(entry, "admission_assignment_changed")
            return "cancel"
        end
        local dest = entry.destination
        local mayForce, forceReason
        if entry.forceInstant and entry.allowInstant ~= false then
            mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId, entry.destinationIdentity)
        else
            mayForce, forceReason = false, entry.allowInstant == false and "allow_instant_false" or nil
        end
        dbg("executeAdmission npc=%s mode=%s force=%s policy=%s", tostring(npcId),
            tostring(entry.admissionMode), tostring(entry.forceInstant), tostring(forceReason))
        local dispatchOpts = {
            endpointProjection = entry.endpointProjection,
            allowInstant = entry.allowInstant,
            _pcArrivalId = arrivalId,
            _pcArrivalEpoch = entry._pcArrivalEpoch,
            _pcRecordId = entry.recordId,
            _pcOperationId = entry.operationId,
            _pcAdmissionMode = entry.admissionMode,
        }
        if not mayForce then





            local alreadyInDest = ScheduleUtils.sameCellIdentity(
                ScheduleUtils.cellIdentity(npc.cell), dest.destCellName)
            if alreadyInDest or Relocator.isPlayerObservingNpc(npc) then
                local started = Relocator.dispatchSmooth(npc, dest, entry.moduleName, dispatchOpts)
                if started == false then return "retry" end
            else
                Relocator.retireSupersededOwners(npc.id,
                    ScheduleUtils.canonicalIdentityString(dest.destCellName), "smooth_dispatch_start")
                local placed = Relocator.dispatch(npc, dest, entry.moduleName, dispatchOpts)
                if placed == false then return "retry" end
            end
        else
            local placed = Relocator.dispatch(npc, dest, entry.moduleName, dispatchOpts)
            if placed == false and entry.endpointProjection then
                Relocator.dispatchSmooth(npc, dest, entry.moduleName, dispatchOpts)
            end
        end
        return "executed"
    end

    function Relocator.executeDistanceArrivalGate(gate)
        if not gate or not gate.npcId then return false end
        local npcId = gate.npcId
        local live = gate.operationKind == "transition"
            and RelocatorState.activeTransitions[npcId]
            or RelocatorState.activeDepartures[npcId]
        if not live or live.operationId ~= gate.operationId
            or not ScheduleUtils.playerIsInCell(gate.destinationIdentity) then
            return false
        end
        local npc = ScheduleUtils.findNpcById(npcId)
        if not ScheduleUtils.isValidNpc(npc) then return false end
        live.npc = npc
        if gate.operationKind == "transition" then
            SmoothArrival.onTransitionComplete({ npc = npc, forced = true, chainLeg = gate.chainLeg,
                reason = "distance_arrival_estimate", operationId = gate.operationId })
        else
            SmoothDeparture.onDepartureReachedDoor({ npc = npc, _dep = live, forced = true,
                chainLeg = gate.chainLeg, reason = "distance_arrival_estimate", operationId = gate.operationId })
        end
        return true
    end

    function Relocator.ensureDistanceArrivalGate(npcId, cellIdentity)
        local dep = RelocatorState.activeDepartures[npcId]
        if dep and dep.mode == "dispatch" and dep.dest
            and ScheduleUtils.sameCellIdentity(dep.dest.destCellName, cellIdentity) then
            return DistanceArrivalGate.create(RelocatorState, npcId, cellIdentity, "departure")
        end
        local trans = RelocatorState.activeTransitions[npcId]
        if trans and trans.dest and ScheduleUtils.sameCellIdentity(trans.dest.destCellName, cellIdentity) then
            return DistanceArrivalGate.create(RelocatorState, npcId, cellIdentity, "transition")
        end
        return false
    end

    function Relocator.prepareForWaitReconcile(cellIdentity)
        AdmissionPacer.prepareForWait(RelocatorState, Relocator.cancelAdmission)
        DistanceArrivalGate.clearAll(RelocatorState, "wait_reconcile", cellIdentity)


        Relocator.materialiseActiveForCell(cellIdentity, true)


        local travels = {}
        for npcId, travel in pairs(RelocatorState.activeExteriorTravels) do
            if not C.Block.isBlocked(npcId) then travels[npcId] = travel end
        end
        for npcId, travel in pairs(travels) do
            local actor = ScheduleUtils.findNpcById(npcId)
            if actor then
                dbg("prepareForWaitReconcile: resolving exterior travel npc=%s", tostring(npcId))
                Relocator.onExteriorTravelFailed({
                    npc = actor,
                    operationId = travel.operationId,
                    targetCell = travel.targetCell,
                    targetPos = travel.targetPos,
                    targetYaw = travel.targetYaw,
                    wanderPackage = travel.opts and travel.opts.wanderPackage or nil,
                    static = travel.opts and travel.opts.static or nil,
                    forceRequested = true,
                    reason = "wait_handoff",
                })
            end
        end
    end


    C.activeOperation = activeOperation
end
