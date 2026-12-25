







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
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local SeatEntryPlan = require("scripts.ProceduralChatter.Local.SeatEntryPlan")
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")
local SequenceKeptOverlay = require("scripts.ProceduralChatter.Local.SequenceKeptOverlay")
local SurfaceProbe = require("scripts.ProceduralChatter.Local.SurfaceProbe")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")

local SeatEntryOperator = mc.class("SeatEntryOperator", IOperator)


local LAND_FRAMES = 2
local ALIGN_SPEED = 70
local ALIGN_MIN_SECONDS = 0.2
local ALIGN_MAX_SECONDS = 0.9
local MAX_ALIGN_DISTANCE = 80
local WALK_OPTS = { maxDistance = MAX_ALIGN_DISTANCE }
local SEATED_EPSILON = 12
local CLIP_END_MARGIN = 0.02


local payload = {}

local function sendPose(npcId, plan, x, y, z, yaw, reason, chairX, chairY, chairYaw, chairHome)
    payload.npcId = npcId
    payload.x, payload.y, payload.z, payload.yaw = x, y, z, yaw
    payload.reason = reason
    payload.setup = plan.setup
    payload.chairX, payload.chairY, payload.chairYaw = chairX, chairY, chairYaw
    payload.chairHome = chairHome
    if chairX or chairHome then
        payload.seatX, payload.seatY, payload.seatYaw = plan.seatX, plan.seatY, plan.seatYaw
    else
        payload.seatX, payload.seatY, payload.seatYaw = nil, nil, nil
    end
    core.sendGlobalEvent("PC_HTNSeatPose", payload)
end

local function trace(ctx, fmt, ...)
    if not ScheduleConfig.DEBUG_MODE then return end
    print(string.format("[SeatEntryTrace] npc=%s " .. fmt, tostring(ctx.npc.recordId), ...))
end

local function actorYaw(npc)
    local forward = npc.rotation * util.vector3(0, 1, 0)
    return math.atan2(forward.x, forward.y)
end

local function shortestArc(from, to)
    return ((to - from + math.pi) % (2 * math.pi)) - math.pi
end



local function chooseHeld(npc, data, plan)
    local overlay = data.entryOverlay
    local bands = overlay and overlay.bands
    if not bands then return end
    local seat = data
    if plan then
        seat = setmetatable({ entry = { kind = plan.kind, side = plan.side, height = plan.height } }, { __index = data })
    end
    local variant = SurfaceProbe.chooseVariant(npc, bands.fit, seat)
    overlay.held = variant and bands.groups[string.format("%g", variant.fit)] or nil
end

local function playSeatedIdle(npc, data)
    SeatEntryPlan.syncIdle(npc, data)
    I.AnimationController.playBlendedAnimation(SeatEntryPlan.BASE_IDLE, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendDuration = 0,
    })
end

function SeatEntryOperator:Start(ctx)
    self.run = nil
    local data = ctx.intent.assignedSeat
    self.setup = data and data.setup
    if not data then return ETaskStatus.Failure end
    if ctx.seatEntryBypass then
        ctx.seatEntryBypass = nil
        return ETaskStatus.Success
    end
    if Posture.isSeated(ctx) or not data.finalPos then return ETaskStatus.Success end

    local npc = ctx.npc
    local pos = npc.position
    local dx, dy = pos.x - data.finalPos.x, pos.y - data.finalPos.y
    if dx * dx + dy * dy <= SEATED_EPSILON * SEATED_EPSILON then
        chooseHeld(npc, data)
        self:_playHold(data)
        return ETaskStatus.Success
    end

    local plan, reason = SeatEntryPlan.choose(npc, data)
    if not plan or not anim.hasGroup(npc, plan.enter) then
        trace(ctx, "no clip (%s) seatType=%s candidate=%s fan=%s", tostring(reason or plan.enter),
            tostring(data.seatType), tostring(data.candidateId), tostring(data.fanSides))
        chooseHeld(npc, data)
        self:_playHold(data)
        return ETaskStatus.Success
    end
    dx, dy = pos.x - plan.startX, pos.y - plan.startY
    local distance = math.sqrt(dx * dx + dy * dy)
    chooseHeld(npc, data, plan)
    trace(ctx, "clip=%s side=%s seatHeight=%.1f fan=%s startDist=%.1f held=%s", plan.enter, tostring(plan.side),
        plan.seatHeight, tostring(data.fanSides), distance, tostring(data.entryOverlay and data.entryOverlay.held))
    if distance > MAX_ALIGN_DISTANCE then
        self:_playHold(data)
        return ETaskStatus.Success
    end
    local track, chairTrack, length = SeatEntryPlan.track(plan, plan.enter)
    plan.setup = self.setup

    local fromYaw = actorYaw(npc)
    self.run = {
        stoolId = data.stoolId, slotIndex = data.slotIndex,
        plan = plan, track = track, chairTrack = chairTrack, length = length,
        phase = "align", elapsed = 0,
        alignSeconds = math.max(ALIGN_MIN_SECONDS, math.min(ALIGN_MAX_SECONDS, distance / ALIGN_SPEED)),
        fromX = pos.x, fromY = pos.y, fromZ = pos.z, fromYaw = fromYaw,
        turn = shortestArc(fromYaw, plan.startYaw),
        anchor = { x = pos.x, y = pos.y, z = pos.z },
    }
    self.run.walk = WalkLerp.begin(pos, fromYaw, { x = plan.startX, y = plan.startY, z = plan.startZ },
        plan.startYaw, WALK_OPTS)
    self:_playHold(data)
    ai.removePackages("Travel")
    ai.removePackages("Wander")
    selfActor:enableAI(false)
    return ETaskStatus.Continue
end

