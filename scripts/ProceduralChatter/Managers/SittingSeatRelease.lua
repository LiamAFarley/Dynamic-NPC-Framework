

local core = require('openmw.core')
local types = require('openmw.types')
local util = require('openmw.util')
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingSeatRecovery = require("scripts.ProceduralChatter.Managers.SittingSeatRecovery")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local world

return function(SittingGlobal, runtime, Holds)
    local heldSeats = runtime.heldSeats
    local standAcceptedAt = runtime.standAcceptedAt
    local seatPoseRetryAt = runtime.seatPoseRetryAt
    local assignedNpcs = SittingState.assignedNpcs
    local conversationOverrides = SittingState.conversationOverrides
    local pendingStandTeleports = SittingState.pendingStandTeleports
    local STAND_SUPPRESS_SECONDS = 12
    local STAND_RETRY_SECONDS = 10
    local STAND_RETRY_COOLDOWN = 0.5


    local function standRetryAt(err)
        return core.getSimulationTime() + (Utils.isTeleportInFlight(err) and 0 or STAND_RETRY_COOLDOWN)
    end
    local clipExits = runtime.clipExits
    local clipExitToken = 0
    local sweepClipExits

    local CLIP_EXIT_SECONDS = 8
    local INSTANT_STAND_REASONS = { died = true, hostility = true, sitting_disabled = true }
    local SEAT_HOLD_SECONDS = 300

    local standWaiters = runtime.standWaiters

    local function standInFlight(npcId)
        if clipExits[npcId] or pendingStandTeleports[npcId] then return true end
        local intent = PCIntentStore.getKey(npcId, "assignedSeat")
        return intent ~= nil and intent.authoredTrackToken ~= nil and intent.exitRequested == true
    end



    function SittingGlobal.isStandingUp(npcId)
        return standInFlight(npcId)
    end

    function SittingGlobal.canTransferToBed(npcId, instant)
        if not standInFlight(npcId) then return true end
        local exiting = clipExits[npcId]
        return not instant and exiting ~= nil and not exiting.authored
            and not exiting.ev.departure and not exiting.ev.holdSeat and standWaiters[npcId] == nil
    end

    local function sameAuthoredExit(intent, exitIntent)
        return intent and exitIntent and intent.exitRequested and intent.authoredTrackToken == exitIntent.authoredTrackToken
            and intent.exitRequestToken == exitIntent.exitRequestToken
    end

    local function dropAuthoredExit(npcId, exitIntent)
        local intent = PCIntentStore.getKey(npcId, "assignedSeat")
        if sameAuthoredExit(intent, exitIntent) then
            intent.exitRequested = nil
            intent.exitRequestToken = nil
            PCIntentStore.set(npcId, "assignedSeat", intent)
            local npc = Utils.resolveActorHandle(nil, npcId)
            if npc and Utils.isObjValid(npc) then npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" }) end
        end
    end

    local function reportStand(waiter, npcId, ok, reason)
        local npc = waiter.npc
        if waiter.requestId and not Utils.isObjValid(npc) then
            npc = Utils.resolveActorHandle(nil, npcId)
        end
        if waiter.requestId and Utils.isObjValid(npc) then
            npc:sendEvent("PC_SeatStandResult", {
                requestId = waiter.requestId, npcId = npcId, ok = ok, reason = reason,
            })
        end
        if waiter.onResult then waiter.onResult(ok, reason) end
    end

    local function hasLocalStandRequester(npcId)
        for _, waiter in ipairs(standWaiters[npcId] or {}) do
            if waiter.requestId then return true end
        end
        return false
    end




    local function settleStand(npcId, failure, placementFailed)
        local waiters = standWaiters[npcId]
        if not waiters or (not placementFailed and standInFlight(npcId)) then return end
        standWaiters[npcId] = nil
        local ok = not placementFailed and assignedNpcs[npcId] == nil and not PCIntentStore.hasKey(npcId, "assignedSeat")
        local reason = not ok and failure or nil
        SittingLog.info("[SittingGlobal] stand report npc=%s ok=%s reason=%s requesters=%d", tostring(npcId),
            tostring(ok), tostring(reason), #waiters)
        for _, waiter in ipairs(waiters) do
            local held = heldSeats[npcId]
            local holdLost = ok and waiter.hold
                and (not held or tostring(held.runId) ~= tostring(waiter.hold.runId))
            local resultOk, resultReason = ok and not holdLost, holdLost and "stand_hold_unavailable" or reason
            if waiter.requesting then
                waiter.ok, waiter.reason = resultOk, resultReason
            else
                reportStand(waiter, npcId, resultOk, resultReason)
            end
        end
    end






    function SittingGlobal.forceRelease(npcId, handedOff)

        local hadSeat = assignedNpcs[npcId] ~= nil or PCIntentStore.getKey(npcId, "assignedSeat") ~= nil
            or FurnitureRegistry.findByNpc(npcId) ~= nil
        SittingGlobal.releaseSeatHold(npcId, "force_release")
        SittingGlobal.cancelSeatQuestion(npcId)
        standAcceptedAt[npcId] = nil
        conversationOverrides[npcId] = nil
        SittingState.recoverySuppressedUntil[npcId] = core.getSimulationTime() + STAND_SUPPRESS_SECONDS
        seatPoseRetryAt[npcId] = nil
        pendingStandTeleports[npcId] = nil
        FurnitureRegistry.releaseByNpc(npcId)
        assignedNpcs[npcId] = nil
        PCIntentStore.clearKey(npcId, "assignedSeat")


        local state = NPCState.get(npcId)
        if state == "sitting" or state == "traveling_to_seat" then
            NPCState.clear(npcId)
        end
        if hadSeat and not handedOff then
            require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, "seat_released")
        end
    end





    function SittingGlobal.finishFurnitureTransferToBed(npcId)
        FurnitureRegistry.finishPcTransfer(npcId)
        pendingStandTeleports[npcId] = nil
        assignedNpcs[npcId] = nil
        PCIntentStore.clearKey(npcId, "assignedSeat")
        conversationOverrides[npcId] = nil
        local live = NPCState.get(npcId)
        if live == "sitting" or live == "traveling_to_seat" then
            NPCState.clear(npcId)
        end
        local npc = Utils.resolveActorHandle(nil, npcId)
        if npc and Utils.isObjValid(npc) then
            npc:sendEvent("PC_SittingDisabled", {
                resetHTN = true,
                reason = "sit_to_bed",
            })
        end
    end




    local validateStandExit
    local resolveStandExit
    local tryClipExit

    function SittingGlobal.isDepartureReady(npcId)
        if pendingStandTeleports[npcId] or clipExits[npcId] then return false end
        local accepted = standAcceptedAt[npcId]
        if accepted and core.getSimulationTime() <= accepted then return false end
        standAcceptedAt[npcId] = nil
        if assignedNpcs[npcId] ~= nil then return false end



        if PCIntentStore.hasKey(npcId, "assignedSeat") then return false end
        local label = NPCState.get(npcId)
        if label == "sitting" or label == "traveling_to_seat" then return false end
        return true
    end

    local function ensureWorld()
        if not world then world = require('openmw.world') end
        return world
    end

    local function resolveStandStool(data, intent, reg)
        local stool = data and data.stool
        if stool and Utils.isObjValid(stool) then return stool end
        local stoolId = intent and intent.stoolId


        if reg and Utils.isObjValid(reg.obj)
            and (not stoolId or tostring(reg.obj.id) == tostring(stoolId)) then
            return reg.obj
        end
        if not stoolId then return nil end

        local id = tostring(stoolId)
        if id:sub(1, 7) ~= "FormId:" then id = "FormId:" .. id end
        local obj = ensureWorld().getObjectByFormId(id)
        if obj and obj:isValid() then return obj end
        return nil
    end




    function SittingGlobal.assignAuthoredSeat(npc, seat, trackToken)
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false, "sitting_disabled" end
        if not (npc and Utils.isObjValid(npc) and seat and seat.position and seat.exitPosition) then
            return false, "invalid_seat"
        end
        local previous = PCIntentStore.getKey(npc.id, "assignedSeat")
        if previous and previous.authoredTrackToken == trackToken then return true end
        if previous then
            SittingGlobal.onCancelSittingForNpc({ npc = npc, reason = "schedule_track", force = true })
            if PCIntentStore.hasKey(npc.id, "assignedSeat") then return false, "seat_release_pending" end
        end
        local finalPos = seat.position
        local exitPos = seat.exitPosition
        local intent = {
            authoredTrackToken = trackToken,
            hitPos = finalPos, finalPos = finalPos, finalYaw = seat.yaw,
            facingYaw = seat.yaw, approachPos = exitPos, exitPos = exitPos,
            exitYaw = seat.exitYaw or seat.yaw,
            animationId = seat.animation or "pcdbssit5", seatType = "authored",
        }
        assignedNpcs[npc.id] = {
            npc = npc, stool = nil, position = util.vector3(finalPos.x, finalPos.y, finalPos.z),
            visualAngle = seat.yaw, animationId = intent.animationId,
            authoredTrackToken = trackToken, since = core.getSimulationTime(),
        }
        PCIntentStore.set(npc.id, "assignedSeat", intent)
        NPCState.set(npc.id, "traveling_to_seat")
        npc:sendEvent("PC_CaptureNativeWanderIntent", {})
        npc:sendEvent("PC_ClearWander", {})
        npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
        SittingLog.info("[SittingGlobal] Authored schedule seat assigned npc=%s token=%s",
            tostring(npc.recordId), tostring(trackToken))
        return true
    end

    function SittingGlobal.releaseAuthoredSeat(npc, trackToken)
        if not (npc and npc.id) then return false end
        local intent = PCIntentStore.getKey(npc.id, "assignedSeat")
        if not (intent and intent.authoredTrackToken == trackToken) then return false end
        SittingGlobal.onCancelSittingForNpc({ npc = npc, reason = "schedule_track_end", force = true })
        return true
    end



    local function wasPosed(npc, data, intent)
        if data and (data.posePosition or data.seatedLocked) then return true end
        if NPCState.get(npc.id) == "sitting" then return true end
        if data then return false end
        local final = intent and intent.finalPos
        if not final then return false end
        local p = npc.position
        local dx, dy = p.x - final.x, p.y - final.y
        return math.sqrt(dx * dx + dy * dy) < SittingSeatUtils.RELOAD_SITTER_H_RADIUS
            and math.abs(p.z - final.z) < SittingSeatUtils.RELOAD_SITTER_V_RADIUS
    end

    function SittingGlobal.forceStandForDeparture(npcId)

        if heldSeats[npcId] then SittingGlobal.releaseSeatHold(npcId, "schedule_departure") end
        if pendingStandTeleports[npcId] then return end
        if standAcceptedAt[npcId] and core.getSimulationTime() <= standAcceptedAt[npcId] then return end
        standAcceptedAt[npcId] = nil
        seatPoseRetryAt[npcId] = nil
        local data = assignedNpcs[npcId]
        local intent = PCIntentStore.getKey(npcId, "assignedSeat")
        if intent and intent.authoredTrackToken then
            local npc = (data and Utils.isObjValid(data.npc) and data.npc) or Utils.resolveActorHandle(nil, npcId)
            if npc and Utils.isObjValid(npc) then
                SittingGlobal.onCancelSittingForNpc({ npc = npc, reason = "seat_departure", force = true })
            end
            return
        end
        local label = NPCState.get(npcId)
        local hadSeat = data ~= nil or intent ~= nil or label == "sitting" or label == "traveling_to_seat"
        local reg = FurnitureRegistry.findByNpc(npcId)
        local npc = (data and Utils.isObjValid(data.npc) and data.npc) or Utils.resolveActorHandle(nil, npcId)
        local stool = resolveStandStool(data, intent, reg)
        if clipExits[npcId] then return end
        if npc and tryClipExit(npc, { reason = "seat_departure", force = true, departure = true }, data, intent) then
            return
        end


        local function commitDeparture(actor, unposed)
            npc = actor or Utils.resolveActorHandle(nil, npcId)
            if data and assignedNpcs[npcId] ~= data then
                SittingLog.info("[SittingGlobal] deferred departure commit skipped (ownership changed) npc=%s",
                    tostring(npcId))
                return settleStand(npcId, "ownership_changed")
            end
            FurnitureRegistry.releaseByNpc(npcId)
            assignedNpcs[npcId] = nil
            conversationOverrides[npcId] = nil
            PCIntentStore.clearKey(npcId, "assignedSeat")
            local live = NPCState.get(npcId)
            if live == "sitting" or live == "traveling_to_seat" then
                NPCState.clear(npcId)
            end
            if not unposed then
                SittingState.recoverySuppressedUntil[npcId] = core.getSimulationTime() + STAND_SUPPRESS_SECONDS
            end



            if hadSeat and npc and Utils.isObjValid(npc) then
                local localStand = hasLocalStandRequester(npcId)
                npc:sendEvent("PC_SittingDisabled", {
                    resetHTN = not localStand,
                    reason = "seat_departure",
                })
                if localStand then npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" }) end
            end
            settleStand(npcId)
        end

        if npc and Utils.isObjValid(npc) and not wasPosed(npc, data, intent) then
            SittingLog.info("[SittingGlobal] departure dropped an unreached seat claim npc=%s", tostring(npc.recordId))
            return commitDeparture(npc, true)
        end
        if npc and stool then
            local standVec, standRot, source = resolveStandExit(npc, stool, nil, data, intent, reg)
            if standVec then
                local ok, err = Utils.tryTeleport(npc, npc.cell, standVec, { onGround = true, rotation = standRot })
                if ok then
                    SittingLog.info("[SittingGlobal] Placed actor at standExitPos for departure npc=%s source=%s",
                        tostring(npc.recordId), tostring(source))
                    standAcceptedAt[npcId] = core.getSimulationTime()
                    return commitDeparture()
                end
                SittingLog.warn("[SittingGlobal] Departure tryTeleport deferred/failed npc=%s err=%s; queueing retry",
                    tostring(npc.recordId), tostring(err))
                pendingStandTeleports[npcId] = {
                    cellKey = NPCState.currentCellNameForProfile(npc),
                    owner = data,
                    standVec = standVec,
                    standRot = standRot,
                    retryAt = standRetryAt(err),
                    deadline = core.getSimulationTime() + STAND_RETRY_SECONDS,
                    commit = commitDeparture,
                }
                return
            end
            if data then
                SittingLog.error("[SittingGlobal] No valid floor exit for departure npc=%s; sitting ownership retained",
                    tostring(npc.recordId))
                return settleStand(npcId, "no_floor_exit")
            end
        elseif data then
            SittingLog.error("[SittingGlobal] No valid floor exit for departure npc=%s; sitting ownership retained",
                tostring(npcId))
            return settleStand(npcId, "no_floor_exit")
        end
        commitDeparture()
    end









    local STAND_BED_SETTLE_SECONDS = 0.75
    local function bedTransferTeardown(npcId)
        local data = assignedNpcs[npcId]
        local intent = PCIntentStore.getKey(npcId, "assignedSeat")
        local reg = FurnitureRegistry.findByNpc(npcId)
        local npc = (data and Utils.isObjValid(data.npc) and data.npc) or Utils.resolveActorHandle(nil, npcId)
        if not (npc and Utils.isObjValid(npc)) then
            SittingLog.error("[SittingGlobal] sit-to-bed teardown: actor unavailable npc=%s", tostring(npcId))
            return false
        end
        local exiting = clipExits[npcId]
        if exiting then
            exiting.ev.transferToBed = true
            return "clip"
        end


        if intent and intent.authoredTrackToken then
            return SittingGlobal.onCancelSittingForNpc({
                npc = npc, reason = "sit_to_bed", transferToBed = true, force = true, instant = true,
            }) or false
        end
        local stool = resolveStandStool(data, intent, intent and intent.stoolId and reg or nil)
        if not stool then
            SittingLog.error("[SittingGlobal] sit-to-bed teardown: seat object not found npc=%s; seat kept",
                tostring(npc.recordId))
            return false
        end
        if tryClipExit(npc, { reason = "sit_to_bed", transferToBed = true, force = true }, data, intent) then
            return "clip"
        end
        local function commit()
            SittingGlobal.finishFurnitureTransferToBed(npcId)
            standAcceptedAt[npcId] = core.getSimulationTime() + STAND_BED_SETTLE_SECONDS
        end
        if not wasPosed(npc, data, intent) then
            SittingLog.info("[SittingGlobal] sit-to-bed teardown dropped an unreached seat claim npc=%s",
                tostring(npc.recordId))
            commit()
            return true
        end
        local standVec, standRot, source = resolveStandExit(npc, stool, nil, data, intent, reg)
        if standVec then
            local ok, err = Utils.tryTeleport(npc, npc.cell, standVec,
                { onGround = true, rotation = standRot })
            if ok then
                SittingLog.info("[SittingGlobal] sit-to-bed teardown placed at standExit npc=%s source=%s",
                    tostring(npc.recordId), tostring(source))
                commit()
                return true
            end
            SittingLog.warn("[SittingGlobal] sit-to-bed teardown teleport deferred npc=%s err=%s; queueing retry",
                tostring(npc.recordId), tostring(err))
            pendingStandTeleports[npcId] = {
                cellKey = NPCState.currentCellNameForProfile(npc),
                owner = data,
                standVec = standVec,
                standRot = standRot,
                retryAt = standRetryAt(err),
                deadline = core.getSimulationTime() + STAND_RETRY_SECONDS,
                commit = commit,
            }
            return false
        end
        SittingLog.error("[SittingGlobal] sit-to-bed teardown: no stand exit npc=%s stool=%s; seat kept",
            tostring(npc.recordId), tostring(stool.recordId))
        return false
    end


    function SittingGlobal.standTeardownForBedTransfer(npcId, onResult)
        if onResult then
            local waiters = standWaiters[npcId] or {}
            standWaiters[npcId] = waiters
            waiters[#waiters + 1] = { onResult = onResult }
            SittingLog.info("[SittingGlobal] stand request npc=%s reason=sit_to_bed", tostring(npcId))
        end
        local result = bedTransferTeardown(npcId)
        settleStand(npcId, "refused")
        return result
    end

    local function retryPendingStandTeleports()
        sweepClipExits()
        local now = core.getSimulationTime()
        for npcId, pending in pairs(pendingStandTeleports) do
            local npc = Utils.resolveActorHandle(nil, npcId)
            if not npc or not Utils.isObjValid(npc)
                or NPCState.currentCellNameForProfile(npc) ~= pending.cellKey
                or assignedNpcs[npcId] ~= pending.owner
                or (pending.authoredExit and not sameAuthoredExit(
                    PCIntentStore.getKey(npcId, "assignedSeat"), pending.authoredExit)) then
                pendingStandTeleports[npcId] = nil
                dropAuthoredExit(npcId, pending.authoredExit)
                settleStand(npcId, "interrupted", true)
            elseif now >= pending.retryAt then
                local ok, err = Utils.tryTeleport(npc, npc.cell, pending.standVec, {
                    onGround = true, rotation = pending.standRot,
                })
                if ok then
                    pendingStandTeleports[npcId] = nil
                    standAcceptedAt[npcId] = now
                    pending.commit(npc)
                elseif now >= pending.deadline then


                    SittingLog.error("[SittingGlobal] stand placement timed out npc=%s err=%s; ownership retained",
                        tostring(npc.recordId), tostring(err))
                    pendingStandTeleports[npcId] = nil
                    dropAuthoredExit(npcId, pending.authoredExit)
                    settleStand(npcId, "placement_timeout", true)
                else
                    pending.retryAt = standRetryAt(err)
                end
            end
        end

        if next(standWaiters) ~= nil then
            local ids = {}
            for npcId in pairs(standWaiters) do ids[#ids + 1] = npcId end
            for _, npcId in ipairs(ids) do settleStand(npcId, "seat_kept") end
        end
    end

    local function interruptPendingStandTeleports()
        for npcId, pending in pairs(pendingStandTeleports) do
            pendingStandTeleports[npcId] = nil
            dropAuthoredExit(npcId, pending.authoredExit)
            settleStand(npcId, "interrupted", true)
        end
    end






    function SittingGlobal.teardownDisabled(cell, reason)
        local ids = {}
        for npcId in pairs(assignedNpcs) do ids[npcId] = true end
        for npcId in pairs(pendingStandTeleports) do ids[npcId] = true end
        for _, npc in ipairs(Utils.collectCellNpcs(cell, { useActiveActors = false })) do
            if PCIntentStore.hasKey(npc.id, "assignedSeat") then ids[npc.id] = true end
        end
        SittingGlobal.restoreMovedChairs()
        local count = 0
        for npcId in pairs(ids) do
            count = count + 1
            SittingGlobal.releaseSeatHold(npcId, "sitting_disabled")
            SittingGlobal.cancelSeatQuestion(npcId)
            local npc = Utils.resolveActorHandle(nil, npcId)
            if npc and Utils.isObjValid(npc) then
                SittingGlobal.onCancelSittingForNpc({
                    npc = npc, reason = reason or "sitting_disabled", force = true, instant = true,
                })
            else
                SittingGlobal.forceRelease(npcId)
            end
        end
        return count
    end










    validateStandExit = function(stool, candidate, refFloorZ, requireClearance)
        return SittingSeatRecovery.validateStandExit(stool, candidate, refFloorZ, requireClearance)
    end



    resolveStandExit = function(npc, stool, evPos, assigned, intent, reg)
        if not (stool and Utils.isObjValid(stool)) then return nil end
        local rawExit = FurnitureRegistry.getExitPos(stool, npc.id)
            or (assigned and assigned.exitPos)
            or (intent and intent.exitPos)
        local slotIndex = (assigned and assigned.slotIndex)
            or (intent and intent.slotIndex)
        local fallbackFacing = assigned and assigned.facingDirection
        local entrancePos = SittingSeatUtils.resolveSeatEntrancePos(stool, slotIndex, fallbackFacing)
        local anchorPos = (assigned and assigned.entryAnchor) or (intent and intent.entryAnchor)




        local refFloorZ = SittingSeatUtils.floorReferenceZ(stool, rawExit, entrancePos, evPos, anchorPos)
        local standRot = (assigned and assigned.npcStandingRot)
            or (intent and intent.exitYaw and util.transform.rotateZ(intent.exitYaw))
            or nil
        local okExit, vExit = validateStandExit(stool, rawExit, refFloorZ, true)
        if not okExit then
            okExit, vExit = validateStandExit(stool, entrancePos, refFloorZ, true)
        end
        if not okExit then


            local okAnchor, vAnchor = validateStandExit(stool, anchorPos, refFloorZ, false)
            if not okAnchor then return nil end
            return vAnchor, standRot, "entry_anchor_no_floor_ref"
        end
        local okEv, vEv = validateStandExit(stool, evPos, refFloorZ, false)
        if okEv then return vEv, standRot, "entry_anchor_ev" end
        local okAnchor, vAnchor = validateStandExit(stool, anchorPos, refFloorZ, false)
        if okAnchor then return vAnchor, standRot, "entry_anchor_intent" end
        local okRef, vRef = validateStandExit(stool, vExit, refFloorZ, true)
        if okRef then return vRef, standRot, rawExit and "seat_exit" or "entrance_rule_fallback" end
        return nil
    end





    local function commitStandUp(npc, ev, assignedData, assignedIntent, unposed)
        local current = PCIntentStore.getKey(npc.id, "assignedSeat")
        local intentChanged = assignedData == nil and assignedIntent ~= nil
            and (not current or current.stoolId ~= assignedIntent.stoolId
                or current.slotIndex ~= assignedIntent.slotIndex
                or current.authoredTrackToken ~= assignedIntent.authoredTrackToken)
        if assignedNpcs[npc.id] ~= assignedData or intentChanged then
            SittingLog.info("[SittingGlobal] deferred stand-up commit skipped (ownership changed) npc=%s",
                tostring(npc.id))
            return settleStand(npc.id, "ownership_changed")
        end
        if ev.transferToBed then
            SittingGlobal.finishFurnitureTransferToBed(npc.id)
            standAcceptedAt[npc.id] = core.getSimulationTime() + STAND_BED_SETTLE_SECONDS
            return settleStand(npc.id)
        end
        if ev.holdSeat and ScheduleConfig.SITTING_GLOBAL_ENABLED and not NPCState.scheduleMovementIntent(npc.id) then


            local seconds = tonumber(ev.holdSeconds) or SEAT_HOLD_SECONDS
            local expiresAt = core.getSimulationTime() + seconds
            if FurnitureRegistry.markHeldByNpc(npc.id, expiresAt, ev.holdKind or "sequence") then
                heldSeats[npc.id] = {
                    expiresAt = expiresAt,
                    runId = ev.runId,
                    kind = ev.holdKind or "sequence",
                    createdAt = core.getSimulationTime(),
                    cellKey = NPCState.currentCellNameForProfile(npc),

                    seat = assignedIntent,
                }
                Holds.publishSeatHold(npc.id, heldSeats[npc.id])
                SittingLog.info("[SittingGlobal] seat hold npc=%s seconds=%s runId=%s", tostring(npc.id),
                    tostring(seconds), tostring(ev.runId))
            else
                FurnitureRegistry.releaseByNpc(npc.id)
            end
        else


            FurnitureRegistry.releaseByNpc(npc.id, ev.force == true)
        end
        local label = NPCState.get(npc.id)


        if (not ev.departure and not unposed) or label == "sitting" or label == "traveling_to_seat" then
            NPCState.clear(npc.id)
        end
        assignedNpcs[npc.id] = nil
        PCIntentStore.clearKey(npc.id, "assignedSeat")
        PCIntentStore.clearKey(npc.id, "preActivityPos")
        if not unposed then

            SittingState.recoverySuppressedUntil[npc.id] = core.getSimulationTime() + STAND_SUPPRESS_SECONDS
        end

        if unposed then


            npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
        else

            local localStand = hasLocalStandRequester(npc.id)
            npc:sendEvent("PC_SittingDisabled", {
                resetHTN = not localStand,
                reason = ev.reason or "stand_up",
                animationId = assignedData and assignedData.animationId
                    or (assignedIntent and assignedIntent.animationId or nil),
            })
            if localStand then npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" }) end
        end


        local requested = ev.reason == "schedule_routine"
            or (standWaiters[npc.id] ~= nil and #standWaiters[npc.id] > 0)
        local handedOn = ev.onStandComplete ~= nil and ev.onStandComplete() == true
        if not (requested or handedOn) then
            require('scripts.ProceduralChatter.Chooser.Endings').ended(npc.id, "stood_up")
        end
        if ev.reason == "schedule_routine" then
            core.sendGlobalEvent("PC_ScheduleRoutineSeatReleased", { npcId = npc.id })
        end
        settleStand(npc.id)
    end


    local function placeAndCommit(npc, ev, assignedData, assignedIntent)

        SittingGlobal.onSeatChairRelease({ npcId = npc.id })
        if ev.reason ~= "died" then
            local reg = FurnitureRegistry.findByNpc(npc.id)
            local stool = resolveStandStool(assignedData, assignedIntent,
                (not ev.transferToBed or (assignedIntent and assignedIntent.stoolId)) and reg or nil)
            if ev.transferToBed and not stool then
                SittingLog.error("[SittingGlobal] sit-to-bed teardown: seat object not found npc=%s; seat kept",
                    tostring(npc.recordId))
                return settleStand(npc.id, "seat_object_missing")
            end
            if stool and not ev.snapTo and not wasPosed(npc, assignedData, assignedIntent) then
                SittingLog.info("[SittingGlobal] stand-up dropped an unreached seat claim npc=%s stool=%s",
                    tostring(npc.recordId), tostring(stool.recordId))
                commitStandUp(npc, ev, assignedData, assignedIntent, true)
                return
            end
            if stool then

                local standVec, standRot, source
                if ev.snapTo then


                    standVec, standRot, source = ev.snapTo.pos, ev.snapTo.rot, "teardown_snap"
                else
                    standVec, standRot, source = resolveStandExit(
                        npc, stool, ev.standExitPos, assignedData, assignedIntent, reg)
                end

                if standVec then
                    local ok, err = Utils.tryTeleport(npc, npc.cell, standVec, { onGround = true, rotation = standRot })
                    if ok then
                        SittingLog.info("[SittingGlobal] Placed actor at standExitPos npc=%s stool=%s source=%s pos=(%.1f,%.1f,%.1f)",
                            tostring(npc.recordId), tostring(stool.recordId), source, standVec.x, standVec.y, standVec.z)
                        pendingStandTeleports[npc.id] = nil
                        standAcceptedAt[npc.id] = core.getSimulationTime()
                        commitStandUp(npc, ev, assignedData, assignedIntent)
                        return
                    end



                    SittingLog.warn("[SittingGlobal] Stand-up tryTeleport deferred/failed npc=%s stool=%s err=%s; queueing retry",
                        tostring(npc.recordId), tostring(stool.recordId), tostring(err))
                    pendingStandTeleports[npc.id] = {
                        cellKey = NPCState.currentCellNameForProfile(npc),
                        owner = assignedData,
                        standVec = standVec,
                        standRot = standRot,
                        retryAt = standRetryAt(err),
                        deadline = core.getSimulationTime() + STAND_RETRY_SECONDS,
                        stoolRecordId = stool.recordId,
                        ev = ev,
                        commit = function(actor) commitStandUp(actor, ev, assignedData, assignedIntent) end,
                    }
                    return
                end
                SittingLog.error("[SittingGlobal] No valid floor exit found npc=%s stool=%s; sitting ownership retained",
                    tostring(npc.recordId), tostring(stool.recordId))
                return settleStand(npc.id, "no_floor_exit")
            end
        end

        commitStandUp(npc, ev, assignedData, assignedIntent)
    end

    local function isInstantStandUp(ev)
        return ev.instant == true or ev.snapTo ~= nil or INSTANT_STAND_REASONS[ev.reason] == true
    end



    local function wantsClipExit(ev, npc, assignedData, assignedIntent)
        if isInstantStandUp(ev) or runtime.waitMenuPaused then return false end
        if not (assignedData and assignedData.seatedLocked and assignedIntent and assignedIntent.entry) then
            return false
        end
        return types.Actor.isInActorsProcessingRange(npc)
    end

    tryClipExit = function(npc, ev, assignedData, assignedIntent)
        if not wantsClipExit(ev, npc, assignedData, assignedIntent) then return false end
        clipExitToken = clipExitToken + 1
        clipExits[npc.id] = {
            npc = npc, ev = ev, data = assignedData, intent = assignedIntent,
            token = clipExitToken, deadline = core.getSimulationTime() + CLIP_EXIT_SECONDS,
        }
        npc:sendEvent("PC_SeatClipExit", { token = clipExitToken, seat = assignedIntent })
        return true
    end

    local function placeAuthoredExit(npc, ev, data, intent)
        local standVec = SittingSeatUtils.tableToVec3(intent.exitPos)
        if not standVec then
            dropAuthoredExit(npc.id, intent)
            SittingLog.error("[SittingGlobal] Authored seat has no floor exit npc=%s", tostring(npc.recordId))
            settleStand(npc.id, "no_floor_exit", true)
            return false
        end
        local standRot = util.transform.rotateZ(intent.exitYaw or intent.finalYaw or 0)
        local ok, err = Utils.tryTeleport(npc, npc.cell, standVec,
            { onGround = true, rotation = standRot })
        if not ok then
            pendingStandTeleports[npc.id] = {
                cellKey = NPCState.currentCellNameForProfile(npc), owner = data,
                standVec = standVec, standRot = standRot, authoredExit = intent,
                retryAt = standRetryAt(err),
                deadline = core.getSimulationTime() + STAND_RETRY_SECONDS,
                commit = function(actor) commitStandUp(actor, ev, data, intent) end,
            }
            SittingLog.warn("[SittingGlobal] Authored seat final exit deferred npc=%s err=%s",
                tostring(npc.recordId), tostring(err))
            return "pending"
        end
        standAcceptedAt[npc.id] = core.getSimulationTime()
        commitStandUp(npc, ev, data, intent)
        return true
    end

    local function endClipExit(npcId, exiting, standNow)
        clipExits[npcId] = nil
        local npc = exiting.npc
        if exiting.authored then
            local current = PCIntentStore.getKey(npcId, "assignedSeat")
            if standNow and Utils.isObjValid(npc) and sameAuthoredExit(current, exiting.intent)
                and NPCState.currentCellNameForProfile(npc) == exiting.cellKey
                and assignedNpcs[npcId] == exiting.data then
                placeAuthoredExit(npc, exiting.ev, exiting.data, current)
            else
                dropAuthoredExit(npcId, exiting.intent)
                settleStand(npcId, "interrupted", true)
            end
            return
        end
        if not Utils.isObjValid(npc) then
            settleStand(npcId, "interrupted", true)
            return
        end
        npc:sendEvent("PC_SeatClipExitCancel", { token = exiting.token })
        if standNow and assignedNpcs[npcId] == exiting.data then
            placeAndCommit(npc, exiting.ev, exiting.data, exiting.intent)
        elseif standNow then
            settleStand(npcId, "interrupted", true)
        end
    end


    function SittingGlobal.flushClipExits()
        for npcId, exiting in pairs(clipExits) do endClipExit(npcId, exiting, true) end
    end

    sweepClipExits = function()
        if next(clipExits) == nil then return end
        local now = core.getSimulationTime()
        for npcId, exiting in pairs(clipExits) do
            if now >= exiting.deadline or assignedNpcs[npcId] ~= exiting.data or not Utils.isObjValid(exiting.npc) then
                endClipExit(npcId, exiting, true)
            end
        end
    end

    function SittingGlobal.onSeatClipExitComplete(ev)
        local exiting = ev and ev.npcId and clipExits[ev.npcId]
        if not exiting or exiting.authored or exiting.token ~= ev.token then return end
        if ev.failed or not Utils.isObjValid(exiting.npc) then
            endClipExit(ev.npcId, exiting, true)
            return
        end
        clipExits[ev.npcId] = nil
        SittingGlobal.onSeatChairRelease({ npcId = ev.npcId })
        standAcceptedAt[ev.npcId] = core.getSimulationTime()
        commitStandUp(exiting.npc, exiting.ev, exiting.data, exiting.intent)
    end




    function SittingGlobal.onCancelSittingForNpc(ev)
        local npc = ev and ev.npc
        if not npc or not npc.id then return end
        if pendingStandTeleports[npc.id] then return end
        if standAcceptedAt[npc.id] and core.getSimulationTime() <= standAcceptedAt[npc.id] then return end
        standAcceptedAt[npc.id] = nil
        local standRequest = {}
        for key, value in pairs(ev) do if key ~= "npc" then standRequest[key] = value end end
        ev = standRequest
        local assignedData = assignedNpcs[npc.id]
        local assignedIntent = PCIntentStore.getKey(npc.id, "assignedSeat")
        local exiting = clipExits[npc.id]
        if assignedIntent and assignedIntent.authoredTrackToken and ev.reason ~= "died" then
            if exiting then
                if isInstantStandUp(ev) or runtime.waitMenuPaused then endClipExit(npc.id, exiting, true) end
                return
            end
            clipExitToken = clipExitToken + 1
            assignedIntent.exitRequested = true
            assignedIntent.exitRequestToken = clipExitToken
            PCIntentStore.set(npc.id, "assignedSeat", assignedIntent)
            npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
            if isInstantStandUp(ev) or runtime.waitMenuPaused or NPCState.scheduleMovementIntent(npc.id) then
                return placeAuthoredExit(npc, ev, assignedData, assignedIntent)
            else
                clipExits[npc.id] = {
                    authored = true, npc = npc, ev = ev, data = assignedData, intent = assignedIntent,
                    cellKey = NPCState.currentCellNameForProfile(npc),
                    token = clipExitToken, deadline = core.getSimulationTime() + CLIP_EXIT_SECONDS,
                }
            end
            return
        end

        if exiting then
            if not isInstantStandUp(ev) then return end
            endClipExit(npc.id, exiting, false)
            placeAndCommit(npc, ev, exiting.data, exiting.intent)
            return
        end
        if tryClipExit(npc, ev, assignedData, assignedIntent) then return end
        placeAndCommit(npc, ev, assignedData, assignedIntent)
    end

    function SittingGlobal.onAuthoredSeatExitComplete(ev)
        if not (ev and ev.npcId and ev.trackToken) then return end
        local exiting = clipExits[ev.npcId]
        if exiting then
            if exiting.authored and exiting.token == ev.requestToken
                and exiting.intent.authoredTrackToken == ev.trackToken then
                endClipExit(ev.npcId, exiting, true)
            end
            return
        end
        if pendingStandTeleports[ev.npcId] then return end
        local intent = PCIntentStore.getKey(ev.npcId, "assignedSeat")
        if not (intent and intent.authoredTrackToken == ev.trackToken and intent.exitRequested
            and intent.exitRequestToken == ev.requestToken) then return end
        local npc = Utils.resolveActorHandle(nil, ev.npcId)
        if npc and Utils.isObjValid(npc) then
            placeAuthoredExit(npc, { reason = "schedule_track_end", force = true }, assignedNpcs[ev.npcId], intent)
        end
    end

    local function resumeAuthoredSeatExit(npc)
        local intent = PCIntentStore.getKey(npc.id, "assignedSeat")
        if intent and intent.authoredTrackToken and intent.exitRequested
            and not clipExits[npc.id] and not pendingStandTeleports[npc.id] then
            SittingGlobal.onCancelSittingForNpc({ npc = npc, reason = "schedule_track_end", force = true })
        end
    end







    function SittingGlobal.requestStand(npc, options)
        if not (npc and Utils.isObjValid(npc)) then return false, "invalid_actor" end
        local npcId = npc.id

        if options.yieldToSchedule and NPCState.scheduleMovementIntent(npcId) then
            return false, "schedule_movement"
        end
        local intent = PCIntentStore.getKey(npcId, "assignedSeat")
        if options.holdSeat and intent and intent.authoredTrackToken then return false, "stand_hold_unavailable" end
        local inFlight = clipExits[npcId] or pendingStandTeleports[npcId]
        if inFlight and options.holdSeat then
            local current = inFlight.ev
            if not current or current.departure or current.transferToBed or inFlight.authored
                or NPCState.scheduleMovementIntent(npcId) then
                return false, "stand_hold_unavailable"
            end
            if current.holdSeat and tostring(current.runId) ~= tostring(options.runId) then
                return false, "stand_hold_conflict"
            end
            current.holdSeat, current.holdKind, current.holdSeconds = true, options.holdKind, options.holdSeconds
            current.runId, current.runDefinition = options.runId, options.runDefinition
        end
        local waiters = standWaiters[npcId] or {}
        standWaiters[npcId] = waiters
        local waiter = {
            onResult = options.onResult, requestId = options.requestId, npc = npc, requesting = true,
            hold = inFlight and options.holdSeat and { runId = options.runId } or nil,
        }
        local label = NPCState.get(npcId)
        if not (inFlight or options.departure or intent or assignedNpcs[npcId]
            or label == "sitting" or label == "traveling_to_seat") then
            reportStand(waiter, npcId, true)
            return true
        end
        waiters[#waiters + 1] = waiter
        SittingLog.info("[SittingGlobal] stand request npc=%s reason=%s", tostring(npc.recordId),
            tostring(options.departure and "departure" or options.reason))
        if options.departure then
            SittingGlobal.forceStandForDeparture(npcId)
        elseif not inFlight then
            local ev = { npc = npc }
            for key, value in pairs(options) do
                if key ~= "onResult" and key ~= "requestId" and key ~= "yieldToSchedule" then ev[key] = value end
            end
            SittingGlobal.onCancelSittingForNpc(ev)
        end
        if waiter.ok == nil and not standInFlight(npcId) then
            settleStand(npcId, "refused")
        end
        waiter.requesting = nil
        if waiter.ok == false then return false, waiter.reason end
        if waiter.ok then reportStand(waiter, npcId, true) end
        return true
    end


    function SittingGlobal.onStandRequest(ev)
        if not ev then return end
        local npc = Utils.resolveActorHandle(ev.npc, ev.npcId)
        if not (npc and Utils.isObjValid(npc)) then return end
        local options = {}
        for key, value in pairs(ev) do if key ~= "npc" then options[key] = value end end
        local accepted, reason = SittingGlobal.requestStand(npc, options)
        if not accepted then
            npc:sendEvent("PC_SeatStandResult", { requestId = ev.requestId, npcId = npc.id, ok = false, reason = reason })
        end
    end

    return {
        retryPendingStandTeleports = retryPendingStandTeleports,
        interruptPendingStandTeleports = interruptPendingStandTeleports,
        resumeAuthoredSeatExit = resumeAuthoredSeatExit,
    }
end
