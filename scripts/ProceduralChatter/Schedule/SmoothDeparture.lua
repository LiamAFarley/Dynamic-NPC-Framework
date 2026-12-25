



local world            = require('openmw.world')

local RelocatorState   = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleUtils    = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Materializer     = require('scripts.ProceduralChatter.Schedule.Materializer')
local NPCState         = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore    = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local Config           = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local PCLog            = require('scripts.ProceduralChatter.Shared.PCLog')
local DistanceArrivalGate = require('scripts.ProceduralChatter.Schedule.DistanceArrivalGate')
local DoorChain         = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain')

local SmoothDeparture  = {}

local HOME_WALK_REACH  = 8192

local function _hashString(value)
    local hash = 2166136261
    for i = 1, #value do
        hash = (hash * 16777619 + string.byte(value, i)) % 2147483647
    end
    return hash
end

local function _computeStaggerOffset(npcId, destIdentity)
    local enabled = Config.SCHEDULE_DEPARTURE_STAGGER_ENABLED
    if enabled == false then return 0 end
    local minDelay = tonumber(Config.SCHEDULE_DEPARTURE_STAGGER_MIN) or 0
    local maxDelay = tonumber(Config.SCHEDULE_DEPARTURE_STAGGER_MAX) or 0
    if maxDelay <= minDelay then return 0 end
    local key = tostring(npcId) .. "|" .. tostring(destIdentity or "")
    return minDelay + (_hashString(key) % 100000) / 100000 * (maxDelay - minDelay)
end

function SmoothDeparture.startDispatchSmooth(npc, dest, moduleName, doorPos, exteriorDoorPos, exitDoorObj, slotIndex,
                                             walkTime, routeDistance, dispatchOpts)
    if not npc or not dest then return end
    local npcId = npc.id



    local admissionMode = dispatchOpts and dispatchOpts._pcAdmissionMode or nil
    local admissionRecordId = dispatchOpts and dispatchOpts._pcRecordId or nil
    local admissionOperationId = dispatchOpts and dispatchOpts._pcOperationId or nil
    local admissionArrivalId = dispatchOpts and dispatchOpts._pcArrivalId or nil
    local admissionArrivalEpoch = dispatchOpts and dispatchOpts._pcArrivalEpoch or nil

    local now = ScheduleUtils.nowSeconds()
    local createdAt, deadlineAt, watchdogAt = RelocatorState.operationWindow(RelocatorState.DEPARTURE_TIMEOUT, now)
    local operationId = RelocatorState.nextOperationId("depart", npcId, createdAt)

    RelocatorState.activeDepartures[npcId] = {
        npc             = npc,
        mode            = "dispatch",
        dest            = dest,
        moduleName      = moduleName,
        slotIndex       = slotIndex,
        doorPos         = doorPos,
        exteriorDoorPos = exteriorDoorPos,
        arrivalTimer    = walkTime,
        routeDistance   = tonumber(routeDistance) or 0,
        estimatedTravelSeconds = tonumber(walkTime) or 0,
        routeStartedAt  = createdAt,
        exitDoor        = exitDoorObj,
        operationId     = operationId,
        createdAt       = createdAt,
        deadlineAt      = deadlineAt,
        watchdogAt      = watchdogAt,
        dispatchGameHours = RelocatorState.gameHoursNow(),
        _pcAdmissionMode = admissionMode,
        _pcRecordId = admissionRecordId,
        _pcOperationId = admissionOperationId,
        _pcArrivalId = admissionArrivalId,
        _pcArrivalEpoch = admissionArrivalEpoch,
    }






    local staggerOffset = (dispatchOpts and dispatchOpts.noStagger) and 0
        or _computeStaggerOffset(npcId, dest.destCellName)
    RelocatorState.activeDepartures[npcId].staggerOffset = staggerOffset
    RelocatorState.activeDepartures[npcId].estimatedTravelSeconds =
        RelocatorState.activeDepartures[npcId].estimatedTravelSeconds + staggerOffset

    NPCState.set(npcId, "departing")




    require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(npcId, "smooth_depart")

    PCIntentStore.set(npcId, "scheduleDeparture", {
        doorPos = doorPos,
        timeout = RelocatorState.DEPARTURE_TIMEOUT,
        mode = "dispatch",
        destCellName = dest.destCellName,
        slotIndex = slotIndex,
        operationId = operationId,
        createdAt = createdAt,
        deadlineAt = deadlineAt,
        staggerOffset = staggerOffset,
        entranceChosen = dest.entranceChosen == true or nil,
        entranceApproach = not exteriorDoorPos and dest.entranceApproach or nil,
        entranceFloorZ = not exteriorDoorPos and dest.entranceFloorZ or nil,
    })
    npc:sendEvent("PC_HTNIntentDirty", {})

    PCLog.debug("[Relocator] dispatchSmooth: started smooth depart npc=%s -> '%s' doorPos=%s",
        tostring(npcId), tostring(dest.destCellName), tostring(doorPos))
