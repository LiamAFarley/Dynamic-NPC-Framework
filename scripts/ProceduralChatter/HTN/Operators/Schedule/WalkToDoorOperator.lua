

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local DoorWalk = require("scripts.ProceduralChatter.Local.DoorWalk")
local DoorGeometry = require("scripts.ProceduralChatter.Shared.DoorGeometry")
local WaypointRoute = require("scripts.ProceduralChatter.Local.WaypointRoute")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local SeatStand = require("scripts.ProceduralChatter.Local.SeatStand")
local BareHead = require("scripts.ProceduralChatter.Local.BareHead")

local WalkToDoorOperator = mc.class("WalkToDoorOperator", IOperator)




local DEPARTURE_DOOR_DIST = ScheduleConfig.ARRIVAL_DIST or 200
local DEPARTURE_TIMEOUT = 45
local DEPARTURE_TRAVEL_RETRIES = 3



local lastPick = nil



local PICK_RETRY = 3.0
local PICK_TRIES = 4


local function seatStillHeld(ctx)
    local npcId = ctx and ctx.npc and ctx.npc.id
    if not npcId then return false end
    if PCIntentStore.hasKey(npcId, "assignedSeat") then return true end
    local label = NPCState.get(npcId)
    return label == "sitting" or label == "traveling_to_seat"
end


function WalkToDoorOperator:_owned(ctx)
    if ctx.ownsDoorWalk then return true end
    local live = PCIntentStore.getKey(ctx.npc.id, 'scheduleDeparture')
    return live ~= nil and live.operationId == self.operationId
end

function WalkToDoorOperator:_startDoorTravel()


    if not self.detourPlanned then
        self.detourPlanned = true
        if self.entranceDestination then
            local pick = self.operationId ~= nil and lastPick and lastPick.operationId == self.operationId
                and lastPick or nil
            if pick then
                self.doorPos, self.doorFloorZ = pick.point, pick.floorZ
                self.detour = DoorWalk.route(self.actor, self.doorPos)
            else

                local preferred = self.rawDoor and {
                    door = self.rawDoor,
                    approach = self.rawApproachAt == core.getSimulationTime() and self.rawReachable ~= nil
                        and { point = self.doorPos, floorZ = self.doorFloorZ, reachable = self.rawReachable } or nil,
                }
                local door, point, floorZ, route = DoorWalk.selectEntrance(
                    self.actor, self.entranceDestination, self.rawDoorPos, preferred)
                if door then
                    pick = { operationId = self.operationId, doorId = tostring(door.id), point = point,
                        floorZ = floorZ }
                    lastPick = pick
                    self.doorPos, self.doorFloorZ = point, floorZ
                    self.detour = route
                else
                    self.pickTries = self.pickTries + 1
                    if self.pickTries >= PICK_TRIES then
                        self.routeUnavailable = true
                        return
                    end
                    self.pickRetryAt = core.getSimulationTime() + PICK_RETRY
                    self.doorPos, self.doorFloorZ = DoorWalk.doorTarget(self.actor, self.rawDoorPos)
                    self.detour = DoorWalk.route(self.actor, self.doorPos)
                end
            end
            if pick then
                self.sourceDoorId = pick.doorId
                self:_measureDepartureRoute({ npc = self.actor })
            end
        else

            if not self.approachKnown then
                self.doorPos, self.doorFloorZ = DoorWalk.doorTarget(self.actor, self.rawDoorPos)
            end
            self.detour = DoorWalk.route(self.actor, self.doorPos)
        end
    end
    local target = WaypointRoute.target(self.detour, self.doorPos)
    BareHead.putOn()
    ai.removePackages("Travel")
    ai.startPackage({
        type = "Travel",
        destPosition = target,
        isRepeat = false,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(target, "departure_door",
        WaypointRoute.onWaypoint(self.detour) and WaypointRoute.WAYPOINT_DIST or DEPARTURE_DOOR_DIST)
end

function WalkToDoorOperator:_clearDoorTravel()
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
end

function WalkToDoorOperator:_measureDepartureRoute(ctx)
    local distance = NavPath.length(ctx.npc, self.doorPos)
    if distance then


        self.routeDeadlineAt = self.setOffAt + NavPath.allowedSeconds(self.actor, distance)
        self.deadlineAt = math.max(self.deadlineAt, self.routeDeadlineAt)
    end
    if self.operationId == nil then return end
    if not distance and not self.sourceDoorId then return end

    core.sendGlobalEvent("PC_DepartureRouteMeasured", {
        npcId = ctx.npc.id,
        operationId = self.operationId,
        distance = distance or 1,
        deadlineAt = self.routeDeadlineAt,
        sourceDoorId = self.sourceDoorId,
        sourceCellKey = self.sourceCellKey,
        entranceApproach = self.sourceDoorId and self.doorPos
            and { x = self.doorPos.x, y = self.doorPos.y, z = self.doorPos.z } or nil,
        entranceFloorZ = self.sourceDoorId and self.doorFloorZ or nil,
    })
end


function WalkToDoorOperator:_leave(ctx)
    HTNActivityBridge.suppressHello()


    if seatStillHeld(ctx) or Posture.isSeated(ctx) or Posture.hasSeatIntent(ctx) then
        self.waitingForStandUp = true


        local seatData = ctx.intent.assignedSeat
            or PCIntentStore.getKey(ctx.npc.id, "assignedSeat")
        local standExitPos = seatData and seatData.entryAnchor or nil

        self.standTicket = SeatStand.request({ reason = "relocation", standExitPos = standExitPos })
        ctx.intent.assignedSeat = nil
        if ctx.WorldState then
            local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
            ctx.WorldState[WS.HasAssignedSeat] = 0
        end
    end


    if Posture.isSleeping(ctx) or Posture.hasBedIntent(ctx) or NPCState.get(ctx.npc.id) == "pending_sleep" then
        self.waitingForWakeUp = true
        ctx.intent.wakeRequest = { immediate = true, skipLerp = true, reason = "schedule" }
        if ctx.WorldState then
            local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
            ctx.WorldState[WS.HasWakeRequest] = 1
        end
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = ctx.npc.id,
            key = "wakeRequest",
            value = { immediate = true, skipLerp = true, reason = "schedule" },
        })
    end



    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = ctx.npc.id,
        key = "scheduleWander",
        value = nil,
        silent = true,
    })

    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = ctx.npc.id,
        key = "sequenceReturn",
        value = nil,
        silent = true,
    })


    if not self.waitingForStandUp and not self.waitingForWakeUp then
        self:_startDoorTravel()
    end

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "departing" })
end

