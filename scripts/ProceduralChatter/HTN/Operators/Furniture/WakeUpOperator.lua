

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local Bridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
local core = require('openmw.core')
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local SpatialIdentity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local SleepLogic = require("scripts.ProceduralChatter.Local.SleepLogic")
local selfActor = require('openmw.self')
local PropManager = require("scripts.ProceduralChatter.Local.PropManager")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local BedEntryPlan = require("scripts.ProceduralChatter.Local.BedEntryPlan")
local BedClipRunner = require("scripts.ProceduralChatter.Local.BedClipRunner")
local BedArmour = require("scripts.ProceduralChatter.Local.BedArmour")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")


local CLIP_EXIT_DISPLACEMENT = 12

local function trace(ctx, fmt, ...)
    if not ScheduleConfig.DEBUG_MODE then return end
    print(string.format("[BedExitTrace] npc=%s " .. fmt, tostring(ctx.npc.recordId), ...))
end

local WAKE_LERP_DURATION = require('scripts.ProceduralChatter.Sleep.Config').WAKE_LERP_DURATION

local WakeUpOperator = mc.class("WakeUpOperator", IOperator)

local function getSleepAnimation(npc, data)
    return SleepLogic.getSleepAnimation(npc, data, "idle")
end

local function toVec3(pos)
    if not pos then return nil end
    return util.vector3(pos.x, pos.y, pos.z)
end






local function farFromBed(a, b)
    if not (a and b) then return false end
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    local d = math.sqrt(dx * dx + dy * dy + (4 * dz) * (4 * dz))
    return d > 128
end

local function resolveWakeDestination(ctx, req)
    local bed = ctx.intent.assignedBed
    if req.snapToHome then


        return (bed and bed.preActivityPos) or req.fallbackPos
    end


    local besideBed = bed and (bed.exitPos or bed.preActivityPos)
    if besideBed and req.fallbackPos and farFromBed(besideBed, req.fallbackPos) then
        return NavPath.standablePoint(ctx.npc, toVec3(besideBed))
    end
    if req.fallbackPos then return req.fallbackPos end
    return besideBed and NavPath.standablePoint(ctx.npc, toVec3(besideBed))
end

local function sendWakePose(ctx, pos, rot, reason, token, cellKey)
    if not pos then return end
    core.sendGlobalEvent("PC_HTNWakePose", {
        actor = ctx.npc,
        npcId = ctx.npc.id,
        position = { x = pos.x, y = pos.y, z = pos.z },
        yaw = rot and rot.yaw,
        reason = reason,
        wakeToken = token,
        cellKey = cellKey,
    })
end

function WakeUpOperator:Start(ctx)
    local req = ctx.intent.wakeRequest
    local resumingReturn = self.resumeReturn and req and self.wakeRequest
        and req.token == self.wakeRequest.token
    self.resumeReturn = nil
    self.lerpTime = nil
    self:_endClipExit()
    self.finished = false
    self.returnPos, self.returnTurn, self.returnStartedAt = nil, nil, nil
    if not req then return ETaskStatus.Failure end
    self.wakeRequest = req
    self.returnOwner = ArrivalTurn.captureOwner(ctx, 'wakeRequest')
    self.wakeCell = SpatialIdentity.normalizeCellKey(ctx.npc.cell)

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "waking" })

    self.lastBedData = ctx.intent.assignedBed
    local sleepIdle = getSleepAnimation(ctx.npc, self.lastBedData)
    if sleepIdle then anim.cancel(selfActor, sleepIdle) end
    self.targetRot = req.fallbackRot
        or (self.lastBedData and self.lastBedData.exitPos and { yaw = self.lastBedData.exitPos.yaw })
    if resumingReturn then
        self.lerpTime = 0
        return ETaskStatus.Continue
    end

    if req.immediate or req.snapToHome then
        local dest = resolveWakeDestination(ctx, req)
        if dest then sendWakePose(ctx, toVec3(dest), self.targetRot, 'wake_instant', req.token, self.wakeCell) end
        self:_finish(ctx)
        return ETaskStatus.Success
    end


    if SleepLogic.hasLeftBed(ctx.npc, self.lastBedData or req.bedExit) then
        self.lerpTime = 0
        return ETaskStatus.Continue
    end

    if self:_startClipExit(ctx) then return ETaskStatus.Continue end

    self.startPos = ctx.npc.position
    self.targetPos = toVec3(resolveWakeDestination(ctx, req)) or ctx.npc.position
    self.lerpTime = WAKE_LERP_DURATION

    return ETaskStatus.Continue
end


