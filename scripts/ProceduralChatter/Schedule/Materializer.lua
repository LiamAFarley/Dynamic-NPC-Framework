



local util             = require('openmw.util')
local world            = require('openmw.world')

local RelocatorState   = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleUtils    = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local NPCState         = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore    = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local Config           = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local PCLog            = require('scripts.ProceduralChatter.Shared.PCLog')
local ArrivalDiagnostics = require('scripts.ProceduralChatter.Debug.ArrivalDiagnostics')

local Materializer     = {}

local function positionComponent(pos, name, index)
    if not pos then return nil end
    return pos[name] or pos[index]
end

local function queueDeferredArrival(npcId, entry, targetPos, source)
    local slotPos = ScheduleUtils.positionToTable(targetPos)
    if not slotPos then return false end
    local dest = entry and entry.dest or nil
    local createdAt = ScheduleUtils.nowSeconds()
    local moduleName = entry and entry.moduleName
        or (dest and dest.isReturn and "return_to_origin" or nil)
    RelocatorState.arrivingNpcs[npcId] = {
        moduleName = moduleName,
        targetPos = util.vector3(slotPos.x, slotPos.y, slotPos.z),
        createdAt = createdAt,
        targetSource = source,
        destination = dest and ScheduleUtils.canonicalIdentityString(dest.destCellName) or nil,
        operationId = entry and entry.operationId or nil,
        wanderPackage = dest and dest.wanderPackage or nil,
        static = dest and dest.static or nil,
        _pcArrivalId = entry and entry._pcArrivalId or nil,
        _pcArrivalEpoch = entry and entry._pcArrivalEpoch or nil,
        _pcRecordId = entry and (entry._pcRecordId or entry.recordId) or nil,
        _pcOperationId = entry and (entry._pcOperationId or entry.operationId) or nil,
        _pcAdmissionMode = entry and entry._pcAdmissionMode or nil,
    }
    PCIntentStore.set(npcId, "pendingArrivalWalk", {
        slotPos = slotPos,
        createdAt = createdAt,
        source = source,
        moduleName = moduleName,
        wanderPackage = dest and dest.wanderPackage or nil,
        static = dest and dest.static or nil,
    })
    return true
end









local function resolveCachedDoorSlot(route, variant, requestedSlot, npcId)
    if type(route) ~= "table" or route.sourceCellKey == nil
        or route.destinationCellKey == nil or route.sourceDoorId == nil then
        return nil
    end

    local function try(slotIndex)
        local hit = SpatialPlacementResolver.resolveDoorRoute(
            route.sourceCellKey, route.destinationCellKey, route.sourceDoorId,
            variant, slotIndex)
        if not hit then return nil end
        local cellKey = hit.cellKey
        local placementKey = hit.placementKey
        if cellKey == nil or placementKey == nil then return nil end
        local owner = OccupancyTracker.cachedSlotOwner(cellKey, placementKey, slotIndex)
        if owner ~= nil and owner ~= npcId then return nil end
        if OccupancyTracker.reserveCachedSlot(cellKey, placementKey, slotIndex, npcId) == false then
            return nil
        end
        return hit
    end

    if variant == "door" then
        return try(0), 0
    end

    local capacity = tonumber(Config.SAFE_PLACE_MAX_OCCUPANCY) or 6
    local index = tonumber(requestedSlot) or 1
    if index < 1 then index = 1 end
    if index > capacity then index = capacity end

    local hit = try(index)
    if hit then return hit, index end
    for i = 1, capacity do
        if i ~= index then
            local alternate = try(i)
            if alternate then return alternate, i end
        end
    end
    return nil
end





function Materializer.consumeArrivalQueue(npcId, arrival)
    local queued = RelocatorState.graceTable[npcId]
    if not (arrival and arrival.destination and queued and queued.dest) then return end
    if arrival.operationId and queued.operationId and arrival.operationId ~= queued.operationId then
        return
    end
    if not ScheduleUtils.sameCellIdentity(queued.dest.destCellName, arrival.destination) then return end
    RelocatorState.graceTable[npcId] = nil
    PCLog.debug("[Relocator] arrival walk consumed queued handoff npc=%s dest='%s'",
        tostring(npcId), tostring(arrival.destination))
end