end

function SmoothDeparture.startQueueReturnSmooth(npc, cellName, pos, rot, opts, doorPos, exteriorDoorPos, exteriorCellName,
                                                exitDoorObj, walkTime, routeDistance)
    if not npc then return end
    local npcId = npc.id


    local now = ScheduleUtils.nowSeconds()
    local createdAt, deadlineAt, watchdogAt = RelocatorState.operationWindow(RelocatorState.DEPARTURE_TIMEOUT, now)
    local operationId = RelocatorState.nextOperationId("depart", npcId, createdAt)

    RelocatorState.activeDepartures[npcId] = {
        npc                 = npc,
        mode                = "queueReturn",
        cellName            = cellName,
        pos                 = pos,
        rot                 = rot,
        doorPos             = doorPos,
        exteriorDoorPos     = exteriorDoorPos,
        exteriorCellName    = exteriorCellName,
        forceExteriorReturn = opts and opts.exterior or false,
        wanderPackage       = opts and opts.wanderPackage or nil,
        static              = opts and opts.static or nil,
        exitDoor            = exitDoorObj,
        operationId         = operationId,
        createdAt           = createdAt,
        deadlineAt          = deadlineAt,
        watchdogAt          = watchdogAt,
        routeDistance       = tonumber(routeDistance) or 0,
        arrivalTimer        = tonumber(walkTime) or 0,
        estimatedTravelSeconds = tonumber(walkTime) or 0,
        routeStartedAt       = createdAt,
        dispatchGameHours = RelocatorState.gameHoursNow(),
    }
    local staggerOffset = _computeStaggerOffset(npcId, cellName)
    RelocatorState.activeDepartures[npcId].staggerOffset = staggerOffset
    RelocatorState.activeDepartures[npcId].estimatedTravelSeconds =
        RelocatorState.activeDepartures[npcId].estimatedTravelSeconds + staggerOffset

    NPCState.set(npcId, "departing")

    require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(npcId, "smooth_return")

    PCIntentStore.set(npcId, "scheduleDeparture", {
        doorPos = doorPos,
        timeout = RelocatorState.DEPARTURE_TIMEOUT,
        mode = "queueReturn",
        destCellName = cellName,
        operationId = operationId,
        createdAt = createdAt,
        deadlineAt = deadlineAt,
        staggerOffset = staggerOffset,
    })
    npc:sendEvent("PC_HTNIntentDirty", {})

    PCLog.debug("[Relocator] queueReturnSmooth: started smooth return npc=%s doorPos=%s",
        tostring(npcId), tostring(doorPos))
end




local function departureDestIdentity(dep)
    if not dep then return nil end
    if dep.mode == "dispatch" and dep.dest then
        return ScheduleUtils.canonicalIdentityString(dep.dest.destCellName)
    end
    return ScheduleUtils.canonicalIdentityString(dep.cellName)
end




