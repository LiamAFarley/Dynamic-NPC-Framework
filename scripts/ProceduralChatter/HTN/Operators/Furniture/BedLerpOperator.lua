

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local core = require('openmw.core')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local SleepLogic = nil
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local selfActor = require('openmw.self')
local Posture = require('scripts.ProceduralChatter.HTN.Utils.Posture')
local ScalePolicy = require('scripts.ProceduralChatter.Shared.ScalePolicy')

local BED_LERP_DURATION = 0.5
local MAX_VISUAL_DT = 0.05
local SLEEP_ANIM_TRIGGER_T = 0.40
local RESTORED_POSTURE_DISPLACEMENT = 36

local ENTERED_BY_CLIP_DISPLACEMENT = 6

local BedLerpOperator = mc.class("BedLerpOperator", IOperator)

local function getSleepLogic()
    if not SleepLogic then
        SleepLogic = require("scripts.ProceduralChatter.Local.SleepLogic")
    end
    return SleepLogic
end

local function cancelMovementPackages()
    ai.removePackages("Travel")
    ai.removePackages("Wander")
end




local BED_LERP_TRACE = false

local function trace(ctx, fmt, ...)
    if not BED_LERP_TRACE then return end
    print(string.format("[BedLerpTrace] npc=%s " .. fmt, tostring(ctx.npc.recordId), ...))
end

local function readActorYaw(npc)
    local fwd = npc.rotation * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

local function sendBedPose(ctx, pos, yaw, reason)
    core.sendGlobalEvent("PC_HTNBedPose", {
        actor = ctx.npc,
        npcId = ctx.npc.id,
        position = { x = pos.x, y = pos.y, z = pos.z },
        yaw = yaw,
        reason = reason,
    })
end

local function playSleepAnimation(npc, data)
    local logic = getSleepLogic()
    local sleepAnim = logic.getSleepAnimation(npc, data, "idle")
    if not sleepAnim then return false end
    I.AnimationController.playBlendedAnimation(sleepAnim, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendMask = 15,
        blendDuration = BED_LERP_DURATION * (1 - SLEEP_ANIM_TRIGGER_T),
    })
    return true
end

function BedLerpOperator:Start(ctx)
    local data = ctx.intent.assignedBed
    if not data then return ETaskStatus.Failure end
    self.lastBedData = data
    self.bedCell = SpatialIdentity.normalizeCellKey(ctx.npc.cell)
    self.finished = false
    self.aborted = false
    self.lerpTime = 0
    self.targetPos = nil
    self.didFinalSnap = true
    self.finalPoseHandedOff = false
    self.observationSent = false
    cancelMovementPackages()

    local pos = util.vector3(data.seatedPos.x, data.seatedPos.y, data.seatedPos.z)
    local offset = (ctx.npc.position - pos):length()

    local restoredPosture = (Posture.isSleeping(ctx)
            and offset <= RESTORED_POSTURE_DISPLACEMENT * ScalePolicy.actorPoseScale(ctx.npc))
        or (data.entry ~= nil and offset <= ENTERED_BY_CLIP_DISPLACEMENT)
    if data.teleport or restoredPosture then
        sendBedPose(ctx, pos, data.seatedPos.yaw or 0, data.teleport and 'teleport' or 'recovery')
        self.finished = true
        return ETaskStatus.Success
    end

    self.startPos = ctx.npc.position
    self.startYaw = readActorYaw(ctx.npc)
    self.targetPos = util.vector3(data.seatedPos.x, data.seatedPos.y, data.seatedPos.z)
    self.targetYaw = data.seatedPos.yaw or 0
    self.elapsed = 0
    self.lerpTime = BED_LERP_DURATION
    self.didFinalSnap = false
    self.didSleepAnim = false
    self.finalPoseHandedOff = false
    self.observationSent = false

    local exitPos = data.exitPos and util.vector3(data.exitPos.x, data.exitPos.y, data.exitPos.z)
    trace(ctx, "start start=%s target=%s exit=%s delta=%.2f targetYaw=%.3f",
        tostring(self.startPos),
        tostring(self.targetPos),
        tostring(exitPos),
        (self.targetPos - self.startPos):length(),
        data.seatedPos.yaw or 0)

    return ETaskStatus.Continue
end