function Materializer.finishScheduleArrival(npcId, npc, opts)
    if not npcId then return end
    local finalizeStart = ArrivalDiagnostics.start()
    Materializer.consumeArrivalQueue(npcId, RelocatorState.arrivingNpcs[npcId])
    RelocatorState.arrivingNpcs[npcId] = nil
    RelocatorState.pendingExteriorReturns[npcId] = nil
    PCIntentStore.clearKey(npcId, "pendingArrivalWalk")



    PCIntentStore.clearKey(npcId, "assignedSeat")




    RelocatorState.clearScheduleGrace(npcId, "arrival_finalized")

    local s = NPCState.get(npcId)
    if s == "arriving" or s == "departing" or s == "transitioning"
        or s == "returning" or s == "traveling_to_destination"
        or s == "traveling_home" then
        NPCState.clear(npcId)
    elseif s == "at_destination" and opts and opts.startWander == true
        and ScheduleUtils.isValidNpc(npc)
        and npc.cell and npc.cell.isExterior then




        NPCState.clear(npcId)
    end

    if ScheduleUtils.isValidNpc(npc) then
        require('scripts.ProceduralChatter.Schedule.PostArrivalCoordinator').finishArrival(npc, opts)
    end
    if opts and opts._pcDeferDiagnostics then
        ArrivalDiagnostics.deferFinalize(finalizeStart, npcId, "success")
    else
        ArrivalDiagnostics.finalize(finalizeStart, npcId, "success")
    end
end





