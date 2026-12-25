








local core = require('openmw.core')
local util = require('openmw.util')
local nearby = require('openmw.nearby')
local types = require('openmw.types')
local selfActor = require('openmw.self')
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local anim = BehaviorControl.animation
local SeatEntryPlan = require("scripts.ProceduralChatter.Local.SeatEntryPlan")
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")

local SeatExitRunner = {}

local LAND_FRAMES = 2
local CLIP_END_MARGIN = 0.02
local COMMIT_WAIT_SECONDS = 2.0
local FLOOR_REACH = util.vector3(40, 40, 60)

local run
local payload = {}

local function sendPose(plan, x, y, z, yaw, chairX, chairY, chairYaw, chairHome)
    payload.npcId = selfActor.id
    payload.x, payload.y, payload.z, payload.yaw = x, y, z, yaw
    payload.reason = "exit_clip"
    payload.token = run.token
    payload.chairX, payload.chairY, payload.chairYaw = chairX, chairY, chairYaw
    payload.chairHome = chairHome
    payload.seatX, payload.seatY, payload.seatYaw = plan.seatX, plan.seatY, plan.seatYaw
    core.sendGlobalEvent("PC_HTNSeatPose", payload)
end


local function isTaken(point)
    local width = 2 * types.Actor.getPathfindingAgentBounds(selfActor).halfExtents.x
    for _, other in ipairs(nearby.actors) do
        local offset = other.position - point
        if other.id ~= selfActor.id and math.abs(offset.z) < FLOOR_REACH.z
            and offset.x * offset.x + offset.y * offset.y < width * width and not types.Actor.isDead(other) then
            return true
        end
    end
    return false
end



local function floorShift(plan, track, length)
    local x, y, z = SeatEntryPlan.toWorld(plan, SeatEntryPlan.sample(track, length))
    local floor = NavPath.nearest(selfActor, util.vector3(x, y, z), FLOOR_REACH)

    if not floor or isTaken(floor) and not isTaken(util.vector3(x, y, z)) then return 0, 0 end
    return floor.x - x, floor.y - y
end

local function shifted(x, y, t)
    local u = util.clamp(2 * t / run.length - 1, 0, 1)
    u = u * u * (3 - 2 * u)
    return x + run.shiftX * u, y + run.shiftY * u
end

local function release()
    if not run then return end
    anim.cancel(selfActor, run.plan.leave)
    selfActor:enableAI(true)
    run = nil
end

function SeatExitRunner.isActive()
    return run ~= nil
end


function SeatExitRunner.onRequest(ev)
    release()
    local plan = SeatEntryPlan.fromEntry(selfActor, ev.seat)
    local track, chairTrack, length
    if plan and plan.leave and anim.hasAnimation(selfActor) and anim.hasGroup(selfActor, plan.leave) then
        track, chairTrack, length = SeatEntryPlan.track(plan, plan.leave)
    end
    if not track then
        core.sendGlobalEvent("PC_SeatClipExitComplete", { npcId = selfActor.id, token = ev.token, failed = true })
        return
    end
    local shiftX, shiftY = floorShift(plan, track, length)
    run = { token = ev.token, plan = plan, track = track, chairTrack = chairTrack, length = length,
        shiftX = shiftX, shiftY = shiftY }
    selfActor:enableAI(false)
    BehaviorControl.playUnderOverlays(plan.leave, {
        loops = 0,
        autoDisable = false,
        blendDuration = 0,
    })
    run.clipStartKey = AnimKeys.time(plan.leave, "start")
    run.clipStartSim = core.getSimulationTime()
end

function SeatExitRunner.onCancel(ev)
    if run and (not ev or not ev.token or ev.token == run.token) then release() end
end


function SeatExitRunner.onSittingStopped()
    release()
end

function SeatExitRunner.update(dt)
    if not run or dt <= 0 then return end
    selfActor.controls.yawChange = 0
    local plan = run.plan
    if run.doneAt then
        if core.getSimulationTime() - run.doneAt > COMMIT_WAIT_SECONDS then release() end
        return
    end
    local clipTime = anim.getCurrentTime(selfActor, plan.leave)
    local t = clipTime and (clipTime - run.clipStartKey) or (core.getSimulationTime() - run.clipStartSim)
    if t >= run.length - CLIP_END_MARGIN or (t > 0.05 and not clipTime) then
        local x, y, z, yaw = SeatEntryPlan.toWorld(plan, SeatEntryPlan.sample(run.track, run.length))
        x, y = shifted(x, y, run.length)
        sendPose(plan, x, y, z, yaw, nil, nil, nil, run.chairTrack ~= nil or nil)
        run.doneAt = core.getSimulationTime()
        core.sendGlobalEvent("PC_SeatClipExitComplete", { npcId = selfActor.id, token = run.token })
        return
    end
    local lead = t + LAND_FRAMES * dt
    local x, y, z, yaw = SeatEntryPlan.toWorld(plan, SeatEntryPlan.sample(run.track, lead))
    x, y = shifted(x, y, lead)
    if run.chairTrack then
        local chairX, chairY, _, chairYaw = SeatEntryPlan.sample(run.chairTrack, lead)
        sendPose(plan, x, y, z, yaw, chairX, chairY, chairYaw)
    else
        sendPose(plan, x, y, z, yaw)
    end
end

function SeatExitRunner.resetRuntimeState()
    run = nil
end

return SeatExitRunner