local function playKept(group, mask, runId)
    I.AnimationController.playBlendedAnimation(group, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Scripted,
        blendMask = mask,
        blendDuration = 0.25,
    })
    SequenceKeptOverlay.keep(group, runId)
end




function SeatEntryOperator:_playHold(data)
    local overlay = data.entryOverlay
    local group = overlay and (overlay.held or overlay.group)
    if not group or anim.isPlaying(selfActor, group) then return end
    playKept(group, overlay.mask, data.sequenceRunId)
end

function SeatEntryOperator:_startClip(ctx, run)
    local group = run.plan.enter
    local mask = BehaviorControl.playUnderOverlays(group, {
        loops = 0,

        autoDisable = false,
    })
    trace(ctx, "play %s bodyMask=%d rightArm=%s", group, mask,
        tostring(anim.getActiveGroup(selfActor, anim.BONE_GROUP.RightArm)))
    run.phase = "clip"
    run.clipStartKey = AnimKeys.time(group, "start")
    run.clipStartSim = core.getSimulationTime()
end

function SeatEntryOperator:_finish(ctx, run)
    local data = ctx.intent.assignedSeat
    local plan = run.plan
    run.phase = "done"
    data.entry = { kind = plan.kind, side = plan.side, height = plan.height }
    playSeatedIdle(ctx.npc, data)
    anim.cancel(selfActor, plan.enter)
    sendPose(ctx.npc.id, plan, plan.seatX, plan.seatY, plan.seatZ, plan.seatYaw, "lerp_final",
        nil, nil, nil, run.chairTrack ~= nil or nil)
    selfActor:enableAI(true)
end

function SeatEntryOperator:UpdateVisuals(ctx, dt)
    local run = self.run
    if not run or run.phase == "done" or not ctx.intent.assignedSeat then return end
    selfActor.controls.yawChange = 0
    local plan = run.plan
    local npcId = ctx.npc.id

    if run.phase == "align" then
        run.elapsed = run.elapsed + dt
        if run.walk then
            local x, y, z, yaw, done = WalkLerp.drive(run.walk, run.elapsed)
            sendPose(npcId, plan, x, y, z, yaw, "entry")
            if done then self:_startClip(ctx, run) end
            return
        end
        local f = math.min(1, run.elapsed / run.alignSeconds)
        local eased = f * f * (3 - 2 * f)
        sendPose(npcId, plan,
            run.fromX + (plan.startX - run.fromX) * eased,
            run.fromY + (plan.startY - run.fromY) * eased,
            run.fromZ + (plan.startZ - run.fromZ) * eased,
            run.fromYaw + run.turn * eased, "entry")
        if f >= 1 then self:_startClip(ctx, run) end
        return
    end


    local clipTime = anim.getCurrentTime(selfActor, plan.enter)
    local t = clipTime and (clipTime - run.clipStartKey) or (core.getSimulationTime() - run.clipStartSim)
    if t >= run.length - CLIP_END_MARGIN or (t > 0.05 and not clipTime) then
        self:_finish(ctx, run)
        return
    end
    if ScheduleConfig.DEBUG_MODE and not run.tracedArm and t > 1.0 then
        run.tracedArm = true
        trace(ctx, "t=%.2f rightArm=%s", t, tostring(anim.getActiveGroup(selfActor, anim.BONE_GROUP.RightArm)))
    end
    local lead = t + LAND_FRAMES * dt
    local x, y, z, yaw = SeatEntryPlan.toWorld(plan, SeatEntryPlan.sample(run.track, lead))
    if run.chairTrack then
        local chairX, chairY, _, chairYaw = SeatEntryPlan.sample(run.chairTrack, lead)
        sendPose(npcId, plan, x, y, z, yaw, "entry", chairX, chairY, chairYaw)
    else
        sendPose(npcId, plan, x, y, z, yaw, "entry")
    end
end

function SeatEntryOperator:Update(ctx)
    local data = ctx.intent.assignedSeat
    if not data then return ETaskStatus.Failure end
    local run = self.run
    if not run then return ETaskStatus.Success end
    if run.phase ~= "done" then return ETaskStatus.Continue end
    self.run = nil

    data.entryAnchor = run.anchor
    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = ctx.npc.id,
        key = "assignedSeat",
        value = data,
        silent = true,
    })
    return ETaskStatus.Success
end

function SeatEntryOperator:_release(ctx)
    local run = self.run
    self.run = nil
    if not run or run.phase == "done" then return false end
    if run.walk then WalkLerp.stop(run.walk) end
    if run.phase == "clip" then anim.cancel(selfActor, run.plan.enter) end
    selfActor:enableAI(true)
    if run.chairTrack then
        core.sendGlobalEvent("PC_SeatChairRelease", { npcId = ctx.npc.id })
    end
    return true
end

function SeatEntryOperator:Stop(ctx)
    if not self:_release(ctx) then return end

    if ctx.intent and (ctx.intent.assignedSeat or ctx.intent.convPartner) then
        return
    end
    local npcState = NPCState.get(ctx.npc.id)
    if npcState == "conversation" or npcState == "pending_conversation" then return end
    ctx.intent.assignedSeat = nil
    if ctx.WorldState then
        ctx.WorldState[WS.HasAssignedSeat] = 0
    end
    if not self.aborting then
        core.sendGlobalEvent("PC_HTNIntentCompleted", {
            npcId = ctx.npc.id,
            key = "assignedSeat",
            reason = "preempted",
            setup = self.setup,
        })
    end
end

function SeatEntryOperator:Abort(ctx)
    self.aborting = true
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "assignedSeat",
        reason = "seat_entry_aborted",
        setup = self.setup,
    })
    self:Stop(ctx)
    self.aborting = false
end

return SeatEntryOperator
