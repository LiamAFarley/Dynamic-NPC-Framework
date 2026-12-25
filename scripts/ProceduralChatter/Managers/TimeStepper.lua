





local core = require('openmw.core')
local world = require('openmw.world')
local WaitCleanup = require('scripts.ProceduralChatter.Managers.WaitCleanup')
local BackgroundLane = require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local TimeStepper = {}

local STEP_SECONDS = 900
local TOLERANCE = 1

local run
local serial = 0
local waitEnd

local function finish(now)
    local done = run
    run = nil
    PCLog.info('[TimeStepper] finish token=%s steps=%d start=%.0f end=%.0f', done.token, done.steps,
        done.startGameTime, now)
    if waitEnd then
        waitEnd({ token = done.token, startGameTime = done.startGameTime, endGameTime = now })
    end
    local player = world.players[1]
    if player then player:sendEvent('PC_TimeStepperFinished', { steps = done.steps }) end
end



function TimeStepper.start(ev)
    local minutes = ev and tonumber(ev.minutes)
    if run then
        PCLog.info('[TimeStepper] request ignored: a stepped wait is already running')
        return false
    end
    if not minutes or minutes <= 0 then
        PCLog.info('[TimeStepper] request ignored: invalid minutes=%s', tostring(ev and ev.minutes))
        return false
    end
    local now = core.getGameTime()
    serial = serial + 1
    run = {
        token = 'stepper:' .. tostring(now) .. ':' .. tostring(serial),
        startGameTime = now,
        targetGameTime = now + minutes * 60,
        expected = nil,
        steps = 0,
    }
    WaitCleanup.begin({ token = run.token })
    PCLog.info('[TimeStepper] start token=%s minutes=%.2f', run.token, minutes)
    return true
end




function TimeStepper.onUpdate()
    if not run then return end
    local now = core.getGameTime()
    if run.expected then
        if now < run.expected - TOLERANCE then return end
        run.expected = nil
        run.steps = run.steps + 1
        WaitCleanup.releaseEnded()
        BackgroundLane.crossover('wait_progress')
    end
    local remaining = run.targetGameTime - now
    if remaining <= TOLERANCE then
        finish(now)
        return
    end
    local step = math.min(STEP_SECONDS, remaining)
    run.expected = now + step
    world.advanceTime(step / 3600)
end

function TimeStepper.bindWaitEnd(handler)
    waitEnd = handler
end

function TimeStepper.resetRuntimeState()
    run = nil
end

return TimeStepper
