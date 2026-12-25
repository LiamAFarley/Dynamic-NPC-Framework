

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local SeatPose = require("scripts.ProceduralChatter.HTN.Utils.SeatPose")
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local SeatEntryPlan = require("scripts.ProceduralChatter.Local.SeatEntryPlan")
local BedEntryPlan = require("scripts.ProceduralChatter.Local.BedEntryPlan")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local function horizontalDistSq(posA, posB)
    local dx = posA.x - posB.x
    local dy = posA.y - posB.y
    return dx * dx + dy * dy
end

local function horizontalDist(posA, posB)
    return math.sqrt(horizontalDistSq(posA, posB))
end

local WalkToFurnitureOperator = mc.class("WalkToFurnitureOperator", IOperator)
local SIT_ANIMATION_ID = "pcdbssit5"

local ENTRY_ARRIVE_DIST = 14

local BED_STALL_SECONDS = 20
local BED_PROGRESS_STEP = 32
local BED_PLACEMENT_GRACE = 10


local ENTRY_NEAR_DIST = 60
local ENTRY_STUCK_SECONDS = 0.4

local ENTRY_SETOFF_SECONDS = 1.2
local ENTRY_PROGRESS_STEP = 5
local SEAT_WATCHDOG_LABEL = "walk_to_seat"

local WATCHDOG_CHECK_SECONDS = 0.5

local function playSitAnimation(npc, data)
    local animationId = (data and data.animationId) or SIT_ANIMATION_ID
    SeatEntryPlan.syncIdle(npc, data)
    I.AnimationController.playBlendedAnimation(animationId, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendDuration = 0,
    })
end

function WalkToFurnitureOperator:initialize(furnitureType)
    self.furnitureType = furnitureType
end

function WalkToFurnitureOperator:_issueTravel(dest)
    ai.startPackage({
        type = "Travel",
        destPosition = dest,
        isRepeat = false,
    })
    HTNActivityBridge.pinHello()
end



function WalkToFurnitureOperator:_startTravel()
    local dest = self.approachPos or self.exitPos
    if not dest then return end
    if not self.helloHeld then
        HTNActivityBridge.suppressHello()
        self.helloHeld = true
    end
    self:_issueTravel(dest)
    if self.furnitureType == "seat" then
        local arriveDist = ScheduleConfig.SIT_ARRIVE_DIST or 40
        HTNActivityBridge.armTargetedTravel(dest, SEAT_WATCHDOG_LABEL, arriveDist)
    elseif self.furnitureType == "bed" then
        HTNActivityBridge.armTargetedTravel(dest, "walk_to_bed", 32)
    end
end

function WalkToFurnitureOperator:handoffToLerp(ctx)
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    if self.helloHeld then
        self.helloHeld = false
        HTNActivityBridge.restoreHello()
    end
end

function WalkToFurnitureOperator:_warnNotArrived(ctx, cause, dist, heightDiff)
    local data = ctx.intent and ctx.intent.assignedSeat
    PCLog.warn("[WalkToSeat] %s did not reach its seat (%s): seat=%s dist=%.0f heightDiff=%.0f after %.1fs",
        tostring(ctx.npc.recordId), cause, tostring(data and data.stoolId), dist, heightDiff,
        core.getSimulationTime() - self.startTime)
end


function WalkToFurnitureOperator:_lerpFromHere(ctx)
    self:handoffToLerp(ctx)
    ctx.seatEntryBypass = true
end


function WalkToFurnitureOperator:_instantSeatFailsafe(ctx)
    self:handoffToLerp(ctx)

    local data = ctx.intent and ctx.intent.assignedSeat
    if not data or not (data.finalPos or data.hitPos) then return end

    local targetPos, targetYaw
    if data.finalPos then
        targetPos = util.vector3(data.finalPos.x, data.finalPos.y, data.finalPos.z)
        targetYaw = data.finalYaw or data.facingYaw or 0
    else
        local facingYaw = data.facingYaw or 0
        targetPos, targetYaw = SeatPose.applySeatedPoseOffsets(
            data.hitPos, facingYaw,
            data.zOffset, data.fwdOffset, data.animationOffset, nil,
            data.scale
        )
    end

    core.sendGlobalEvent("PC_HTNSeatPose", {
        npcId = ctx.npc.id,
        position = { x = targetPos.x, y = targetPos.y, z = targetPos.z },
        yaw = targetYaw,
        reason = "lerp_final",
        setup = data.setup,
    })

    playSitAnimation(ctx.npc, data)
    ctx.seatEntryBypass = true

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "sitting" })
end

