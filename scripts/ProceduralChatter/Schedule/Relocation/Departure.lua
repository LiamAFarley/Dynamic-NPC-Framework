


return function(Relocator, C)
    local Block = C.Block
    local world = C.world
    local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
    local Config = C.Config
    local NPCState = C.NPCState
    local OccupancyTracker = C.OccupancyTracker
    local PCIntentStore = C.PCIntentStore
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local TimeService = C.TimeService
    local ExteriorReturn = C.ExteriorReturn
    local Materializer = C.Materializer
    local SmoothDeparture = C.SmoothDeparture
    local SmoothArrival = C.SmoothArrival
    local DistanceArrivalGate = C.DistanceArrivalGate
    local dbg = C.dbg
    local skipSdpStatic = C.skipSdpStatic
    local DoorChain  = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain')
    local DoorKeys = require('scripts.ProceduralChatter.Schedule.DoorKeys')
    local EntranceChoice = require('scripts.ProceduralChatter.Schedule.DoorRouter.EntranceChoice')





    local function adoptSelectedEntrance(actor, dest, doorId, approach, floorZ)
        if not (actor and actor.cell and actor.cell.isExterior and dest and doorId) then return nil end
        local types = require('openmw.types')
        local selected = world.getObjectByFormId('FormId:' .. doorId)
        local destination = selected and selected:isValid() and types.Door.objectIsInstance(selected)
            and selected.cell.isExterior and types.Door.isTeleport(selected) and types.Door.destCell(selected)
        if not destination
            or not ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(destination), dest.destCellName) then
            return nil
        end
        DoorKeys.provision(actor, { selected })
        dest.door = selected
        dest.doorExteriorPos = selected.position
        dest.doorInsidePos = types.Door.destPosition(selected)
        dest.doorInsideRot = types.Door.destRotation(selected)
        dest.sourceDoorId = tostring(selected.id)
        dest.sourceCellKey = ScheduleUtils.cellIdentity(selected.cell)
        dest.placementKey, dest.placementSource = nil, nil
        EntranceChoice.record(dest.destCellName, selected, approach, floorZ)
        return selected
    end

    function Relocator.dispatchSmooth(npc, dest, moduleName, dispatchOpts)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return
        end
        if not npc or not dest then
            dbg("dispatchSmooth ABORT nil npc or dest")
            return
        end

        local npcId = npc.id
        if NPCState.isHostile(npcId) then
            dbg("dispatchSmooth SKIP hostile npc=%s", tostring(npcId))
            return
        end
        if C.Block.isBlocked(npcId) then
            dbg("dispatchSmooth SKIP external-control-suspended npc=%s", tostring(npcId))
            return
        end
        if skipSdpStatic(npc) then return end



        Relocator.retireSupersededOwners(npcId,
            ScheduleUtils.canonicalIdentityString(dest.destCellName), "smooth_dispatch_start")
        dbg("dispatchSmooth START npc=%s dest='%s' module=%s",
            tostring(npcId), tostring(dest.destCellName), tostring(moduleName))
        RelocatorState.cancelPendingNavmeshForNpc(npcId)
        ScheduleUtils.clearArrivalHandoffState(RelocatorState, npcId, npc, "dispatchSmooth")

        local alreadyInDest = ScheduleUtils.sameCellIdentity(
            ScheduleUtils.cellIdentity(npc.cell), dest.destCellName)
        if alreadyInDest then
            dbg("dispatchSmooth alreadyInDest npc=%s", tostring(npcId))
            local Scheduler = ScheduleUtils.getScheduler()
            Scheduler.registerAssignment(npcId, moduleName, dest, npc)
            if dest.finalPos and not dest.isReturn then


                ScheduleUtils.deliverPendingArrivalWalk(npcId, npc, dest,
                    dest.finalPos, "schedule_final_pos")
            else
                Scheduler.onArrivedDoor({ npc = npc, moduleName = moduleName })
            end
            return
        end




        local playerObserving = Observation.isObserved(npc)
            or Observation.isObserved(npc, dest.destCellName)
        dbg("dispatchSmooth playerObserving=%s npc=%s", tostring(playerObserving),
            tostring(npcId))

        if not playerObserving then
            dbg("dispatchSmooth fallback to dispatch npc=%s (player not observing)",
                tostring(npcId))
            return Relocator.dispatch(npc, dest, moduleName, dispatchOpts)
        end

        local npcIsInterior = npc.cell ~= nil and not npc.cell.isExterior

        local doorPos = nil
        local exteriorDoorPos = nil
        local exitDoorObj = nil
        local doorSnapshot = nil
        local doorChain = nil
        if npcIsInterior then


            doorChain = DoorChain.chainFor(npc, dest.destCellName)
        end
        if doorChain then
            dest = DoorChain.destForChain(dest, doorChain)
            doorPos = doorChain[1].doorPos
            exitDoorObj = doorChain[1].door
            dbg("dispatchSmooth: interior door chain npc=%s legs=%d", tostring(npcId), #doorChain)
        elseif npcIsInterior then
            local DestRes = nil
            DestRes = require("scripts.ProceduralChatter.Schedule.DestinationResolver")
            if DestRes then
                doorSnapshot = DestRes.buildDoorSnapshot(npc)
                doorPos, exteriorDoorPos, _, exitDoorObj = DestRes.findExitDoor(npc, doorSnapshot)
            end
        elseif dest.doorExteriorPos then
            doorPos = dest.doorExteriorPos
            exitDoorObj = dest.door
        end

        if not doorPos then
            dbg("dispatchSmooth: no door walk target; using instant dispatch")
            return Relocator.dispatch(npc, dest, moduleName, dispatchOpts)
        end

        OccupancyTracker.reserve(dest.destCellName, npcId)
        local slotIndex = OccupancyTracker.getSlot(dest.destCellName, npcId)
        local route = ScheduleUtils.estimateRoute(npc, dest, dest.finalPos or npc.position, {
            doorPos = doorPos,
            exteriorDoorPos = exteriorDoorPos,
        })

        SmoothDeparture.startDispatchSmooth(npc, dest, moduleName, doorPos, exteriorDoorPos, exitDoorObj, slotIndex,
            route.seconds, route.distance, dispatchOpts)
        local dep = doorChain and RelocatorState.activeDepartures[npcId]
        if dep then
            dep.doorChain = doorChain
            DoorChain.startTimer(dep, doorChain, dep.estimatedTravelSeconds, dep.routeStartedAt)
            dep.estimatedTravelSeconds = DoorChain.timerTotal(dep)
        end
    end

    function Relocator.queueReturnSmooth(npc, cellName, pos, rot, opts)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return
        end
        if not npc then
            dbg("queueReturnSmooth: missing npc, aborting")
            return
        end

        local npcId = npc.id
        if NPCState.isHostile(npcId) then
            dbg("queueReturnSmooth SKIP hostile npc=%s", tostring(npcId))
            return
        end
        if C.Block.isBlocked(npcId) then
            dbg("queueReturnSmooth SKIP external-control-suspended npc=%s", tostring(npcId))
            return
        end
        if skipSdpStatic(npc) then return end
        if Relocator.isIndoorHome(npc, cellName) then

            local observed = Observation.isObserved(npc)
            local Helper = require("scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper")
            local dest = Helper.buildInteriorDest(npc, cellName, "Return home")
            if observed and Helper.departureSmoothWindowOpen(string.lower(npc.recordId), TimeService.getDayIndex(),
                    TimeService.getHour(), opts and opts.graceDuration, ScheduleUtils.cellIdentity(npc.cell)) then
                ScheduleUtils.getScheduler().registerAssignment(npcId, "JSONSchedule", dest, npc)
                RelocatorState.ensureScheduleGrace(npcId, ScheduleUtils.canonicalIdentityString(cellName),
                    { allowInstant = not opts or opts.allowInstant ~= false, hourOfDay = TimeService.getHour() })
                return Relocator.dispatchSmooth(npc, dest, "JSONSchedule") ~= false
            end
            return Relocator.queueReturn(npc, cellName, pos, rot, opts)
        end


        dbg("queueReturnSmooth npc=%s cellName='%s' pos=%s",
            tostring(npc.id), tostring(cellName), tostring(pos))
        RelocatorState.cancelPendingNavmeshForNpc(npcId)





        local smoothWindowOpen = true
        do
            local recordId = npc.recordId and string.lower(tostring(npc.recordId)) or nil
            local actorCellId = ScheduleUtils.cellIdentity(npc.cell)
            local ScheduleRelocationHelper = require(
                "scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper")
            local boundaryHour = recordId and recordId ~= ""
                and ScheduleRelocationHelper.departureWindowStartHour(recordId,
                    TimeService.getDayIndex(), TimeService.getHour(), actorCellId) or nil
            if recordId and recordId ~= "" then
                smoothWindowOpen = ScheduleRelocationHelper.departureSmoothWindowOpen(
                    recordId, TimeService.getDayIndex(), TimeService.getHour(),
                    opts and opts.graceDuration, actorCellId)
            end
            dbg("queueReturnSmooth: schedule window %s npc=%s cell=%s hour=%.2f boundary=%s",
                smoothWindowOpen and "OPEN" or "CLOSED", tostring(npcId), tostring(actorCellId),
                TimeService.getHour(), tostring(boundaryHour))
        end

        local npcIsInterior = npc.cell ~= nil and not npc.cell.isExterior
        if not npcIsInterior then
            local extPlayerObserving = Observation.isObserved(npc)
            if extPlayerObserving and smoothWindowOpen
                and ScheduleUtils.sameCellIdentity(cellName, ScheduleUtils.cellIdentity(npc.cell)) then
                dbg("queueReturnSmooth: exterior return walk npc=%s", tostring(npcId))
                ScheduleUtils.clearSittingForRelocation(npc, "smooth_return")
                local returnOpts = {}
                for key, value in pairs(opts or {}) do returnOpts[key] = value end
                returnOpts.cellKey = ScheduleUtils.canonicalIdentityString(cellName)
                returnOpts.yaw = rot and rot:getYaw() or nil
                return ExteriorReturn.requestExteriorNativeWalk(npc, pos, returnOpts)
            end
            Relocator.queueReturn(npc, cellName, pos, rot, opts)
        return false
        end

        local DestRes = nil
        DestRes = require("scripts.ProceduralChatter.Schedule.DestinationResolver")
        local doorPos, exteriorDoorPos, exteriorCellName, exitDoorObj = nil, nil, nil, nil
        local doorSnapshot = nil
        if DestRes then
            doorSnapshot = DestRes.buildDoorSnapshot(npc)
            doorPos, exteriorDoorPos, exteriorCellName, exitDoorObj = DestRes.findExitDoor(npc, doorSnapshot)
        end

        if not doorPos then
            dbg("queueReturnSmooth: no exit door; using instant queueReturn")
            Relocator.queueReturn(npc, cellName, pos, rot, opts)
        return false
        end

        local playerObserving = Observation.isObserved(npc)

        if not playerObserving or not smoothWindowOpen then
            dbg("queueReturnSmooth: playerObserving=%s windowOpen=%s; using instant queueReturn npc=%s",
                tostring(playerObserving), tostring(smoothWindowOpen), tostring(npcId))
            Relocator.queueReturn(npc, cellName, pos, rot, opts)
        return false
        end

        local route = ScheduleUtils.estimateRoute(npc, { isReturn = true }, pos, {
            doorPos = doorPos,
            exteriorDoorPos = exteriorDoorPos,
        })




        local graceDest = ScheduleUtils.canonicalIdentityString(cellName)
        if graceDest then
            RelocatorState.ensureScheduleGrace(npcId, graceDest, {
                allowInstant = not opts or opts.allowInstant ~= false,
                travelDuration = opts and opts.travelDuration or nil,
                hourOfDay = TimeService.getHour(),
            })
        end
        SmoothDeparture.startQueueReturnSmooth(npc, cellName, pos, rot, opts, doorPos, exteriorDoorPos, exteriorCellName,
            exitDoorObj, route.seconds, route.distance)
        return true
    end





    function Relocator.finishScheduleArrival(npcId, npc, opts)
        if C.Block.isBlocked(npcId) then
            dbg("finishScheduleArrival SKIP external-control-suspended npc=%s", tostring(npcId))
            return
        end
        return Materializer.finishScheduleArrival(npcId, npc, opts)
    end

    function Relocator.materialiseSingleNpc(npcId, currentCell)
        if Block.isBlocked(npcId) then return false end
        if C.Block.isBlocked(npcId) then
            dbg("materialiseSingleNpc SKIP external-control-suspended npc=%s",
                tostring(npcId))
            return false
        end
        return Materializer.materialiseSingleNpc(npcId, currentCell)
    end




    function Relocator.onDepartureReachedDoor(ev)
        if ev and ev.npc and C.Block.isBlocked(ev.npc.id) then
            dbg("onDepartureReachedDoor SKIP external-control-suspended npc=%s",
                tostring(ev.npc.id))
            return
        end
        return SmoothDeparture.onDepartureReachedDoor(ev)
    end





    function Relocator.forceCompleteDeparture(npcId, operationId, reason)
        if not npcId or operationId == nil or C.Block.isBlocked(npcId) then
            return false
        end

        local dep = RelocatorState.activeDepartures[npcId]
        if not dep or dep.operationId == nil or dep.operationId ~= operationId then
            dbg("forceCompleteDeparture REJECT ledger mismatch npc=%s op=%s",
                tostring(npcId), tostring(operationId))
            return false
        end

        local intent = PCIntentStore.get(npcId)
        local stored = intent and intent.scheduleDeparture
        if not stored or stored.operationId == nil or stored.operationId ~= operationId then
            dbg("forceCompleteDeparture REJECT intent mismatch npc=%s op=%s",
                tostring(npcId), tostring(operationId))
            return false
        end
        if NPCState.get(npcId) ~= "departing" then
            dbg("forceCompleteDeparture REJECT state npc=%s state=%s",
                tostring(npcId), tostring(NPCState.get(npcId)))
            return false
        end



        local npc = ScheduleUtils.findNpcById(npcId)
        if not ScheduleUtils.isValidNpc(npc) then
            dbg("forceCompleteDeparture DEFER npc=%s op=%s (no valid handle)",
                tostring(npcId), tostring(operationId))
            return false
        end

        dep.npc = npc
        SmoothDeparture.onDepartureReachedDoor({
            npc = npc,
            _dep = dep,
            operationId = operationId,
            forced = true,
            reason = reason or "reconcile_grace_expired",
        })
        return true
    end




    function Relocator.forceCompleteTransition(npcId, operationId, reason)
        if not npcId or operationId == nil or C.Block.isBlocked(npcId) then
            return false
        end

        local trans = RelocatorState.activeTransitions[npcId]
        if not trans or trans.operationId == nil or trans.operationId ~= operationId then
            dbg("forceCompleteTransition REJECT ledger mismatch npc=%s op=%s",
                tostring(npcId), tostring(operationId))
            return false
        end

        local intent = PCIntentStore.get(npcId)
        local stored = intent and intent.pendingTransitionWalk
        if not stored or stored.operationId == nil or stored.operationId ~= operationId then
            dbg("forceCompleteTransition REJECT intent mismatch npc=%s op=%s",
                tostring(npcId), tostring(operationId))
            return false
        end
        local state = NPCState.get(npcId)
        if state ~= "transitioning" and state ~= "departing" then
            dbg("forceCompleteTransition REJECT state npc=%s state=%s",
                tostring(npcId), tostring(state))
            return false
        end

        local npc = ScheduleUtils.findNpcById(npcId)
        if not ScheduleUtils.isValidNpc(npc) then
            dbg("forceCompleteTransition DEFER npc=%s op=%s (no valid handle)",
                tostring(npcId), tostring(operationId))
            return false
        end
        trans.npc = npc
        SmoothArrival.onTransitionComplete({
            npc = npc,
            forced = true,
            reason = reason or "reconcile_grace_expired",
            operationId = operationId,
        })
        return true
    end


    function Relocator.onTransitionRouteMeasured(ev)
        local trans = type(ev) == "table" and ev.npcId and RelocatorState.activeTransitions[ev.npcId]
        if not trans or ev.operationId == nil or trans.operationId ~= ev.operationId then return false end
        if ev.sourceDoorId then
            local stored = PCIntentStore.getKey(ev.npcId, 'pendingTransitionWalk')
            local selected = stored and stored.operationId == trans.operationId
                and adoptSelectedEntrance(ScheduleUtils.findNpcById(ev.npcId), trans.dest, ev.sourceDoorId,
                    ev.entranceApproach, ev.entranceFloorZ)
            if selected then
                trans.targetPos = selected.position
                stored.doorPos = ScheduleUtils.positionToTable(selected.position)
                stored.entranceChosen = true
                stored.entranceApproach, stored.entranceFloorZ = ev.entranceApproach, ev.entranceFloorZ
                PCIntentStore.setSilent(ev.npcId, 'pendingTransitionWalk', stored)
            end
        end
        local distance = tonumber(ev.distance)
        if not (distance and distance > 0 and distance < math.huge) then return false end
        trans.walkDistance = distance
        DoorChain.measureLeg(trans, distance, ScheduleUtils.nowSeconds(), ev.startPos)
        local gate = RelocatorState.distanceArrivalGates[ev.npcId]
        if gate and gate.operationKind == "transition" and gate.operationId == trans.operationId then
            DistanceArrivalGate.create(RelocatorState, ev.npcId, gate.destinationIdentity, "transition")
        end
        return true
    end

    function Relocator.onDepartureRouteMeasured(ev)
        if type(ev) ~= "table" or not ev.npcId or ev.operationId == nil then
            dbg("departure route measurement REJECT missing identity")
            return false
        end
        if C.Block.isBlocked(ev.npcId) then
            dbg("departure route measurement IGNORE external-control-suspended npc=%s",
                tostring(ev.npcId))
            return false
        end

        local distance = tonumber(ev.distance)
        if not distance or distance ~= distance or distance <= 0 or distance >= math.huge then
            dbg("departure route measurement REJECT npc=%s op=%s distance=%s",
                tostring(ev.npcId), tostring(ev.operationId), tostring(ev.distance))
            return false
        end

        local dep = RelocatorState.activeDepartures[ev.npcId]
        if not dep then
            dbg("departure route measurement REJECT no live departure npc=%s op=%s",
                tostring(ev.npcId), tostring(ev.operationId))
            return false
        end
        if dep.operationId == nil or ev.operationId ~= dep.operationId then
            dbg("departure route measurement IGNORE stale operation npc=%s evOp=%s ledgerOp=%s",
                tostring(ev.npcId), tostring(ev.operationId), tostring(dep.operationId))
            return false
        end

        local speed = tonumber(Config.SCHEDULE_ARRIVAL_ETA_SPEED) or 230
        if speed <= 0 or speed ~= speed or speed >= math.huge then
            dbg("departure route measurement REJECT invalid ETA speed=%s", tostring(speed))
            return false
        end

        local estimatedSeconds = distance / speed
        if estimatedSeconds ~= estimatedSeconds or estimatedSeconds <= 0
            or estimatedSeconds >= math.huge then
            dbg("departure route measurement REJECT npc=%s op=%s eta=%s",
                tostring(ev.npcId), tostring(ev.operationId), tostring(estimatedSeconds))
            return false
        end

        if ev.sourceDoorId then
            local actor = ScheduleUtils.findNpcById(ev.npcId)
            local stored = PCIntentStore.getKey(ev.npcId, 'scheduleDeparture')
            if not actor or not actor.cell or not actor.cell.isExterior or not stored
                or stored.operationId ~= dep.operationId or dep.mode ~= 'dispatch' or not dep.dest
                or not ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(actor.cell), ev.sourceCellKey) then
                return false
            end
            local selected = adoptSelectedEntrance(actor, dep.dest, ev.sourceDoorId,
                ev.entranceApproach, ev.entranceFloorZ)
            if not selected then return false end
            dep.exitDoor = selected
            stored.doorPos = ScheduleUtils.positionToTable(selected.position)
            stored.entranceChosen = true
            stored.entranceApproach, stored.entranceFloorZ = ev.entranceApproach, ev.entranceFloorZ
            PCIntentStore.setSilent(ev.npcId, 'scheduleDeparture', stored)
        end
        dep.routeDistance = distance

        local deadlineAt = tonumber(ev.deadlineAt)
        if deadlineAt and deadlineAt > (tonumber(dep.deadlineAt) or 0) then
            dep.deadlineAt = deadlineAt
            dep.watchdogAt = deadlineAt + RelocatorState.OPERATION_WATCHDOG_BUFFER
            local stored = PCIntentStore.getKey(ev.npcId, 'scheduleDeparture')
            if stored and stored.operationId == dep.operationId then
                stored.deadlineAt = deadlineAt
                PCIntentStore.setSilent(ev.npcId, 'scheduleDeparture', stored)
            end
        end
        dep.estimatedTravelSeconds = estimatedSeconds + (dep.staggerOffset or 0)
        dep.arrivalTimer = estimatedSeconds
        if dep.legSeconds then

            dep.legSeconds[1] = dep.estimatedTravelSeconds
            dep.estimatedTravelSeconds = DoorChain.timerTotal(dep)
        end

        local gate = RelocatorState.distanceArrivalGates[ev.npcId]
        local gateRefreshed = false
        if gate and gate.operationKind == "departure"
            and gate.operationId == dep.operationId
            and dep.mode == "dispatch" and dep.dest then



            gateRefreshed = DistanceArrivalGate.create(RelocatorState, ev.npcId,
                gate.destinationIdentity, "departure")
        end

        dbg("departure route measurement ACCEPT npc=%s op=%s distance=%.1f eta=%.2f gateRefreshed=%s",
            tostring(ev.npcId), tostring(ev.operationId), distance, estimatedSeconds,
            tostring(gateRefreshed))
        return true
    end

    function Relocator.onArrivalComplete(ev)
        if ev and ev.npc and C.Block.isBlocked(ev.npc.id) then
            dbg("onArrivalComplete SKIP external-control-suspended npc=%s",
                tostring(ev.npc.id))
            return
        end
        return SmoothArrival.onArrivalComplete(ev)
    end


    function Relocator.onArrivalRouteMeasured(ev)
        local arrival = RelocatorState.arrivingNpcs[ev.npcId]
        if arrival then arrival.watchdogAt = ev.deadlineAt + RelocatorState.OPERATION_WATCHDOG_BUFFER end
    end

    function Relocator.onArrivalFailed(ev)
        if ev and ev.npc and C.Block.isBlocked(ev.npc.id) then
            dbg("onArrivalFailed SKIP external-control-suspended npc=%s",
                tostring(ev.npc.id))
            return
        end
        return SmoothArrival.onArrivalFailed(ev)
    end

    function Relocator.onTransitionComplete(ev)
        if ev and ev.npc and C.Block.isBlocked(ev.npc.id) then
            dbg("onTransitionComplete SKIP external-control-suspended npc=%s",
                tostring(ev.npc.id))
            return
        end
        return SmoothArrival.onTransitionComplete(ev)
    end

    function Relocator.requestExteriorNativeWalk(npc, targetPos, opts)
        if npc and C.Block.isBlocked(npc.id) then
            dbg("requestExteriorNativeWalk SKIP external-control-suspended npc=%s",
                tostring(npc.id))
            return false
        end
        return ExteriorReturn.requestExteriorNativeWalk(npc, targetPos, opts)
    end

    function Relocator.redirectDepartureToExteriorReturn(npc, targetPos)
        if npc and C.Block.isBlocked(npc.id) then
            dbg("redirectDepartureToExteriorReturn SKIP external-control-suspended npc=%s",
                tostring(npc.id))
            return false
        end
        return ExteriorReturn.redirectDepartureToExteriorReturn(npc, targetPos)
    end




end
