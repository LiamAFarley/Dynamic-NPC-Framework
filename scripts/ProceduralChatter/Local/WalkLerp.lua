





local types = require('openmw.types')
local selfActor = require('openmw.self')
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local anim = BehaviorControl.animation
local I = BehaviorControl.interfaces

local WalkLerp = {}

WalkLerp.ENABLED = true
WalkLerp.GROUP = 'walkforward'



WalkLerp.GROUND_SPEED = { base = 139.33, female = 139.33, kna = 100.02 }

WalkLerp.MIN_DISTANCE = 8
WalkLerp.MAX_RISE = 24
WalkLerp.RAMP_SECONDS = 0.25
WalkLerp.MAX_TURN_RATE = math.rad(360)

local FULL_HEADING_DISTANCE = 24


local STEP_NO_TURN = math.rad(35)
local STEP_TURN_FULL = math.rad(60)

local MIN_RATE_SHARE = 0.35
local RATE_EPSILON = 0.02

local function shortestArc(from, to)
    return ((to - from + math.pi) % (2 * math.pi)) - math.pi
end

local function smooth(u)
    if u <= 0 then return 0 end
    if u >= 1 then return 1 end
    return u * u * (3 - 2 * u)
end


local function rampDistance(peak, ramp, u)
    local u3 = u * u * u
    return peak * ramp * (u3 - 0.5 * u3 * u)
end

local function groundSpeed(actor)
    local record = types.NPC.record(actor)
    local race = types.NPC.races.record(record.race)
    return WalkLerp.GROUND_SPEED[race.isBeast and "kna" or (record.isMale and "base" or "female")]
end



local function profile(distance, pace, minSeconds, rolling)
    local ramp = WalkLerp.RAMP_SECONDS
    if rolling and distance >= 0.5 * pace * ramp and distance / pace + 0.5 * ramp >= minSeconds then
        return pace, ramp, distance / pace + 0.5 * ramp, true
    end
    local peak, rampTime, duration
    if distance >= pace * ramp then
        peak, rampTime, duration = pace, ramp, distance / pace + ramp
    else
        peak = pace
        rampTime = distance / pace
        duration = 2 * rampTime
    end
    if duration < minSeconds then
        duration = minSeconds
        if minSeconds >= 2 * ramp then
            peak, rampTime = distance / (minSeconds - ramp), ramp
        else
            peak, rampTime = 2 * distance / minSeconds, minSeconds / 2
        end
    end
    return peak, rampTime, duration, false
end




function WalkLerp.begin(from, fromYaw, to, toYaw, opts)
    if not WalkLerp.ENABLED then return nil end
    local dx, dy, dz = to.x - from.x, to.y - from.y, to.z - from.z
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance < WalkLerp.MIN_DISTANCE then return nil end
    if opts and opts.maxDistance and distance > opts.maxDistance then return nil end
    if math.abs(dz) > (opts and opts.maxRise or WalkLerp.MAX_RISE) then return nil end
    if not anim.hasGroup(selfActor, WalkLerp.GROUP) then return nil end
    local pace = types.Actor.getWalkSpeed(selfActor)
    if not (pace and pace > 0) then return nil end

    local heading = math.atan2(dx, dy)
    local off = math.max(math.abs(shortestArc(fromYaw, heading)), math.abs(shortestArc(heading, toYaw)))
    local weight = math.min(1, distance / FULL_HEADING_DISTANCE)
        * smooth((off - STEP_NO_TURN) / (STEP_TURN_FULL - STEP_NO_TURN))
    local headingYaw = fromYaw + shortestArc(fromYaw, heading) * weight
    local endYaw = headingYaw + shortestArc(headingYaw, toYaw)

    local turnIn = 1.5 * math.abs(headingYaw - fromYaw) / WalkLerp.MAX_TURN_RATE
    local turnOut = 1.5 * math.abs(endYaw - headingYaw) / WalkLerp.MAX_TURN_RATE
    local peak, ramp, duration, rolling = profile(distance, pace, math.max(turnIn, turnOut), opts and opts.rolling)
    return {
        fromX = from.x, fromY = from.y, fromZ = from.z,
        toX = to.x, toY = to.y, toZ = to.z, toYaw = toYaw,
        dx = dx, dy = dy, dz = dz, distance = distance,
        pace = pace, peak = peak, ramp = ramp, duration = duration, rolling = rolling,
        fromYaw = fromYaw, headingYaw = headingYaw, endYaw = endYaw,
        turnIn = turnIn, turnOut = turnOut,
        groundSpeed = groundSpeed(selfActor),
        playing = false, rate = nil,
    }
end

local function travelled(run, t)
    local peak, ramp, duration = run.peak, run.ramp, run.duration
    if not run.rolling and t < ramp then return rampDistance(peak, ramp, t / ramp) end
    if t <= duration - ramp then return peak * (t - (run.rolling and 0 or 0.5 * ramp)) end
    return run.distance - rampDistance(peak, ramp, (duration - t) / ramp)
end


function WalkLerp.speedAt(run, elapsed)
    local t, ramp, duration = elapsed, run.ramp, run.duration
    if t <= 0 or t >= duration then return 0 end
    if not run.rolling and t < ramp then return run.peak * smooth(t / ramp) end
    if t > duration - ramp then return run.peak * smooth((duration - t) / ramp) end
    return run.peak
end


function WalkLerp.sample(run, elapsed)
    if elapsed >= run.duration then return run.toX, run.toY, run.toZ, run.toYaw, true end
    local t = elapsed > 0 and elapsed or 0
    local f = travelled(run, t) / run.distance
    local turnIn = run.turnIn > 0 and smooth(t / run.turnIn) or 1
    local turnOut = run.turnOut > 0 and smooth((t - (run.duration - run.turnOut)) / run.turnOut) or 0
    local yaw = run.fromYaw + (run.headingYaw - run.fromYaw) * turnIn + (run.endYaw - run.headingYaw) * turnOut
    return run.fromX + run.dx * f, run.fromY + run.dy * f, run.fromZ + run.dz * f, yaw, false
end


function WalkLerp.play(run, speed)
    local rate = math.max(speed or run.peak, MIN_RATE_SHARE * run.peak) / run.groundSpeed

    if not run.playing or not anim.isPlaying(selfActor, WalkLerp.GROUP) then
        I.AnimationController.playBlendedAnimation(WalkLerp.GROUP, {
            loops = 999,
            forceLoop = true,
            priority = anim.PRIORITY.Movement,
            speed = rate,
        })
        run.playing, run.rate = true, rate
    elseif math.abs(rate - run.rate) > RATE_EPSILON then
        anim.setSpeed(selfActor, WalkLerp.GROUP, rate)
        run.rate = rate
    end
end

function WalkLerp.stop(run)
    if not run.playing then return end
    run.playing = false
    anim.cancel(selfActor, WalkLerp.GROUP)
end


function WalkLerp.drive(run, elapsed)
    local x, y, z, yaw, done = WalkLerp.sample(run, elapsed)
    if done then
        WalkLerp.stop(run)
    else
        WalkLerp.play(run, WalkLerp.speedAt(run, elapsed))
    end
    return x, y, z, yaw, done
end

return WalkLerp
