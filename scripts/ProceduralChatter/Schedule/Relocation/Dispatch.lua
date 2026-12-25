


return function(Relocator, C)
    local Block = C.Block
    local util = C.util
    local Config = C.Config
    local NPCState = C.NPCState
    local OccupancyTracker = C.OccupancyTracker
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local Materializer = C.Materializer
    local ArrivalDiagnostics = C.ArrivalDiagnostics
    local dbg = C.dbg
    local warn = C.warn
    local resolvePostTeleportNpc = C.resolvePostTeleportNpc
    local setPendingExteriorReturn = C.setPendingExteriorReturn
    local skipSdpStatic = C.skipSdpStatic

    function Relocator.dispatch(npc, dest, moduleName, dispatchOpts)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return
        end
        if not npc or not dest then
            dbg("dispatch ABORT nil npc or dest")
            return
        end

        local npcId = npc.id
        local diagArrivalId = dispatchOpts and dispatchOpts._pcArrivalId or nil
        local diagArrivalEpoch = dispatchOpts and dispatchOpts._pcArrivalEpoch or nil
        local diagRecordId = dispatchOpts and dispatchOpts._pcRecordId or nil
        local diagOperationId = dispatchOpts and dispatchOpts._pcOperationId or nil
        local diagAdmissionMode = dispatchOpts and dispatchOpts._pcAdmissionMode or nil
        if NPCState.isHostile(npcId) then
            dbg("dispatch SKIP hostile npc=%s", tostring(npcId))
            return
        end
        if C.Block.isBlocked(npcId) then
            dbg("dispatch SKIP external-control-suspended npc=%s", tostring(npcId))
            return
        end
        if skipSdpStatic(npc) then return end
        local destCellLo = string.lower(dest.destCellName or "")
        dbg("dispatch START npc=%s dest='%s' module=%s",
            tostring(npcId), tostring(dest.destCellName), tostring(moduleName))
        RelocatorState.cancelPendingNavmeshForNpc(npcId)
        ScheduleUtils.clearArrivalHandoffState(RelocatorState, npcId, npc, "dispatch")

        local alreadyInDest = ScheduleUtils.sameCellIdentity(
            ScheduleUtils.cellIdentity(npc.cell), dest.destCellName)
        if alreadyInDest then
            dbg("dispatch alreadyInDest npc=%s; marking arrived in place", tostring(npcId))
            local Scheduler = ScheduleUtils.getScheduler()
            Scheduler.registerAssignment(npcId, moduleName, dest, npc)
            if dest.finalPos then


                ScheduleUtils.deliverPendingArrivalWalk(npcId, npc, dest,
                    dest.finalPos, "schedule_final_pos")
            else
                Scheduler.onArrivedDoor({ npc = npc, moduleName = moduleName })
            end
            return
        end

        if not dest.doorInsidePos then
            local DestinationResolver = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
            local entrance = DestinationResolver.findDoorByDestCell(npc, dest.destCellName)
            if not entrance or not entrance.doorInsidePos then
                warn("dispatch DEFER npc=%s destination='%s' has no validated entrance",
                    tostring(npcId), tostring(dest.destCellName))
                OccupancyTracker.releaseNpc(npcId)
                local Scheduler = ScheduleUtils.getScheduler()
                Scheduler.clearAssignment(npcId, "entrance_missing")
                return false
            end
            dest.doorInsidePos = entrance.doorInsidePos
            dest.doorInsideRot = entrance.doorInsideRot
            dest.doorExteriorPos = entrance.doorExteriorPos
            dest.door = entrance.door
        end






        local mayPlace, placeReason = RelocatorState.mayInstantPlace(npcId,
            ScheduleUtils.canonicalIdentityString(dest.destCellName), Relocator.isPlayerObservingNpc(npc),
            dispatchOpts and dispatchOpts.allowInstant, dispatchOpts and dispatchOpts.endpointProjection)
        if not mayPlace then
            dbg("dispatch SKIP npc=%s dest='%s' (instant placement denied: %s)",
                tostring(npcId), tostring(dest.destCellName), tostring(placeReason))
            return false
        end

        Relocator.retireSupersededOwners(npcId,
            ScheduleUtils.canonicalIdentityString(dest.destCellName), "dispatch_start")

        OccupancyTracker.reserve(dest.destCellName, npcId)
        dbg("dispatch reserved occupancy cell='%s' npc=%s", tostring(dest.destCellName),
            tostring(npcId))

        local slotIndex = OccupancyTracker.getSlot(dest.destCellName, npcId)
        dbg("dispatch slotIndex=%d npc=%s", slotIndex, tostring(npcId))

        ScheduleUtils.clearSittingForRelocation(npc, "schedule_dispatch", true)
        npc:sendEvent("PC_ClearForSchedule", {})

        if not ScheduleUtils.playerIsInCell(dest.destCellName) then

            return Relocator.enterDestination(npcId, npc, dest, nil, 0)
        end

        local npcIdentity = ScheduleUtils.cellIdentity(npc.cell)
        local isCrossCell = (destCellLo ~= "" and npcIdentity ~= nil
            and not ScheduleUtils.sameCellIdentity(npcIdentity, dest.destCellName))
        dbg("dispatch isCrossCell=%s npc=%s currentCell='%s'",
            tostring(isCrossCell), tostring(npcId), tostring(npc.cell and npc.cell.name or "?"))






        if isCrossCell and diagAdmissionMode == "corrective_late"
            and dest.doorInsidePos and ScheduleUtils.playerIsInCell(dest.destCellName) then
            local IdleBake = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
            local resolved = IdleBake.resolveCellPosition(npcId, dest.destCellName, {
                npc = npc,
                existingOnly = true,
            })
            if resolved and resolved.position
                and tonumber(resolved.position.x)
                and tonumber(resolved.position.y)
                and tonumber(resolved.position.z) then
                local preAnchorPos = util.vector3(
                    resolved.position.x, resolved.position.y, resolved.position.z)
                local preAnchorRot = nil
                local resolvedYaw = tonumber(resolved.yaw)
                if resolvedYaw then
                    preAnchorRot = util.transform.rotateZ(resolvedYaw)
                end
                dbg("dispatch late direct anchor npc=%s source=%s",
                    tostring(npcId), tostring(resolved.source))



                local Scheduler = ScheduleUtils.getScheduler()
                local assignment = Scheduler.getAssignment(npcId) or nil
                if assignment then
                    Scheduler.markDirectArrival(npcId, assignment)
                else
                    Scheduler.registerAssignment(npcId, moduleName, dest, npc,
                        { directTeleport = true, phase = "at_destination" })
                end

                local preTeleportStart = ArrivalDiagnostics.start()
                local tpOk = ScheduleUtils.safeTeleport(npc, dest.destCellName, preAnchorPos, {
                    rotation = preAnchorRot or dest.doorInsideRot,
                })
                ArrivalDiagnostics.emit(preTeleportStart, "dispatch_preteleport",
                    tpOk and "direct_teleport" or "failed",
                    npcId, diagRecordId, diagOperationId, diagArrivalId,
                    dest.destCellName, diagAdmissionMode)

                if not tpOk then
                    dbg("dispatch direct teleport FAILED npc=%s", tostring(npcId))
                    OccupancyTracker.release(dest.destCellName, npcId)
                    Scheduler.releaseAssignment(npcId, "direct_teleport_failed")
                    return false
                end

                dbg("dispatch direct teleport SUCCESS npc=%s to '%s'",
                    tostring(npcId), tostring(dest.destCellName))
                return true
            end
        end

        local anchored = false
        local preTpOk = true
        local preTeleportStart = ArrivalDiagnostics.start()
        if isCrossCell then






            local prePos = dest.doorInsidePos
            local preRot = dest.doorInsideRot
            dbg("dispatch pre-teleport npc=%s to '%s' pos=%s",
                tostring(npcId), tostring(dest.destCellName), tostring(prePos))
            preTpOk = ScheduleUtils.safeTeleport(npc, dest.destCellName, prePos, { rotation = preRot })
            if preTpOk then
                anchored = true
            else
                dbg("dispatch pre-teleport FAILED npc=%s; falling back to anchorToExterior",
                    tostring(npcId))
                anchored = ScheduleUtils.anchorToExterior(npc)
            end
        else
            anchored = ScheduleUtils.anchorToExterior(npc)
        end

        ArrivalDiagnostics.emit(preTeleportStart, "dispatch_preteleport",
            anchored and (isCrossCell and preTpOk and "success" or "fallback") or "failed",
            npcId, diagRecordId, diagOperationId, diagArrivalId,
            dest.destCellName, diagAdmissionMode)

        if not anchored then
            dbg("dispatch ABORT could not anchor npc=%s to exterior", tostring(npcId))
            OccupancyTracker.release(dest.destCellName, npcId)
            local Scheduler = ScheduleUtils.getScheduler()
            Scheduler.releaseAssignment(npcId, "anchor_failed")
            return
        end







        local Scheduler = ScheduleUtils.getScheduler()
        local assignment = Scheduler.getAssignment(npcId) or nil




        if assignment then
            Scheduler.markDirectArrival(npcId, assignment)
        else
            Scheduler.registerAssignment(npcId, moduleName, dest, npc,
                { directTeleport = true, phase = "at_destination" })
        end
        ArrivalDiagnostics.emit(preTeleportStart, "dispatch_no_park",
            "arrived", npcId, diagRecordId, diagOperationId, diagArrivalId,
            dest.destCellName, diagAdmissionMode)
        dbg("dispatch no-park arrival npc=%s dest='%s'",
            tostring(npcId), tostring(dest.destCellName))
        return true
    end



    function Relocator.isIndoorHome(npc, cellName)
        if not cellName or cellName == "" or ScheduleUtils.parseExteriorGridIdentity(cellName) then return false end
        local authored = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').getHomeCell(
            string.lower(npc.recordId))
        return ScheduleUtils.sameCellIdentity(NPCState.loadPersistedNativeCell(npc), cellName)
            or ScheduleUtils.sameCellIdentity(authored, cellName)
    end

    function Relocator.queueReturn(npc, cellName, pos, rot, opts)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return
        end
        if not npc then
            dbg("queueReturn ABORT missing npc")
            return
        end

        local npcId = npc.id
        if NPCState.isHostile(npcId) then
            dbg("queueReturn SKIP hostile npc=%s", tostring(npcId))
            return
        end
        if C.Block.isBlocked(npcId) then
            dbg("queueReturn SKIP external-control-suspended npc=%s", tostring(npcId))
            return
        end
        if skipSdpStatic(npc) then return end

        local mayPlace, placeReason = RelocatorState.mayInstantPlace(npcId,
            ScheduleUtils.canonicalIdentityString(cellName), Relocator.isPlayerObservingNpc(npc), opts and opts.allowInstant)
        if not mayPlace then
            dbg("queueReturn SKIP npc=%s cellName='%s' (instant placement denied: %s)",
                tostring(npcId), tostring(cellName), tostring(placeReason))
            return false
        end
        Relocator.retireSupersededOwners(npcId,
            ScheduleUtils.canonicalIdentityString(cellName), "queue_return_start")
        dbg("queueReturn START npc=%s cellName='%s' pos=%s",
            tostring(npcId), tostring(cellName), tostring(pos))
        RelocatorState.cancelPendingNavmeshForNpc(npcId)

        ScheduleUtils.clearSittingForRelocation(npc, "schedule_return", true)
        npc:sendEvent("PC_ClearForSchedule", {})

        if not Relocator.isIndoorHome(npc, cellName) then
            NPCState.set(npcId, "traveling_home")

            local refreshed = ScheduleUtils.findNpcById(npcId)
            if not ScheduleUtils.isValidNpc(refreshed) then
                dbg("queueReturn DEFER npc=%s (no live handle before teleport)", tostring(npcId))
                return false
            end
            npc = refreshed
            local enOk = ScheduleUtils.safeSetEnabled(npc, true)
            local tpOk = false
            if pos then
                tpOk = ScheduleUtils.safeTeleport(npc, "", pos, { rotation = rot })
                if tpOk then
                    local refreshed = resolvePostTeleportNpc(npcId, nil)
                    if refreshed then
                        npc = refreshed
                        enOk = ScheduleUtils.safeSetEnabled(npc, true)
                    else
                        setPendingExteriorReturn(npcId, opts)
                        NPCState.set(npcId, "traveling_home")
                        dbg("queueReturn exterior DEFER npc=%s (replacement handle unavailable)",
                            tostring(npcId))
                        return false
                    end
                end
            end
            if tpOk and enOk then
                RelocatorState.pendingExteriorReturns[npcId] = nil
                Materializer.finishScheduleArrival(npcId, npc, {
                    startWander = true,
                    wanderPackage = opts and opts.wanderPackage or nil,
                    static = opts and opts.static or nil,
                })
            elseif tpOk and not enOk then
                RelocatorState.pendingExteriorReturns[npcId] = {
                    createdAt = ScheduleUtils.nowSeconds(),
                    wanderPackage = opts and opts.wanderPackage or nil,
                    static = opts and opts.static or nil,
                }
            elseif not tpOk then
                RelocatorState.pendingExteriorReturns[npcId] = nil
                NPCState.clear(npcId)
            end
            dbg("queueReturn exterior direct npc=%s enable=%s tp=%s",
                tostring(npcId), tostring(enOk), tostring(tpOk))
            return
        end

        local Helper = require("scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper")
        local dest = Helper.buildInteriorDest(npc, cellName, "Return home")
        if Relocator.enterDestination(npcId, npc, dest) then return true end
        Relocator.noWayIn(npcId, npc, dest)
        return false
    end





    function Relocator.queueEndpointReturn(npc, dest, moduleName)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not npc or not dest or not dest.destCellName or dest.allowInstant == false then
            return false
        end
        if not ScheduleUtils.isValidNpc(npc) then return false end
        local npcId = npc.id
        Relocator.retireSupersededOwners(npcId,
            ScheduleUtils.canonicalIdentityString(dest.destCellName), "endpoint_return")








        if not dest.doorExteriorPos then
            if not ScheduleUtils.anchorToExterior(npc) then return false end
            local refreshed = ScheduleUtils.findNpcById(npcId)
            if not ScheduleUtils.isValidNpc(refreshed) then return false end
            npc = refreshed
        end
        if not ScheduleUtils.safeSetEnabled(npc, false) then return false end

        RelocatorState.graceTable[npcId] = {
            npc = npc,
            dest = dest,
            moduleName = moduleName or "JSONSchedule",
            slotIndex = nil,
        }
        NPCState.set(npcId, "traveling_home")


        Relocator.materialiseSingleNpc(npcId, dest.destCellName)
        return true
    end




end
