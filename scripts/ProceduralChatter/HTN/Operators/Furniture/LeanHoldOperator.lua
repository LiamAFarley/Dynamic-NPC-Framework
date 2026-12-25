







local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local nearby = require('openmw.nearby')
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")
local selfActor = require('openmw.self')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local LeanPose = require("scripts.ProceduralChatter.Local.LeanPose")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FurnitureRouteScorer = require("scripts.ProceduralChatter.Shared.FurnitureRouteScorer")

local LeanHoldOperator = mc.class("LeanHoldOperator", IOperator)

local WALK_ARRIVE = 24
local WALK_TIMEOUT = 40


local STALL_SECONDS = 6
local STALL_REACH = 16

local MAX_LERP = 96
local LERP_WALK = { maxDistance = MAX_LERP }
local POSE_WAIT = 2.5
local FLOOR_BAND = 24
local CLEARANCE_Z = 40
local DISPLACE_CHECK_SECONDS = 1

local function vec(p) return util.vector3(p.x, p.y, p.z) end

local function horizontal(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function fail(ctx, hold, reason)
    core.sendGlobalEvent("PC_HTNIntentFailed", { npcId = ctx.npc.id, key = "leanHold", token = hold.token,
        operation = "hold", reason = reason })
    return ETaskStatus.Failure
end


local function wayInClear(from, feet)
    local lift = util.vector3(0, 0, CLEARANCE_Z)
    local below = util.vector3(0, 0, FLOOR_BAND)
    for _, point in ipairs({ (from + feet) * 0.5, feet }) do
        local down = nearby.castRay(point + lift, point - below, { ignore = selfActor })
        if not (down.hit and math.abs(down.hitPos.z - point.z) <= FLOOR_BAND) then return false, "no_floor" end
    end
    local across = nearby.castRay(from + lift, feet + lift, { ignore = selfActor })
    if across.hit and horizontal(across.hitPos, feet) > 2 then return false, "way_blocked" end
    return true
end

function LeanHoldOperator:_record(hold, entry)
    return { token = hold.token, feet = hold.feet, yaw = hold.yaw, height = hold.height,
        cellKey = hold.cellKey, entry = entry, object = self.counter }
end

function LeanHoldOperator:_hold(ctx, hold)
    self.phase = "hold"
    LeanPose.setStage("hold")
    LeanPose.playHold()
    self.checkAt = core.getSimulationTime() + DISPLACE_CHECK_SECONDS
    ctx.IsDirty = true
end

function LeanHoldOperator:Start(ctx)
    local hold = ctx.intent and ctx.intent.leanHold
    if not hold or hold.phase == "leave" then return ETaskStatus.Failure end
    self.token = hold.token
    self.phase = nil
    if SpatialIdentity.normalizeCellKey(selfActor.cell) ~= hold.cellKey then return fail(ctx, hold, "cell_changed") end
    local valid
    valid, self.counter = LeanPose.counterValid(hold)
    if not valid then return fail(ctx, hold, "counter_moved") end
    local into, idle, out = LeanPose.groups(hold.height)
    if not (anim.hasGroup(selfActor, into) and anim.hasGroup(selfActor, idle) and anim.hasGroup(selfActor, out)) then
        return fail(ctx, hold, "lean_clip_missing")
    end
    ai.removePackages("Wander")
    if (LeanPose.isApplied(hold.token) or hold.phase == "settled") and not LeanPose.atFeet(hold) then
        LeanPose.clear()
        return fail(ctx, hold, "displaced")
    end
    if LeanPose.isApplied(hold.token) then
        if hold.phase == "approach" and LeanPose.current().stage == "in" then
            self.entry = LeanPose.current().entry
            self:_playIn(hold)
            return ETaskStatus.Continue
        end
        self:_hold(ctx, hold)
        return ETaskStatus.Continue
    end
    if hold.phase == "settled" then

        LeanPose.set(self:_record(hold, hold.entry or hold.approach))
        self:_hold(ctx, hold)
        return ETaskStatus.Continue
    end
    local approach = NavPath.nearest(selfActor, vec(hold.approach),
        util.vector3(WALK_ARRIVE, WALK_ARRIVE, FLOOR_BAND))
    if not approach or math.abs(approach.z - hold.feet.z) > FLOOR_BAND then
        return fail(ctx, hold, "approach_floor")
    end
    self.approachPoint = approach
    if (selfActor.position - approach):length() <= WALK_ARRIVE then
        return self:_beginLerp(ctx, hold) and ETaskStatus.Continue or ETaskStatus.Failure
    end

    local _, lengths = FurnitureRouteScorer.rankPoints(selfActor.object, { { id = "spot", pos = approach } })
    if not lengths.spot then return fail(ctx, hold, "approach_unreachable") end
    self.phase = "walk"
    self.walkStarted = core.getSimulationTime()
    self.stoodAt, self.stoodSince = selfActor.position, self.walkStarted
    ai.startPackage({ type = "Travel", destPosition = approach, isRepeat = false })
    HTNActivityBridge.armTargetedTravel(approach, "walk_to_lean", WALK_ARRIVE)
    HTNActivityBridge.suppressHello()
    self.helloHeld = true
    return ETaskStatus.Continue
end

function LeanHoldOperator:_playIn(hold)
    local into = LeanPose.groups(hold.height)
    LeanPose.setStage("in")
    LeanPose.playOnce(into)
    self.phase = "in"
    self.inEnds = core.getSimulationTime() + math.max(0.1,
        AnimKeys.span(into, "start", "stop") or 0.9)
end

function LeanHoldOperator:_beginLerp(ctx, hold)
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    local from = selfActor.position
    local feet = vec(hold.feet)
    local fromYaw = LeanPose.yawOf(selfActor)
    local approach = vec(hold.approach) - feet
    local offset = from - feet
    if offset.x * approach.x + offset.y * approach.y <= 0 or not LeanPose.counterValid(hold, self.counter) then
        fail(ctx, hold, "approach_changed")
        return false
    end
    if horizontal(from, feet) > MAX_LERP then
        fail(ctx, hold, "lerp_too_long")
        return false
    end
    local clear, why = wayInClear(from, feet)
    if not clear then
        fail(ctx, hold, why)
        return false
    end
    local walk = WalkLerp.begin(from, fromYaw, feet, hold.yaw, LERP_WALK)
    if not walk and math.abs(feet.z - from.z) > WalkLerp.MAX_RISE then
        fail(ctx, hold, "lerp_rise")
        return false
    end
    self.phase = "lerp"
    self.entry = { x = from.x, y = from.y, z = from.z }
    self.lerp = { walk = walk, from = from, fromYaw = fromYaw, to = feet, toYaw = hold.yaw,
        startedAt = core.getSimulationTime() }
    self.poseAck = nil
    return true
end

function LeanHoldOperator:UpdateVisuals(ctx, dt)
    local lerp = self.lerp
    if self.phase ~= "lerp" or not lerp or lerp.sent then return end
    local elapsed = core.getSimulationTime() - lerp.startedAt
    local x, y, z, yaw, done
    if lerp.walk then
        x, y, z, yaw, done = WalkLerp.drive(lerp.walk, elapsed)
    else
        local u = math.min(1, elapsed / 0.4)
        local d = (lerp.toYaw - lerp.fromYaw + math.pi) % (2 * math.pi) - math.pi
        x = lerp.from.x + (lerp.to.x - lerp.from.x) * u
        y = lerp.from.y + (lerp.to.y - lerp.from.y) * u
        z = lerp.from.z + (lerp.to.z - lerp.from.z) * u
        yaw, done = lerp.fromYaw + d * u, u >= 1
    end
    selfActor.controls.yawChange = 0
    LeanPose.sendPose(self.token, "hold", nil, x, y, z, yaw, done)
    if done then
        lerp.sent = true
        lerp.sentAt = core.getSimulationTime()
    end
end



local function forgetEnded(ctx, token)
    local hold = ctx and ctx.intent and ctx.intent.leanHold
    if not hold or hold.token ~= token then
        local current = LeanPose.current()
        if current and current.token == token then LeanPose.clear() end
    end
end

function LeanHoldOperator:Update(ctx)
    local hold = ctx.intent and ctx.intent.leanHold
    if not hold or hold.token ~= self.token or hold.phase == "leave" then
        forgetEnded(ctx, self.token)
        return ETaskStatus.Success
    end
    local now = core.getSimulationTime()
    if self.phase == "walk" then
        if (selfActor.position - self.approachPoint):length() <= WALK_ARRIVE then
            return self:_beginLerp(ctx, hold) and ETaskStatus.Continue or ETaskStatus.Failure
        end
        local active = ai.getActivePackage()
        local walking = active and active.type == "Travel"
        if horizontal(selfActor.position, self.stoodAt) > STALL_REACH then
            self.stoodAt, self.stoodSince = selfActor.position, now
        end
        local stalled = now - self.walkStarted > WALK_TIMEOUT or now - self.stoodSince > STALL_SECONDS

        if (not walking or stalled) and horizontal(selfActor.position, hold.feet) <= MAX_LERP then
            return self:_beginLerp(ctx, hold) and ETaskStatus.Continue or ETaskStatus.Failure
        end
        if stalled then return fail(ctx, hold, "approach_unreachable") end
        if not walking then
            ai.startPackage({ type = "Travel", destPosition = self.approachPoint, isRepeat = false })
        end
        return ETaskStatus.Continue
    elseif self.phase == "lerp" then
        local lerp = self.lerp
        if not lerp.sent then return ETaskStatus.Continue end
        if self.poseAck == nil then self.poseAck = LeanPose.consumeAck(self.token, "hold") end
        if self.poseAck == false then return fail(ctx, hold, "placement_refused") end
        if self.poseAck == nil then
            if now - lerp.sentAt > POSE_WAIT then return fail(ctx, hold, "placement_timeout") end
            return ETaskStatus.Continue
        end
        if not LeanPose.atFeet(hold) then return fail(ctx, hold, "displaced") end
        LeanPose.set(self:_record(hold, self.entry))
        self:_playIn(hold)
        return ETaskStatus.Continue
    elseif self.phase == "in" then
        if now < self.inEnds then return ETaskStatus.Continue end
        if not LeanPose.atFeet(hold) or not LeanPose.counterValid(hold, self.counter) then
            LeanPose.clear()
            return fail(ctx, hold, "lean_in_displaced")
        end
        self:_hold(ctx, hold)
        core.sendGlobalEvent("PC_HTNIntentCompleted", { npcId = ctx.npc.id, key = "leanHold", token = hold.token,
            reason = "applied", entry = self.entry })
        return ETaskStatus.Continue
    elseif self.phase == "hold" then
        if not LeanPose.isApplied(hold.token) then return ETaskStatus.Failure end
        if now >= self.checkAt then
            self.checkAt = now + DISPLACE_CHECK_SECONDS
            if not LeanPose.atFeet(hold) then
                LeanPose.clear()
                return fail(ctx, hold, "displaced")
            end
            if not LeanPose.counterValid(hold, self.counter) then
                LeanPose.clear()
                return fail(ctx, hold, "counter_moved")
            end
        end
        LeanPose.playHold()
        return ETaskStatus.Continue
    end
    return ETaskStatus.Failure
end

function LeanHoldOperator:_release()
    ai.removePackages("Travel")
    if self.phase == "walk" then HTNActivityBridge.clearTargetedTravel() end
    if self.lerp and self.lerp.walk then WalkLerp.stop(self.lerp.walk) end
    self.lerp = nil
    if self.helloHeld then
        self.helloHeld = false
        HTNActivityBridge.restoreHello()
    end

    if self.phase == "in" or self.phase == "hold" then LeanPose.cancelClips() end
end

function LeanHoldOperator:Stop(ctx)
    self:_release()
    forgetEnded(ctx, self.token)
end

function LeanHoldOperator:Abort(ctx)
    self:_release()
    forgetEnded(ctx, self.token)
end

return LeanHoldOperator
