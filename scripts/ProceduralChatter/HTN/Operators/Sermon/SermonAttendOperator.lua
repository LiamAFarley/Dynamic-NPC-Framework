












local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local AudienceFocusLocal = require("scripts.ProceduralChatter.Local.AudienceFocus").get()
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local core = require('openmw.core')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local selfActor = require('openmw.self')

local SermonAttendOperator = mc.class("SermonAttendOperator", IOperator)

local DEFAULT_ANIMATION_ID = "prayer2"
local DEFAULT_MASK = 15
local DRIFT_LIMIT = 128

local function attendData(ctx)
    return ctx.intent and ctx.intent.attend or nil
end

local function animationOpts(data)
    return {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendMask = tonumber(data and data.mask) or DEFAULT_MASK,
    }
end

function SermonAttendOperator:_teardown(ctx, opts)
    opts = opts or {}
    if self.cleaned then return end
    self.cleaned = true
    AudienceFocusLocal.clear()
    local data = attendData(ctx)
    anim.cancel(selfActor, (data and data.animation) or DEFAULT_ANIMATION_ID)
    if not opts.failed then
        ctx.intent.attend = nil
        if ctx.WorldState then
            ctx.WorldState[WS.HasAttend] = 0
            ctx.WorldState[WS.HasAttendPose] = 0
        end
        core.sendGlobalEvent("PC_HTNIntentCompleted", {
            npcId = ctx.npc.id,
            key = "attend",
            reason = opts.reason or "attend_done",
        })
    end
end

function SermonAttendOperator:_fail(ctx, reason)
    if self.failed then return end
    self.failed = true
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "attend",
        reason = reason,
    })
    self:_teardown(ctx, { failed = true })
end

function SermonAttendOperator:Start(ctx)
    local data = attendData(ctx)
    if not data or data.mode == "sit" then return ETaskStatus.Failure end
    self.cleaned = false
    self.failed = false
    self.animationId = data.animation or DEFAULT_ANIMATION_ID


    ai.removePackages("Travel")
    ai.removePackages("Wander")


    AudienceFocusLocal.requestIfMissing()

    if not anim.isPlaying(ctx.npc, self.animationId) then
        I.AnimationController.playBlendedAnimation(self.animationId, animationOpts(data))
    end

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "sermon_attending" })
    return ETaskStatus.Continue
end

function SermonAttendOperator:UpdateVisuals(ctx, dt)
    selfActor.controls.yawChange = 0
    local data = attendData(ctx)
    if not data then return end
    local animationId = data.animation or DEFAULT_ANIMATION_ID
    if not anim.isPlaying(ctx.npc, animationId) then
        I.AnimationController.playBlendedAnimation(animationId, animationOpts(data))
    end
end

function SermonAttendOperator:Update(ctx)
    local data = attendData(ctx)
    if not data then
        self:_teardown(ctx, { reason = "attend_released" })
        return ETaskStatus.Success
    end

    local cellKey = data.cellKey
    if cellKey then
        local current = NPCState.currentCellNameForProfile(ctx.npc)
        if current and tostring(cellKey) ~= tostring(current) then
            self:_fail(ctx, "cell_changed")
            return ETaskStatus.Failure
        end
    end

    local pos = data.pos
    if pos and pos.x then
        local target = util.vector3(tonumber(pos.x), tonumber(pos.y), tonumber(pos.z))
        local delta = ctx.npc.position - target
        if math.sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z) > DRIFT_LIMIT then
            self:_fail(ctx, "drifted")
            return ETaskStatus.Failure
        end
    end

    return ETaskStatus.Continue
end

function SermonAttendOperator:Stop(ctx)
    self:_teardown(ctx, { reason = "attend_stopped" })
end

function SermonAttendOperator:Abort(ctx)
    self:_teardown(ctx, { reason = "attend_aborted" })
end

return SermonAttendOperator