function WalkToFurnitureOperator:Start(ctx)
    local intent = ctx.intent
    local data = (self.furnitureType == "seat") and intent.assignedSeat or intent.assignedBed
    self.setup = self.furnitureType == "seat" and data and data.setup or nil
    self.failureReason = nil
    self.unreached = nil
    self.lastDistSq = nil
    self.failureReported = false
    self.hitPos = nil
    self.entryStart = false

    if not data then
        self.failureReason = "missing_intent"
        self:ReportFailure(ctx)
        return ETaskStatus.Failure
    end

    if self.furnitureType == "seat" and Posture.isSeated(ctx) then
        return ETaskStatus.Success
    end

    if data.skipWalk then
        return ETaskStatus.Success
    end



    local npcPos = ctx.npc.position
    local entry = self.furnitureType == "seat" and SeatEntryPlan.choose(ctx.npc, data) or nil
    local bedEntry
    if entry then

        if data.finalPos and horizontalDistSq(npcPos, data.finalPos) < ENTRY_ARRIVE_DIST * ENTRY_ARRIVE_DIST
            and math.abs(npcPos.z - data.finalPos.z) < 50 then
            return ETaskStatus.Success
        end
        self.entryStart = true
        self.hitPos = data.hitPos and util.vector3(data.hitPos.x, data.hitPos.y, data.hitPos.z)
        self.facingYaw = data.facingYaw or 0
    elseif self.furnitureType == "seat" then
        local hitPos = data.hitPos and util.vector3(data.hitPos.x, data.hitPos.y, data.hitPos.z)
        local approachPos = data.approachPos and util.vector3(data.approachPos.x, data.approachPos.y, data.approachPos.z)
            or (data.exitPos and util.vector3(data.exitPos.x, data.exitPos.y, data.exitPos.z))
        local finalPos = data.finalPos and util.vector3(data.finalPos.x, data.finalPos.y, data.finalPos.z)
        if finalPos and horizontalDistSq(npcPos, finalPos) < 80 * 80 and math.abs(npcPos.z - finalPos.z) < 60 then
            return ETaskStatus.Success
        end
        if approachPos and horizontalDistSq(npcPos, approachPos) < 60 * 60 and math.abs(npcPos.z - approachPos.z) < 50 then
            return ETaskStatus.Success
        end
        self.hitPos = hitPos
        self.facingYaw = data.facingYaw or 0
    elseif self.furnitureType == "bed" then
        local exitPos = data.exitPos and util.vector3(data.exitPos.x, data.exitPos.y, data.exitPos.z)
        local bedPos = data.seatedPos and util.vector3(data.seatedPos.x, data.seatedPos.y, data.seatedPos.z)
        bedEntry = BedEntryPlan.choose(ctx.npc, data)
        if bedEntry then

            local dx, dy = npcPos.x - bedEntry.startX, npcPos.y - bedEntry.startY
            if dx * dx + dy * dy < ENTRY_ARRIVE_DIST * ENTRY_ARRIVE_DIST and math.abs(npcPos.z - bedEntry.startZ) < 50 then
                return ETaskStatus.Success
            end
        else
            if bedPos and horizontalDistSq(npcPos, bedPos) < 90 * 90 and math.abs(npcPos.z - bedPos.z) < 140 then
                return ETaskStatus.Success
            end
            if exitPos and horizontalDistSq(npcPos, exitPos) < 70 * 70 and math.abs(npcPos.z - exitPos.z) < 70 then
                return ETaskStatus.Success
            end
        end
    end

    self.exitPos = data.exitPos and util.vector3(data.exitPos.x, data.exitPos.y, data.exitPos.z)
    if self.exitPos and self.furnitureType == "bed" then
        self.exitPos = bedEntry and util.vector3(bedEntry.startX, bedEntry.startY, bedEntry.startZ)
            or NavPath.standablePoint(ctx.npc, self.exitPos)
    end
    self.bedArriveDist = bedEntry and ENTRY_ARRIVE_DIST or 32
    self.bedEntry = bedEntry ~= nil
    self.bestStepDist = math.huge


    self.approachPos = data.entryAnchor
            and util.vector3(data.entryAnchor.x, data.entryAnchor.y, data.entryAnchor.z)
        or (data.approachPos and util.vector3(data.approachPos.x, data.approachPos.y, data.approachPos.z))
        or self.exitPos
    if entry then
        self.approachPos = util.vector3(entry.startX, entry.startY, entry.startZ)
    end
    if not self.exitPos and not self.approachPos then
        self.failureReason = "missing_exit_pos"
        self:ReportFailure(ctx)
        return ETaskStatus.Failure
    end

    self.startTime = core.getSimulationTime()
    self.setOffFrom, self.measured = npcPos, false
    self.lastProgressTime = self.startTime
    self.lastStepTime = self.startTime
    self.lastWatchdogCheck = self.startTime
    self.bestApproachDist = math.huge
    self.placementRequestedAt = nil

    if self.furnitureType == "bed" then
        self.timeout = 90
        self.bedId = data.bedId
        self.claimGameTime = data.gameTime
    else
        self.timeout = ScheduleConfig.SIT_APPROACH_TIMEOUT or 25.0
    end

    self:_startTravel()

    return ETaskStatus.Continue
