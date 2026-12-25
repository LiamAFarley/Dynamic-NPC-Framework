






local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")
local selfActor = require('openmw.self')
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")
local LeanPose = require("scripts.ProceduralChatter.Local.LeanPose")

local LeanLeaveOperator = mc.class("LeanLeaveOperator", IOperator)

local POSE_WAIT = 2.5
local INSTANT_SECONDS = 0.25
local LERP_WALK = { maxDistance = 128, maxRise = 64 }

local function reply(ctx, hold)
    LeanPose.clear()
    core.sendGlobalEvent("PC_HTNIntentCompleted", { npcId = ctx.npc.id, key = "leanHold", token = hold.token,
        operation = "leave", requestToken = hold.leave.requestToken, reason = "left" })
    return ETaskStatus.Success
end

function LeanLeaveOperator:Start(ctx)
    local hold = ctx.intent and ctx.intent.leanHold
    if not (hold and hold.phase == "leave") then return ETaskStatus.Failure end
    self.token = hold.token
    self.requestToken = hold.leave.requestToken
    if not LeanPose.atFeet(hold) or not LeanPose.counterValid(hold) then return reply(ctx, hold) end
    local current = LeanPose.current()
    local ours = current and current.token == hold.token
    local instant = hold.leave and hold.leave.instant
    if ours and current.stage == "outro" and not instant then
        self.phase = "outro"
    elseif ours and current.stage == "hold" and not instant then
        self:_beginOut(hold)
    else
        LeanPose.cutOutro()
        LeanPose.cancelClips()
        self:_beginWalk(hold, instant)
    end
    return ETaskStatus.Continue
end

function LeanLeaveOperator:_beginOut(hold)
    local _, _, out = LeanPose.groups(hold.height)
    LeanPose.cancelClips()
    LeanPose.setStage("out")
    LeanPose.playOnce(out)
    self.phase = "out"
    self.outEnds = core.getSimulationTime() + math.max(0.1, AnimKeys.span(out, "start", "stop") or 0.9)
end

function LeanLeaveOperator:_beginWalk(hold, instant)
    if LeanPose.isApplied(hold.token) then LeanPose.releaseControls() end
    local to = hold.entry or hold.approach
    local from = selfActor.position
    local fromYaw = LeanPose.yawOf(selfActor)
    local back = util.vector3(to.x, to.y, to.z)
    local heading = math.atan2(back.x - from.x, back.y - from.y)
    self.phase = "walk"
    self.walk = { lerp = WalkLerp.begin(from, fromYaw, back, heading, LERP_WALK), from = from, to = back,
        fromYaw = fromYaw, toYaw = heading, startedAt = core.getSimulationTime(), instant = instant }
end

function LeanLeaveOperator:UpdateVisuals(ctx, dt)
    local walk = self.walk
    if self.phase ~= "walk" or not walk or walk.sent then return end
    local elapsed = core.getSimulationTime() - walk.startedAt
    local x, y, z, yaw, done
    if walk.lerp and not walk.instant then
        x, y, z, yaw, done = WalkLerp.drive(walk.lerp, elapsed)
    elseif walk.lerp then
        local u = math.min(1, elapsed / INSTANT_SECONDS)
        x, y, z, yaw = WalkLerp.sample(walk.lerp, u * walk.lerp.duration)
        done = u >= 1
    else
        local u = math.min(1, elapsed / INSTANT_SECONDS)
        x = walk.from.x + (walk.to.x - walk.from.x) * u
        y = walk.from.y + (walk.to.y - walk.from.y) * u
        z = walk.from.z + (walk.to.z - walk.from.z) * u
        yaw, done = walk.fromYaw, u >= 1
    end
    selfActor.controls.yawChange = 0
    LeanPose.sendPose(self.token, "leave", self.requestToken, x, y, z, yaw, done)
    if done then
        walk.sent = true
        walk.sentAt = core.getSimulationTime()
    end
end

function LeanLeaveOperator:Update(ctx)
    local hold = ctx.intent and ctx.intent.leanHold
    if not hold or hold.token ~= self.token or hold.phase ~= "leave" or hold.leave.requestToken ~= self.requestToken then
        return ETaskStatus.Success
    end
    local now = core.getSimulationTime()
    if self.phase == "outro" then

        local current = LeanPose.current()
        if not (current and current.token == hold.token) then return reply(ctx, hold) end
        if current.stage == "hold" then
            self:_beginOut(hold)
        elseif current.stage ~= "outro" then
            LeanPose.cancelClips()
            self:_beginWalk(hold, false)
        end
        return ETaskStatus.Continue
    end
    if self.phase == "out" then
        if now >= self.outEnds then
            if not LeanPose.atFeet(hold) then return reply(ctx, hold) end
            LeanPose.cancelClips(hold.height)
            self:_beginWalk(hold, false)
        end
        return ETaskStatus.Continue
    end
    local walk = self.walk
    if not (walk and walk.sent) then return ETaskStatus.Continue end
    local ok = LeanPose.consumeAck(self.token, "leave", self.requestToken)
    if ok == nil and now - walk.sentAt <= POSE_WAIT then return ETaskStatus.Continue end

    return reply(ctx, hold)
end

function LeanLeaveOperator:_release()
    LeanPose.cancelClips()
    if self.walk and self.walk.lerp then WalkLerp.stop(self.walk.lerp) end
    self.walk = nil
end

function LeanLeaveOperator:Stop(ctx)
    self:_release()
end

function LeanLeaveOperator:Abort(ctx)
    self:_release()
end

return LeanLeaveOperator