function WakeUpOperator:_startClipExit(ctx)
    local data = self.lastBedData or self.wakeRequest.bedExit
    local plan = data and BedEntryPlan.leave(ctx.npc, data)
    local steps = plan and BedEntryPlan.exitSteps(plan)
    if not (steps and BedEntryPlan.hasSteps(selfActor, steps)) then
        trace(ctx, "no clip exit: entry=%s leave=%s clip=%s", tostring(data and data.entry and data.entry.kind),
            tostring(data and data.entry and data.entry.leave and data.entry.leave.kind), tostring(plan and plan.leave))
        return false
    end
    local pos = ctx.npc.position
    local dx, dy, dz = pos.x - plan.rootX, pos.y - plan.rootY, pos.z - plan.rootZ
    if dx * dx + dy * dy + dz * dz > CLIP_EXIT_DISPLACEMENT * CLIP_EXIT_DISPLACEMENT then
        trace(ctx, "no clip exit: %.1f off the pose", math.sqrt(dx * dx + dy * dy + dz * dz))
        return false
    end
    trace(ctx, "clip exit kind=%s first=%s last=%s", plan.kind, steps[1].group, steps[#steps].group)
    selfActor:enableAI(false)
    self.exit = BedClipRunner.start(plan, steps)
    self.exitPos, self.exitRot = {}, {}
    return true
end

function WakeUpOperator:_endClipExit()
    if not (self.exit or self.stepOut) then return end
    BedClipRunner.cancel(self.exit)
    if self.stepOut then WalkLerp.stop(self.stepOut.walk) end
    selfActor:enableAI(true)
    self.exit, self.stepOut = nil, nil
end



function WakeUpOperator:_stepOut(ctx, x, y, z, yaw)
    BedClipRunner.cancel(self.exit)
    self.exit = nil
    local to = toVec3(resolveWakeDestination(ctx, self.wakeRequest))
    local from = util.vector3(x, y, z)
    local walk = to and WalkLerp.begin(from, yaw, to, math.atan2(to.x - x, to.y - y))
    if walk then
        self.stepOut = { walk = walk, elapsed = 0 }
        return
    end
    selfActor:enableAI(true)
    if to and (to - from):length() > 1 then
        self.startPos, self.targetPos, self.lerpTime = from, to, WAKE_LERP_DURATION
    else
        self.lerpTime = 0
    end
end

local function returnTakeover(intent)
    return intent.hostile or intent.waitWrapUp or intent.scheduleDeparture or intent.pendingArrivalWalk
        or intent.pendingTransitionWalk or intent.pendingExteriorTravel
        or intent.sequenceAction or intent.sequenceReturn
end

function WakeUpOperator:_stopReturn()
    if self.returnStartedAt then
        ai.removePackages('Travel')
        Bridge.clearTargetedTravel()
        Bridge.restoreHello()
        ArrivalTurn.stop()
    end
    self.returnPos, self.returnTurn, self.returnStartedAt = nil, nil, nil
end

function WakeUpOperator:_finish(ctx)
    if self.finished then return end
    if not ctx.intent.wakeRequest or ctx.intent.wakeRequest.token ~= self.wakeRequest.token then
        self:_abortCleanup(ctx)
        return
    end
    BedArmour.putOn()
    local req = self.wakeRequest or ctx.intent.wakeRequest or {}
    if req.returnToAnchor and not req.immediate and not req.snapToHome and req.clearAssignedBed ~= false
        and not returnTakeover(ctx.intent) then
        local now = core.getSimulationTime()
        if not self.returnStartedAt then
            self.lerpTime = nil
            self.returnPos, self.returnYaw = Bridge.resolveReturnAnchor(ctx.npc, ctx.intent)
            if not self.returnPos then
                req.returnToAnchor = false
                return self:_finish(ctx)
            end
            self.returnStartedAt = now
            ai.removePackages('Wander')
            Bridge.suppressHello()
        end
        local delta = self.returnPos - ctx.npc.position
        local arrived = math.sqrt(delta.x * delta.x + delta.y * delta.y) <= 40 and math.abs(delta.z) <= 32
        if not arrived and now - self.returnStartedAt < 45 then
            local active = ai.getActivePackage()
            if not active or active.type ~= 'Travel' then
                ai.startPackage({ type = 'Travel', destPosition = self.returnPos, cancelIfStuck = true })
                Bridge.armTargetedTravel(self.returnPos, 'wake_return', 40)
            end
            Bridge.pinHello()
            return ETaskStatus.Continue
        end
        if arrived and self.returnYaw ~= nil then
            if not self.returnTurn then self.returnTurn = ArrivalTurn.begin(self.returnYaw) end
            if not ArrivalTurn.update(self.returnTurn) then return ETaskStatus.Continue end
        end
    end
    self:_stopReturn()
    self.finished = true


    if not (self.wakeRequest and self.wakeRequest.keepOutfit)
        and not SequenceRunQuery.playsIn(selfActor.id) then
        PropManager.restoreKeptOutfit()
    end






    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = ctx.npc.id,
        key = "wakeRequest",
        value = nil,
    })
    if req.clearAssignedBed ~= false then
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = ctx.npc.id,
            key = "assignedBed",
            value = nil,
        })
    end

    ctx.intent.wakeRequest = nil
    if req.clearAssignedBed ~= false then
        ctx.intent.assignedBed = nil
    end
    if ctx.WorldState then
        ctx.WorldState[WS.HasWakeRequest] = 0
        if req.clearAssignedBed ~= false then
            ctx.WorldState[WS.HasAssignedBed] = 0
        end
    end

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "idle" })
    ctx.npc:sendEvent("PC_RestoreHello", {})





    local nativeWander = require("scripts.ProceduralChatter.Local.NPCNativeOrigin").resolveNativeWanderPackage()
    if nativeWander and not (ctx.intent.scheduleWander or ctx.intent.nativeWander) then
        ctx.intent.nativeWander = nativeWander
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = ctx.npc.id,
            key = "nativeWander",
            value = ctx.intent.nativeWander,
            silent = true,
        })
    end










    ctx._completingWake = true
    ctx._completingWakeKeepBed = (req.clearAssignedBed == false)


    core.sendGlobalEvent("PC_HTNWakeFinished", {
        npc = ctx.npc,
        npcId = ctx.npc.id,
        immediate = req.immediate,
        dialogue = req.dialogue,
        snapToHome = req.snapToHome,
    })
    core.sendGlobalEvent("PC_HTNIntentCompleted", {
        npcId = ctx.npc.id,
        key = "assignedBed",
        reason = "wake",




        clearAssignedBed = req.clearAssignedBed,
    })
    core.sendGlobalEvent("PC_HTNIntentCompleted", {
        npcId = ctx.npc.id,
        key = "wakeRequest",
        reason = "wake",
    })
    return ETaskStatus.Success