end



function WalkToFurnitureOperator:_entryNearStop(now, dist)
    if dist < self.bestStepDist - ENTRY_PROGRESS_STEP then
        self.bestStepDist = dist
        self.lastStepTime = now
        return false
    end
    return dist < ENTRY_NEAR_DIST and now - self.lastStepTime >= ENTRY_STUCK_SECONDS
        and now - self.startTime >= ENTRY_SETOFF_SECONDS
end

function WalkToFurnitureOperator:_updateBed(ctx)
    local now = core.getSimulationTime()
    local pos = ctx.npc.position
    local dx = pos.x - self.exitPos.x
    local dy = pos.y - self.exitPos.y
    local distSq = dx * dx + dy * dy
    self.lastDistSq = distSq

    if distSq < self.bedArriveDist * self.bedArriveDist then
        self:handoffToLerp(ctx)
        return ETaskStatus.Success
    end

    local dist = math.sqrt(distSq)
    if self.bedEntry and self:_entryNearStop(now, dist) then
        self:handoffToLerp(ctx)
        return ETaskStatus.Success
    end
    if dist < self.bestApproachDist - BED_PROGRESS_STEP then
        self.bestApproachDist = dist
        self.lastProgressTime = now
    end

    local timedOut = now - self.startTime >= self.timeout
    if not self.placementRequestedAt and (timedOut or now - self.lastProgressTime >= BED_STALL_SECONDS) then
        self.placementRequestedAt = now
        PCLog.warn("[WalkToBed] %s did not reach its bed (%s): bed=%s dist=%.0f after %.1fs",
            tostring(ctx.npc.recordId), timedOut and "timeout" or "stalled", tostring(self.bedId), dist,
            now - self.startTime)
        core.sendGlobalEvent("PC_BedWalkStalled", {
            npcId = ctx.npc.id,
            actor = ctx.npc,
            bedId = self.bedId,
            claimGameTime = self.claimGameTime,
            reason = timedOut and "walk_timeout" or "walk_stalled",
            dist = dist,
        })
    end

    if timedOut and now - self.placementRequestedAt >= BED_PLACEMENT_GRACE then
        self.failureReason = "walk_timeout"
        self:ReportFailure(ctx)
        return ETaskStatus.Failure
    end

    return ETaskStatus.Continue
end



function WalkToFurnitureOperator:_setupSeat(ctx)
    local data = ctx.intent and ctx.intent.assignedSeat
    return data ~= nil and data.setup ~= nil
end

function WalkToFurnitureOperator:_failSetupWalk(ctx, cause, dist)
    self:_warnNotArrived(ctx, cause .. ", setup failed", dist, 0)
    self:handoffToLerp(ctx)
    self.failureReason = "setup_walk_" .. cause
    self.unreached = true
    self:ReportFailure(ctx)
    return ETaskStatus.Failure
end



function WalkToFurnitureOperator:_hasLonger(ctx, now, targetPos)
    if self.measured then return false end
    self.measured = true
    local limit = NavPath.routeLimit(ctx.npc, targetPos, self.setOffFrom, now - self.startTime)
    self.timeout = limit or self.timeout
    return limit ~= nil
end

