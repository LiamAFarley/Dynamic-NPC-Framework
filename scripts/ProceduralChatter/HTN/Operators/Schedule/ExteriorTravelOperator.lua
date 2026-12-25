

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local ExteriorTravelOperator = mc.class("ExteriorTravelOperator", IOperator)

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print(string.format("[ExteriorTravelOperator] " .. fmt, ...))
    end
end

local ARRIVAL_DIST = 120


local RESTART_COOLDOWN = 2.0
local MAX_RESTARTS = 5

function ExteriorTravelOperator:_startTravel()
    ai.removePackages("Wander")
    ai.removePackages("Travel")
    ai.startPackage({
        type = "Travel",
        destPosition = self.targetPos,
        isRepeat = false,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(self.targetPos, "exterior_travel", ARRIVAL_DIST)
end

function ExteriorTravelOperator:_clearTravel()
    ArrivalTurn.stop()
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
end



function ExteriorTravelOperator:_reportArrived(ctx, dist)
    self:_clearTravel()
    HTNActivityBridge.restoreHello()
    local npc = ctx.npc
    npc:sendEvent("PC_SetScheduleControlled", { value = false })
    dbg("npc=%s exterior travel arrived target=%s dist=%.1f",
        tostring(npc and npc.recordId), tostring(self.targetCell), dist or -1)
    core.sendGlobalEvent("PC_ExteriorTravelArrived", {
        npc = npc,
        operationId = self.operationId,
        targetCell = self.targetCell,
        targetPos = self.targetPos,
        targetYaw = self.targetYaw,
        wanderPackage = self.wanderPackage,
        static = self.staticArrival,
        forced = false,
        reason = "arrived",
        distance = dist,
    })
    core.sendGlobalEvent("PC_StateChanged", { npcId = npc.id, state = "idle" })
    core.sendGlobalEvent("PC_HTNIntentCompleted", {
        npcId = npc.id,
        key = "pendingExteriorTravel",
        reason = "arrived",
        operationId = self.operationId,
    })
end





function ExteriorTravelOperator:_reportForceRequest(ctx, reason, dist)
    self:_clearTravel()
    HTNActivityBridge.restoreHello()
    local npc = ctx.npc
    npc:sendEvent("PC_SetScheduleControlled", { value = false })
    dbg("npc=%s exterior travel stall; force requested reason=%s dist=%s",
        tostring(npc and npc.recordId), tostring(reason), tostring(dist))
    core.sendGlobalEvent("PC_ExteriorTravelFailed", {
        npc = npc,
        operationId = self.operationId,
        targetCell = self.targetCell,
        targetPos = self.targetPos,
        targetYaw = self.targetYaw,
        wanderPackage = self.wanderPackage,
        static = self.staticArrival,
        forceRequested = true,
        reason = reason,
        distance = dist,
    })
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = npc.id,
        key = "pendingExteriorTravel",
        reason = reason,
        operationId = self.operationId,
    })
end


function ExteriorTravelOperator:_reportFailure(ctx, reason)
    self:_clearTravel()
    HTNActivityBridge.restoreHello()
    local npc = ctx.npc
    npc:sendEvent("PC_SetScheduleControlled", { value = false })
    core.sendGlobalEvent("PC_ExteriorTravelFailed", {
        npc = npc,
        operationId = self.operationId,
        targetCell = self.targetCell,
        targetPos = self.targetPos,
        targetYaw = self.targetYaw,
        wanderPackage = self.wanderPackage,
        static = self.staticArrival,
        forceRequested = false,
        reason = reason,
    })
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = npc.id,
        key = "pendingExteriorTravel",
        reason = reason,
        operationId = self.operationId,
    })
end

function ExteriorTravelOperator:Start(ctx)
    self.ctx = ctx
    self.turn = nil
    self.owner = ArrivalTurn.captureOwner(ctx, "pendingExteriorTravel")
    local intent = ctx.intent
    local travel = intent.pendingExteriorTravel
    self.failureReason = nil
    self.targetPos = nil
    self.targetYaw = nil
    self.wanderPackage = nil
    self.staticArrival = nil
    self.restarts = 0
    self.operationId = nil

    if not travel then
        self.failureReason = "missing_intent"
        return ETaskStatus.Failure
    end

    self.targetPos = travel.targetPos and util.vector3(travel.targetPos.x, travel.targetPos.y, travel.targetPos.z)
    self.targetYaw = tonumber(travel.targetYaw)
    self.targetCell = travel.targetCell
    self.wanderPackage = travel.wanderPackage
    self.staticArrival = travel.static == true

    if not self.targetPos then
        self.failureReason = "missing_target_pos"
        return ETaskStatus.Failure
    end



    self.lastRestartAt = core.getSimulationTime()
    self.operationId = travel.operationId

    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = true })

    HTNActivityBridge.suppressHello()

    self:_startTravel()

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "traveling_to_destination" })
    return ETaskStatus.Continue
end

function ExteriorTravelOperator:Update(ctx)
    if not ArrivalTurn.owns(ctx, self.owner) then
        ArrivalTurn.stop()
        return ETaskStatus.Success
    end
    if self.turn then
        if not ArrivalTurn.update(self.turn) then return ETaskStatus.Continue end
        dbg("npc=%s exterior turn residual=%s timeout=%s", tostring(ctx.npc.recordId),
            tostring(self.turn.yawResidualDeg), tostring(self.turn.orientationTimedOut == true))
        self:_reportArrived(ctx, self.arrivalDistance)
        return ETaskStatus.Success
    end
    local now = core.getSimulationTime()
    local pos = ctx.npc.position
    local dx = pos.x - self.targetPos.x
    local dy = pos.y - self.targetPos.y
    local dz = pos.z - self.targetPos.z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)

    if dist < ARRIVAL_DIST then
        self.arrivalDistance = dist
        self.turn = ArrivalTurn.begin(self.targetYaw)
        return ETaskStatus.Continue
    end

    local status = HTNActivityBridge.getTargetedTravelStatus()
    local armed = status and status.label == "exterior_travel"
    if armed and status.exhausted or (not armed and self.restarts >= MAX_RESTARTS) then
        dbg("npc=%s exterior travel no progress dist=%.1f restarts=%d", tostring(ctx.npc.recordId),
            dist, self.restarts)
        self:_reportForceRequest(ctx, "exterior_no_progress", dist)
        return ETaskStatus.Success
    end
    if not armed and now - self.lastRestartAt >= RESTART_COOLDOWN then
        self.restarts = self.restarts + 1
        self.lastRestartAt = now
        dbg("npc=%s exterior travel re-armed (%d/%d)", tostring(ctx.npc.recordId),
            self.restarts, MAX_RESTARTS)
        self:_startTravel()
    end

    return ETaskStatus.Continue
end

function ExteriorTravelOperator:UpdateVisuals(ctx, dt)
    if self.turn then ArrivalTurn.visuals(ctx, self.owner, self.turn, dt) end
end

function ExteriorTravelOperator:Stop(ctx)
    self.turn = nil
    self:_clearTravel()
    HTNActivityBridge.restoreHello()
end

function ExteriorTravelOperator:Abort(ctx)
    ArrivalTurn.stop()
    if not ArrivalTurn.sameOwner(self.owner) then return ETaskStatus.Failure end
    self:_reportFailure(ctx, self.failureReason or "walk_failed")
    return ETaskStatus.Failure
end

return ExteriorTravelOperator
