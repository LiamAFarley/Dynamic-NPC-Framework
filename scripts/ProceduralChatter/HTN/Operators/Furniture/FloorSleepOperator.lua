







local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local core = require('openmw.core')
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")
local selfActor = require('openmw.self')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local SleepBlind = require("scripts.ProceduralChatter.Local.SleepBlind")
local SeatSleep = require("scripts.ProceduralChatter.Local.SeatSleep")

local FloorSleepOperator = mc.class("FloorSleepOperator", IOperator)

local DOWN, LOOP, UP = "pcfloorsleepdown", "pcfloorsleep", "pcfloorsleepup"

local AWAKE = "rafsit1"
local WHOLE_BODY = 15
local BLEND_SECONDS = 1.0

local function length(group)
    return AnimKeys.span(group, "start", "stop")
end

local function once(group)
    I.AnimationController.playBlendedAnimation(group, {
        loops = 0, priority = anim.PRIORITY.Scripted, blendMask = WHOLE_BODY, autoDisable = false,
    })
end

local function loop(group, opts)
    I.AnimationController.playBlendedAnimation(group, {
        loops = 999, forceLoop = true, priority = anim.PRIORITY.Scripted, blendMask = WHOLE_BODY,
        blendDuration = opts and opts.blend or BLEND_SECONDS, startKey = opts and opts.startKey, stopKey = opts and opts.stopKey,
    })
end


function FloorSleepOperator:_asleep(on)
    if on == self.held then return end
    self.held = on
    if on then HTNActivityBridge.suppressHello() else HTNActivityBridge.restoreHello() end
    SleepBlind.set(on)
end

function FloorSleepOperator:_clear()
    for _, group in ipairs({ DOWN, LOOP, UP, AWAKE }) do anim.cancel(selfActor, group) end
    self:_asleep(false)
    self.phase = nil
end

function FloorSleepOperator:_enter(phase, group, seconds, blend)
    self.phase = phase
    self.phaseEnd = seconds and core.getSimulationTime() + seconds or nil
    if phase == "down" or phase == "up" then
        once(group)
    elseif phase == "awake" then
        anim.cancel(selfActor, LOOP)
        loop(AWAKE, { startKey = "loop start", stopKey = "loop stop" })
    else
        anim.cancel(selfActor, AWAKE)
        anim.cancel(selfActor, DOWN)
        loop(LOOP, { blend = blend })
    end
    self:_asleep(phase == "asleep")
end

function FloorSleepOperator:Start(ctx)
    local data = ctx.intent and ctx.intent.floorSleep
    if not data then return ETaskStatus.Failure end
    if not (anim.hasGroup(selfActor, DOWN) and anim.hasGroup(selfActor, LOOP) and anim.hasGroup(selfActor, UP)) then
        core.sendGlobalEvent("PC_HTNIntentFailed", { npcId = ctx.npc.id, key = "floorSleep", reason = "no_clip" })
        return ETaskStatus.Failure
    end
    self.held = false
    if data.release then

        ctx.intent.floorSleep = nil
        if ctx.WorldState then ctx.WorldState[WS.HasFloorSleep] = 0 end
        core.sendGlobalEvent("PC_HTNIntentCompleted", { npcId = ctx.npc.id, key = "floorSleep", reason = "released" })
        return ETaskStatus.Success
    end
    ai.removePackages("Travel")
    ai.removePackages("Wander")
    local met = self.lainFor ~= data.trackToken
        and (data.asleep or core.getSimulationTime() - (data.at or 0) > length(DOWN))
    self.lainFor = data.trackToken
    if met then self:_enter("asleep", nil, nil, 0) else self:_enter("down", DOWN, length(DOWN)) end
    return ETaskStatus.Continue
end

function FloorSleepOperator:UpdateVisuals(ctx, dt)
    selfActor.controls.yawChange = 0
end

function FloorSleepOperator:Update(ctx)
    local intent = ctx.intent
    local data = intent and intent.floorSleep
    if not data then
        self:_clear()
        return ETaskStatus.Success
    end
    local now = core.getSimulationTime()
    local leave = data.release == true or intent.assignedBed ~= nil
    local phase = self.phase
    if phase == "down" then
        if now >= self.phaseEnd then self:_enter("asleep") end
    elseif phase == "up" then
        if now >= self.phaseEnd then
            self:_clear()
            intent.floorSleep = nil
            if ctx.WorldState then ctx.WorldState[WS.HasFloorSleep] = 0 end
            core.sendGlobalEvent("PC_HTNIntentCompleted", { npcId = ctx.npc.id, key = "floorSleep", reason = "got_up" })
            return ETaskStatus.Success
        end
    elseif leave then
        anim.cancel(selfActor, AWAKE)
        anim.cancel(selfActor, LOOP)
        self:_enter("up", UP, length(UP))
    elseif phase == "asleep" then
        if SeatSleep.isAwake() then
            self:_enter("awake")
        elseif not anim.isPlaying(ctx.npc, LOOP) then
            loop(LOOP)
        end
    elseif phase == "awake" then
        if not SeatSleep.isAwake() then self:_enter("asleep") end
    end
    return ETaskStatus.Continue
end

function FloorSleepOperator:Stop(ctx)
    self:_clear()
end


function FloorSleepOperator:Abort(ctx)
    self:_clear()
end

return FloorSleepOperator
