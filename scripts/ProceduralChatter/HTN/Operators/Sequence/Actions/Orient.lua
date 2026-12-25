




local util = require('openmw.util')
local core = require('openmw.core')
local selfActor = require('openmw.self')
local SeatPose = require('scripts.ProceduralChatter.HTN.Utils.SeatPose')
local SequenceMeetSignals = require('scripts.ProceduralChatter.Local.SequenceMeetSignals')

local Orient = {}
Orient.__index = Orient

function Orient.new()
    return setmetatable({ finished = false }, Orient)
end

function Orient:start(ctx, payload)
    self.targetYaw = tonumber(payload.yaw)
    if self.targetYaw == nil then
        return nil, "missing_yaw"
    end
    if ctx.intent and ctx.intent.seatedSequence and ctx.intent.assignedSeat then

        self.targetYaw = SeatPose.capSequenceAngle(ctx.intent.assignedSeat, self.targetYaw)
    end
    self.thresholdRad = math.rad(tonumber(payload.thresholdDegrees) or 10)

    self.meetFrom = payload.onMeet and payload.towardNpcId and tostring(payload.towardNpcId) or nil
    self.turn = nil
    self.finished = false
    return true
end

local function wrap(diff)
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end

local function currentYaw()
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

local function wrappedDelta(targetYaw)
    return wrap(targetYaw - currentYaw())
end


function Orient:_meetYaw()
    if not self.turn then
        local signal = SequenceMeetSignals.take(self.meetFrom)
        if not signal then return nil end
        local at = selfActor.position
        local yaw = math.atan2(signal.point.x - at.x, signal.point.y - at.y)
        self.targetYaw = yaw

        self.turn = { from = currentYaw(), arc = wrap(yaw - currentYaw()), at = signal.at, seconds = signal.seconds }
        self.turn.last = self.turn.from
    end
    local t = self.turn
    local f = t.seconds > 0 and math.min(1, (core.getSimulationTime() - t.at) / t.seconds) or 1
    if f >= 1 then return self.targetYaw end
    return t.from + t.arc * (1 - math.cos(math.pi * f)) / 2
end






function Orient:updateVisuals(ctx, dt)
    if self.finished then return end
    if self.meetFrom and not (self.turn and self.turn.landed) then
        local yaw = self:_meetYaw()
        if not yaw then return end

        selfActor.controls.yawChange = wrap(yaw - self.turn.last)
        self.turn.last = yaw
        self.turn.landed = yaw == self.targetYaw
        return
    end
    local diff = wrappedDelta(self.targetYaw)


    if math.abs(diff) <= self.thresholdRad then
        selfActor.controls.yawChange = 0
        self.finished = true
        return
    end

    local maxDelta = 5.0 * (dt or 0)
    selfActor.controls.yawChange = util.clamp(diff * 0.5, -maxDelta, maxDelta)
end

function Orient:update(now)
    if self.finished then return "done" end
    if self.meetFrom and not self.turn then return "running" end
    local diff = wrappedDelta(self.targetYaw)
    if math.abs(diff) <= self.thresholdRad then
        selfActor.controls.yawChange = 0
        self.finished = true
        return "done"
    end
    return "running"
end

function Orient:stop()
    self.targetYaw = nil
    selfActor.controls.yawChange = 0
end

return Orient
