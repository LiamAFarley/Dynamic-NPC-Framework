














local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local storage = require('openmw.storage')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local selfActor = require('openmw.self')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local EngineSimulation = require("scripts.ProceduralChatter.Local.EngineSimulation")

local SequenceReturnOperator = mc.class("SequenceReturnOperator", IOperator)

local ARRIVE_THRESHOLD = 60
local ARRIVE_Z_TOLERANCE = 64
local WALK_TIMEOUT = 30
local STUCK_MULT = 2
local STUCK_SECONDS = 2.5
local PROGRESS_EPSILON = 5





local ORIENT_THRESHOLD_DEGREES = 10
local ORIENT_SPEED = 5.0
local ORIENT_TIMEOUT = 5




local SEAT_RETURN_CLAIM_WINDOW = 5

local seatHoldSection = storage.globalSection("PC_SeatHolds")

local function dbg(fmt, ...)
    local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
    if ScheduleConfig.DEBUG_MODE then
        print(string.format("[SequenceReturnOperator] " .. fmt, ...))
    end
end

local function horizontalDist(a, b)
    local dx = a.x - b.x
    local dy = a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function wrappedYawError(targetYaw)
    if targetYaw == nil then return 0 end
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local current = math.atan2(fwd.x, fwd.y)
    local diff = targetYaw - current
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end

local function toVec3(t)
    if not t then return nil end
    if t.x and t.y and t.z then
        return util.vector3(t.x, t.y, t.z)
    end
    return t
end

local function readSeatHold(npcId)
    if not npcId then return nil end


    local row = seatHoldSection:getCopy(tostring(npcId))
    if type(row) ~= "table" then return nil end
    return row
end

local function seatHoldAlive(row, now)
    return row ~= nil and now < (tonumber(row.expiresAt) or 0)
end


local function releaseSeatHold(npcId, reason, seatReturn)
    if not npcId then return end
    core.sendGlobalEvent("PC_SeatHoldRelease", {
        npcId = npcId,
        reason = reason or "sequence_return",
        runId = seatReturn and seatReturn.runId or nil,
    })
end



local function hasOwnershipConflict(ctx)
    if require("scripts.ProceduralChatter.State.HTN.PCIntentStore").firstOwnerKey(ctx.intent or {}, "sequenceReturn") then
        return true
    end
    local npcId = ctx.npc and ctx.npc.id
    if npcId then
        local state = NPCState.get(npcId)
        if state == "hostile" or state == "sleeping" or state == "pending_sleep" or state == "waking" then
            return true
        end
    end
    return false
end




function SequenceReturnOperator:_succeed(ctx, restorePackage)
    if self.completionReported then return ETaskStatus.Success end
    self.completionReported = true

    selfActor.controls.yawChange = 0
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    HTNActivityBridge.restoreHello()

    if restorePackage and not hasOwnershipConflict(ctx) then
        core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "idle" })



        HTNActivityBridge.restorePostActivityWander()
    end

    core.sendGlobalEvent("PC_HTNIntentCompleted", {
        npcId = ctx.npc.id,
        key = "sequenceReturn",
        reason = "completed",
        runId = self.runId,
        returnCreatedAt = self.owner and self.owner.value and self.owner.value.createdAt,
        deferWaitRestore = self.deferWaitRestore,
        waitToken = self.waitToken,
        outcome = self.outcome,
    })
    return ETaskStatus.Success
end



function SequenceReturnOperator:_completeAtAnchor(ctx)
    self.outcome.reached = true
    ai.removePackages("Wander")
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    if not self.returnYaw then
        self.outcome.orientationSkipped = true
        return self:_succeed(ctx, true)
    end
    self.orienting = true
    self.orientStartedAt = core.getSimulationTime()
    return ETaskStatus.Continue
end


function SequenceReturnOperator:_finishRestore(ctx)
    self.orienting = false
    selfActor.controls.yawChange = 0
    return self:_succeed(ctx, true)
end





