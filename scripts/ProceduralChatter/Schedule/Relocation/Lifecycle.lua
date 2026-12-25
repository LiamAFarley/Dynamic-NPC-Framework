


return function(Relocator, C)
    local NPCState = C.NPCState
    local OccupancyTracker = C.OccupancyTracker
    local PCIntentStore = C.PCIntentStore
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local DistanceArrivalGate = C.DistanceArrivalGate
    local AdmissionPacer = C.AdmissionPacer
    local pendingStandDepartures = C.pendingStandDepartures
    local dbg = C.dbg

    local activeOperation = C.activeOperation
    function Relocator.releaseNpc(npcId)
        pendingStandDepartures[npcId] = nil
        RelocatorState.clearNpc(npcId)
        dbg("releaseNpc: cleared all state for npc=%s", tostring(npcId))
    end


    function Relocator.clearAll()
        for id in pairs(pendingStandDepartures) do pendingStandDepartures[id] = nil end
        for reqId in pairs(RelocatorState.pendingNavmeshRequests) do
            RelocatorState.pendingNavmeshRequests[reqId] = nil
        end
        local count = 0
        for npcId, entry in pairs(RelocatorState.graceTable) do
            if entry.dest and entry.dest.destCellName then
                OccupancyTracker.release(entry.dest.destCellName, npcId)
            end
            count = count + 1
        end
        dbg("clearAll: released %d grace entries", count)

        for k in pairs(RelocatorState.graceTable) do
            RelocatorState.graceTable[k] = nil
        end
        for k in pairs(RelocatorState.activeDepartures) do
            RelocatorState.activeDepartures[k] = nil
        end
        for k in pairs(RelocatorState.arrivingNpcs) do
            RelocatorState.arrivingNpcs[k] = nil
        end
        for k in pairs(RelocatorState.activeTransitions) do
            RelocatorState.activeTransitions[k] = nil
        end
        for k in pairs(RelocatorState.activeExteriorTravels) do
            RelocatorState.activeExteriorTravels[k] = nil
        end
        for k in pairs(RelocatorState.pendingExteriorReturns) do
            RelocatorState.pendingExteriorReturns[k] = nil
        end
        for k in pairs(RelocatorState.pendingInstantArrivals) do
            RelocatorState.setPendingInstantArrival(k, nil)
        end
        for npcId in pairs(RelocatorState.pendingAdmissions) do
            Relocator.cancelAdmission(npcId, "clear_all")
        end


        DistanceArrivalGate.clearAll(RelocatorState, "clear_all")
    end


    function Relocator.resetRuntimeState()
        for id in pairs(pendingStandDepartures) do pendingStandDepartures[id] = nil end
        C.resetRuntimeTimers()
        RelocatorState.resetRuntimeState()
        AdmissionPacer.resetRuntimeState()
        DistanceArrivalGate.resetRuntimeState()
    end

    function Relocator.clearArrivalWalkLedger(npcId, createdAt)
        local arrival = RelocatorState.arrivingNpcs[npcId]

        if arrival and arrival.createdAt and createdAt and math.abs(arrival.createdAt - createdAt) < 0.001 then
            RelocatorState.arrivingNpcs[npcId] = nil
        end
    end


    function Relocator.hasCurrentArrivalWalk(npcId, npc)
        local intent = PCIntentStore.getKey(npcId, "pendingArrivalWalk")
        local ArrivalIntent = require('scripts.ProceduralChatter.Shared.ArrivalIntent')
        if ArrivalIntent.isCurrent(intent, npc) then return true end
        if intent then
            PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
            RelocatorState.arrivingNpcs[npcId] = nil
            local npc = ScheduleUtils.findActiveNpcById(npcId)
            if npc then npc:sendEvent("PC_HTNIntentDirty", { key = "pendingArrivalWalk" }) end
            dbg("retired stale arrival walk npc=%s", tostring(npcId))
        end
        return false
    end

    function Relocator.isInTransit(npcId)
        local arrivalOwned = Relocator.hasCurrentArrivalWalk(npcId)
        return arrivalOwned or pendingStandDepartures[npcId] ~= nil or RelocatorState.graceTable[npcId] ~= nil
            or RelocatorState.activeDepartures[npcId] ~= nil
            or RelocatorState.activeTransitions[npcId] ~= nil
            or RelocatorState.arrivingNpcs[npcId] ~= nil
            or RelocatorState.activeExteriorTravels[npcId] ~= nil
            or RelocatorState.pendingInstantArrivals[npcId] ~= nil
            or RelocatorState.pendingExteriorReturns[npcId] ~= nil
            or RelocatorState.pendingAdmissions[npcId] ~= nil
            or RelocatorState.distanceArrivalGates[npcId] ~= nil
    end




    function Relocator.clearStaleTransit(npcId, reason)
        if not npcId then return end
        if C.Block.isBlocked(npcId) then
            dbg("clearStaleTransit SKIP external-control-suspended npc=%s reason=%s",
                tostring(npcId), tostring(reason))
            return
        end
        Relocator.cancelAdmission(npcId, reason or "stale_transit")
        DistanceArrivalGate.clear(RelocatorState, npcId, nil, reason or "stale_transit")
        Relocator.releaseNpc(npcId)
        require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(npcId)
        local state = NPCState.get(npcId)
        if state == "departing" or state == "transitioning" or state == "arriving"
            or state == "returning" or state == "traveling_to_destination" or state == "traveling_home" then
            NPCState.clear(npcId)
        end
        local actor = ScheduleUtils.findActiveNpcById(npcId)
        if actor then actor:sendEvent("PC_HTNIntentDirty", {}) end

    end

    function Relocator.getTransitReason(npcId)
        if not npcId then return "none" end
        local reasons = {}
        if RelocatorState.graceTable[npcId] ~= nil then reasons[#reasons + 1] = "grace" end
        if RelocatorState.activeDepartures[npcId] ~= nil then reasons[#reasons + 1] = "departing" end
        if RelocatorState.activeTransitions[npcId] ~= nil then reasons[#reasons + 1] = "transition" end
        if RelocatorState.arrivingNpcs[npcId] ~= nil then reasons[#reasons + 1] = "arriving" end
        if RelocatorState.activeExteriorTravels[npcId] ~= nil then reasons[#reasons + 1] = "exterior_travel" end
        if RelocatorState.pendingInstantArrivals[npcId] ~= nil then reasons[#reasons + 1] = "pending_arrival" end
        if RelocatorState.pendingExteriorReturns[npcId] ~= nil then reasons[#reasons + 1] = "pending_ext_return" end
        if RelocatorState.pendingAdmissions[npcId] ~= nil then reasons[#reasons + 1] = "admission_pacing" end
        if RelocatorState.distanceArrivalGates[npcId] ~= nil then reasons[#reasons + 1] = "distance_arrival" end
        if #reasons == 0 then return "none" end
        return table.concat(reasons, ",")
    end

    function Relocator.isQueued(npcId)
        return RelocatorState.graceTable[npcId] ~= nil
    end


    function Relocator.isWaiting(npcId)
        return RelocatorState.graceTable[npcId] ~= nil and RelocatorState.pendingInstantArrivals[npcId] == nil
            and RelocatorState.pendingAdmissions[npcId] == nil and not Relocator.isDeparting(npcId)
            and not Relocator.isFinishingArrival(npcId)
    end

    function Relocator.isDeparting(npcId)
        return RelocatorState.activeDepartures[npcId] ~= nil or RelocatorState.activeTransitions[npcId] ~= nil
    end

    function Relocator.isInTransitToCell(npcId, cellIdentity)
        if not npcId or not cellIdentity or cellIdentity == "" then return false end
        if ScheduleUtils.sameCellIdentity(Relocator.getDirectTeleportDestination(npcId), cellIdentity) then
            return true
        end
        local stand = pendingStandDepartures[npcId]
        if stand and ScheduleUtils.sameCellIdentity(stand.destination, cellIdentity) then return true end
        local queued = RelocatorState.graceTable[npcId]
        if queued and queued.dest
            and ScheduleUtils.sameCellIdentity(queued.dest.destCellName, cellIdentity) then
            return true
        end
        local dep = RelocatorState.activeDepartures[npcId]
        if dep and dep.mode == "dispatch" and dep.dest
            and ScheduleUtils.sameCellIdentity(dep.dest.destCellName, cellIdentity) then
            return true
        end
        local trans = RelocatorState.activeTransitions[npcId]
        if trans and trans.dest
            and ScheduleUtils.sameCellIdentity(trans.dest.destCellName, cellIdentity) then
            return true
        end
        local extTravel = RelocatorState.activeExteriorTravels[npcId]
        if extTravel and extTravel.targetCell
            and ScheduleUtils.sameCellIdentity(extTravel.targetCell, cellIdentity) then
            return true
        end
        local pending = RelocatorState.pendingInstantArrivals[npcId]
        if pending and pending.dest
            and ScheduleUtils.sameCellIdentity(pending.dest.destCellName, cellIdentity) then
            return true
        end
        local admission = RelocatorState.pendingAdmissions[npcId]
        if admission and ScheduleUtils.sameCellIdentity(admission.destinationIdentity, cellIdentity) then
            return true
        end
        local gate = RelocatorState.distanceArrivalGates[npcId]
        if gate and ScheduleUtils.sameCellIdentity(gate.destinationIdentity, cellIdentity) then
            return true
        end
        return false
    end




    function Relocator.hasCorrelatedInboundOperation(npcId, cellIdentity)
        if not npcId or not cellIdentity then return false end
        if ScheduleUtils.sameCellIdentity(Relocator.getDirectTeleportDestination(npcId), cellIdentity) then
            return true
        end
        local activeKind, _, activeDest = activeOperation(npcId)
        if activeKind then
            return activeDest ~= nil and ScheduleUtils.sameCellIdentity(activeDest, cellIdentity)
        end
        local queued = RelocatorState.graceTable[npcId]
        if queued and queued.dest
            and ScheduleUtils.sameCellIdentity(queued.dest.destCellName, cellIdentity) then
            return true
        end
        local dep = RelocatorState.activeDepartures[npcId]
        if dep and dep.mode == "dispatch" and dep.dest
            and ScheduleUtils.sameCellIdentity(dep.dest.destCellName, cellIdentity) then
            return true
        end
        local trans = RelocatorState.activeTransitions[npcId]
        if trans and trans.dest
            and ScheduleUtils.sameCellIdentity(trans.dest.destCellName, cellIdentity) then
            return true
        end
        local travel = RelocatorState.activeExteriorTravels[npcId]
        if travel and travel.targetCell
            and ScheduleUtils.sameCellIdentity(travel.targetCell, cellIdentity) then
            return true
        end
        local pending = RelocatorState.pendingInstantArrivals[npcId]
        if pending and pending.dest
            and ScheduleUtils.sameCellIdentity(pending.dest.destCellName, cellIdentity) then
            return true
        end
        return false
    end

    function Relocator.isArrivalDelayed(npcId)
        return RelocatorState.pendingAdmissions[npcId] ~= nil
            or RelocatorState.distanceArrivalGates[npcId] ~= nil
    end

    function Relocator.isAdmissionPending(npcId)
        return RelocatorState.pendingAdmissions[npcId] ~= nil
    end

    function Relocator.isAdmissionForBlock(npcId, blockToken)
        local entry = RelocatorState.pendingAdmissions[npcId]
        return entry ~= nil and tostring(entry.blockToken or '') == tostring(blockToken or '')
    end

    function Relocator.isAdmissionForceInstant(npcId)
        local entry = RelocatorState.pendingAdmissions[npcId]
        return entry ~= nil and entry.forceInstant == true
    end

    function Relocator.isDistanceArrivalGated(npcId)
        return RelocatorState.distanceArrivalGates[npcId] ~= nil
    end

    function Relocator.clearDistanceArrivalGate(npcId, reason)
        if not npcId then return end
        DistanceArrivalGate.clear(RelocatorState, npcId, nil, reason or "clear")
    end

    function Relocator.hasPendingArrivalWalk(npcId)
        return Relocator.hasCurrentArrivalWalk(npcId)
    end

    function Relocator.isFinishingArrival(npcId)
        local current = Relocator.hasCurrentArrivalWalk(npcId)
        return current or RelocatorState.arrivingNpcs[npcId] ~= nil
            or Relocator.getDirectTeleportDestination(npcId) ~= nil
    end




    function Relocator.clearActiveDeparture(npcId, operationId)
        if not npcId then return end
        local dep = RelocatorState.activeDepartures[npcId]
        if dep and (operationId == nil or dep.operationId == operationId) then
            RelocatorState.activeDepartures[npcId] = nil
        end
    end

    function Relocator.clearActiveTransition(npcId, operationId)
        if not npcId then return end
        local trans = RelocatorState.activeTransitions[npcId]
        if trans and (operationId == nil or trans.operationId == operationId) then
            RelocatorState.activeTransitions[npcId] = nil
        end
    end
end