local function materialiseNpc(npc, npcId, entry, finalPos, rotationOverride)
    local diagRecordId = entry and (entry._pcRecordId or entry.recordId) or nil
    local diagOperationId = entry and (entry._pcOperationId or entry.operationId) or nil
    local diagAdmissionMode = entry and entry._pcAdmissionMode or nil
    local arrivalId = ArrivalDiagnostics.ensureTrace(entry, npcId, diagRecordId,
        diagOperationId, entry and entry.dest and entry.dest.destCellName or nil,
        diagAdmissionMode)
    PCIntentStore.clearKeys(npcId, {
        "scheduleDeparture",
        "pendingTransitionWalk",
    })

    PCLog.debug("[Relocator] materialiseNpc START npc=%s finalPos=%s destCell='%s'",
        tostring(npcId), tostring(finalPos), tostring(entry.dest.destCellName))

    local authoredFinalPos = entry.dest and entry.dest.finalPos or nil
    local hasAuthoredFinalPos = authoredFinalPos
        and tonumber(positionComponent(authoredFinalPos, "x", 1)) ~= nil
        and tonumber(positionComponent(authoredFinalPos, "y", 2)) ~= nil
        and tonumber(positionComponent(authoredFinalPos, "z", 3)) ~= nil
        and not entry.dest.isReturn
    local useSmoothArrival = false
    local spawnPos = finalPos







    local resolvedCellPos = nil
    if not hasAuthoredFinalPos and not entry.dest.isReturn then
        local IdleBake = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
        resolvedCellPos = IdleBake.resolveCellPosition(npcId, entry.dest.destCellName, { npc = npc })
    end

    if entry.dest.isReturn and entry.dest.doorExteriorPos then
        spawnPos = entry.dest.doorExteriorPos
        useSmoothArrival = true
    end




    if hasAuthoredFinalPos then
        useSmoothArrival = true
    end







    local lateAdmission = entry._pcAdmissionMode == "corrective_late"
    local resolvedAnchorPos = nil
    if resolvedCellPos and resolvedCellPos.position then
        local rp = resolvedCellPos.position
        if tonumber(rp.x) and tonumber(rp.y) and tonumber(rp.z) then
            resolvedAnchorPos = util.vector3(rp.x, rp.y, rp.z)
        end
        PCLog.info("[Relocator] materialiseNpc resolved npc=%s source=%s late=%s",
            tostring(npcId), tostring(resolvedCellPos.source), tostring(lateAdmission))
    end


    local player = world.players[1]
    local watched = player and player.cell and ScheduleUtils.sameCellIdentity(
        ScheduleUtils.cellIdentity(player.cell), entry.dest.destCellName)
    if resolvedAnchorPos and watched then
        local inWindow = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').inArrivalWindow(npc)
        if inWindow == nil then inWindow = not lateAdmission end
        if inWindow then useSmoothArrival = true end
    end
    if resolvedAnchorPos and (not useSmoothArrival or lateAdmission) then


        spawnPos = resolvedAnchorPos
        local resolvedYaw = resolvedCellPos and tonumber(resolvedCellPos.yaw) or nil
        if resolvedYaw then
            rotationOverride = util.transform.rotateZ(resolvedYaw)
        end
    elseif resolvedAnchorPos then


        authoredFinalPos = resolvedAnchorPos
        hasAuthoredFinalPos = true
    end

    local destCell = entry.dest.destCellName
    local teleportCell = destCell
    if entry.dest.isReturn and entry.dest.exterior then
        teleportCell = ""
    end
    PCLog.debug("[Relocator] materialiseNpc spawnPos=%s useSmoothArrival=%s isReturn=%s npc=%s",
        tostring(spawnPos), tostring(useSmoothArrival), tostring(entry.dest.isReturn or false), tostring(npcId))

    local enableStart = ArrivalDiagnostics.start()
    local enOk, tpOk = ScheduleUtils.safeSetEnabled(npc, true), false
    PCLog.debug("[Relocator] materialiseNpc first enable=%s npc=%s", tostring(enOk), tostring(npcId))
    if not enOk then
        local refreshed = ScheduleUtils.findNpcById(npcId)
        if refreshed then
            entry.npc = refreshed
            npc = refreshed
            enOk = ScheduleUtils.safeSetEnabled(npc, true)
            PCLog.debug("[Relocator] materialiseNpc refreshed enable=%s npc=%s", tostring(enOk), tostring(npcId))
        else
            PCLog.warn("[Relocator] materialiseNpc enable FAIL, no refresh found npc=%s", tostring(npcId))
        end
    end
    ArrivalDiagnostics.emit(enableStart, "materialize_enable", enOk and "success" or "failed",
        npcId, diagRecordId, diagOperationId, arrivalId,
        destCell, diagAdmissionMode)

    local teleportLookupStart = ArrivalDiagnostics.start()
    if enOk then
        if PCIntentStore.getKey(npcId, "leanHold") then
            require("scripts.ProceduralChatter.Managers.LeanGlobal").drop(npcId, "schedule_departure")
        end
        tpOk = ScheduleUtils.safeTeleport(npc, teleportCell, spawnPos, {




            rotation = rotationOverride or entry.dest.doorInsideRot,
        })
        if tpOk then



            local refreshed = ScheduleUtils.findNpcById(npcId)







            local staleWrapper = refreshed and refreshed == npc
            local destinationReady = refreshed and not staleWrapper
                and refreshed.cell
                and ScheduleUtils.sameCellIdentity(
                    ScheduleUtils.cellIdentity(refreshed.cell), entry.dest.destCellName)
            if not destinationReady then
                entry.npc = nil
                if useSmoothArrival then
                    local target = entry.dest.isReturn and finalPos or authoredFinalPos
                    if queueDeferredArrival(npcId, entry, target,
                            entry.dest.isReturn and "return_to_origin" or "schedule_final_pos") then
                        PCLog.debug("[Relocator] materialiseNpc deferred arrival handoff npc=%s",
                            tostring(npcId))
                    end
                else
                    RelocatorState.setPendingInstantArrival(npcId, {
                        moduleName = entry.moduleName,
                        dest       = entry.dest,
                        createdAt  = ScheduleUtils.nowSeconds(),
                        operationId = entry.operationId,
                        _pcArrivalId = arrivalId,
                        _pcArrivalEpoch = entry._pcArrivalEpoch,
                        _pcRecordId = diagRecordId,
                        _pcOperationId = diagOperationId,
                        _pcAdmissionMode = diagAdmissionMode,
                    })
                    PCLog.debug("[Relocator] materialiseNpc post-teleport handle pending npc=%s",
                        tostring(npcId))
                end
                ArrivalDiagnostics.emit(teleportLookupStart, "materialize_teleport_lookup", "deferred",
                    npcId, diagRecordId, diagOperationId, arrivalId,
                    destCell, diagAdmissionMode)




                return false
            end
            npc = refreshed
            entry.npc = refreshed
            local postEnableOk = ScheduleUtils.safeSetEnabled(npc, true)
            PCLog.debug("[Relocator] materialiseNpc post-teleport enable=%s npc=%s",
                tostring(postEnableOk), tostring(npcId))
            if not postEnableOk then
                entry.npc = nil





                if useSmoothArrival then
                    local target = entry.dest.isReturn and finalPos or authoredFinalPos
                    queueDeferredArrival(npcId, entry, target,
                        entry.dest.isReturn and "return_to_origin" or "schedule_final_pos")
                else
                    RelocatorState.setPendingInstantArrival(npcId, {
                        moduleName = entry.moduleName,
                        dest       = entry.dest,
                        createdAt  = ScheduleUtils.nowSeconds(),
                        operationId = entry.operationId,
                        _pcArrivalId = arrivalId,
                        _pcArrivalEpoch = entry._pcArrivalEpoch,
                        _pcRecordId = diagRecordId,
                        _pcOperationId = diagOperationId,
                        _pcAdmissionMode = diagAdmissionMode,
                    })
                end
                if ScheduleUtils.isValidNpc(npc) then
                    npc:sendEvent("PC_HTNIntentDirty", { key = "pendingArrivalWalk" })
                end
                ArrivalDiagnostics.emit(teleportLookupStart, "materialize_teleport_lookup", "failed",
                    npcId, diagRecordId, diagOperationId, arrivalId,
                    destCell, diagAdmissionMode)
                return false
            end
            ArrivalDiagnostics.emit(teleportLookupStart, "materialize_teleport_lookup", "success",
                npcId, diagRecordId, diagOperationId, arrivalId,
                destCell, diagAdmissionMode)
        end
        PCLog.debug("[Relocator] materialiseNpc teleport ok=%s npc=%s", tostring(tpOk), tostring(npcId))
    else
        PCLog.warn("[Relocator] materialiseNpc teleport SKIPPED (enable failed) npc=%s", tostring(npcId))
    end
    if not tpOk then
        ArrivalDiagnostics.emit(teleportLookupStart, "materialize_teleport_lookup",
            enOk and "failed" or "skipped", npcId, diagRecordId,
            diagOperationId, arrivalId, destCell, diagAdmissionMode)
    end

    PCLog.debug("[Relocator] materialise npc=%s cell='%s' spawnPos=%s enable=%s tp=%s smooth=%s return=%s",
        tostring(npcId), tostring(destCell), tostring(spawnPos),
        tostring(enOk), tostring(tpOk), tostring(useSmoothArrival),
        tostring(entry.dest.isReturn or false))

    if not enOk or not tpOk then
        PCLog.warn("[Relocator] materialiseNpc INCOMPLETE npc=%s en=%s tp=%s; keeping queued", tostring(npcId),
            tostring(enOk), tostring(tpOk))
        if not entry.dest.isReturn then
            OccupancyTracker.release(entry.dest.destCellName, npcId)
        end
        if enOk and not tpOk then
            ScheduleUtils.safeSetEnabled(npc, false)
        end
        return false
    end

    if tpOk then
        local searchPos = entry.dest.doorInsidePos or spawnPos
        local doorScanStart = ArrivalDiagnostics.start()
        local arriveDoor = ScheduleUtils.findDoorNearPos(npc.cell, searchPos)
        ArrivalDiagnostics.emit(doorScanStart, "materialize_door_scan", "success",
            npcId, diagRecordId, diagOperationId, arrivalId,
            destCell, diagAdmissionMode)
        if arriveDoor then
            ScheduleUtils.playDoorSound(arriveDoor)
        end

        local handoffStart = ArrivalDiagnostics.start()
        local handoffOutcome = "skipped"
        if not entry.dest.isReturn then
            if useSmoothArrival and not RelocatorState.pendingInstantArrivals[npcId] then
                local delivered = ScheduleUtils.deliverPendingArrivalWalk(npcId, npc, entry,
                    authoredFinalPos, "schedule_final_pos")
                handoffOutcome = delivered and "success" or "failed"
                if delivered then
                    PCLog.debug("[Relocator] materialiseNpc wrote pendingArrivalWalk intent npc=%s source=%s",
                        tostring(npcId), "schedule_final_pos")
                end
            elseif RelocatorState.pendingInstantArrivals[npcId] then
                handoffOutcome = "deferred"
                PCLog.debug("[Relocator] materialiseNpc queued pending instant arrival npc=%s", tostring(npcId))
            else
                handoffOutcome = "success"
                PCLog.debug("[Relocator] materialiseNpc instant notify npc=%s", tostring(npcId))
                local Scheduler = ScheduleUtils.getScheduler()
                Scheduler.onArrivedDoor({ npc = npc, moduleName = entry.moduleName })
            end
        else
            if useSmoothArrival then
                handoffOutcome = "deferred"
                RelocatorState.arrivingNpcs[npcId] = {
                    moduleName = "return_to_origin",
                    targetPos = finalPos,
                    yaw = ScheduleUtils.arrivalYaw(entry.dest),
                    createdAt = ScheduleUtils.nowSeconds(),
                    wanderPackage = entry.dest and entry.dest.wanderPackage or nil,
                    static = entry.dest and entry.dest.static or nil,
                }
                local slotPos = ScheduleUtils.positionToTable(finalPos)
                if slotPos then
                    PCIntentStore.set(npcId, "pendingArrivalWalk", {
                        slotPos = slotPos,
                        yaw = ScheduleUtils.arrivalYaw(entry.dest),
                        createdAt = ScheduleUtils.nowSeconds(),
                        source = "return_to_origin",
                        moduleName = "return_to_origin",
                        wanderPackage = entry.dest and entry.dest.wanderPackage or nil,
                        static = entry.dest and entry.dest.static or nil,
                    })
                    npc:sendEvent("PC_HTNIntentDirty", {})
                else
                    handoffOutcome = "failed"
                end
                PCLog.debug("[Relocator] materialiseNpc wrote pendingArrivalWalk intent npc=%s", tostring(npcId))
            else
                handoffOutcome = "success"
                ArrivalDiagnostics.emit(handoffStart, "materialize_handoff", handoffOutcome,
                    npcId, diagRecordId, diagOperationId, arrivalId,
                    destCell, diagAdmissionMode)
                handoffStart = nil
                PCLog.debug("[Relocator] materialiseNpc instant return wander npc=%s", tostring(npcId))
                Materializer.finishScheduleArrival(npcId, npc, {
                    startWander = true,
                    wanderPackage = entry.dest and entry.dest.wanderPackage or nil,
                    static = entry.dest and entry.dest.static or nil,
                })
            end
        end
        ArrivalDiagnostics.emit(handoffStart, "materialize_handoff", handoffOutcome,
            npcId, diagRecordId, diagOperationId, arrivalId,
            destCell, diagAdmissionMode)
    else
        PCLog.warn("[Relocator] materialiseNpc teleport failed, releasing occupancy npc=%s", tostring(npcId))
        if not entry.dest.isReturn then
            OccupancyTracker.release(entry.dest.destCellName, npcId)
        end
    end
    PCLog.debug("[Relocator] materialiseNpc SUCCESS npc=%s", tostring(npcId))


    local finalizeStart = (not useSmoothArrival
        and not RelocatorState.pendingInstantArrivals[npcId])
        and ArrivalDiagnostics.start() or nil
    RelocatorState.clearScheduleGraceFor(npcId,
        ScheduleUtils.canonicalIdentityString(entry.dest.destCellName), "materialised_at_destination")
    ArrivalDiagnostics.finalize(finalizeStart, npcId, tpOk and "success" or "failed")
    return true