function WalkToDoorOperator:Start(ctx)
    local intent = ctx.intent
    local dep = intent.scheduleDeparture
    self.failureReason = nil
    self.doorPos = nil
    self.rawDoorPos = nil
    self.doorFloorZ = nil
    self.travelRetries = 0
    self.waitingForStandUp = false
    self.standTicket = nil
    self.waitingForWakeUp = false
    self.operationId = nil
    self.staggerBlocked = false
    self.actor = ctx.npc
    self.detour = nil
    self.detourPlanned = false
    self.staggerNotBefore = nil
    self.routeDeadlineAt = nil
    self.routeUnavailable = false
    self.sourceDoorId = nil
    self.rawDoor, self.rawReachable, self.rawApproachAt = nil, nil, nil
    self.approachKnown = false
    self.pickTries, self.pickRetryAt = 0, nil
    self.sourceCellKey = Utils.cellIdentity(ctx.npc.cell)
    self.outdoors = ctx.npc.cell.isExterior
    self.entranceDestination = dep and dep.mode == 'dispatch' and ctx.npc.cell.isExterior
        and not dep.entranceChosen and dep.destCellName or nil

    ctx.scheduleDoorOutcome = nil

    if not dep then
        self.failureReason = "missing_intent"
        return ETaskStatus.Failure
    end

    self.doorPos = dep.doorPos and util.vector3(dep.doorPos.x, dep.doorPos.y, dep.doorPos.z)
    if not self.doorPos then
        self.failureReason = "missing_door_pos"
        return ETaskStatus.Failure
    end
    self.rawDoorPos = self.doorPos
    local approach = ctx.npc.cell.isExterior and dep.entranceApproach
    if approach and tonumber(approach.x) and tonumber(approach.y) and tonumber(approach.z) then

        self.doorPos = util.vector3(approach.x, approach.y, approach.z)
        self.doorFloorZ = tonumber(dep.entranceFloorZ)
        self.approachKnown = true
    else

        self.doorPos, self.doorFloorZ, self.rawDoor, self.rawReachable = DoorWalk.doorTarget(ctx.npc, self.rawDoorPos)
        self.rawApproachAt = core.getSimulationTime()
    end




    local now = core.getSimulationTime()
    self.startTime = now
    self.operationId = dep.operationId
    self.deadlineAt = tonumber(dep.deadlineAt)
    if not self.deadlineAt then
        local createdAt = tonumber(dep.createdAt)
        local timeout = tonumber(dep.timeout) or DEPARTURE_TIMEOUT
        if createdAt then
            self.deadlineAt = createdAt + timeout
        else
            self.deadlineAt = now + timeout
        end
    end




    local staggerOffset = tonumber(dep.staggerOffset) or 0
    self.setOffAt = (tonumber(dep.createdAt) or now) + staggerOffset
    if staggerOffset > 0 then

        local createdAt = tonumber(dep.createdAt)
        self.staggerNotBefore = (createdAt or now) + staggerOffset

        if createdAt then self.deadlineAt = self.deadlineAt + staggerOffset end
        if now < self.staggerNotBefore then
            self.staggerBlocked = true
            if not createdAt then self.deadlineAt = self.deadlineAt + staggerOffset end


            self:_measureDepartureRoute(ctx)
            ctx.npc:sendEvent("PC_SetScheduleControlled", { value = true })
            return ETaskStatus.Continue
        end
    end



    self:_measureDepartureRoute(ctx)


    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = true })

    self:_leave(ctx)
    return ETaskStatus.Continue
