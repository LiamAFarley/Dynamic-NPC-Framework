







local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local selfActor = require('openmw.self')
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local anim = BehaviorControl.animation
local I = BehaviorControl.interfaces
local ai = BehaviorControl.interfaces.AI
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")
local BedEntryPlan = require("scripts.ProceduralChatter.Local.BedEntryPlan")
local BedClipRunner = require("scripts.ProceduralChatter.Local.BedClipRunner")
local BedArmour = require("scripts.ProceduralChatter.Local.BedArmour")
local SpatialIdentity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")

local BedEntryOperator = mc.class("BedEntryOperator", IOperator)

local ALIGN_SPEED = 70
local ALIGN_MIN_SECONDS = 0.2
local ALIGN_MAX_SECONDS = 0.9
local MAX_ALIGN_DISTANCE = 80
local WALK_OPTS = { maxDistance = MAX_ALIGN_DISTANCE }


local payload, position = {}, {}

local function sendPose(npc, x, y, z, yaw, reason)
    position.x, position.y, position.z = x, y, z
    payload.actor, payload.npcId = npc, npc.id
    payload.position, payload.yaw, payload.reason = position, yaw, reason
    core.sendGlobalEvent("PC_HTNBedPose", payload)
end

local function trace(ctx, fmt, ...)
    if not ScheduleConfig.DEBUG_MODE then return end
    print(string.format("[BedEntryTrace] npc=%s " .. fmt, tostring(ctx.npc.recordId), ...))
end

local function actorYaw(npc)
    local forward = npc.rotation * util.vector3(0, 1, 0)
    return math.atan2(forward.x, forward.y)
end

local function shortestArc(from, to)
    return ((to - from + math.pi) % (2 * math.pi)) - math.pi
end

function BedEntryOperator:Start(ctx)
    self.run = nil
    local data = ctx.intent.assignedBed
    if not data then return ETaskStatus.Failure end
    if data.teleport or Posture.isSleeping(ctx) then return ETaskStatus.Success end

    local npc = ctx.npc
    local plan, reason = BedEntryPlan.choose(npc, data)
    local steps = plan and BedEntryPlan.entrySteps(plan)
    if not steps or not BedEntryPlan.hasSteps(npc, steps) or not anim.hasGroup(npc, plan.loop) then
        trace(ctx, "no clip (%s) pose=%s", tostring(reason or "missing_group"), tostring(data.sleepPose))
        return ETaskStatus.Success
    end
    local pos = npc.position
    local dx, dy = pos.x - plan.startX, pos.y - plan.startY
    local distance = math.sqrt(dx * dx + dy * dy)
    trace(ctx, "kind=%s first=%s side=%s height=%s startDist=%.1f", plan.kind, steps[1].group, tostring(plan.side),
        tostring(plan.height), distance)
    if distance > MAX_ALIGN_DISTANCE then return ETaskStatus.Success end

    local fromYaw = actorYaw(npc)
    self.run = {
        plan = plan, phase = "align", elapsed = 0,
        steps = steps,
        alignSeconds = math.max(ALIGN_MIN_SECONDS, math.min(ALIGN_MAX_SECONDS, distance / ALIGN_SPEED)),
        fromX = pos.x, fromY = pos.y, fromZ = pos.z, fromYaw = fromYaw,
        turn = shortestArc(fromYaw, plan.startYaw),
        bedId = data.bedId, claimGameTime = data.gameTime,
        cellKey = SpatialIdentity.normalizeCellKey(npc.cell),
    }
    self.run.walk = WalkLerp.begin(pos, fromYaw, { x = plan.startX, y = plan.startY, z = plan.startZ },
        plan.startYaw, WALK_OPTS)
    ai.removePackages("Travel")
    ai.removePackages("Wander")

    selfActor:enableAI(false)
    BedArmour.takeOff()
    return ETaskStatus.Continue
end

