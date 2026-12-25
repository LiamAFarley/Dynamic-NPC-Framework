






local selfActor = require('openmw.self')
local BehaviorControl = require('scripts.ProceduralChatter.Local.BehaviorControl')
local SeatEntryPlan = require('scripts.ProceduralChatter.Local.SeatEntryPlan')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local anim = BehaviorControl.animation
local controller = BehaviorControl.interfaces.AnimationController

local SEAT_IDLE = "pcdbssit5"
local LEAN = "pcsitlean"

local SeatPosture = {}
SeatPosture.__index = SeatPosture


local active, leanRun

function SeatPosture.new()
    return setmetatable({ finished = false }, SeatPosture)
end

local function playIdle(group, loop, settle)
    BehaviorControl.setSeatIdleGroup(group, settle)
    controller.playBlendedAnimation(SEAT_IDLE, loop
        and { loops = 999, forceLoop = true, priority = anim.PRIORITY.Movement }
        or { loops = 0, autoDisable = false, priority = anim.PRIORITY.Movement })
end

function SeatPosture.leaning()
    local group = BehaviorControl.seatIdleGroup()
    return group ~= nil and group:find(LEAN, 1, true) == 1 and not group:find("_out", 1, true)
end



function SeatPosture.restore(ctx)
    local seat = ctx.intent and ctx.intent.seatedSequence and ctx.intent.assignedSeat
    if not seat or SeatPosture.leaning() then return end
    local loop = SeatEntryPlan.idleGroup(selfActor, seat, LEAN)
    if not loop then return end
    playIdle(loop, true)
    leanRun = ctx.intent.seatedSequence.runId
end

function SeatPosture:start(ctx, payload)
    if type(payload.lean) ~= "boolean" then return nil, "invalid_lean" end
    local posture = payload.lean and "lean" or "upright"
    local seat = ctx.intent and ctx.intent.seatedSequence and ctx.intent.assignedSeat
    if not seat or (posture == "lean") == SeatPosture.leaning() then
        self.finished = true
        return true
    end
    local transition = SeatEntryPlan.idleGroup(selfActor, seat, LEAN .. (posture == "lean" and "_in" or "_out"))
    local settled = posture == "lean" and SeatEntryPlan.idleGroup(selfActor, seat, LEAN)
        or SeatEntryPlan.idleGroup(selfActor, seat)
    if not (transition and settled) then
        PCLog.debug("[SeatPosture] no %s variant at this seat height", posture)
        self.finished = true
        return true
    end
    self.transition, self.settled, self.posture = transition, settled, posture
    self.runId = ctx.intent.seatedSequence.runId
    active = self
    playIdle(transition, false)
    return true
end

function SeatPosture:_settle()
    playIdle(self.settled, true)
    self.finished = true
    if active == self then active = nil end
    leanRun = self.posture == "lean" and self.runId or nil
end

function SeatPosture:update()
    if self.finished then return "done" end
    if (anim.getCompletion(selfActor, self.transition) or 1) < 1 then return "running" end
    self:_settle()
    return "done"
end

function SeatPosture:stop()

    if not self.finished and self.settled then self:_settle() end
    self.finished = true
end




function SeatPosture.release(runId, seat)
    local owner = active and active.runId or leanRun
    if runId ~= nil and owner ~= nil and tostring(owner) ~= tostring(runId) then return end
    local cut = active
    active, leanRun = nil, nil
    if cut then cut.finished = true end
    local group = BehaviorControl.seatIdleGroup()
    if not group or group:find(LEAN, 1, true) ~= 1 then return end
    if cut and cut.posture == "upright" then
        BehaviorControl.setSeatIdleGroup(group, cut.settled)
        return
    end
    if group:find(LEAN .. "_out", 1, true) == 1 then return end
    local upright = seat and SeatEntryPlan.idleGroup(selfActor, seat)
    local transition = upright and group:find(LEAN .. "_in", 1, true) ~= 1
        and SeatEntryPlan.idleGroup(selfActor, seat, LEAN .. "_out")
    local seated = seat ~= nil and anim.isPlaying(selfActor, SEAT_IDLE)
    if transition and seated then
        playIdle(transition, false, upright)
    elseif seated then
        playIdle(upright, true)
    else
        BehaviorControl.setSeatIdleGroup(upright)
    end
end

return SeatPosture
