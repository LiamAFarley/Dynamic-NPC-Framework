

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local SeatPose = require("scripts.ProceduralChatter.HTN.Utils.SeatPose")
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local core = require('openmw.core')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SeatEntryPlan = require("scripts.ProceduralChatter.Local.SeatEntryPlan")
local selfActor = require('openmw.self')
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")

local SeatLerpOperator = mc.class("SeatLerpOperator", IOperator)

local WALK_OPTS = { maxDistance = 160 }
local SEAT_LERP_DURATION = 1.0
local SIT_ANIMATION_TRIGGER_T = 0.40
local DEFAULT_SIT_ANIMATION_ID = "pcdbssit5"
local YAW_LERP_EPSILON = 0.08
local POSITION_LERP_EPSILON = 12
local STALE_POSTURE_DISPLACEMENT = POSITION_LERP_EPSILON * 3

local function sitAnimationId(data)
    return (data and data.animationId) or DEFAULT_SIT_ANIMATION_ID
end

local function playSitAnimation(npc, data)
    local animationId = sitAnimationId(data)
    SeatEntryPlan.syncIdle(npc, data)
    I.AnimationController.playBlendedAnimation(animationId, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendDuration = 0,
    })
end

local function cancelMovementPackages()
    ai.removePackages("Travel")
    ai.removePackages("Wander")
end

local function readActorYaw(npc)
    local fwd = npc.rotation * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

local function angleDelta(a, b)
    local diff = b - a
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end

local function sendSeatPose(ctx, pos, yaw, reason)
    core.sendGlobalEvent("PC_HTNSeatPose", {
        npcId = ctx.npc.id,
        position = { x = pos.x, y = pos.y, z = pos.z },
        yaw = yaw,
        reason = reason,
        setup = ctx.intent.assignedSeat and ctx.intent.assignedSeat.setup,
    })
end

function SeatLerpOperator:_sendFinalSeatPose(ctx, pos, yaw)
    if self.sentFinalPose then return end
    self.sentFinalPose = true
    sendSeatPose(ctx, pos, yaw, "lerp_final")
end

local function trace(ctx, fmt, ...)
    if not ScheduleConfig.DEBUG_MODE then return end
    print(string.format("[SeatLerpTrace] npc=%s " .. fmt, tostring(ctx.npc.recordId), ...))
end