end





function Materializer.materialiseSingleNpc(npcId, currentCell)
    PCLog.debug("[Relocator] materialiseSingleNpc START npc=%s currentCell='%s'", tostring(npcId),
        tostring(currentCell))
    local entry = RelocatorState.graceTable[npcId]
    if not entry then
        PCLog.debug("[Relocator] materialiseSingleNpc ABORT no graceTable entry npc=%s", tostring(npcId))
        return false
    end



    if not ScheduleUtils.sameCellIdentity(entry.dest.destCellName, currentCell) then
        PCLog.debug("[Relocator] materialiseSingleNpc SKIP dest mismatch npc=%s entryDest='%s' current='%s'",
            tostring(npcId), tostring(entry.dest.destCellName), tostring(currentCell))
        return false
    end

    local npc = entry.npc
    local valid = ScheduleUtils.isValidNpc(npc)
    if not valid then
        npc = ScheduleUtils.findNpcById(npcId)
        valid = ScheduleUtils.isValidNpc(npc)
    end
    PCLog.debug("[Relocator] materialiseSingleNpc valid=%s npc=%s", tostring(valid), tostring(npcId))

    if not valid then
        PCLog.debug("[Relocator] materialiseSingleNpc DEFER npc=%s not found in loaded cells", tostring(npcId))
        return false
    end

    entry.npc = npc

    local slotPos
    local placementSource = "live"
    local rotationOverride = nil
    if entry.dest.isReturn then
        slotPos = entry.dest.doorInsidePos
        PCLog.debug("[Relocator] materialiseSingleNpc slotPos=doorInsidePos (return) npc=%s pos=%s",
            tostring(npcId), tostring(slotPos))
    elseif entry.dest.doorInsidePos and entry.dest.doorInsideRot then
        local slotIndex = entry.arrivalPlacement == "door" and 1 or entry.slotIndex



        local variant = entry.arrivalPlacement == "door" and "door" or "spread"
        local hit, usedSlot = resolveCachedDoorSlot({
            sourceCellKey = entry.dest.sourceCellKey,
            destinationCellKey = entry.dest.destinationCellKey,
            sourceDoorId = entry.dest.sourceDoorId,
        }, variant, slotIndex, npcId)
        if hit then
            slotPos = util.vector3(hit.position.x, hit.position.y, hit.position.z)
            rotationOverride = SpatialPlacementResolver.yawRotation(hit.yaw)
            placementSource = hit.source
            PCLog.debug("[Relocator] materialiseSingleNpc slotPos=%s npc=%s pos=%s cachedSlot=%s",
                tostring(hit.source), tostring(npcId), tostring(slotPos), tostring(usedSlot))
        end
        if not slotPos then
            slotPos = OccupancyTracker.getGridSlot(
                entry.dest.destCellName,
                entry.dest.doorInsidePos,
                entry.dest.doorInsideRot,
                slotIndex,
                Config.DOOR_ARRIVAL_SPACING,
                entry.arrivalPlacement == "door" and Config.DOOR_ARRIVAL_FORWARD or nil
            )
            placementSource = "live"
            PCLog.debug("[Relocator] materialiseSingleNpc slotPos=%s npc=%s pos=%s",
                entry.arrivalPlacement == "door" and "doorEntry" or "spreadGrid",
                tostring(npcId), tostring(slotPos))
        end
    else
        local basePos = nil
        local p = world.players[1]
        if p and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(p.cell), currentCell) then
            basePos = p.position
        end
        if basePos then
            local spacing = Config.GRID_SPACING or 48
            local col = ((entry.slotIndex - 1) % 3) - 1
            local row = math.floor((entry.slotIndex - 1) / 3)
            slotPos = util.vector3(basePos.x + col * spacing, basePos.y + row * spacing, basePos.z)
            PCLog.debug("[Relocator] materialiseSingleNpc slotPos=playerGrid npc=%s pos=%s", tostring(npcId),
                tostring(slotPos))
        else
            slotPos = util.vector3(0, 0, 0)
            PCLog.debug("[Relocator] materialiseSingleNpc slotPos=ORIGIN npc=%s (no basePos)", tostring(npcId))
        end
    end


    entry._pcPlacementSource = placementSource
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("door.placement." .. placementSource, 1)
    end

    local didMaterialise = false
    if entry.dest.isReturn or entry.dest.doorInsidePos then



        didMaterialise = materialiseNpc(npc, npcId, entry, slotPos, rotationOverride)
    else
        if entry._navmeshRequestId and not RelocatorState.pendingNavmeshRequests[entry._navmeshRequestId] then
            entry._navmeshRequestId = nil
        end
        if not entry._navmeshRequestId then
            local reqId = RelocatorState.nextNavmeshRequestId(npcId)
            entry._navmeshRequestId = reqId
            RelocatorState.pendingNavmeshRequests[reqId] = {
                npcId = npcId,
                createdAt = ScheduleUtils.nowSeconds(),
                entry = entry,
                slotPos = slotPos,
                doorInsidePos = entry.dest.doorInsidePos,
                destCellName = entry.dest.destCellName,
            }
            local player = world.players[1]
            if player then
                player:sendEvent("PC_RequestNavmeshSnap", {
                    requestId = reqId,
                    position = slotPos,


                    actorId = npcId,
                    recordId = entry._pcRecordId or entry.recordId or nil,
                })
            end
            PCLog.debug("[Relocator] materialiseSingleNpc DEFER navmesh npc=%s reqId=%s", tostring(npcId),
                tostring(reqId))
        end
        return false
    end

    PCLog.debug("[Relocator] materialiseSingleNpc result=%s npc=%s", tostring(didMaterialise), tostring(npcId))
    if didMaterialise then
        RelocatorState.graceTable[npcId] = nil
        return true
    end
    return false
end


function Materializer.materialiseNpcAt(npc, npcId, entry, finalPos)
    return materialiseNpc(npc, npcId, entry, finalPos)
end

return Materializer
