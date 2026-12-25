


return function(Relocator, C)
    local Block = C.Block
    local WanderPackage = C.WanderPackage
    local world = C.world
    local util = C.util
    local Config = C.Config
    local NPCState = C.NPCState
    local PCIntentStore = C.PCIntentStore
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local ExteriorReturn = C.ExteriorReturn
    local Materializer = C.Materializer
    local SmoothArrival = C.SmoothArrival
    local dbg = C.dbg
    local warn = C.warn
    local resolvePostTeleportNpc = C.resolvePostTeleportNpc
    local setPendingExteriorReturn = C.setPendingExteriorReturn
    local skipSdpStatic = C.skipSdpStatic
    local deferUntilStanding = C.deferUntilStanding

    local function vectorToTable(pos)
        if not pos then return nil end
        return { x = pos.x, y = pos.y, z = pos.z }
    end

    function Relocator.exteriorTravelSmooth(npc, targetCellName, targetPos, targetRot, opts, moduleName)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return false
        end
        if not npc or not targetPos then
            dbg("exteriorTravelSmooth ABORT nil npc or targetPos")
            return false
        end

        local npcId = npc.id
        if NPCState.isHostile(npcId) then
            dbg("exteriorTravelSmooth SKIP hostile npc=%s", tostring(npcId))
            return false
        end
        if C.Block.isBlocked(npcId) then
            dbg("exteriorTravelSmooth SKIP external-control-suspended npc=%s",
                tostring(npcId))
            return false
        end
        if skipSdpStatic(npc) then return false end
        if deferUntilStanding(npc, "exteriorTravelSmooth", { n = 5, targetCellName, targetPos, targetRot, opts, moduleName }, targetCellName) then return true end

        local currentCellName = ScheduleUtils.cellIdentity(npc.cell) or ""
        local targetIdentity = ScheduleUtils.canonicalIdentityString(targetCellName)

        local playerObserving = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
            .isObserved(npc, targetIdentity)

        local canSmooth = playerObserving
            and ScheduleUtils.parseExteriorGridIdentity(currentCellName) ~= nil
            and targetIdentity ~= nil
            and ScheduleUtils.parseExteriorGridIdentity(targetIdentity) ~= nil

        dbg("exteriorTravelSmooth npc=%s current='%s' target='%s' canSmooth=%s observing=%s",
            tostring(npcId), tostring(currentCellName), tostring(targetCellName),
            tostring(canSmooth), tostring(playerObserving))

        if not canSmooth then
            return Relocator.queueReturnSmooth(npc, targetCellName, targetPos, targetRot, opts) == true
        end



        Relocator.retireSupersededOwners(npcId, targetIdentity, "exterior_travel_start")
        ScheduleUtils.clearArrivalHandoffState(RelocatorState, npcId, npc, "exterior_travel_start")

        ScheduleUtils.clearSittingForRelocation(npc, "exterior_travel")
        npc:sendEvent("PC_ClearForSchedule", {})
        npc:sendEvent("PC_CancelSittingForNpc", { reason = "exterior_travel" })


        PCIntentStore.clearKey(npcId, "scheduleWander")

        local yaw = targetRot and targetRot:getYaw()




        local createdAt = ScheduleUtils.nowSeconds()
        local operationId = RelocatorState.nextOperationId("exttravel", npcId, createdAt)

        PCIntentStore.set(npcId, "pendingExteriorTravel", {
            targetPos = vectorToTable(targetPos),
            targetYaw = yaw,
            targetCell = targetIdentity,
            wanderPackage = opts and opts.wanderPackage or nil,
            static = opts and opts.static or nil,
            createdAt = createdAt,
            operationId = operationId,
        })
        RelocatorState.activeExteriorTravels[npcId] = {
            npc = npc,
            targetCell = targetIdentity,
            targetYaw = yaw,
            targetPos = targetPos,
            createdAt = createdAt,
            operationId = operationId,
            moduleName = moduleName,
            opts = opts,
        }

        NPCState.set(npcId, "traveling_to_destination")
        npc:sendEvent("PC_HTNIntentDirty", {})

        dbg("exteriorTravelSmooth START walk npc=%s -> '%s' pos=%s",
            tostring(npcId), tostring(targetIdentity), tostring(targetPos))
        return true
    end








    local function correlateExteriorTravelEvent(npcId, ev)
        local travel = RelocatorState.activeExteriorTravels[npcId]
        local intent = PCIntentStore.get(npcId)
        local stored = intent and intent.pendingExteriorTravel
        if ev.operationId ~= nil then
            if travel then
                if travel.operationId ~= ev.operationId then
                    return travel, stored, false
                end
                return travel, stored, true
            end
            if stored and stored.operationId == ev.operationId then
                return travel, stored, true
            end
            return travel, stored, false
        end
        return travel, stored, true
    end



    local function clearExteriorTravelOwnership(npcId, ev)
        local travel = RelocatorState.activeExteriorTravels[npcId]
        if travel and (ev.operationId == nil or travel.operationId == ev.operationId) then
            RelocatorState.activeExteriorTravels[npcId] = nil
        end
        do
            local intent = PCIntentStore.get(npcId)
            local stored = intent and intent.pendingExteriorTravel
            if stored and (ev.operationId == nil or stored.operationId == ev.operationId) then
                PCIntentStore.clearKey(npcId, "pendingExteriorTravel")
            end
        end
    end

    function Relocator.onExteriorTravelArrived(ev)
        if not ev or not ev.npc then
            dbg("onExteriorTravelArrived ABORT no npc")
            return
        end
        local npcId = ev.npc.id
        if C.Block.isBlocked(npcId) then
            dbg("onExteriorTravelArrived SKIP external-control-suspended npc=%s",
                tostring(npcId))
            return
        end
        local travel, _, correlated = correlateExteriorTravelEvent(npcId, ev)
        if not correlated then
            dbg("onExteriorTravelArrived IGNORE stale operation npc=%s evOp=%s",
                tostring(npcId), tostring(ev.operationId))
            return
        end
        dbg("onExteriorTravelArrived npc=%s target='%s'",
            tostring(npcId), tostring(ev.targetCell))
        RelocatorState.activeExteriorTravels[npcId] = nil
        RelocatorState.arrivingNpcs[npcId] = nil
        RelocatorState.pendingExteriorReturns[npcId] = nil


        do
            local intent = PCIntentStore.get(npcId)
            local cur = intent and intent.pendingExteriorTravel
            if cur and (ev.operationId == nil or cur.operationId == ev.operationId) then
                PCIntentStore.clearKey(npcId, "pendingExteriorTravel")
            end
        end



        local finalWander = nil
        if type(ev.wanderPackage) == "table" then
            finalWander = ev.wanderPackage
        elseif ev.static == true then
            finalWander = {
                type = "Wander",
                distance = 0,
                duration = 0,
                idle = WanderPackage.copyIdle(),
                isRepeat = true,
            }
        end
        if finalWander then
            PCIntentStore.set(npcId, "scheduleWander", finalWander)
        else
            PCIntentStore.clearKey(npcId, "scheduleWander")
        end
        RelocatorState.clearScheduleGraceFor(npcId, ScheduleUtils.canonicalIdentityString(
            ev.targetCell or (travel and travel.targetCell)), "exterior_travel_arrived")

        NPCState.set(npcId, "idle")
        ev.npc:sendEvent("PC_HTNIntentDirty", {})
    end




    function Relocator.hasCorrelatedExteriorTravel(npcId)
        if not npcId then return false end
        local travel = RelocatorState.activeExteriorTravels[npcId]
        local intent = PCIntentStore.getKey(npcId, "pendingExteriorTravel")
        return travel ~= nil
            and intent ~= nil
            and travel.operationId ~= nil
            and intent.operationId ~= nil
            and travel.operationId == intent.operationId
    end

    function Relocator.onExteriorTravelFailed(ev)
        if not ev or not ev.npc then
            dbg("onExteriorTravelFailed ABORT no npc")
            return
        end
        local npcId = ev.npc.id
        if C.Block.isBlocked(npcId) then
            dbg("onExteriorTravelFailed SKIP external-control-suspended npc=%s",
                tostring(npcId))
            return
        end
        local travel, _, correlated = correlateExteriorTravelEvent(npcId, ev)
        if not correlated then
            dbg("onExteriorTravelFailed IGNORE stale operation npc=%s evOp=%s reason=%s",
                tostring(npcId), tostring(ev.operationId), tostring(ev.reason))
            return
        end
        dbg("onExteriorTravelFailed npc=%s reason=%s forceRequested=%s",
            tostring(npcId), tostring(ev.reason), tostring(ev.forceRequested == true))

        local destIdentity = ScheduleUtils.canonicalIdentityString(
            ev.targetCell or (travel and travel.targetCell))

        if ev.forceRequested == true then



            local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId, destIdentity)
            if not mayForce then


                clearExteriorTravelOwnership(npcId, ev)
                if NPCState.get(npcId) == "traveling_to_destination" then
                    NPCState.clear(npcId)
                end
                dbg("exterior travel STALL (no force) npc=%s reason=%s policy=%s dist=%s",
                    tostring(npcId), tostring(ev.reason), tostring(forceReason), tostring(ev.distance))
                        if ScheduleUtils.isValidNpc(ev.npc) then
                            ev.npc:sendEvent("PC_HTNIntentDirty", {})
                        end
                        return
                    end



                    dbg("exterior travel FORCE PERMITTED npc=%s reason=%s policy=%s; global snap",
                        tostring(npcId), tostring(ev.reason), tostring(forceReason))
                    RelocatorState.activeExteriorTravels[npcId] = nil
                    do
                        local intent = PCIntentStore.get(npcId)
                        local cur = intent and intent.pendingExteriorTravel
                        if cur and (ev.operationId == nil or cur.operationId == ev.operationId) then
                            PCIntentStore.clearKey(npcId, "pendingExteriorTravel")
                        end
                    end

            local actor = ev.npc
            if not ScheduleUtils.isValidNpc(actor) then
                actor = ScheduleUtils.findNpcById(npcId)
            end
            local tpOk = false
            if actor and ev.targetPos then
                local rotOpts = nil
                if tonumber(ev.targetYaw) then
                    rotOpts = { rotation = util.transform.rotateZ(tonumber(ev.targetYaw)) }
                end
                tpOk = ScheduleUtils.safeTeleport(actor, destIdentity or "", ev.targetPos, rotOpts)
            end
            if not tpOk then



                warn("exterior travel forced snap TELEPORT FAILED npc=%s; terminating as failed relocation",
                    tostring(npcId))
                NPCState.clear(npcId)
                if actor and ScheduleUtils.isValidNpc(actor) then
                    actor:sendEvent("PC_HTNIntentDirty", {})
                end
                return
            end
            local refreshed = ScheduleUtils.findNpcById(npcId)
            if refreshed then actor = refreshed end

            local wanderPackage = ev.wanderPackage or (travel and travel.opts and travel.opts.wanderPackage)
            local static = ev.static
            if static == nil then static = travel and travel.opts and travel.opts.static end
            local finalWander = nil
            if type(wanderPackage) == "table" then
                finalWander = wanderPackage
            elseif static == true then
                finalWander = {
                    type = "Wander",
                    distance = 0,
                    duration = 0,
                    idle = WanderPackage.copyIdle(),
                    isRepeat = true,
                }
            end
            if finalWander then
                PCIntentStore.set(npcId, "scheduleWander", finalWander)
            else
                PCIntentStore.clearKey(npcId, "scheduleWander")
            end
            RelocatorState.clearScheduleGraceFor(npcId, destIdentity, "forced_exterior_snap")
            NPCState.set(npcId, "idle")
            if actor and ScheduleUtils.isValidNpc(actor) then
                actor:sendEvent("PC_HTNIntentDirty", {})
            end
            return
        end



        clearExteriorTravelOwnership(npcId, ev)
        NPCState.clear(npcId)
        if ScheduleUtils.isValidNpc(ev.npc) then
            ev.npc:sendEvent("PC_HTNIntentDirty", {})
        end
    end






    function Relocator.dispatchInstantExterior(npc, targetCellName, targetPos, targetRot, opts, moduleName)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not Config.SCHEDULE_MOVEMENT_ENABLED then return end
        if not npc or not targetPos then
            dbg("dispatchInstantExterior ABORT nil npc or targetPos")
            return
        end
        local npcId = npc.id
        if NPCState.isHostile(npcId) then
            dbg("dispatchInstantExterior SKIP hostile npc=%s", tostring(npcId))
            return
        end
        if C.Block.isBlocked(npcId) then
            dbg("dispatchInstantExterior SKIP external-control-suspended npc=%s",
                tostring(npcId))
            return
        end
        if skipSdpStatic(npc) then return end

        moduleName = moduleName or "JSONSchedule"
        opts = opts or {}






        local mayPlace, placeReason = RelocatorState.mayInstantPlace(npcId,
            ScheduleUtils.canonicalIdentityString(targetCellName), Relocator.isPlayerObservingNpc(npc),
            opts.allowInstant, opts.endpointProjection)
        if not mayPlace then
            dbg("dispatchInstantExterior SKIP npc=%s target='%s' (instant placement denied: %s)",
                tostring(npcId), tostring(targetCellName), tostring(placeReason))
            return false
        end

        dbg("dispatchInstantExterior START npc=%s target='%s' pos=%s",
            tostring(npcId), tostring(targetCellName), tostring(targetPos))



        Relocator.retireSupersededOwners(npcId,
            ScheduleUtils.canonicalIdentityString(targetCellName), "instant_exterior_start")

        RelocatorState.cancelPendingNavmeshForNpc(npcId)
        ScheduleUtils.clearArrivalHandoffState(RelocatorState, npcId, npc, "dispatchInstantExterior")


        ScheduleUtils.clearSittingForRelocation(npc, "dispatchInstantExterior", true)
        npc:sendEvent("PC_ClearForSchedule", {})

        local function tryTeleportToTarget(cellName)
            local refreshed = ScheduleUtils.findNpcById(npcId)
            if not ScheduleUtils.isValidNpc(refreshed) then
                npc = nil
                return false, false
            end
            local ok = ScheduleUtils.safeTeleport(refreshed, cellName or "", targetPos, { rotation = targetRot })
            if ok then


                local postTeleport = resolvePostTeleportNpc(npcId, nil)
                if postTeleport then
                    npc = postTeleport
                else
                    npc = nil
                end
            end
            return ok, npc ~= nil
        end

        local tpOk, handleAvailable = tryTeleportToTarget(targetCellName)
        if tpOk and not handleAvailable then
            setPendingExteriorReturn(npcId, opts)
            NPCState.set(npcId, "traveling_home")
            dbg("dispatchInstantExterior DEFER npc=%s (replacement handle unavailable after teleport)",
                tostring(npcId))
            return true
        end
        if not tpOk then
            dbg("dispatchInstantExterior teleport failed npc=%s; anchoring to exterior and retrying",
                tostring(npcId))
            if not ScheduleUtils.isValidNpc(npc) then
                dbg("dispatchInstantExterior DEFER npc=%s (no live handle before teleport)",
                    tostring(npcId))
                return false
            end
            local anchored = ScheduleUtils.anchorToExterior(npc)
            if anchored then
                tpOk, handleAvailable = tryTeleportToTarget("")
                if tpOk and not handleAvailable then
                    setPendingExteriorReturn(npcId, opts)
                    NPCState.set(npcId, "traveling_home")
                    dbg("dispatchInstantExterior DEFER npc=%s (replacement handle unavailable after retry)",
                        tostring(npcId))
                    return true
                end
            end
        end

        if not tpOk then
            warn("dispatchInstantExterior ABORT teleport failed npc=%s", tostring(npcId))
            return
        end




        local refreshed = resolvePostTeleportNpc(npcId, nil)
        if not refreshed then
            setPendingExteriorReturn(npcId, opts)
            NPCState.set(npcId, "traveling_home")
            dbg("dispatchInstantExterior DEFER npc=%s (no live handle before enable)", tostring(npcId))
            return true
        end
        npc = refreshed

        local enableOk = false
        if ScheduleUtils.isValidNpc(npc) then



            local alreadyEnabled = npc.enabled
            if alreadyEnabled then
                enableOk = true
            else
                enableOk = ScheduleUtils.safeSetEnabled(npc, true)
                if not enableOk then
                    local enableRefreshed = ScheduleUtils.findNpcById(npcId)
                    if enableRefreshed then
                        npc = enableRefreshed
                        enableOk = ScheduleUtils.safeSetEnabled(npc, true)
                    end
                end
            end
        end

        if not enableOk then
            warn("dispatchInstantExterior ABORT enable failed npc=%s", tostring(npcId))
            return
        end

        local finalWander = nil
        local static = opts.static
        if type(opts.wanderPackage) == "table" then
            finalWander = opts.wanderPackage
        elseif static then
            finalWander = {
                type = "Wander",
                distance = 0,
                duration = 0,
                idle = WanderPackage.copyIdle(),
                isRepeat = true,
            }
        end

        Materializer.finishScheduleArrival(npcId, npc, {
            startWander = true,
            wanderPackage = finalWander,
            static = static,
        })
        RelocatorState.clearScheduleGraceFor(npcId, ScheduleUtils.canonicalIdentityString(targetCellName),
            "instant_exterior_arrival")
        NPCState.set(npcId, "idle")
        npc:sendEvent("PC_HTNIntentDirty", {})

        dbg("dispatchInstantExterior DONE npc=%s target='%s' enabled=%s",
            tostring(npcId), tostring(targetCellName), tostring(npc.enabled))
    end

    function Relocator.onArrivalWalkComplete(ev)
        if not ev or not ev.npc then return end
        local npcId = ev.npc.id
        if C.Block.isBlocked(npcId) then
            dbg("onArrivalWalkComplete SKIP external-control-suspended npc=%s",
                tostring(npcId))
            return
        end
        if RelocatorState.arrivingNpcs[npcId] or RelocatorState.pendingExteriorReturns[npcId] then
            dbg("onArrivalWalkComplete npc=%s; terminal finalization deferred to PC_ArrivalComplete",
                tostring(npcId))
        end



        RelocatorState.pendingExteriorReturns[npcId] = nil
    end

    function Relocator.isInExteriorTravel(npcId)
        return RelocatorState.activeExteriorTravels[npcId] ~= nil
    end




    function Relocator.isArrivalWalkTo(npcId, targetPos, tolerance)
        if not npcId or not targetPos then return false end
        local arrival = RelocatorState.arrivingNpcs[npcId]
        local currentPos = arrival and arrival.targetPos or nil
        if not currentPos then
            local intent = PCIntentStore.get(npcId)
            currentPos = intent and intent.pendingArrivalWalk and intent.pendingArrivalWalk.slotPos or nil
        end
        if not currentPos then return false end
        local cx, cy, cz = tonumber(currentPos.x), tonumber(currentPos.y), tonumber(currentPos.z)
        local tx, ty, tz = tonumber(targetPos.x), tonumber(targetPos.y), tonumber(targetPos.z)
        if not (cx and cy and cz and tx and ty and tz) then return false end
        local dx = cx - tx
        local dy = cy - ty
        local dz = cz - tz
        local maxDist = tonumber(tolerance) or 192
        return (dx * dx + dy * dy + dz * dz) <= (maxDist * maxDist)
    end

    function Relocator.getExteriorTravelTarget(npcId)
        local t = RelocatorState.activeExteriorTravels[npcId]
        return t and t.targetCell or nil
    end



    function Relocator.redirectArrivalWalkIfDifferent(npcId, newTargetPos)
        if C.Block.isBlocked(npcId) then return false end
        local arrival = RelocatorState.arrivingNpcs[npcId]
        if not arrival then return false end
        if not arrival.targetPos or not newTargetPos then
            Relocator.releaseNpc(npcId)
            return true
        end
        local dist = (arrival.targetPos - newTargetPos):length()
        if dist > 192 then
            Relocator.releaseNpc(npcId)
            return true
        end
        return false
    end
end
