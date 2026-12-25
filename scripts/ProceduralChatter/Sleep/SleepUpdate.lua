


local SleepPoseGuard = require('scripts.ProceduralChatter.Sleep.SleepPoseGuard')
local SpatialIdentity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local core                 = require('openmw.core')
local util                 = require('openmw.util')
local ScheduleConfig       = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local TimeService          = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState             = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore        = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils                = require("scripts.ProceduralChatter.Shared.Utils")
local PCLog                = require("scripts.ProceduralChatter.Shared.PCLog")
local FurnitureRegistry    = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local Eligibility          = require("scripts.ProceduralChatter.Sleep.Eligibility")
local SittingGlobal        = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local WakeController       = require("scripts.ProceduralChatter.Sleep.WakeController")
local SleepState           = require("scripts.ProceduralChatter.Sleep.State")
local FramePlayer          = require("scripts.ProceduralChatter.Shared.FramePlayer")
local Endings              = require("scripts.ProceduralChatter.Chooser.Endings")

return function(SleepManager)
    local SleepUpdate = {}

    local function releaseStandBed(npcId, assigned, reason)
        PCLog.warn("[SleepManager] sit-to-bed claim released npc=%s reason=%s",
            tostring(npcId), tostring(reason))
        local claim = FurnitureRegistry.findByNpc(npcId)
        if claim and Utils.isObjValid(claim.obj) and tostring(claim.obj.id) == tostring(assigned.bedId) then
            FurnitureRegistry.releaseSlot(claim.obj, npcId)
        end
        SleepState.bedNpcs[npcId] = nil
        PCIntentStore.clearKey(npcId, 'assignedBed')
        local npc = Utils.resolveActorHandle(nil, npcId)
        if npc then
            npc:sendEvent('PC_RestoreHello', {})
            npc:sendEvent('PC_HTNIntentDirty', {})
        end
        Endings.ended(npcId, 'bed_released')
    end

    local function processStandClaim(npcId, standClaim)
        local assigned = PCIntentStore.getKey(npcId, 'assignedBed')
        if not assigned or PCIntentStore.hasKey(npcId, 'wakeRequest') then return end
        if not standClaim.reported then
            SleepState.queueStandClaim(npcId, standClaim)
        elseif standClaim.failed then
            releaseStandBed(npcId, assigned, standClaim.failed)
        elseif core.getSimulationTime() >= standClaim.settleBy then
            releaseStandBed(npcId, assigned, 'stand_settle_timeout')
        elseif not SleepPoseGuard.movementOwns(npcId) and SittingGlobal.isDepartureReady(npcId) then
            local npc = Utils.resolveActorHandle(nil, npcId)
            if npc then
                NPCState.set(npcId, 'pending_sleep')
                npc:sendEvent('PC_HTNIntentDirty', {})
                PCLog.debug("[SleepManager] sit-to-bed settle complete; bed movement armed npc=%s", tostring(npcId))
            else
                releaseStandBed(npcId, assigned, 'actor_gone')
            end
        else
            SleepState.queueStandClaim(npcId, standClaim)
        end
    end

    function SleepUpdate.onUpdate(dt)
        if not ScheduleConfig.SLEEP_MANAGER_ENABLED then return end
        local player = FramePlayer.get()
        if not player then return end
        local playerCell = FramePlayer.cell()


        if playerCell ~= SleepState.lastCell then
            SleepState.lastCell = playerCell
            SleepManager.onCellChange(playerCell)
            return
        end





        WakeController.sweepDeferredReturns(core.getSimulationTime())






        if (SleepState.standClaimTail or 0) > 0 then
            local visits = math.min(4, SleepState.standClaimTail - (SleepState.standClaimHead or 1) + 1)
            for _ = 1, visits do
                local head = SleepState.standClaimHead or 1
                local npcId = SleepState.standClaimQueue[head]
                SleepState.standClaimQueue[head] = nil
                SleepState.standClaimHead = head + 1
                local standClaim = SleepState.pendingStandClaims[npcId]
                if standClaim then
                    SleepState.pendingStandClaims[npcId] = nil
                    processStandClaim(npcId, standClaim)
                end
            end
            if SleepState.standClaimHead > SleepState.standClaimTail then
                SleepState.standClaimQueue = {}
                SleepState.standClaimHead, SleepState.standClaimTail = 1, 0
            end
        end

        local nowHour = TimeService.getHour()
        local nowHourInt = math.floor(nowHour) % 24
        if SleepState.prevHour == nil then
            WakeController.wakeOverdueSleepers(playerCell, nowHour, "initial_update")
        end
        SleepState.prevHour = nowHour

        WakeController.tickWakeWindow(playerCell, nowHour)
        WakeController.tickStagger(playerCell)
        if core.getSimulationTime() >= (SleepState.nextWakePruneAt or 0) then
            SleepState.nextWakePruneAt = core.getSimulationTime() + 5
            WakeController.pruneAbandonedWakes()
        end

        if TimeService.getPeriod() == "night" then
            if SleepState.lastNightReconcileHour ~= nowHourInt then
                SleepState.lastNightReconcileHour = nowHourInt
                SleepManager.reconcileSleepHour(playerCell)
            end
        else
            SleepState.lastNightReconcileHour = nil
        end


        for npcId, data in pairs(SleepState.bedNpcs) do
            local npc = data.npc
            if not Utils.isObjValid(npc) then


                local refreshed = Eligibility.refreshActorHandle(npcId, playerCell)
                if refreshed then
                    data.npc = refreshed
                    data.missingHandleTimer = nil
                    data.sleepEventPending = nil
                    if ScheduleConfig.DEBUG_MODE then
                        print(string.format("[SleepManager] Refreshed stale bed handle for npc=%s", tostring(npcId)))
                    end
                else
                    data.missingHandleTimer = (data.missingHandleTimer or 0) + dt
                    if data.missingHandleTimer >= 3.0 then
                        if Utils.isObjValid(data.bed) then FurnitureRegistry.releaseSlot(data.bed, npcId) end
                        if not PCIntentStore.hasKey(npcId, 'assignedBed')
                            and (NPCState.isSleeping(npcId) or NPCState.isPendingSleep(npcId)) then
                            NPCState.clear(npcId)
                        end
                        SleepState.bedNpcs[npcId] = nil
                        print(string.format(
                            "[SleepManager] Cleared bed entry for npc=%s (handle invalid, not found after grace)",
                            tostring(npcId)))
                    end
                end
            else
                data.missingHandleTimer = nil
                local assigned = PCIntentStore.getKey(npcId, 'assignedBed')
                local ownsBed = assigned and Utils.isObjValid(data.bed)
                    and tostring(assigned.bedId) == tostring(data.bed.id)
                    and SpatialIdentity.normalizeCellKey(npc.cell) == SpatialIdentity.normalizeCellKey(data.bed.cell)
                    and not PCIntentStore.hasKey(npcId, 'wakeRequest')
                    and not SleepPoseGuard.movementOwns(npcId)
                if not ownsBed then data.pendingPose = nil end
                if data.pendingPose and ownsBed then
                    local pending = data.pendingPose
                    local ok = Utils.tryTeleport(npc, npc.cell, pending.position, {
                        rotation = util.transform.rotateZ(pending.yaw or 0),
                        onGround = false,
                    })
                    if ok then
                        data.pendingPose = nil
                        data.currentPosition = pending.position
                        data.currentRotation = util.transform.rotateZ(pending.yaw or 0)
                        if pending.reason == "lerp_final" or pending.reason == "idle" or pending.reason == "teleport" then
                            data.seatedPosition = pending.position
                            data.seatedRotation = data.currentRotation
                        end
                    end
                end



            end
        end

        if SleepState.pendingWakePoses then
            for npcId, pending in pairs(SleepState.pendingWakePoses) do
                local npc = Utils.resolveActorHandle(pending.actor, npcId)
                if npc and SleepPoseGuard.wake(npc, pending, true) then
                    local opts = pending.yaw ~= nil and { rotation = util.transform.rotateZ(pending.yaw) } or nil
                    local ok = Utils.tryTeleport(npc, npc.cell, pending.position, opts)
                    if ok then
                        SleepState.pendingWakePoses[npcId] = nil
                    end
                else
                    SleepState.pendingWakePoses[npcId] = nil
                end
            end
        end
    end

    return SleepUpdate
end