function BedEntryOperator:_finish(ctx, run)
    local plan = run.plan
    run.phase = "done"
    I.AnimationController.playBlendedAnimation(plan.loop, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendDuration = 0,
    })
    BedClipRunner.cancel(run.clips)
    sendPose(ctx.npc, plan.rootX, plan.rootY, plan.rootZ, plan.rootYaw, "lerp_final")
    selfActor:enableAI(true)
end

function BedEntryOperator:UpdateVisuals(ctx, dt)
    local run = self.run
    if not run or run.phase == "done" or not ctx.intent.assignedBed then return end
    selfActor.controls.yawChange = 0
    local plan = run.plan
    if run.phase == "align" then
        run.elapsed = run.elapsed + dt
        if run.walk then
            local x, y, z, yaw, done = WalkLerp.drive(run.walk, run.elapsed)
            sendPose(ctx.npc, x, y, z, yaw, "lerp")
            if done then
                run.phase = "clip"
                run.clips = BedClipRunner.start(plan, run.steps)
            end
            return
        end
        local f = math.min(1, run.elapsed / run.alignSeconds)
        local eased = f * f * (3 - 2 * f)
        sendPose(ctx.npc,
            run.fromX + (plan.startX - run.fromX) * eased,
            run.fromY + (plan.startY - run.fromY) * eased,
            run.fromZ + (plan.startZ - run.fromZ) * eased,
            run.fromYaw + run.turn * eased, "lerp")
        if f >= 1 then
            run.phase = "clip"
            run.clips = BedClipRunner.start(plan, run.steps)
        end
        return
    end
    local x, y, z, yaw, done = BedClipRunner.update(run.clips, dt)
    if done then
        self:_finish(ctx, run)
    else
        sendPose(ctx.npc, x, y, z, yaw, "lerp")
    end
end

function BedEntryOperator:Update(ctx)
    local data = ctx.intent.assignedBed
    if not data then return ETaskStatus.Failure end
    local run = self.run
    if not run then return ETaskStatus.Success end
    if run.phase ~= "done" then return ETaskStatus.Continue end
    self.run = nil

    data.entry = run.plan.entry
    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = ctx.npc.id,
        key = "assignedBed",
        value = data,
        silent = true,
    })
    return ETaskStatus.Success
end

function BedEntryOperator:_release()
    local run = self.run
    self.run = nil
    if not run or run.phase == "done" then return nil end
    if run.walk then WalkLerp.stop(run.walk) end
    BedClipRunner.cancel(run.clips)
    selfActor:enableAI(true)
    return run
end

function BedEntryOperator:Stop(ctx)
    local run = self:_release()
    if not run then return end
    local bed = ctx.intent.assignedBed
    if ctx.intent.wakeRequest then return end
    if bed and tostring(bed.bedId) == tostring(run.bedId) and bed.gameTime == run.claimGameTime
        and not ctx.intent.hostile and not ctx.intent.scheduleDeparture and not ctx.intent.pendingArrivalWalk
        and not ctx.intent.pendingTransitionWalk and not ctx.intent.pendingExteriorTravel then

        return
    end
    self:_fail(ctx, run)
end

function BedEntryOperator:_fail(ctx, run)
    BedArmour.putOn()

    core.sendGlobalEvent('PC_HTNWakePose', {
        npcId = ctx.npc.id, actor = ctx.npc,
        position = { x = run.fromX, y = run.fromY, z = run.fromZ },
        yaw = run.fromYaw,
        bedId = run.bedId, claimGameTime = run.claimGameTime,
        cellKey = run.cellKey, reason = 'bed_abort',
    })
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "assignedBed",
        reason = "bed_entry_aborted",
        bedId = run.bedId,
        claimGameTime = run.claimGameTime,
        actor = ctx.npc,
    })
end

function BedEntryOperator:Abort(ctx)
    local run = self:_release()
    if run then self:_fail(ctx, run) end
end

return BedEntryOperator