function SeatLerpOperator:Start(ctx)
    cancelMovementPackages()
    local data = ctx.intent.assignedSeat
    self.setup = data and data.setup
    if not data then return ETaskStatus.Failure end
    self.lastSeatData = data

    self.facingYaw = data.facingYaw or 0
    if data.finalPos then
        self.targetPos = util.vector3(data.finalPos.x, data.finalPos.y, data.finalPos.z)
        self.targetYaw = data.finalYaw or self.facingYaw
    else
        self.targetPos, self.targetYaw = SeatPose.applySeatedPoseOffsets(
            data.hitPos, self.facingYaw,
            data.zOffset, data.fwdOffset, data.animationOffset
        )
    end
    self.startPos = ctx.npc.position
    self.startYaw = data.conversationAngle or readActorYaw(ctx.npc)
    self.yawOnly = false
    self.teleportFailed = false
    self.sentSitDownPlease = false
    self.sentFinalPose = false
    self.entryPersisted = false





    if data.teleport then
        self.lerpTime = 0
        self.entryPersisted = true
        self.sentSitDownPlease = true
        playSitAnimation(ctx.npc, data)
        self:_sendFinalSeatPose(ctx, self.targetPos, self.targetYaw or self.facingYaw)
        data.teleport = nil
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = ctx.npc.id,
            key = "assignedSeat",
            value = data,
        })
        trace(ctx, "teleport target=%s", tostring(self.targetPos))
        return ETaskStatus.Success
    end








    local posDelta = (self.startPos - self.targetPos):length()
    local stand = data.approachPos or data.exitPos
    if not Posture.isSeated(ctx) and posDelta > POSITION_LERP_EPSILON then
        ctx.intent.assignedSeat.entryAnchor = { x = self.startPos.x, y = self.startPos.y, z = self.startPos.z }
    end

    if Posture.isSeated(ctx) then
        if posDelta <= STALE_POSTURE_DISPLACEMENT then
            if data.skipWalk then
                playSitAnimation(ctx.npc, data)
            end
            trace(ctx,
                "skip already_seated_no_pose state=%s posDelta=%.2f startZ=%.2f targetZ=%.2f startYaw=%.3f targetYaw=%.3f convAngle=%s",
                tostring(NPCState.get(ctx.npc.id)),
                posDelta,
                self.startPos.z,
                self.targetPos.z,
                self.startYaw,
                self.targetYaw or self.facingYaw,
                tostring(data.conversationAngle))
            return ETaskStatus.Success
        end
        trace(ctx,
            "stale_seated_displacement posDelta=%.2f threshold=%.1f; falling through to lerp",
            posDelta, STALE_POSTURE_DISPLACEMENT)
    end
    if posDelta <= POSITION_LERP_EPSILON then
        local yawDelta = angleDelta(self.startYaw, self.targetYaw or self.facingYaw)
        if data.conversationAngle then




            trace(ctx, "skip conversation_return_no_pose posDelta=%.2f yawDelta=%.3f state=%s convAngle=%s",
                posDelta,
                yawDelta,
                tostring(NPCState.get(ctx.npc.id)),
                tostring(data.conversationAngle))
            return ETaskStatus.Success
        end
        if math.abs(yawDelta) <= YAW_LERP_EPSILON then
            self:_sendFinalSeatPose(ctx, self.targetPos, self.targetYaw or self.facingYaw)
            trace(ctx, "skip close_enough posDelta=%.2f yawDelta=%.3f startZ=%.2f targetZ=%.2f",
                posDelta, yawDelta, self.startPos.z, self.targetPos.z)
            return ETaskStatus.Success
        end
        trace(ctx, "yaw_only posDelta=%.2f yawDelta=%.3f startZ=%.2f targetZ=%.2f state=%s convAngle=%s",
            posDelta,
            yawDelta,
            self.startPos.z,
            self.targetPos.z,
            tostring(NPCState.get(ctx.npc.id)),
            tostring(data.conversationAngle))
        self.yawOnly = true
        self.startPos = self.targetPos
    end

    self.lerpTime = SEAT_LERP_DURATION

    self.walk = nil
    if stand and not self.yawOnly and not Posture.isSeated(ctx) then
        self.walk = WalkLerp.begin(self.startPos, readActorYaw(ctx.npc), stand,
            self.targetYaw or self.facingYaw, WALK_OPTS)
        if self.walk then
            self.walkElapsed = 0
            self.startPos = util.vector3(stand.x, stand.y, stand.z)
            trace(ctx, "walk_lerp dist=%.1f duration=%.2f", self.walk.distance, self.walk.duration)
        end
    end

    ai.removePackages("Travel")

    return ETaskStatus.Continue
end

function SeatLerpOperator:UpdateVisuals(ctx, dt)
    selfActor.controls.yawChange = 0



    if self.walk then
        self.walkElapsed = self.walkElapsed + dt
        local x, y, z, yaw, done = WalkLerp.drive(self.walk, self.walkElapsed)
        sendSeatPose(ctx, util.vector3(x, y, z), yaw, "lerp")
        if done then self.walk = nil end
        return
    end
    if self.lerpTime > 0 then
        self.lerpTime = math.max(0, self.lerpTime - dt)
        local t = 1.0 - (self.lerpTime / SEAT_LERP_DURATION)
        if t >= SIT_ANIMATION_TRIGGER_T and not self.sentSitDownPlease then
            self.sentSitDownPlease = true
            playSitAnimation(ctx.npc, ctx.intent.assignedSeat)
        end
        local currX = self.startPos.x + (self.targetPos.x - self.startPos.x) * t
        local currY = self.startPos.y + (self.targetPos.y - self.startPos.y) * t
        local currZ = self.startPos.z + (self.targetPos.z - self.startPos.z) * t
        local endYaw = self.targetYaw or self.facingYaw
        local currYaw = self.yawOnly
            and (self.startYaw + angleDelta(self.startYaw, endYaw) * t)
            or endYaw
        if self.lerpTime <= 0 then
            self:_sendFinalSeatPose(ctx, self.targetPos, endYaw)
        else
            sendSeatPose(ctx, util.vector3(currX, currY, currZ), currYaw, "lerp")
        end
    else
        if not self.sentSitDownPlease then
            self.sentSitDownPlease = true
            playSitAnimation(ctx.npc, ctx.intent.assignedSeat)
        end
        self:_sendFinalSeatPose(ctx, self.targetPos, self.targetYaw or self.facingYaw)
    end
