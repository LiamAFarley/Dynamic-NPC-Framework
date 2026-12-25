


return function(Relocator, C)
    local world = C.world
    local util = C.util
    local Config = C.Config
    local NPCState = C.NPCState
    local OccupancyTracker = C.OccupancyTracker
    local PCIntentStore = C.PCIntentStore
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local TimeService = C.TimeService
    local Materializer = C.Materializer
    local SmoothDeparture = C.SmoothDeparture
    local SmoothArrival = C.SmoothArrival
    local AdmissionPacer = C.AdmissionPacer
    local DistanceArrivalGate = C.DistanceArrivalGate
    local ArrivalDiagnostics = C.ArrivalDiagnostics
    local pendingStandDepartures = C.pendingStandDepartures
    local dbg = C.dbg
    local warn = C.warn
    local core = require('openmw.core')

    local activeOperation = C.activeOperation
    local function hasAnyEntries(t)
        return next(t) ~= nil
    end

    local function abandonOperation(npcId, reason)
        Relocator.releaseNpc(npcId)
        require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(npcId)
        local Scheduler = ScheduleUtils.getScheduler()
        Scheduler.clearAssignment(npcId, reason)
        local actor = ScheduleUtils.findActiveNpcById(npcId)
        if actor then actor:sendEvent("PC_HTNIntentDirty", {}) end
        warn("relocation terminated npc=%s reason=%s", tostring(npcId), tostring(reason))
        Relocator.tripLost(npcId, reason)
    end

    local function retryWatchdog(npcId, row, reason)
        row.watchdogRetries = (row.watchdogRetries or 0) + 1
        if row.watchdogRetries >= 3 then
            abandonOperation(npcId, reason)
            return false
        end
        return true
    end





    local graceExpiryScanAccum = 0
    local GRACE_EXPIRY_SCAN_INTERVAL = 5.0
    local deferredSweepAccum = 0
    local transitionCheckAccum = 0
    local TRANSITION_CHECK_INTERVAL = 0.25
    C.resetRuntimeTimers = function()
        graceExpiryScanAccum, deferredSweepAccum, transitionCheckAccum = 0, 0, 0
    end

    local function scanGraceExpiry(dt)
        graceExpiryScanAccum = graceExpiryScanAccum + dt
        if graceExpiryScanAccum < GRACE_EXPIRY_SCAN_INTERVAL then return end
        graceExpiryScanAccum = 0
        local now = RelocatorState.gameHoursNow()
        local expired = {}
        local ended = {}
        for npcId, record in pairs(RelocatorState.scheduleGraceTimers) do

            if type(record) == "table" and record.blockEnd and now >= record.blockEnd then
                ended[#ended + 1] = npcId
                if not record._expirySignaled then expired[#expired + 1] = npcId end
            elseif type(record) == "table" and record.graceEnd and now >= record.graceEnd
                and not record._expirySignaled then
                record._expirySignaled = true
                expired[#expired + 1] = npcId
                dbg("grace timer EXPIRED npc=%s dest='%s' (game hour %.2f >= %.2f)",
                    tostring(npcId), tostring(record.destination), now, record.graceEnd)
            end
        end
        for _, npcId in ipairs(ended) do
            RelocatorState.clearScheduleGrace(npcId, "block_ended")
        end
        if #expired == 0 then return end

        local module = require("scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule")
        local timeService = require("scripts.ProceduralChatter.Shared.TimeService")
        local Utils = require("scripts.ProceduralChatter.Shared.Utils")
        local actors = {}
        for _, npcId in ipairs(expired) do
            local actor = Utils.resolveActorHandle(nil, npcId)
            if actor then actors[#actors + 1] = actor end
        end
        local player = world.players[1]
        if player and player.cell then
            module.reconcileNpcs(player.cell, timeService.getDayIndex(), timeService.getHour(), actors)
        end
    end

    local function finalizePendingInstantArrival(npcId, actor, pending, deferTerminal)
        local arrivalId = ArrivalDiagnostics.ensureTrace(pending, npcId,
            pending and pending._pcRecordId or nil,
            pending and pending._pcOperationId or (pending and pending.operationId),
            pending and pending.dest and pending.dest.destCellName or nil,
            pending and pending._pcAdmissionMode or nil,
            pending and pending._pcArrivalId == nil)
        local finalizeStart = ArrivalDiagnostics.start()
        if not ScheduleUtils.finalizeInstantArrival(npcId, actor, pending) then
            return false
        end



        if RelocatorState.pendingInstantArrivals[npcId] ~= pending then
            dbg("deferred instant arrival preserved replacement npc=%s", tostring(npcId))
            return true
        end

        RelocatorState.setPendingInstantArrival(npcId, nil)





        local destination = pending.dest
            and ScheduleUtils.canonicalIdentityString(pending.dest.destCellName)
        local queued = RelocatorState.graceTable[npcId]
        local sameOperation = not pending.operationId or not (queued and queued.operationId)
            or pending.operationId == queued.operationId
        if destination and queued and queued.dest
            and sameOperation
            and ScheduleUtils.sameCellIdentity(queued.dest.destCellName, destination) then
            RelocatorState.graceTable[npcId] = nil
            dbg("deferred instant arrival consumed queued handoff npc=%s dest='%s'",
                tostring(npcId), tostring(destination))
        end

        RelocatorState.clearScheduleGraceFor(npcId, destination, "deferred_instant_arrival")
        local outcome = pending.dest and pending.dest.finalPos and "deferred" or "success"
        ArrivalDiagnostics.emit(finalizeStart, "materialize_handoff", outcome,
            npcId, pending._pcRecordId, pending._pcOperationId or pending.operationId,
            arrivalId, destination, pending._pcAdmissionMode)
        if outcome ~= "deferred" then
            if deferTerminal then
                ArrivalDiagnostics.deferFinalize(finalizeStart, npcId, "success")
            else
                ArrivalDiagnostics.finalize(finalizeStart, npcId, "success")
            end
        end
        return true
    end

    function Relocator.onUpdate(dt)
        for npcId, pending in pairs(pendingStandDepartures) do
            if NPCState.isHostile(npcId) or not Config.SCHEDULE_MOVEMENT_ENABLED then
                pendingStandDepartures[npcId] = nil
                dbg("stand departure dropped npc=%s (hostile or movement disabled)", tostring(npcId))
            elseif pending.reported then
                local npc = ScheduleUtils.findNpcById(npcId)
                local failure = pending.failure
                if not failure and core.getSimulationTime() >= pending.settleBy then failure = 'settle_timeout' end
                if failure or not ScheduleUtils.isValidNpc(npc) then
                    pendingStandDepartures[npcId] = nil
                    warn("smooth departure stand placement unresolved npc=%s (%s); retaining assignment for reconcile",
                        tostring(npcId), tostring(failure or "actor_gone"))
                elseif not C.Block.isBlocked(npcId)
                    and require('scripts.ProceduralChatter.Managers.SittingGlobal').isDepartureReady(npcId) then
                    pendingStandDepartures[npcId] = nil
                    Relocator[pending.method](npc, unpack(pending.args, 1, pending.args.n))
                end
            end
        end
        deferredSweepAccum = deferredSweepAccum + dt
        local sweepDeferred = deferredSweepAccum >= 1
        if sweepDeferred then deferredSweepAccum = 0 end
        if sweepDeferred then
            local now = ScheduleUtils.nowSeconds()
            ScheduleUtils.getScheduler().expireDirectArrivals()
            require('scripts.ProceduralChatter.Schedule.PostArrivalCoordinator').expirePendingArrivalSamples(now)
            for requestId, request in pairs(RelocatorState.pendingNavmeshRequests) do
                if not C.Block.isBlocked(request.npcId)
                    and now - (request.createdAt or now) >= RelocatorState.PENDING_HANDOFF_TIMEOUT then
                    RelocatorState.pendingNavmeshRequests[requestId] = nil
                    if RelocatorState.graceTable[request.npcId] == request.entry
                        and request.entry._navmeshRequestId == requestId then
                        abandonOperation(request.npcId, "navmesh_response_timeout")
                    end
                end
            end
        end
        if not hasAnyEntries(RelocatorState.graceTable)
            and not hasAnyEntries(RelocatorState.activeDepartures)
            and not hasAnyEntries(RelocatorState.activeTransitions)
            and not hasAnyEntries(RelocatorState.arrivingNpcs)
            and not hasAnyEntries(RelocatorState.activeExteriorTravels)
            and not hasAnyEntries(RelocatorState.pendingExteriorReturns)
            and not hasAnyEntries(RelocatorState.pendingInstantArrivals)
            and not hasAnyEntries(RelocatorState.pendingAdmissions)
            and not hasAnyEntries(RelocatorState.distanceArrivalGates)
            and not hasAnyEntries(RelocatorState.scheduleGraceTimers)
            and not hasAnyEntries(RelocatorState.lostTrips) then
            return
        end

        scanGraceExpiry(dt)

        DistanceArrivalGate.update(RelocatorState, function(gate)
            return Relocator.executeDistanceArrivalGate(gate)
        end)
        AdmissionPacer.update(RelocatorState, function(entry)
            return Relocator.executeAdmission(entry)
        end)

        for npcId, entry in pairs(RelocatorState.graceTable) do
            if not ScheduleUtils.isValidNpc(entry.npc) then
                local refreshed = ScheduleUtils.findNpcById(npcId)
                if refreshed then
                    entry.npc = refreshed
                    dbg("onUpdate: refreshed stale handle npc=%s", tostring(npcId))
                else
                    dbg("onUpdate: handle stale but keeping queued npc=%s", tostring(npcId))
                end
            end
        end

        local now = ScheduleUtils.nowSeconds()
        local transitionCheck = transitionCheckAccum + dt >= TRANSITION_CHECK_INTERVAL
        transitionCheckAccum = transitionCheck and 0 or (transitionCheckAccum + dt)

        for npcId, dep in pairs(RelocatorState.activeDepartures) do


            if not C.Block.isBlocked(npcId) then
                local watchdogAt = tonumber(dep.watchdogAt)
                if transitionCheck and not RelocatorState.distanceArrivalGates[npcId] then
                    if ScheduleUtils.findActiveNpcById(npcId) then
                        Relocator.seen(dep)
                    elseif watchdogAt and Relocator.departedUnseen(npcId, dep, now) then
                        watchdogAt = math.min(watchdogAt, now)
                    end
                end
                if not watchdogAt then


                    local createdAt = tonumber(dep.createdAt) or now
                    dep.createdAt = createdAt
                    dep.deadlineAt = tonumber(dep.deadlineAt)
                        or (createdAt + (tonumber(dep.timeout) or RelocatorState.DEPARTURE_TIMEOUT))
                    dep.watchdogAt = dep.deadlineAt + RelocatorState.OPERATION_WATCHDOG_BUFFER
                elseif now >= watchdogAt then
                    if NPCState.isHostile(npcId) then

                        RelocatorState.activeDepartures[npcId] = nil
                        dbg("departure watchdog drop (hostile) npc=%s", tostring(npcId))
                    else
                        local state = NPCState.get(npcId)
                        if state ~= "departing" then
                            if dep.mode == "dispatch" and dep.dest and dep.dest.destCellName then
                                OccupancyTracker.release(dep.dest.destCellName, npcId)
                            end
                            RelocatorState.activeDepartures[npcId] = nil
                            dbg("departure watchdog drop stale npc=%s state=%s mode=%s",
                                tostring(npcId), tostring(state), tostring(dep.mode))
                        else
                            dbg("departure watchdog npc=%s; forcing door handoff", tostring(npcId))
                            local npc = ScheduleUtils.findNpcById(npcId)
                            if ScheduleUtils.isValidNpc(npc) then
                                dep.npc = npc



                                SmoothDeparture.onDepartureReachedDoor({ npc = npc, _dep = dep,
                                    forced = true, reason = "watchdog",
                                    operationId = dep.operationId })
                            else
                                dbg("departure watchdog npc=%s; stale handle, keeping departure active",
                                    tostring(npcId))
                                if retryWatchdog(npcId, dep, "departure_handle_timeout") then
                                    dep.watchdogAt, dep.outAt = now + 5.0, now + 5.0
                                end
                            end
                        end
                    end
                end
            end
        end







        local gameNow = transitionCheck and RelocatorState.gameHoursNow() or nil
        if transitionCheck then Relocator.retryLostTrips(now) end
        for npcId, trans in pairs(RelocatorState.activeTransitions) do

            if transitionCheck and not C.Block.isBlocked(npcId)
                and not RelocatorState.distanceArrivalGates[npcId] then
                local reason = nil
                local walker = ScheduleUtils.findActiveNpcById(npcId)
                if walker and trans.retryAt
                    and (trans.forceReason == "walk_unloaded" or trans.forceReason == "exit_hold_expired") then

                    trans.retryAt, trans.forceReason, trans.watchdogRetries = nil, nil, nil
                end
                if trans.retryAt then
                    if now >= trans.retryAt then reason = trans.forceReason end
                elseif walker then
                    trans.walkStarted = true
                    Relocator.seen(trans)
                    reason = Relocator.watchWalk(trans, walker, trans.targetPos, now)
                elseif trans.walkStarted then
                    if Relocator.outOfSight(trans, now) then reason = "walk_unloaded" end
                else
                    if gameNow >= trans.holdUntil then reason = "exit_hold_expired" end
                end
                if reason then
                    trans.forceReason = reason



                    local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId,
                        ScheduleUtils.canonicalIdentityString(trans.dest and trans.dest.destCellName))
                    if not mayForce then
                        RelocatorState.activeTransitions[npcId] = nil
                        PCIntentStore.clearKey(npcId, "pendingTransitionWalk")
                        if trans.dest and trans.dest.destCellName then
                            OccupancyTracker.release(trans.dest.destCellName, npcId)
                        end
                        local transState = NPCState.get(npcId)
                        if transState == "departing" or transState == "transitioning" then
                            NPCState.clear(npcId)
                        end
                        dbg("transition STALL (no force) npc=%s reason=%s policy=%s; movement terminated",
                            tostring(npcId), reason, tostring(forceReason))
                        local stallActor = ScheduleUtils.findNpcById(npcId)
                        if ScheduleUtils.isValidNpc(stallActor) then
                            stallActor:sendEvent("PC_HTNIntentDirty", {})
                        end
                        Relocator.tripLost(npcId, "force_forbidden")
                    else
                        if walker then
                            warn("walk in sight ended npc=%s reason=%s dest='%s'", tostring(npcId), reason,
                                tostring(trans.dest.destCellName))
                        end
                        dbg("transition %s npc=%s; door handoff", reason, tostring(npcId))
                        local npc = ScheduleUtils.findNpcById(npcId)
                        if ScheduleUtils.isValidNpc(npc) then
                            trans.npc = npc
                            SmoothArrival.onTransitionComplete({ npc = npc, forced = true,
                                reason = reason, operationId = trans.operationId })
                            if RelocatorState.activeTransitions[npcId] == trans
                                and retryWatchdog(npcId, trans, "transition_handoff_timeout") then
                                trans.retryAt = now + 5.0
                            end
                        else
                            dbg("transition %s npc=%s; stale handle, keeping transition active",
                                reason, tostring(npcId))
                            if retryWatchdog(npcId, trans, "transition_handle_timeout") then
                                trans.retryAt = now + 5.0
                            end
                        end
                    end
                end
            end
        end

        for npcId, arrival in pairs(RelocatorState.arrivingNpcs) do
            if not C.Block.isBlocked(npcId) then
                local createdAt = type(arrival) == "table" and arrival.createdAt or nil
                if not createdAt then
                    RelocatorState.arrivingNpcs[npcId] = {
                        moduleName = type(arrival) == "table" and arrival.moduleName or nil,
                        targetPos = type(arrival) == "table" and arrival.targetPos or nil,
                        yaw = type(arrival) == "table" and arrival.yaw or nil,
                        cellKey = type(arrival) == "table" and arrival.cellKey or nil,
                        createdAt = now,
                        wanderPackage = type(arrival) == "table" and arrival.wanderPackage or nil,
                        static = type(arrival) == "table" and arrival.static or nil,
                    }
                elseif now >= (arrival.watchdogAt or createdAt + RelocatorState.ARRIVAL_TIMEOUT) then
                    local actor = ScheduleUtils.findNpcById(npcId)
                    local targetPos = arrival.targetPos
                    local moduleName = arrival.moduleName
                    if ScheduleUtils.isValidNpc(actor) and targetPos then
                        SmoothArrival.onArrivalFailed({
                            npc = actor,
                            wanderPackage = arrival.wanderPackage,
                            static = arrival.static,
                        })
                        dbg("arrival timeout routed to onArrivalFailed npc=%s", tostring(npcId))
                    else
                        abandonOperation(npcId, "arrival_handle_or_target_missing")
                    end
                end
            end
        end





        for npcId, travel in pairs(RelocatorState.activeExteriorTravels) do
            if transitionCheck and not C.Block.isBlocked(npcId) then
                local walker = ScheduleUtils.findActiveNpcById(npcId)
                local stuck = walker and not travel.retryAt
                    and Relocator.watchWalk(travel, walker, travel.targetPos, now)
                if NPCState.isHostile(npcId) then

                    RelocatorState.activeExteriorTravels[npcId] = nil
                    dbg("exterior travel watchdog drop (hostile) npc=%s", tostring(npcId))
                elseif travel.retryAt and now < travel.retryAt then

                elseif walker and not stuck then
                    Relocator.seen(travel)
                else
                    if stuck or Relocator.outOfSight(travel, now) then
                        if stuck then
                            warn("walk in sight ended npc=%s reason=%s dest='%s'", tostring(npcId), stuck,
                                tostring(travel.targetCell))
                        end
                        local actor = ScheduleUtils.findNpcById(npcId)
                        if not actor then



                            RelocatorState.activeExteriorTravels[npcId] = nil
                            dbg("exterior travel unloaded: invalid handle npc=%s; ledger cleared, intent kept",
                                tostring(npcId))
                        else
                            dbg("exterior travel %s npc=%s; resolved without it", stuck or "walk_unloaded", tostring(npcId))
                            travel.retryAt = now + 5.0
                            Relocator.onExteriorTravelFailed({
                                npc = actor,
                                operationId = travel.operationId,
                                targetCell = travel.targetCell,
                                targetPos = travel.targetPos,
                                targetYaw = travel.targetYaw,
                                wanderPackage = travel.opts and travel.opts.wanderPackage or nil,
                                static = travel.opts and travel.opts.static or nil,
                                forceRequested = true,
                                reason = stuck or "walk_unloaded",
                            })
                        end
                    end
                end
            end
        end

        for npcId, pending in pairs(RelocatorState.pendingExteriorReturns) do
            if not C.Block.isBlocked(npcId) then
                local createdAt = type(pending) == "table" and pending.createdAt or nil
                if not createdAt then
                    RelocatorState.pendingExteriorReturns[npcId] = {
                        createdAt = now,
                        wanderPackage = type(pending) == "table" and pending.wanderPackage or nil,
                        static = type(pending) == "table" and pending.static or nil,
                    }
                elseif now - createdAt >= RelocatorState.PENDING_HANDOFF_TIMEOUT then
                    local actor = ScheduleUtils.findNpcById(npcId)
                    if ScheduleUtils.isValidNpc(actor) then
                        RelocatorState.pendingExteriorReturns[npcId] = nil
                        ScheduleUtils.safeSetEnabled(actor, true)
                        Materializer.finishScheduleArrival(npcId, actor, {
                            startWander = true,
                            wanderPackage = pending.wanderPackage,
                            static = pending.static,
                            _pcDeferDiagnostics = true,
                        })
                        dbg("pending exterior return timeout finalized npc=%s",
                            tostring(npcId))
                    else
                        RelocatorState.pendingExteriorReturns[npcId] = nil
                        NPCState.clear(npcId)
                        dbg("pending exterior return timeout cleared npc=%s", tostring(npcId))
                    end
                end
            end
        end

        for npcId, pending in pairs(RelocatorState.pendingInstantArrivals) do
            if not C.Block.isBlocked(npcId) and sweepDeferred then
                if now - (pending.createdAt or now) >= RelocatorState.ARRIVAL_TIMEOUT then
                    abandonOperation(npcId, "instant_arrival_timeout")
                else
                    finalizePendingInstantArrival(npcId, nil, pending, false)
                end
            end
        end
    end

    function Relocator.onActorActive(actor)
        if not actor then return end
        local npcId = actor.id
        if C.Block.isBlocked(npcId) then
            dbg("onActorActive SKIP external-control-suspended npc=%s", tostring(npcId))
            return
        end

        local transition = RelocatorState.activeTransitions[npcId]
        if transition then






            local isExterior = actor.cell and actor.cell.isExterior
            if not isExterior then
                dbg("onActorActive transition DEFER npc=%s (not exterior); retaining ownership",
                    tostring(npcId))
            else
                transition.npc = actor
                ScheduleUtils.safeSetEnabled(actor, true)
                actor:sendEvent("PC_HTNIntentDirty", { key = "pendingTransitionWalk" })
            end
        end

        Relocator.hasCurrentArrivalWalk(npcId, actor)
        local arrivalIntent = PCIntentStore.getKey(npcId, "pendingArrivalWalk")
        if arrivalIntent and type(arrivalIntent.slotPos) == "table" then
            local recoveredArrivalId = ArrivalDiagnostics.ensureTrace(nil, npcId,
                nil, nil, nil, nil, true)
            if not RelocatorState.arrivingNpcs[npcId] then
                local x = tonumber(arrivalIntent.slotPos.x)
                local y = tonumber(arrivalIntent.slotPos.y)
                local z = tonumber(arrivalIntent.slotPos.z)
                if x and y and z then
                    RelocatorState.arrivingNpcs[npcId] = {
                        moduleName = arrivalIntent.moduleName,
                        targetPos = util.vector3(x, y, z),
                        yaw = arrivalIntent.yaw,
                        cellKey = arrivalIntent.cellKey,
                        createdAt = tonumber(arrivalIntent.createdAt) or ScheduleUtils.nowSeconds(),
                        targetSource = arrivalIntent.source,
                        wanderPackage = arrivalIntent.wanderPackage,
                        static = arrivalIntent.static,
                        _pcArrivalId = recoveredArrivalId,
                    }
                end
            end
            actor:sendEvent("PC_HTNIntentDirty", { key = "pendingArrivalWalk" })
        end

        local Scheduler = ScheduleUtils.getScheduler()
        local assignment = Scheduler.getAssignment(npcId)
        if assignment and assignment.directTeleport and assignment.dest
            and ScheduleUtils.sameCellIdentity(
                assignment.dest.destCellName, ScheduleUtils.cellIdentity(actor.cell)) then
            if not ScheduleUtils.isValidNpc(actor) or NPCState.isHostile(npcId) then
                dbg("onActorActive directTeleport ABORT invalid or hostile npc=%s", tostring(npcId))
                return
            end
            dbg("onActorActive directTeleport ARRIVED npc=%s cell=%s",
                tostring(npcId), tostring(actor.cell and actor.cell.name or ""))
            Scheduler.onArrivedDoor({ npc = actor, moduleName = assignment.moduleName })
            return
        end

        local pendingExteriorReturn = RelocatorState.pendingExteriorReturns[npcId]
        if pendingExteriorReturn then
            RelocatorState.pendingExteriorReturns[npcId] = nil
            ScheduleUtils.safeSetEnabled(actor, true)
            Materializer.finishScheduleArrival(npcId, actor, {
                startWander = true,
                wanderPackage = pendingExteriorReturn.wanderPackage,
                static = pendingExteriorReturn.static,
                _pcDeferDiagnostics = true,
            })
            dbg("onActorActive: finalized exterior return npc=%s", tostring(npcId))
            return
        end

        local instantArrival = RelocatorState.pendingInstantArrivals[npcId]
        if instantArrival then
            finalizePendingInstantArrival(npcId, actor, instantArrival, true)
            return
        end
    end





    function Relocator.redirectToCell(npcId, newDest)
        if not npcId or not newDest or not newDest.destCellName then return false end
        if C.Block.isBlocked(npcId) then
            dbg("redirectToCell SKIP external-control-suspended npc=%s", tostring(npcId))
            return false
        end

        local activeKind, _, activeDest = activeOperation(npcId)
        if activeKind then
            if activeDest and ScheduleUtils.sameCellIdentity(activeDest, newDest.destCellName) then
                Relocator.retainActiveOwner(npcId, activeDest, "redirect_active_owner")
                return true
            end
            dbg("redirectToCell DEFER active owner npc=%s kind=%s", tostring(npcId), tostring(activeKind))
            return false
        end

        local pending = RelocatorState.pendingAdmissions[npcId]
        if pending then
            local oldIdentity = pending.destinationIdentity
            if not ScheduleUtils.sameCellIdentity(oldIdentity, newDest.destCellName) then
                Relocator.cancelAdmission(npcId, "redirect_admission")
                DistanceArrivalGate.clear(RelocatorState, npcId, nil, "redirect_admission")
            else
                pending.destination = newDest
                pending.destinationIdentity = ScheduleUtils.canonicalIdentityString(newDest.destCellName)
                return true
            end
        end

        local entry = RelocatorState.graceTable[npcId]
        if not entry then
            dbg("redirectToCell FAIL no entry npc=%s", tostring(npcId))
            return false
        end

        local oldDestName = entry.dest and entry.dest.destCellName or "nil"
        dbg("redirectToCell npc=%s old='%s' -> new='%s'",
            tostring(npcId), oldDestName, tostring(newDest.destCellName))
        local oldDest = entry.dest or {}
        local sameDest = ScheduleUtils.sameCellIdentity(oldDest.destCellName, newDest.destCellName)

        if not sameDest then
            RelocatorState.cancelPendingNavmeshForNpc(npcId)
        end
        if not sameDest and not oldDest.isReturn and oldDest.destCellName then
            OccupancyTracker.release(oldDest.destCellName, npcId)
        end

        local canInheritRoute = sameDest and newDest.exterior ~= true
        if canInheritRoute and oldDest.doorChainLegs then



            newDest.door = oldDest.door
            newDest.doorInsidePos = oldDest.doorInsidePos
            newDest.doorInsideRot = oldDest.doorInsideRot
            newDest.sourceDoorId = oldDest.sourceDoorId
            newDest.sourceCellKey = oldDest.sourceCellKey
            newDest.destinationCellKey = oldDest.destinationCellKey
            newDest.doorChainLegs = oldDest.doorChainLegs
        end
        if canInheritRoute and not newDest.doorInsidePos and oldDest.doorInsidePos then
            newDest.doorInsidePos = oldDest.doorInsidePos
        end
        if canInheritRoute and not newDest.doorInsideRot and oldDest.doorInsideRot then
            newDest.doorInsideRot = oldDest.doorInsideRot
        end
        if canInheritRoute and not newDest.doorExteriorPos and oldDest.doorExteriorPos then
            newDest.doorExteriorPos = oldDest.doorExteriorPos
        end
        if canInheritRoute and not newDest.exteriorCellName and oldDest.exteriorCellName then
            newDest.exteriorCellName = oldDest.exteriorCellName
        end



        local returnFromOldDestination = newDest.isReturn
            and (not newDest.sourceCellName
                or ScheduleUtils.sameCellIdentity(newDest.sourceCellName, oldDest.destCellName))
        if returnFromOldDestination and not newDest.doorExteriorPos then
            if oldDest.isReturn then
                newDest.doorExteriorPos = oldDest.doorExteriorPos
            else
                newDest.doorExteriorPos = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
                    .findStreetLanding(oldDest, oldDest.destCellName)
            end
        end
        if returnFromOldDestination and not newDest.exteriorCellName and oldDest.exteriorCellName then
            newDest.exteriorCellName = oldDest.exteriorCellName
        end

        local slotIndex
        if not newDest.isReturn then
            slotIndex = OccupancyTracker.getReservedSlot(newDest.destCellName, npcId)
            if not slotIndex then
                OccupancyTracker.reserve(newDest.destCellName, npcId)
                slotIndex = OccupancyTracker.getReservedSlot(newDest.destCellName, npcId)
            end
        end
        entry.dest = newDest
        entry.slotIndex = slotIndex

        local playerCell = world.players[1].cell
        if playerCell then
            if ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(playerCell), newDest.destCellName) then
                dbg("redirectToCell player already in '%s', materialising npc=%s",
                    tostring(newDest.destCellName), tostring(npcId))
                Relocator.materialiseSingleNpc(npcId, newDest.destCellName)
            end
        end

        return true
    end


end