function SequenceReturnOperator:_queueAnchorTeleport(ctx, reason, dist)
    PCLog.info("[SequenceReturnOperator] %s npc=%s dist=%.1f source=%s; placing on anchor",
        reason, tostring(ctx.npc.recordId), dist or -1, tostring(self.outcome.anchorSource))
    ai.removePackages("Travel")
    ai.removePackages("Wander")
    HTNActivityBridge.clearTargetedTravel()
    self.outcome.teleportReason = reason
    self.completeAfterTeleport = true
    self.instantReturnQueuedAt = core.getSimulationTime()
    require('scripts.ProceduralChatter.Shared.Utils').requestTeleport(ctx.npc, ctx.npc.cell, self.anchorPos, {
        stopMovement = true, reason = reason,
    })
    return ETaskStatus.Continue
end


local function pastDeadline(deadline)
    deadline = tonumber(deadline)
    return deadline ~= nil and core.getGameTime() >= deadline
end




function SequenceReturnOperator:_beginAnchorReturn(ctx)
    local anchor = self.anchor
    if type(anchor) ~= "table" then
        dbg("npc=%s sequence return has no anchor; restoring in place", tostring(ctx.npc.recordId))
        return self:_succeed(ctx, true)
    end

    local pos = toVec3(anchor)
    if not pos then
        return self:_succeed(ctx, true)
    end





    if anchor.cellKey ~= nil
        and tostring(anchor.cellKey) ~= tostring(NPCState.currentCellNameForProfile(ctx.npc)) then
        dbg("npc=%s sequence return anchor is in another cell; restoring in place",
            tostring(ctx.npc.recordId))
        return self:_succeed(ctx, true)
    end

    self.returnYaw = tonumber(anchor.yaw)
    self.anchorPos = pos
    self.bestApproachDist = horizontalDist(ctx.npc.position, pos)
    self.lastProgressTime = self.startTime
    self.outcome.anchorSource = anchor.source

    if self.bestApproachDist < ARRIVE_THRESHOLD
        and math.abs(ctx.npc.position.z - pos.z) <= ARRIVE_Z_TOLERANCE then
        dbg("npc=%s already at sequence return anchor", tostring(ctx.npc.recordId))
        return self:_completeAtAnchor(ctx)
    end


    if pastDeadline(self.deadlineGameTime) then
        return self:_queueAnchorTeleport(ctx, "sequence_return_deadline", self.bestApproachDist)
    end

    ai.removePackages("Wander")
    HTNActivityBridge.suppressHello()
    ai.startPackage({
        type = "Travel",
        destPosition = pos,
        cancelIfStuck = true,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(pos, "sequence_return", ARRIVE_THRESHOLD)
    dbg("npc=%s returning to sequence anchor %s", tostring(ctx.npc.recordId), tostring(pos))
    return ETaskStatus.Continue
end




function SequenceReturnOperator:_requestSeatReturn(ctx)
    local sr = self.seatReturn
    self.seatRequested = true
    self.seatRequestAt = core.getSimulationTime()
    core.sendGlobalEvent("PC_SequenceSeatRequest", {
        mode = "sequenceReturn",
        npcId = ctx.npc.id,
        objectId = sr.objectId,
        slotIndex = sr.slotIndex,
        cellKey = sr.cellKey,
    })
    dbg("npc=%s requested held-seat return stool=%s slot=%s", tostring(ctx.npc.recordId),
        tostring(sr.objectId), tostring(sr.slotIndex))
    return ETaskStatus.Continue
end



function SequenceReturnOperator:_seatReturnFallback(ctx, reason)
    dbg("npc=%s held-seat return fallback (%s)", tostring(ctx.npc.recordId), tostring(reason))
    releaseSeatHold(ctx.npc.id, "sequence_return_" .. tostring(reason), self.seatReturn)
    self.seatReturn = nil
    return self:_beginAnchorReturn(ctx)
end



function SequenceReturnOperator:_beginSeatReturn(ctx, seatReturn)
    self.seatReturn = seatReturn
    self.seatRequested = false
    self.seatRequestAt = nil

    local cellKey = seatReturn.cellKey
    if cellKey ~= nil and tostring(cellKey) ~= tostring(NPCState.currentCellNameForProfile(ctx.npc)) then
        return self:_seatReturnFallback(ctx, "other_cell")
    end

    local now = core.getSimulationTime()
    if not seatHoldAlive(readSeatHold(ctx.npc.id), now) then
        return self:_seatReturnFallback(ctx, "hold_missing")
    end
    return self:_requestSeatReturn(ctx)
end

function SequenceReturnOperator:Start(ctx)
    local sr = ctx.intent.sequenceReturn
    if type(sr) ~= "table" then
        return ETaskStatus.Success
    end

    self.owner = ArrivalTurn.captureOwner(ctx, "sequenceReturn")
    self.runId = sr.runId
    self.completionReported = false
    self.deferWaitRestore = false
    self.waitToken = sr.waitToken
    self.instantReturnQueuedAt = nil
    self.completeAfterTeleport = false
    self.deadlineGameTime = sr.deadlineGameTime
    self.startTime = core.getSimulationTime()
    self.anchor = sr.anchor
    self.anchorPos = nil
    self.returnYaw = nil
    self.orienting = false
    self.outcome = {
        reached = false,
        timedOut = false,
        orientationSkipped = false,
    }




    if hasOwnershipConflict(ctx) then
        dbg("npc=%s sequence return skipped (new owner)", tostring(ctx.npc.recordId))
        if type(sr.seatReturn) == "table" then
            releaseSeatHold(ctx.npc.id, "sequence_return_preempted", sr.seatReturn)
        end
        return self:_succeed(ctx, false)
    end

    if sr.waitResolved and require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding() then
        self.deferWaitRestore = true
        return self:_succeed(ctx, false)
    end
    if sr.waitResolved and self.anchor and tonumber(self.anchor.x)
        and (self.anchor.cellKey == nil
            or tostring(self.anchor.cellKey) == tostring(NPCState.currentCellNameForProfile(ctx.npc))) then
        self.anchorPos = util.vector3(self.anchor.x, self.anchor.y, self.anchor.z)
        self.instantReturnQueuedAt = core.getSimulationTime()
        require('scripts.ProceduralChatter.Shared.Utils').requestTeleport(ctx.npc, ctx.npc.cell, self.anchorPos, {
            stopMovement = true, reason = 'wait_wrap_up',
        })
        return ETaskStatus.Continue
    end
    if type(sr.seatReturn) == "table" then
        return self:_beginSeatReturn(ctx, sr.seatReturn)
    end
    return self:_beginAnchorReturn(ctx)
end





function SequenceReturnOperator:_updateSeatReturn(ctx)
    if ctx.intent.assignedSeat then
        dbg("npc=%s held-seat return committed; handing off to Sit", tostring(ctx.npc.recordId))
        return self:_succeed(ctx, false)
    end
    if hasOwnershipConflict(ctx) then


        releaseSeatHold(ctx.npc.id, "sequence_return_preempted", self.seatReturn)
        return self:_succeed(ctx, false)
    end
    local now = core.getSimulationTime()
    if not seatHoldAlive(readSeatHold(ctx.npc.id), now) then
        return self:_seatReturnFallback(ctx, "hold_lost")
    end
    if not self.seatRequested then
        return self:_requestSeatReturn(ctx)
    end
    if now - (self.seatRequestAt or self.startTime) > SEAT_RETURN_CLAIM_WINDOW then
        return self:_seatReturnFallback(ctx, "timeout")
    end
    return ETaskStatus.Continue
end

function SequenceReturnOperator:Update(ctx)
    if self.instantReturnQueuedAt then
        if hasOwnershipConflict(ctx) then return self:_succeed(ctx, false) end
        local delta = ctx.npc.position - self.anchorPos
        if (math.abs(delta.x) < 1 and math.abs(delta.y) < 1 and math.abs(delta.z) < 64)
            or core.getSimulationTime() - self.instantReturnQueuedAt > 10 then
            self.instantReturnQueuedAt = nil
            if self.completeAfterTeleport then
                return self:_completeAtAnchor(ctx)
            end
            return self:_succeed(ctx, true)
        end
        return ETaskStatus.Continue
    end
    if not ArrivalTurn.sameOwner(self.owner) then
        self.orienting = false
        selfActor.controls.yawChange = 0
        return ETaskStatus.Success
    end
    if not ctx.intent.sequenceReturn then


        return self:_succeed(ctx, false)
    end
    if self.seatReturn then
        return self:_updateSeatReturn(ctx)
    end
    if self.orienting then


        if not ArrivalTurn.owns(ctx, self.owner) then
            self.orienting = false
            selfActor.controls.yawChange = 0
            return self:_succeed(ctx, false)
        end
        if EngineSimulation.isFrozen() and self.returnYaw then
            EngineSimulation.snapYaw(self.returnYaw)
            return self:_finishRestore(ctx)
        end
        if core.getSimulationTime() - (self.orientStartedAt or self.startTime) > ORIENT_TIMEOUT then
            self.outcome.orientationTimedOut = true
            PCLog.info("[SequenceReturnOperator] orient timeout npc=%s residual=%.1fdeg",
                tostring(ctx.npc.recordId), math.deg(wrappedYawError(self.returnYaw)))
            return self:_finishRestore(ctx)
        end
        local residual = wrappedYawError(self.returnYaw)
        self.outcome.yawResidualDeg = math.deg(residual)
        if math.abs(residual) <= math.rad(ORIENT_THRESHOLD_DEGREES) then
            return self:_finishRestore(ctx)
        end
        return ETaskStatus.Continue
    end
    if not self.anchorPos then
        return self:_succeed(ctx, true)
    end

    local dist = horizontalDist(ctx.npc.position, self.anchorPos)
    local zDist = math.abs(ctx.npc.position.z - self.anchorPos.z)
    self.outcome.dist = dist
    self.outcome.zDist = zDist
    if dist < self.bestApproachDist - PROGRESS_EPSILON then
        self.bestApproachDist = dist
        self.lastProgressTime = core.getSimulationTime()
    end



    local arrived = dist < ARRIVE_THRESHOLD and zDist <= ARRIVE_Z_TOLERANCE
    if not arrived and dist <= ARRIVE_THRESHOLD * STUCK_MULT and zDist <= ARRIVE_Z_TOLERANCE then
        local now = core.getSimulationTime()
        if dist >= self.bestApproachDist - PROGRESS_EPSILON
            and now - (self.lastProgressTime or self.startTime) >= STUCK_SECONDS then
            arrived = true
        end
    end
    if arrived then
        return self:_completeAtAnchor(ctx)
    end

    if pastDeadline(self.deadlineGameTime) then
        return self:_queueAnchorTeleport(ctx, "sequence_return_deadline", dist)
    end
    if core.getSimulationTime() - self.startTime > WALK_TIMEOUT then


        self.outcome.timedOut = true
        return self:_queueAnchorTeleport(ctx, "sequence_return_timeout", dist)
    end

    local active = ai.getActivePackage()
    if not active or active.type ~= "Travel" then
        ai.startPackage({
            type = "Travel",
            destPosition = self.anchorPos,
            cancelIfStuck = true,
        })
        HTNActivityBridge.pinHello()
        HTNActivityBridge.armTargetedTravel(self.anchorPos, "sequence_return", ARRIVE_THRESHOLD)
    end

    return ETaskStatus.Continue
end




function SequenceReturnOperator:UpdateVisuals(ctx, dt)
    if not self.orienting or self.returnYaw == nil then return end
    if not ArrivalTurn.owns(ctx, self.owner) then
        selfActor.controls.yawChange = 0
        return
    end
    local diff = wrappedYawError(self.returnYaw)
    local maxDelta = ORIENT_SPEED * (tonumber(dt) or 0)
    selfActor.controls.yawChange = util.clamp(diff, -maxDelta, maxDelta)
end

function SequenceReturnOperator:Stop(ctx)
    self.orienting = false
    selfActor.controls.yawChange = 0
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    HTNActivityBridge.restoreHello()
end

function SequenceReturnOperator:Abort(ctx)
    self:Stop(ctx)
    if not self.completionReported and ArrivalTurn.sameOwner(self.owner) then
        self.completionReported = true
        core.sendGlobalEvent("PC_HTNIntentFailed", {
            npcId = ctx.npc.id,
            key = "sequenceReturn",
            reason = "aborted",
            runId = self.runId,
            returnCreatedAt = self.owner and self.owner.value and self.owner.value.createdAt,
        })
    end
end

return SequenceReturnOperator
