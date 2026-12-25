

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local DoorWalk = require("scripts.ProceduralChatter.Local.DoorWalk")
local DoorGeometry = require("scripts.ProceduralChatter.Shared.DoorGeometry")
local WaypointRoute = require("scripts.ProceduralChatter.Local.WaypointRoute")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")

local TransitionWalkOperator = mc.class("TransitionWalkOperator", IOperator)



local lastPick = nil

local function pickEntrance(actor, operationId, destCellName, rawDoorPos)
    if operationId ~= nil and lastPick and lastPick.operationId == operationId then return lastPick end
    local door, point, floorZ = DoorWalk.selectEntrance(actor, destCellName, rawDoorPos)
    if not door then return nil end
    lastPick = { operationId = operationId, doorId = tostring(door.id), point = point, floorZ = floorZ }
    return lastPick
end

local TRANSITION_DIST = 150


local RESTART_COOLDOWN = 2.0
local MAX_RESTARTS = 5


local PICK_RETRY = 3.0

function TransitionWalkOperator:_startTransitionTravel()
    local target = WaypointRoute.target(self.detour, self.doorPos)
    ai.removePackages("Travel")
    ai.startPackage({
        type = "Travel",
        destPosition = target,
        isRepeat = false,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(target, "transition_walk",
        WaypointRoute.onWaypoint(self.detour) and WaypointRoute.WAYPOINT_DIST or TRANSITION_DIST)
end

function TransitionWalkOperator:_reportRoute(ctx)
    if self.operationId == nil then return end
    local distance = NavPath.length(ctx.npc, self.doorPos)
    if not (distance or self.sourceDoorId) then return end
    core.sendGlobalEvent("PC_TransitionRouteMeasured", {
        npcId = ctx.npc.id, operationId = self.operationId, distance = distance,
        startPos = ctx.npc.position, sourceDoorId = self.sourceDoorId,
        entranceApproach = self.sourceDoorId
            and { x = self.doorPos.x, y = self.doorPos.y, z = self.doorPos.z } or nil,
        entranceFloorZ = self.sourceDoorId and self.doorFloorZ or nil })
end

function TransitionWalkOperator:_clearTransitionTravel()
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
end

function TransitionWalkOperator:Start(ctx)
    local intent = ctx.intent
    local trans = intent.pendingTransitionWalk
    self.failureReason = nil
    self.doorPos = nil
    self.operationId = trans and trans.operationId or nil
    self.helloHeld = false

    if not trans then
        self.failureReason = "missing_intent"
        return ETaskStatus.Failure
    end

    local x = trans.doorPos and tonumber(trans.doorPos.x)
    local y = trans.doorPos and tonumber(trans.doorPos.y)
    local z = trans.doorPos and tonumber(trans.doorPos.z)
    if not (x and y and z) then
        self.failureReason = "missing_door_pos"
        return ETaskStatus.Failure
    end

    local rawDoorPos = util.vector3(x, y, z)
    local approach = trans.entranceApproach
    self.sourceDoorId = nil
    self.pickRetryAt, self.pickDestination, self.rawDoorPos = nil, nil, rawDoorPos
    if approach and tonumber(approach.x) and tonumber(approach.y) and tonumber(approach.z) then

        self.doorPos = util.vector3(approach.x, approach.y, approach.z)
        self.doorFloorZ = tonumber(trans.entranceFloorZ)
    else
        local picking = not trans.entranceChosen and trans.destCellName and ctx.npc.cell.isExterior
        local pick = picking and pickEntrance(ctx.npc, trans.operationId, trans.destCellName, rawDoorPos)
        if pick then
            self.doorPos, self.doorFloorZ, self.sourceDoorId = pick.point, pick.floorZ, pick.doorId
        else

            self.doorPos, self.doorFloorZ = DoorWalk.doorTarget(ctx.npc, rawDoorPos)
            if picking then
                self.pickDestination = trans.destCellName
                self.pickRetryAt = core.getSimulationTime() + PICK_RETRY
            end
        end
    end
    self.detour = DoorWalk.route(ctx.npc, self.doorPos)
    self.restarts = 0
    self.lastRestartAt = core.getSimulationTime()
    self.operationId = trans.operationId

    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = true })

    HTNActivityBridge.suppressHello()
    self.helloHeld = true

    self:_startTransitionTravel()
    self:_reportRoute(ctx)
    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "transitioning" })
    return ETaskStatus.Continue
end

function TransitionWalkOperator:Update(ctx)
    local now = core.getSimulationTime()
    local reached, dist = DoorGeometry.reached(ctx.npc.position, self.doorPos, self.doorFloorZ, TRANSITION_DIST)






    if reached then
        self:Stop(ctx)
        core.sendGlobalEvent("PC_TransitionComplete", {
            npc = ctx.npc,
            operationId = self.operationId,
            forceRequested = false,
            reason = "reached",
            distance = dist,
        })
        return ETaskStatus.Success
    end

    if self.pickRetryAt and now >= self.pickRetryAt then
        local pick = pickEntrance(ctx.npc, self.operationId, self.pickDestination, self.rawDoorPos)
        if pick then
            self.pickRetryAt = nil
            self.doorPos, self.doorFloorZ, self.sourceDoorId = pick.point, pick.floorZ, pick.doorId
            self.detour = DoorWalk.route(ctx.npc, self.doorPos)
            self:_startTransitionTravel()
            self:_reportRoute(ctx)
            return ETaskStatus.Continue
        end
        self.pickRetryAt = now + PICK_RETRY
    end

    local active = ai.getActivePackage()
    if WaypointRoute.advance(self.detour, ctx.npc, active ~= nil and active.type == "Travel") then
        self:_startTransitionTravel()
        return ETaskStatus.Continue
    end

    local status = HTNActivityBridge.getTargetedTravelStatus()
    local armed = status and status.label == "transition_walk"
    if armed and status.exhausted or (not armed and self.restarts >= MAX_RESTARTS) then
        self:Stop(ctx)
        core.sendGlobalEvent("PC_TransitionComplete", {
            npc = ctx.npc,
            operationId = self.operationId,
            forceRequested = true,
            reason = "transition_no_progress",
            distance = dist,
        })
        return ETaskStatus.Success
    end
    if not armed and now - self.lastRestartAt >= RESTART_COOLDOWN then
        self.restarts = self.restarts + 1
        self.lastRestartAt = now
        self:_startTransitionTravel()
    end

    return ETaskStatus.Continue
end

function TransitionWalkOperator:Stop(ctx)
    self:_clearTransitionTravel()
    if self.helloHeld then
        self.helloHeld = false
        HTNActivityBridge.restoreHello()
        ctx.npc:sendEvent("PC_SetScheduleControlled", { value = false })
    end
end

function TransitionWalkOperator:Abort(ctx)
    self:Stop(ctx)
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "pendingTransitionWalk",
        reason = self.failureReason or "walk_failed",
        operationId = self.operationId,
    })
end

return TransitionWalkOperator