end

function WakeUpOperator:UpdateVisuals(ctx, dt)


    if self.returnTurn then
        ArrivalTurn.visuals(ctx, self.returnOwner, self.returnTurn, dt)
        return
    end
    if self.exit then
        selfActor.controls.yawChange = 0
        local pos, rot = self.exitPos, self.exitRot
        local done
        pos.x, pos.y, pos.z, rot.yaw, done = BedClipRunner.update(self.exit, dt)
        sendWakePose(ctx, pos, rot, "wake_lerp", self.wakeRequest.token, self.wakeCell)
        if done then self:_stepOut(ctx, pos.x, pos.y, pos.z, rot.yaw) end
        return
    end
    if self.stepOut then
        selfActor.controls.yawChange = 0
        local step = self.stepOut
        step.elapsed = step.elapsed + dt
        local pos, rot = self.exitPos, self.exitRot
        local done
        pos.x, pos.y, pos.z, rot.yaw, done = WalkLerp.drive(step.walk, step.elapsed)
        sendWakePose(ctx, pos, rot, done and "wake_final" or "wake_lerp", self.wakeRequest.token, self.wakeCell)
        if done then
            self:_endClipExit()
            self.lerpTime = 0
        end
        return
    end
    if self.lerpTime and self.lerpTime > 0 then
        selfActor.controls.yawChange = 0
        self.lerpTime = math.max(0, self.lerpTime - dt)
        local t = 1.0 - (self.lerpTime / WAKE_LERP_DURATION)
        local curr = self.startPos + (self.targetPos - self.startPos) * t
        sendWakePose(ctx, curr, self.targetRot, self.lerpTime <= 0 and "wake_final" or "wake_lerp", self.wakeRequest.token, self.wakeCell)
    end
end

function WakeUpOperator:Update(ctx)
    if self.returnStartedAt or (self.lerpTime and self.lerpTime <= 0) then
        return self:_finish(ctx)
    end
    return ETaskStatus.Continue
end

function WakeUpOperator:Stop(ctx)
    if self.finished then return end
    self:_endClipExit()
    local req = ctx.intent.wakeRequest
    if req and self.wakeRequest and req.token == self.wakeRequest.token
        and not returnTakeover(ctx.intent)
        and SpatialIdentity.normalizeCellKey(ctx.npc.cell) == self.wakeCell then


        self.resumeReturn = self.returnStartedAt ~= nil
        self:_stopReturn()
        return
    end
    self:_abortCleanup(ctx)
end

function WakeUpOperator:Abort(ctx)
    self:_abortCleanup(ctx)
end

function WakeUpOperator:_abortCleanup(ctx)
    if self.finished then return end
    self.finished = true
    self.lerpTime = nil
    self:_endClipExit()
    self:_stopReturn()
    BedArmour.putOn()
    local data = self.lastBedData
    local sleepIdle = getSleepAnimation(ctx.npc, data)
    if sleepIdle then anim.cancel(selfActor, sleepIdle) end


    local req = self.wakeRequest
    if req then
        local dest = self.targetPos or toVec3(resolveWakeDestination(ctx, req))
        if dest then sendWakePose(ctx, dest, self.targetRot, 'wake_abort', req.token, self.wakeCell) end
        core.sendGlobalEvent('PC_HTNWakeFinished', {
            npcId = ctx.npc.id, npc = ctx.npc, aborted = true, wakeToken = req.token,
        })
        if ctx.intent.wakeRequest and ctx.intent.wakeRequest.token == req.token then
            ctx.intent.wakeRequest = nil
            ctx.intent.assignedBed = nil
            ctx._completingWake = true
            ctx._completingWakeKeepBed = false
            if ctx.WorldState then
                ctx.WorldState[WS.HasWakeRequest] = 0
                ctx.WorldState[WS.HasAssignedBed] = 0
            end
        end
    end
end

return WakeUpOperator