function WalkToFurnitureOperator:_updateSeat(ctx)
    local now = core.getSimulationTime()
    local pos = ctx.npc.position

    local arriveDist = ScheduleConfig.SIT_ARRIVE_DIST or 40
    local stoolArriveDist = ScheduleConfig.SIT_STOOL_ARRIVE_DIST or 60
    local stuckMult = ScheduleConfig.SIT_APPROACH_STUCK_MULTIPLIER or 2
    local stuckSeconds = ScheduleConfig.SIT_APPROACH_STUCK_SECONDS or 2.5
    local progressEpsilon = ScheduleConfig.SIT_APPROACH_PROGRESS_EPSILON or 5
    local expandedExit = arriveDist * stuckMult
    local expandedStool = stoolArriveDist * stuckMult
    local zTolerance = 50

    local targetPos = self.approachPos or self.exitPos
    local distToTarget = horizontalDist(pos, targetPos)
    local distToStool = self.hitPos and horizontalDist(pos, self.hitPos) or math.huge
    local zDiff = math.abs(pos.z - targetPos.z)

    self.lastDistSq = distToTarget * distToTarget



    local nearStool = not self.entryStart and distToStool < stoolArriveDist and distToTarget < arriveDist * 3
    local tightDist = self.entryStart and ENTRY_ARRIVE_DIST or arriveDist
    local inTight = (distToTarget < tightDist or nearStool) and zDiff < zTolerance
    local inExpanded = (distToTarget < expandedExit or distToStool < expandedStool) and zDiff < zTolerance

    if inTight then
        self:handoffToLerp(ctx)
        return ETaskStatus.Success
    end
    if self.entryStart and zDiff < zTolerance and self:_entryNearStop(now, distToTarget) then
        self:handoffToLerp(ctx)
        return ETaskStatus.Success
    end

    local approachDist = math.min(distToTarget, distToStool)
    if approachDist < self.bestApproachDist - progressEpsilon then
        self.bestApproachDist = approachDist
        self.lastProgressTime = now
    elseif inExpanded and now - self.lastProgressTime >= stuckSeconds then
        self:handoffToLerp(ctx)
        return ETaskStatus.Success
    end

    if now - self.lastWatchdogCheck >= WATCHDOG_CHECK_SECONDS then
        self.lastWatchdogCheck = now
        local status = HTNActivityBridge.getTargetedTravelStatus()
        if status and status.label == SEAT_WATCHDOG_LABEL and status.exhausted then
            if self:_setupSeat(ctx) then return self:_failSetupWalk(ctx, "nudges_spent", distToTarget) end
            self:_warnNotArrived(ctx, "nudges spent, lerped", distToTarget, pos.z - targetPos.z)
            self:_lerpFromHere(ctx)
            return ETaskStatus.Success
        end
    end


    if now - self.startTime >= self.timeout and now - self.lastProgressTime >= stuckSeconds
        and not self:_hasLonger(ctx, now, targetPos) then
        if self:_setupSeat(ctx) then return self:_failSetupWalk(ctx, "timeout", distToTarget) end
        self:_warnNotArrived(ctx, "timeout, placed", distToTarget, pos.z - targetPos.z)
        self:_instantSeatFailsafe(ctx)
        return ETaskStatus.Success
    end

    local active = ai.getActivePackage()
    if not active or active.type ~= "Travel" then
        self:_issueTravel(targetPos)
    end

    return ETaskStatus.Continue
end

function WalkToFurnitureOperator:Update(ctx)
    if self.furnitureType == "bed" then
        return self:_updateBed(ctx)
    end
    return self:_updateSeat(ctx)
end

function WalkToFurnitureOperator:Stop(ctx)
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    if self.helloHeld then
        self.helloHeld = false
        HTNActivityBridge.restoreHello()
    end
end

function WalkToFurnitureOperator:Abort(ctx)
    self:Stop(ctx)
    self:ReportFailure(ctx, self.failureReason or "walk_failed")
end

function WalkToFurnitureOperator:ReportFailure(ctx, reason)
    if self.failureReported then return end
    self.failureReported = true
    local key = (self.furnitureType == "seat") and "assignedSeat" or "assignedBed"
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = key,
        reason = reason or self.failureReason or "walk_failed",
        furnitureType = self.furnitureType,
        setup = self.setup,
        unreached = self.unreached,
        dist = self.lastDistSq and math.sqrt(self.lastDistSq) or nil,
    })
end

return WalkToFurnitureOperator
