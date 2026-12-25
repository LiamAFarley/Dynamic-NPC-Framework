






local core = require('openmw.core')
local selfActor = require('openmw.self')
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local BedEntryPlan = require("scripts.ProceduralChatter.Local.BedEntryPlan")
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")
local anim = BehaviorControl.animation
local I = BehaviorControl.interfaces

local BedClipRunner = {}

local LAND_FRAMES = 2
local CLIP_END_MARGIN = 0.02

local function startStep(run)
    local step = run.steps[run.index]
    local previous = run.playing
    I.AnimationController.playBlendedAnimation(step.group, {
        loops = 0,
        speed = step.speed,
        startPoint = step.skip,
        priority = anim.PRIORITY.Scripted,
        blendDuration = previous and 0 or 0.25,

        autoDisable = false,
    })
    if previous and previous ~= step.group then anim.cancel(selfActor, previous) end
    run.playing = step.group
    run.startKey = AnimKeys.time(step.group, "start")
    run.startSim = core.getSimulationTime()
end




function BedClipRunner.start(plan, steps)
    local run = { plan = plan, steps = steps, index = 1 }
    startStep(run)
    return run
end


function BedClipRunner.update(run, dt)
    local step = run.steps[run.index]
    local clipTime = anim.getCurrentTime(selfActor, step.group)
    local played = core.getSimulationTime() - run.startSim
    local t = clipTime and (clipTime - run.startKey)
        or (step.skip or 0) * step.length + played * (step.speed or 1)
    local done = false
    if t >= step.length - CLIP_END_MARGIN or (played > 0.05 and not clipTime) then
        if run.index < #run.steps then
            run.index = run.index + 1
            startStep(run)
            step, t = run.steps[run.index], 0
        else
            t, done = step.length, true
        end
    end
    local plan = run.plan
    if not step.track then return plan.rootX, plan.rootY, plan.rootZ, plan.rootYaw, done end
    local x, y, z, yaw = BedEntryPlan.toWorld(plan, BedEntryPlan.sample(step.track, done and t or t + LAND_FRAMES * dt))
    return x, y, z, yaw, done
end


function BedClipRunner.cancel(run)
    if run and run.playing then
        anim.cancel(selfActor, run.playing)
        run.playing = nil
    end
end

return BedClipRunner
