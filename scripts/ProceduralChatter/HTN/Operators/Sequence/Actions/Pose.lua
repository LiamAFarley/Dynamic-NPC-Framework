







local core = require('openmw.core')
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local selfActor = require('openmw.self')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local SequencePoseAcks = require("scripts.ProceduralChatter.Local.SequencePoseAcks")
local SequenceKeptOverlay = require("scripts.ProceduralChatter.Local.SequenceKeptOverlay")

local Pose = {}
Pose.__index = Pose

local NEVER_PLAYING_GRACE = 1.0
local SEATED_ANIMATION_TRIGGER_T = 0.40

function Pose.new()
    return setmetatable({ finished = false }, Pose)
end

local function yawOfSelf()
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

local function lerpAngle(a, b, t)
    local diff = b - a
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return a + diff * t
end

function Pose:start(ctx, payload)
    if type(payload.position) ~= "table" then
        return nil, "missing_position"
    end
    self.from = selfActor.position
    self.fromYaw = yawOfSelf()
    self.to = util.vector3(payload.position.x, payload.position.y,
        payload.keepHeight and self.from.z or payload.position.z)
    self.toYaw = tonumber(payload.yaw) or self.fromYaw
    self.lerp = math.max(0, tonumber(payload.lerpSeconds) or 0)
    self.lockPose = payload.lockPose == true
    self.startedAt = core.getSimulationTime()
    self.runId = payload.runId
    self.actionId = payload.actionId
    self.dispatchGeneration = payload.dispatchGeneration
    self.key = tostring(self.runId) .. ":" .. tostring(self.actionId) .. ":" .. tostring(self.dispatchGeneration)
    self.sentFinal = false

    self.animation = payload.animation
    self.animLoops = tonumber(payload.loops) or (self.lockPose and 9999 or 1)
    self.animDuration = tonumber(payload.duration)
    self.animForceLoop = payload.forceLoop
    self.animMask = tonumber(payload.mask)
    self.animPriority = payload.priority
    self.animSpeed = tonumber(payload.speed)
    self.animStarted = false
    self.animObserved = false
    self.animStartedAt = nil
    self.animCompletedByDuration = false
    if self.lerp <= 0 then
        self:_send(1)
        self.sentFinal = true
    end
    return true
end



local posePosition = {}
local posePayload = { position = posePosition }

function Pose:_send(alpha, held)
    posePosition.x = self.from.x + (self.to.x - self.from.x) * alpha
    posePosition.y = self.from.y + (self.to.y - self.from.y) * alpha
    posePosition.z = self.from.z + (self.to.z - self.from.z) * alpha
    posePayload.npcId = selfActor.id
    posePayload.runId = self.runId
    posePayload.actionId = self.actionId
    posePayload.dispatchGeneration = self.dispatchGeneration
    posePayload.yaw = lerpAngle(self.fromYaw, self.toYaw, alpha)
    posePayload.final = alpha >= 1 and not held
    core.sendGlobalEvent("PC_SequencePoseApply", posePayload)
end

function Pose:_startAnimation()
    SequenceKeptOverlay.claim(self.animation)
    self.animStarted = true
    self.animStartedAt = self.animStartedAt or core.getSimulationTime()
    local opts = {
        loops = self.animLoops,
        priority = self.lockPose and anim.PRIORITY.Scripted or anim.PRIORITY.Movement,
    }
    if self.lockPose then opts.autoDisable = false end
    if self.animForceLoop ~= nil then
        opts.forceLoop = self.animForceLoop == true
    end
    if self.animMask ~= nil then
        opts.blendMask = self.animMask
    end


    if self.animPriority ~= nil then
        opts.priority = self.animPriority
    elseif opts.blendMask ~= nil then
        opts.priority = anim.PRIORITY.Scripted
    end
    if self.animSpeed ~= nil then
        opts.speed = self.animSpeed
    end
    I.AnimationController.playBlendedAnimation(self.animation, opts)
end

function Pose:update(now)
    if not self.sentFinal then
        return "running"
    end
    if not self.poseApplied then
        local ok = SequencePoseAcks.consume(self.key)
        if ok == false then
            return "failed", "pose_apply_failed"
        end
        if ok ~= true then
            return "running"
        end
        self.poseApplied = true
        self.appliedAt = now
    end
    if not self.animation then
        if self.animDuration and now < self.appliedAt + self.animDuration then
            return "running"
        end
        self.finished = true
        return "done"
    end
    if not self.animStarted then
        self:_startAnimation()
        return "running"
    end
    local elapsed = now - self.animStartedAt
    local playing = anim.isPlaying(selfActor, self.animation)
    if playing then self.animObserved = true end
    if not self.animObserved and elapsed > NEVER_PLAYING_GRACE then
        self.finished = true
        return "failed", "animation_never_played"
    end
    if self.animDuration and self.animDuration > 0 and now - self.appliedAt >= self.animDuration then
        self.finished = true
        self.animCompletedByDuration = true
        return "done"
    end
    if self.lockPose then
        return "running"
    end
    if playing then
        return "running"
    end
    if self.animObserved then
        self.finished = true
        return "done"
    end
    return "running"
end

function Pose:updateVisuals(ctx, dt)
    if self.finished then return end
    if not self.sentFinal then



        selfActor.controls.yawChange = 0
        local alpha = math.min(1, (core.getSimulationTime() - self.startedAt) / self.lerp)
        if self.lockPose and self.animation and not self.animStarted
            and alpha >= SEATED_ANIMATION_TRIGGER_T then
            self:_startAnimation()
        end
        self:_send(alpha)
        if alpha >= 1 then self.sentFinal = true end
        return
    end
    if not (self.lockPose and self.poseApplied) then return end
    selfActor.controls.yawChange = 0
    self:_send(1, true)
    if self.animStarted and self.animObserved and self.animation
        and not anim.isPlaying(selfActor, self.animation) then
        self:_startAnimation()
    end
end

function Pose:stop()
    if not self.animation or not self.animStarted then return end
    if self.finished and not self.animCompletedByDuration then return end
    anim.cancel(selfActor, self.animation)
end

return Pose