local function terminateDepartureStall(npc, npcId, dep, reason, distance)
    if RelocatorState.activeDepartures[npcId] == dep then
        RelocatorState.activeDepartures[npcId] = nil
    end


    if dep and dep.mode == "dispatch" and dep.dest and dep.dest.destCellName then
        OccupancyTracker.release(dep.dest.destCellName, npcId)
    end
    do
        local intent = PCIntentStore.get(npcId)
        local stored = intent and intent.scheduleDeparture
        if stored and (not dep.operationId or stored.operationId == dep.operationId) then
            PCIntentStore.clearKey(npcId, "scheduleDeparture")
        end
    end
    if NPCState.get(npcId) == "departing" then
        NPCState.clear(npcId)
    end
    PCLog.debug(
        "[Relocator] departure STALL (no force) npc=%s reason=%s dist=%s op=%s; movement terminated, grace record authoritative",
        tostring(npcId), tostring(reason), tostring(distance), tostring(dep and dep.operationId))
    if ScheduleUtils.isValidNpc(npc) then
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
end

function SmoothDeparture.onDepartureReachedDoor(ev)
    if not ev or not ev.npc then
        PCLog.debug("[Relocator] onDepartureReachedDoor ABORT no npc")
        return
    end
    local npc   = ev.npc
    local npcId = npc.id

    if NPCState.isHostile(npcId) then
        PCLog.debug("[Relocator] onDepartureReachedDoor ABORT hostile npc=%s", tostring(npcId))
        RelocatorState.activeDepartures[npcId] = nil
        return
    end




    local liveDep = RelocatorState.activeDepartures[npcId]
    if ev._dep and ((liveDep and liveDep ~= ev._dep)
        or (not liveDep and ev._dep._inline ~= true)) then
        PCLog.debug("[Relocator] onDepartureReachedDoor IGNORE stale internal operation npc=%s op=%s",
            tostring(npcId), tostring(ev._dep.operationId))
        return
    end
    local dep = ev._dep or liveDep
    if not dep then
        PCLog.debug("[Relocator] onDepartureReachedDoor ABORT no departure record npc=%s", tostring(npcId))

        local stored = PCIntentStore.getKey(npcId, "scheduleDeparture")
        if stored and stored.operationId == ev.operationId then
            PCIntentStore.clearKey(npcId, "scheduleDeparture")
            require('scripts.ProceduralChatter.Schedule.Relocator').tripLost(npcId, "no_departure_record")
        end
        return
    end
    if not ev._dep and dep.operationId ~= nil
        and ev.operationId ~= dep.operationId then


        PCLog.debug(
            "[Relocator] onDepartureReachedDoor IGNORE stale operation npc=%s evOp=%s ledgerOp=%s",
            tostring(npcId), tostring(ev.operationId), tostring(dep.operationId))
        return
    end






    if RelocatorState.activeDepartures[npcId] == dep and dep.operationId ~= nil then
        local intent = PCIntentStore.get(npcId)
        local stored = intent and intent.scheduleDeparture
        if stored and stored.operationId ~= nil and stored.operationId ~= dep.operationId then
            PCLog.debug(
                "[Relocator] onDepartureReachedDoor IGNORE ledger/intent mismatch npc=%s ledgerOp=%s intentOp=%s",
                tostring(npcId), tostring(dep.operationId), tostring(stored.operationId))
            return
        end
    end
    DistanceArrivalGate.clear(RelocatorState, npcId, dep.operationId, 'physical_completion')
    if ev.routeUnavailable == true then
        terminateDepartureStall(npc, npcId, dep, ev.reason, ev.distance)
        return
    end




    local forceRequested = ev.forceRequested == true or ev.forced == true
    local handoffReason = ev.reason
    local forcedHandoff = false
    if forceRequested then
        local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(
            npcId, departureDestIdentity(dep))
        if not mayForce then
            terminateDepartureStall(npc, npcId, dep, ev.reason or forceReason, ev.distance)
            return
        end
        forcedHandoff = true
        handoffReason = handoffReason or "force_requested"
        PCLog.debug("[Relocator] onDepartureReachedDoor FORCE PERMITTED npc=%s reason=%s policy=%s",
            tostring(npcId), tostring(handoffReason), tostring(forceReason))
    end

    RelocatorState.activeDepartures[npcId] = nil
    PCIntentStore.clearKeys(npcId, {
        "scheduleDeparture",
        "pendingTransitionWalk",
    })

    if dep.exitDoor then
        ScheduleUtils.playDoorSound(dep.exitDoor)
    end

    PCLog.debug("[Relocator] onDepartureReachedDoor npc=%s mode=%s forced=%s reason=%s",
        tostring(npcId), tostring(dep.mode), tostring(forcedHandoff), tostring(handoffReason))

    if dep.mode == "dispatch" then
        npc:sendEvent("PC_ClearForSchedule", {})

        local chain = dep.doorChain
        local enterLeg = tonumber(ev.chainLeg) or (not forcedHandoff and 1)
        if chain and enterLeg and enterLeg < #chain then
            dep.handoffReason = handoffReason
            dep.forcedHandoff = forcedHandoff
            dep.lastDoorDistance = ev.distance
            DoorChain.enterNextCell(npcId, npc, dep, chain, enterLeg)
            return
        end

        local Relocator = require('scripts.ProceduralChatter.Schedule.Relocator')
        local playerInDest = ScheduleUtils.playerIsInCell(dep.dest.destCellName)
        if not chain and dep.exteriorDoorPos and not playerInDest then

            PCLog.debug("[Relocator] onDepartureReachedDoor: starting cross-exterior transition Door A -> Door B")
            if not ScheduleUtils.safeTeleport(npc, "", dep.exteriorDoorPos) then
                Relocator.noWayIn(npcId, npc, dep.dest)
                return
            end
            local refreshed = ScheduleUtils.findNpcById(npcId)

            local transition = {
                npc          = npc,
                targetPos    = dep.dest.doorExteriorPos,
                dest         = dep.dest,
                moduleName   = dep.moduleName,
                slotIndex    = dep.slotIndex,


                holdUntil    = RelocatorState.gameHoursNow()
                    + RelocatorState.exitHoldFor(npcId, departureDestIdentity(dep)),
                arrivalTimer = dep.arrivalTimer,

                operationId  = dep.operationId,
                handoffReason = handoffReason,
                forcedHandoff = forcedHandoff,
                lastDoorDistance = ev.distance,
                routeDistance = dep.routeDistance,
                estimatedTravelSeconds = dep.estimatedTravelSeconds or dep.arrivalTimer,
                routeStartedAt = dep.routeStartedAt or dep.createdAt,
            }
            if refreshed then
                transition.npc = refreshed
            else
                transition.npc = nil
            end
            RelocatorState.activeTransitions[npcId] = transition
            if dep.dest.doorExteriorPos then
                PCIntentStore.set(npcId, "pendingTransitionWalk", {
                    doorPos = dep.dest.doorExteriorPos,
                    operationId = dep.operationId,
                    destCellName = dep.dest.destCellName,
                    entranceChosen = dep.dest.entranceChosen == true or nil,
                    entranceApproach = dep.dest.entranceApproach,
                    entranceFloorZ = dep.dest.entranceFloorZ,
                })
            end
            if not refreshed then
                PCLog.debug("[Relocator] onDepartureReachedDoor: transition handle deferred npc=%s",
                    tostring(npcId))
            else
                npc = refreshed
                ScheduleUtils.safeSetEnabled(npc, true)
                npc:sendEvent("PC_HTNIntentDirty", {})
            end
            return
        end

        if forcedHandoff and not playerInDest and not Relocator.isPlayerObservingNpc(npc) then
            Relocator.finishOutOfSight(npcId, handoffReason)
            return
        end
        if not Relocator.enterDestination(npcId, npc, dep.dest, chain) then
            Relocator.noWayIn(npcId, npc, dep.dest)
        end
    elseif dep.mode == "queueReturn" then
        npc:sendEvent("PC_ClearForSchedule", {})

        NPCState.set(npcId, "traveling_home")

        local walks = dep.exteriorDoorPos
            and not (dep.pos and (dep.pos - dep.exteriorDoorPos):length() > HOME_WALK_REACH)
        if walks then
            local enOk = ScheduleUtils.safeSetEnabled(npc, true)
            local tpOk = false
            if dep.pos then
                local slotPos = ScheduleUtils.positionToTable(dep.pos)
                if slotPos then
                    PCIntentStore.set(npcId, "pendingArrivalWalk", {
                        slotPos = slotPos,
                        yaw = dep.rot and dep.rot:getYaw() or nil,
                        source = "return_to_origin",
                        moduleName = "return_to_origin",
                        createdAt = ScheduleUtils.nowSeconds(),
                        wanderPackage = dep.wanderPackage,
                        static = dep.static,
                    })
                end
            end
            if enOk then
                tpOk = ScheduleUtils.safeTeleport(npc, "", dep.exteriorDoorPos)
            end
            if dep.pos and not tpOk and enOk then
                PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
                tpOk = ScheduleUtils.safeTeleport(npc, "", dep.pos, { rotation = dep.rot })
                if tpOk then
                    Materializer.finishScheduleArrival(npcId, npc, {
                        startWander = true,
                        wanderPackage = dep.wanderPackage,
                        static = dep.static,
                    })
                    PCLog.debug(
                    "[Relocator] onDepartureReachedDoor: exterior return (direct fallback) npc=%s", tostring(npcId))
                    return
                end
            end
            if dep.pos and tpOk then
                NPCState.set(npcId, "traveling_home")
                local refreshed = ScheduleUtils.findNpcById(npcId)
                if not ScheduleUtils.isValidNpc(refreshed) then
                    RelocatorState.arrivingNpcs[npcId] = {
                        moduleName = "return_to_origin",
                        targetPos = dep.pos,
                        yaw = dep.rot and dep.rot:getYaw() or nil,
                        cellKey = ScheduleUtils.canonicalIdentityString(dep.cellName),
                        createdAt = ScheduleUtils.nowSeconds(),
                        targetSource = "return_to_origin",
                        wanderPackage = dep.wanderPackage,
                        static = dep.static,
                    }
                    PCLog.debug("[Relocator] onDepartureReachedDoor: exterior return handle deferred npc=%s",
                        tostring(npcId))
                else
                    ScheduleUtils.safeSetEnabled(refreshed, true)
                    refreshed:sendEvent("PC_HTNIntentDirty", {})
                end
                PCLog.debug("[Relocator] onDepartureReachedDoor: exterior return (door+walk) npc=%s",
                    tostring(npcId))
            else
                PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
                if tpOk then
                    Materializer.finishScheduleArrival(npcId, npc, {
                        startWander = true,
                        wanderPackage = dep.wanderPackage,
                        static = dep.static,
                    })
                else
                    NPCState.clear(npcId)
                    require('scripts.ProceduralChatter.Schedule.Relocator').tripLost(npcId, "no_way_out")
                end
                PCLog.debug(
                    "[Relocator] onDepartureReachedDoor: exterior return (door fallback) npc=%s en=%s tp=%s",
                    tostring(npcId), tostring(enOk), tostring(tpOk))
            end
        else
            if dep.pos then
                local tpOk = ScheduleUtils.safeTeleport(npc, "", dep.pos, { rotation = dep.rot })
                if tpOk then
                    local refreshed = ScheduleUtils.findNpcById(npcId)
                    if not ScheduleUtils.isValidNpc(refreshed) then
                        RelocatorState.pendingExteriorReturns[npcId] = {
                            createdAt = ScheduleUtils.nowSeconds(),
                            wanderPackage = dep.wanderPackage,
                            static = dep.static,
                        }
                        NPCState.set(npcId, "traveling_home")
                        PCLog.debug("[Relocator] onDepartureReachedDoor: direct return handle deferred npc=%s",
                            tostring(npcId))
                        return
                    end
                    npc = refreshed
                end
            end
            ScheduleUtils.safeSetEnabled(npc, true)
            Materializer.finishScheduleArrival(npcId, npc, {
                startWander = true,
                wanderPackage = dep.wanderPackage,
                static = dep.static,
            })
            PCLog.debug("[Relocator] onDepartureReachedDoor: exterior return (instant) npc=%s",
                tostring(npcId))
        end
    end
end

return SmoothDeparture