end

function SeatLerpOperator:Update(ctx)
    local data = ctx.intent.assignedSeat
    if not data then return ETaskStatus.Failure end
    self.lastSeatData = data
    if self.teleportFailed then
        return ETaskStatus.Failure
    end
    if self.lerpTime <= 0 then






        if self:_persistEntryAnchor(ctx) then
            self:_sendLerpObservation(ctx)
        end
        return ETaskStatus.Success
    end
    return ETaskStatus.Continue
end

function SeatLerpOperator:_persistEntryAnchor(ctx)

    if self.entryPersisted then return false end
    self.entryPersisted = true
    if not self.startPos then return false end
    local anchor = { x = self.startPos.x, y = self.startPos.y, z = self.startPos.z }
    if ctx.intent and ctx.intent.assignedSeat then
        ctx.intent.assignedSeat.entryAnchor = anchor
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = ctx.npc.id,
            key = "assignedSeat",
            value = ctx.intent.assignedSeat,
        })
        self.persistedAnchor = anchor
        return true
    end
    return false
end




function SeatLerpOperator:_sendLerpObservation(ctx)
    if self.observationSent then return end
    local data = ctx.intent and ctx.intent.assignedSeat
    local anchor = self.persistedAnchor or (data and data.entryAnchor)
    if not data or not anchor then return end
    if data.stoolId == nil or not data.placementKey then return end
    local cellKey = SpatialIdentity.normalizeCellKey(ctx.npc.cell)
    if not cellKey then return end
    self.observationSent = true
    local startYaw = tonumber(self.startYaw)
    if startYaw ~= nil and (startYaw ~= startYaw or startYaw == math.huge or startYaw == -math.huge) then
        startYaw = nil
    end
    core.sendGlobalEvent("PC_SpatialLerpObservation", {
        npcId = ctx.npc.id,
        interaction = "sit",
        cellKey = cellKey,
        objectId = tostring(data.stoolId),
        slotIndex = tonumber(data.slotIndex) or 1,
        placementKey = data.placementKey,
        candidateId = data.candidateId,
        startPos = { x = anchor.x, y = anchor.y, z = anchor.z },
        startYaw = startYaw,
    })
end

function SeatLerpOperator:Stop(ctx)
    if self.walk then
        WalkLerp.stop(self.walk)
        self.walk = nil
    end


    if ctx.intent and ctx.intent.assignedSeat then
        return
    end


    local npcState = NPCState.get(ctx.npc.id)
    if npcState == "conversation" or npcState == "pending_conversation" then
        return
    end
    if ctx.intent and ctx.intent.convPartner then
        return
    end


    local animationId = sitAnimationId(ctx.intent and ctx.intent.assignedSeat)
    anim.cancel(selfActor, animationId)
    ctx.intent.assignedSeat = nil
    if ctx.WorldState then
        ctx.WorldState[WS.HasAssignedSeat] = 0
    end
    if not self.aborting then
        core.sendGlobalEvent("PC_HTNIntentCompleted", {
            npcId = ctx.npc.id,
            key = "assignedSeat",
            reason = "preempted",
            setup = self.setup,
        })
    end
end

function SeatLerpOperator:Abort(ctx)
    self.aborting = true
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "assignedSeat",
        reason = self.teleportFailed and "seat_lerp_teleport_failed" or "seat_lerp_aborted",
        setup = self.setup,
    })
    self:Stop(ctx)
    self.aborting = false
end

return SeatLerpOperator
