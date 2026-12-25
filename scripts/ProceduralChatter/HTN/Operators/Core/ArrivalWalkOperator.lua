
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local BarDoorWalk = require("scripts.ProceduralChatter.Local.BarDoorWalk")

local ArrivalWalkOperator = mc.class("ArrivalWalkOperator", IOperator)

local ARRIVAL_DIST = 48
local ARRIVAL_TIMEOUT = 45

local NEARER_BY = 8
local NEARER_WITHIN = 1




local function _slotVec(pos)
    if not pos then return nil end
    return util.vector3(pos.x, pos.y, pos.z)
end



local function standBeside(npc, slot)
    local beside = NavPath.standablePoint(npc, slot)
    if (beside - slot):length() < ARRIVAL_DIST then return nil end
    if not NavPath.length(npc, beside) and not BarDoorWalk.find(beside) then return nil end
    return { x = beside.x, y = beside.y, z = beside.z }
end

function ArrivalWalkOperator:_startArrivalTravel(destination)
    ai.removePackages("Wander")
    ai.removePackages("Travel")
    ai.startPackage({
        type = "Travel",
        destPosition = _slotVec(destination),
        isRepeat = false,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(_slotVec(destination), "arrival_walk", ARRIVAL_DIST)
end


function ArrivalWalkOperator:_walkLastStretch(ctx, now, dist)
    if not self.nearest then
        if (ctx.npc.position - _slotVec(self.besidePos)):length() >= ARRIVAL_DIST then return end
        self.nearest, self.nearestAt = dist, now
        self:_startArrivalTravel(self.slotPos)
    elseif dist <= self.nearest - NEARER_BY then
        self.nearest, self.nearestAt = dist, now
    elseif not self.placed and now - self.nearestAt >= NEARER_WITHIN then
        self.placed = true
        core.sendGlobalEvent("PC_TargetedTravelNudge", {
            actor = ctx.npc,
            npcId = ctx.npc.id,
            requestId = "arrival_spot",
            position = _slotVec(self.slotPos),
        })
    end
end



function ArrivalWalkOperator:_hasLonger(ctx, now)
    if self.measured then return false end
    self.measured = true
    local limit = NavPath.routeLimit(ctx.npc, _slotVec(self.besidePos or self.slotPos), _slotVec(self.setOffFrom),
        now - self.startTime)
    if not limit then return false end
    self.timeout = limit
    core.sendGlobalEvent("PC_ArrivalRouteMeasured", { npcId = ctx.npc.id, deadlineAt = self.startTime + self.timeout })
    return true
end

function ArrivalWalkOperator:_clearArrivalTravel()
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
end

function ArrivalWalkOperator:Start(ctx)
    local arr = ctx.intent and ctx.intent.pendingArrivalWalk or nil
    self.turn = nil
    self.owner = ArrivalTurn.captureOwner(ctx, "pendingArrivalWalk")
    self.failureReason = nil
    self.failureReported = false
    self.slotPos = nil
    self.slotYaw = nil
    self.besidePos, self.nearest, self.nearestAt, self.placed = nil, nil, nil, false
    self.wanderPackage = nil
    self.staticArrival = nil
    self.helloHeld = false

    if not arr then
        self.failureReason = "missing_intent"
        return ETaskStatus.Failure
    end



    local sx = arr.slotPos and tonumber(arr.slotPos.x) or nil
    local sy = arr.slotPos and tonumber(arr.slotPos.y) or nil
    local sz = arr.slotPos and tonumber(arr.slotPos.z) or nil
    if not (sx and sy and sz) then
        self.failureReason = arr.slotPos and "malformed_slot_pos" or "missing_slot_pos"
        return ETaskStatus.Failure
    end
    self.slotPos = { x = sx, y = sy, z = sz }
    self.slotYaw = tonumber(arr.yaw)
    self.source = arr.source
    self.moduleName = arr.moduleName




    local rawWp = arr.wanderPackage
    if type(rawWp) == "table" then
        local wp = {}
        wp.type = "Wander"
        wp.distance = tonumber(rawWp.distance) or 0
        wp.duration = tonumber(rawWp.duration) or 0
        if type(rawWp.idle) == "table" then
            wp.idle = WanderPackage.copyIdle(rawWp.idle)
        else
            wp.idle = WanderPackage.copyIdle()
        end
        wp.isRepeat = rawWp.isRepeat ~= false
        self.wanderPackage = wp
    end
    self.staticArrival = arr.static == true

    self.timeout = ARRIVAL_TIMEOUT
    self.startTime = core.getSimulationTime()
    self.measured = false
    local from = ctx.npc.position
    self.setOffFrom = { x = from.x, y = from.y, z = from.z }

    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = true })

    HTNActivityBridge.suppressHello()
    self.helloHeld = true

    self.besidePos = standBeside(ctx.npc, _slotVec(self.slotPos))
    self:_startArrivalTravel(self.besidePos or self.slotPos)

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "arriving" })
    return ETaskStatus.Continue