function BedLerpOperator:UpdateVisuals(ctx, dt)
    selfActor.controls.yawChange = 0



    if self.lerpTime > 0 then
        local step = math.min(math.max(dt or 0, 0), MAX_VISUAL_DT)
        self.elapsed = math.min(BED_LERP_DURATION, (self.elapsed or 0) + step)
        self.lerpTime = math.max(0, BED_LERP_DURATION - self.elapsed)
        local t = self.elapsed / BED_LERP_DURATION
        local curr = self.startPos + (self.targetPos - self.startPos) * t
        sendBedPose(ctx, curr, self.targetYaw, self.lerpTime <= 0 and "lerp_final" or "lerp")
        if self.lerpTime <= 0 then self.finalPoseHandedOff = true end
        if t >= SLEEP_ANIM_TRIGGER_T and not self.didSleepAnim then
            self.didSleepAnim = true
            playSleepAnimation(ctx.npc, ctx.intent.assignedBed or self.lastBedData)
        end
        trace(ctx, "visual t=%.3f pos=%s step=%.3f remaining=%.3f", t, tostring(curr), step, self.lerpTime)
    elseif not self.didFinalSnap and self.targetPos then
        self.didFinalSnap = true
        self.finalPoseHandedOff = true
        sendBedPose(ctx, self.targetPos, self.targetYaw, "lerp_final")
        trace(ctx, "final pos=%s", tostring(self.targetPos))
    end
end

function BedLerpOperator:Update(ctx)
    if ctx.intent.assignedBed then
        self.lastBedData = ctx.intent.assignedBed
    end
    if self.lerpTime <= 0 then



        if self.finalPoseHandedOff then
            self:_sendLerpObservation(ctx)
        end
        self.finished = true
        return ETaskStatus.Success
    end
    return ETaskStatus.Continue
end






function BedLerpOperator:_sendLerpObservation(ctx)
    if self.observationSent or not self.startPos then return end
    local data = (ctx.intent and ctx.intent.assignedBed) or self.lastBedData
    if not data or not data.placementKey or data.bedId == nil then return end
    local cellKey = SpatialIdentity.normalizeCellKey(ctx.npc.cell)
    if not cellKey then return end
    self.observationSent = true
    local startYaw = tonumber(self.startYaw)
    if startYaw ~= nil and (startYaw ~= startYaw or startYaw == math.huge or startYaw == -math.huge) then
        startYaw = nil
    end
    core.sendGlobalEvent("PC_SpatialLerpObservation", {
        npcId = ctx.npc.id,
        interaction = "sleep",
        cellKey = cellKey,
        objectId = tostring(data.bedId),
        slotIndex = tonumber(data.slotIndex) or 1,
        placementKey = data.placementKey,
        candidateId = data.candidateId,
        startPos = { x = self.startPos.x, y = self.startPos.y, z = self.startPos.z },
        startYaw = startYaw,
    })
end

function BedLerpOperator:Stop(ctx)
    if self.finished then return end
    local bed = ctx.intent.assignedBed
    local previous = self.lastBedData
    if ctx.intent.wakeRequest then


        self.lerpTime = 0
        return
    end
    if bed and previous and tostring(bed.bedId) == tostring(previous.bedId)
        and bed.gameTime == previous.gameTime and not ctx.intent.hostile
        and not ctx.intent.scheduleDeparture and not ctx.intent.pendingArrivalWalk
        and not ctx.intent.pendingTransitionWalk and not ctx.intent.pendingExteriorTravel then


        self.lerpTime = 0
        return
    end
    self:Abort(ctx)
end

function BedLerpOperator:Abort(ctx)
    if self.finished or self.aborted then return end
    self.aborted = true
    local logic = getSleepLogic()
    local sleepAnim = logic.getSleepAnimation(ctx.npc, self.lastBedData, 'idle')
    if sleepAnim then anim.cancel(selfActor, sleepAnim) end
    local data = ctx.intent.assignedBed or self.lastBedData
    if data and data.exitPos then
        local pos = util.vector3(data.exitPos.x, data.exitPos.y, data.exitPos.z)
        core.sendGlobalEvent('PC_HTNWakePose', {
            npcId = ctx.npc.id, actor = ctx.npc,
            position = { x = pos.x, y = pos.y, z = pos.z },
            yaw = data.exitPos.yaw,
            bedId = data.bedId, claimGameTime = data.gameTime,
            cellKey = self.bedCell, reason = 'bed_abort',
        })
    end
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "assignedBed",
        reason = "lerp_aborted",
        bedId = data and data.bedId,
        claimGameTime = data and data.gameTime,
        actor = ctx.npc,
    })
end

return BedLerpOperator