end

function WalkToDoorOperator:Update(ctx)
    if not self:_owned(ctx) then
        self.failureReason = 'departure_owner_changed'
        return ETaskStatus.Failure
    end
    if Utils.cellIdentity(ctx.npc.cell) ~= self.sourceCellKey then

        if not self.outdoors or not ctx.npc.cell.isExterior then
            self.failureReason = 'departure_cell_changed'
            return ETaskStatus.Failure
        end
        self.actor = ctx.npc
        self.sourceCellKey = Utils.cellIdentity(ctx.npc.cell)

        if self.entranceDestination then
            self.detourPlanned = false
            self.sourceDoorId = nil
            self.routeUnavailable = false
            if not self.staggerBlocked and not self.waitingForStandUp and not self.waitingForWakeUp then
                self:_startDoorTravel()
            end
        end
    end



    if self.staggerBlocked then
        local now = core.getSimulationTime()
        if now < self.staggerNotBefore then
            return ETaskStatus.Continue
        end
        self.staggerBlocked = false
        self:_leave(ctx)

    end

    local now = core.getSimulationTime()


    if self.waitingForStandUp and self.standTicket.done then
        if not self.standTicket.ok then
            self.failureReason = "stand_failed:" .. tostring(self.standTicket.reason)
            return ETaskStatus.Failure
        end
        self.waitingForStandUp, self.standTicket = false, nil
        if not self.waitingForWakeUp then
            self:_startDoorTravel()
        end
    end


    if self.waitingForWakeUp then
        local stillSleeping = Posture.isSleeping(ctx) or Posture.hasBedIntent(ctx)
            or NPCState.get(ctx.npc.id) == "pending_sleep"
        if not stillSleeping then
            self.waitingForWakeUp = false
            if not self.waitingForStandUp then
                self:_startDoorTravel()
            end
        end
    end


    if self.waitingForStandUp or self.waitingForWakeUp then
        if now >= self.deadlineAt then
            self.failureReason = "teardown_timeout"
            return ETaskStatus.Failure
        end
        return ETaskStatus.Continue
    end

    if self.pickRetryAt and now >= self.pickRetryAt then
        self.pickRetryAt = nil
        self.detourPlanned = false
        self:_startDoorTravel()
    end


    if self.routeUnavailable then
        self:_clearDoorTravel()
        ctx.scheduleDoorOutcome = {
            operationId = self.operationId,
            routeUnavailable = true,
            reason = 'entrances_unreachable',
        }
        return ETaskStatus.Success
    end
    local reached, dist = DoorGeometry.reached(ctx.npc.position, self.doorPos, self.doorFloorZ, DEPARTURE_DOOR_DIST)

    if reached then
        self:_clearDoorTravel()

        ctx.scheduleDoorOutcome = {
            operationId = self.operationId,
            reached = true,
            forceRequested = false,
            reason = "reached",
            distance = dist,
        }
        return ETaskStatus.Success
    end

    if now >= self.deadlineAt then
        self:_clearDoorTravel()


        ctx.scheduleDoorOutcome = {
            operationId = self.operationId,
            reached = false,
            forceRequested = true,
            reason = "operator_timeout",
            distance = dist,
        }
        return ETaskStatus.Success
    end





    local active = ai.getActivePackage()
    local travelling = active ~= nil and active.type == "Travel"
    if WaypointRoute.advance(self.detour, ctx.npc, travelling) then
        self:_startDoorTravel()
        return ETaskStatus.Continue
    end
    if not travelling then
        if self.travelRetries < DEPARTURE_TRAVEL_RETRIES then
            self.travelRetries = self.travelRetries + 1
            self:_startDoorTravel()
        else
            self:_clearDoorTravel()
            ctx.scheduleDoorOutcome = {
                operationId = self.operationId,
                reached = false,
                forceRequested = true,
                reason = "travel_package_lost",
                distance = dist,
            }
            return ETaskStatus.Success
        end
    end

    return ETaskStatus.Continue
end

function WalkToDoorOperator:Stop(ctx)
    if not self:_owned(ctx) then return end
    self:_clearDoorTravel()


    HTNActivityBridge.restoreHello()
end

function WalkToDoorOperator:Abort(ctx)
    if not self:_owned(ctx) then return end
    self:_clearDoorTravel()
    ctx.scheduleDoorOutcome = nil
    HTNActivityBridge.restoreHello()
    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = false })
    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "idle" })
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "scheduleDeparture",
        reason = self.failureReason or "walk_failed",
        operationId = self.operationId,
    })
end

return WalkToDoorOperator