end

function ArrivalWalkOperator:_complete(ctx)
    ArrivalTurn.stop()
    require("scripts.ProceduralChatter.Shared.PCLog").debug(
        "[ArrivalWalkOperator] turn npc=%s residual=%s timeout=%s skipped=%s",
        tostring(ctx.npc.recordId), tostring(self.turn.yawResidualDeg),
        tostring(self.turn.orientationTimedOut == true), tostring(self.turn.orientationSkipped == true))



    self:_releaseHello()
    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = false })
    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "idle" })
    core.sendGlobalEvent("PC_ArrivalWalkComplete", { npc = ctx.npc })
    return ETaskStatus.Success
end

function ArrivalWalkOperator:UpdateVisuals(ctx, dt)
    if self.turn then ArrivalTurn.visuals(ctx, self.owner, self.turn, dt) end
end

function ArrivalWalkOperator:Update(ctx)
    if not ArrivalTurn.owns(ctx, self.owner) then
        local _, taker = ArrivalTurn.hasConflict(self.owner.key)
        require("scripts.ProceduralChatter.Shared.PCLog").debug("[ArrivalWalkOperator] walk taken over npc=%s same=%s by=%s",
            tostring(ctx.npc.recordId), tostring(ArrivalTurn.sameOwner(self.owner)), tostring(taker))
        ArrivalTurn.stop()
        self:_releaseHello()
        return ETaskStatus.Success
    end
    if self.turn then
        if not ArrivalTurn.update(self.turn) then return ETaskStatus.Continue end
        return self:_complete(ctx)
    end
    local now = core.getSimulationTime()
    local pos = ctx.npc.position
    local dx = pos.x - self.slotPos.x
    local dy = pos.y - self.slotPos.y
    local dz = pos.z - self.slotPos.z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)

    if dist < ARRIVAL_DIST then
        self:_clearArrivalTravel()
        self.turn = ArrivalTurn.begin(self.slotYaw)
        return ETaskStatus.Continue
    end

    if self.besidePos then self:_walkLastStretch(ctx, now, dist) end

    if now - self.startTime >= self.timeout and not self:_hasLonger(ctx, now) then
        self.failureReason = "arrival_timeout"
        self:_clearArrivalTravel()




        return ETaskStatus.Failure
    end

    return ETaskStatus.Continue
end

function ArrivalWalkOperator:_releaseHello()
    if not self.helloHeld then return end
    self.helloHeld = false
    HTNActivityBridge.restoreHello()
end

function ArrivalWalkOperator:Stop(ctx)
    ArrivalTurn.stop()
    self.turn = nil
    if ArrivalTurn.owns(ctx, self.owner) then self:_clearArrivalTravel() end
    self:_releaseHello()
end

function ArrivalWalkOperator:Abort(ctx)
    ArrivalTurn.stop()
    self.turn = nil
    self:_releaseHello()
    if self.failureReported or not ArrivalTurn.sameOwner(self.owner) then return end
    self.failureReported = true
    self:_clearArrivalTravel()
    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = false })

    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        actor = ctx.npc,
        key = "pendingArrivalWalk",
        arrivalCreatedAt = self.owner.value.createdAt,
        reason = self.failureReason or "walk_failed",
    })
    core.sendGlobalEvent("PC_ArrivalFailed", {
        npc = ctx.npc,
        arrivalCreatedAt = self.owner.value.createdAt,
        targetPos = _slotVec(self.slotPos),
        yaw = self.slotYaw,
        source = self.source,
        moduleName = self.moduleName,
        wanderPackage = self.wanderPackage,
        static = self.staticArrival,
        reason = self.failureReason,
    })

end

return ArrivalWalkOperator
