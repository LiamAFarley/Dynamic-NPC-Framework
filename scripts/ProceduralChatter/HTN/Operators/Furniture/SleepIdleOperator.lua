

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local core = require('openmw.core')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local SleepLogic = require("scripts.ProceduralChatter.Local.SleepLogic")
local PoseHold = require("scripts.ProceduralChatter.Local.PoseHold")
local selfActor = require('openmw.self')

local SleepBlind = require("scripts.ProceduralChatter.Local.SleepBlind")
local BedArmour = require("scripts.ProceduralChatter.Local.BedArmour")
local SleepIdleOperator = mc.class("SleepIdleOperator", IOperator)

local function cancelMovementPackages()
    ai.removePackages("Travel")
    ai.removePackages("Wander")
end

local function resolveBedPose(data)
    if not data or not data.seatedPos then return nil, nil end
    return util.vector3(data.seatedPos.x, data.seatedPos.y, data.seatedPos.z), data.seatedPos.yaw or 0
end

local function getSleepAnimation(npc, data)
    return SleepLogic.getSleepAnimation(npc, data, "idle")
end

local function sendBedPose(ctx, data, reason)
    local pos, yaw = resolveBedPose(data)
    if not pos then return end
    core.sendGlobalEvent("PC_HTNBedPose", {
        actor = ctx.npc,
        npcId = ctx.npc.id,
        position = { x = pos.x, y = pos.y, z = pos.z },
        yaw = yaw,
        reason = reason,
    })
end

function SleepIdleOperator:_cancelAnim(ctx)
    local data = ctx.intent.assignedBed or self.lastBedData
    local sleepAnim = getSleepAnimation(ctx.npc, data)
    if sleepAnim then

        anim.cancel(selfActor, sleepAnim)
    end
end

function SleepIdleOperator:_snapToExit(ctx)
    local data = ctx.intent.assignedBed or self.lastBedData
    if data and data.exitPos and not SleepLogic.hasLeftBed(ctx.npc, data) then
        local pos = util.vector3(data.exitPos.x, data.exitPos.y, data.exitPos.z)
        Utils.requestTeleport(ctx.npc, ctx.npc.cell, pos)
    end
end

function SleepIdleOperator:Start(ctx)
    local data = ctx.intent.assignedBed
    if not data then return ETaskStatus.Failure end
    self.lastBedData = data
    cancelMovementPackages()

    local pos, yaw = resolveBedPose(data)
    PoseHold.acquire({
        owner = "SleepIdleOperator",
        mode = "sleep",
        position = pos,
        yaw = yaw,
        scale = data.scale or 1.0,
        animationId = "sleep",
    })
    sendBedPose(ctx, data, "idle")
    PoseHold.noteSynced(pos, yaw)

    local sleepAnim = getSleepAnimation(ctx.npc, data)
    if sleepAnim then
        I.AnimationController.playBlendedAnimation(sleepAnim, {
            loops = 999,
            forceLoop = true,
            priority = anim.PRIORITY.Movement,
            blendMask = 15,
        })
    end

    BedArmour.takeOff()
    SleepBlind.set(true)
    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "sleeping" })
    return ETaskStatus.Continue
end

function SleepIdleOperator:UpdateVisuals(ctx, _dt)
    selfActor.controls.yawChange = 0
    local data = ctx.intent.assignedBed
    if not data then return end
    if ctx.intent.wakeRequest then return end
    self.lastBedData = data




    local pos, yaw = resolveBedPose(data)
    PoseHold.acquire({
        owner = "SleepIdleOperator",
        mode = "sleep",
        position = pos,
        yaw = yaw,
        scale = data.scale or 1.0,
        animationId = "sleep",
    })



    local replayAnim = getSleepAnimation(ctx.npc, data)
    if replayAnim and not anim.isPlaying(selfActor, replayAnim) then
        I.AnimationController.playBlendedAnimation(replayAnim, {
            loops = 999,
            forceLoop = true,
            priority = anim.PRIORITY.Movement,
            blendMask = 15,
        })
    end



    sendBedPose(ctx, data, "idle")
end

function SleepIdleOperator:Update(ctx)
    if ctx.intent.wakeRequest then
        ctx.IsDirty = true
        return ETaskStatus.Continue
    end
    if not ctx.intent.assignedBed then


        PoseHold.release("SleepIdleOperator")
        SleepBlind.set(false)
        BedArmour.putOn()
        self:_cancelAnim(ctx)
        self:_snapToExit(ctx)
        return ETaskStatus.Success
    end
    return ETaskStatus.Continue
end

function SleepIdleOperator:Stop(ctx)
    PoseHold.release("SleepIdleOperator")
    SleepBlind.set(false)
    self:_cancelAnim(ctx)


    if not ctx.intent.assignedBed and not ctx.intent.wakeRequest then BedArmour.putOn() end
    if not ctx.intent.wakeRequest then
        self:_snapToExit(ctx)
    end
end

function SleepIdleOperator:Abort(ctx)
    self:Stop(ctx)
end

return SleepIdleOperator
