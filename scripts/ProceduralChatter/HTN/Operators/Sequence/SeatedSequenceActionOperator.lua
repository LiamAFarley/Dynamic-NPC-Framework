







local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local selfActor = require('openmw.self')
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local SeatPose = require("scripts.ProceduralChatter.HTN.Utils.SeatPose")
local AudienceFocusLocal = require("scripts.ProceduralChatter.Local.AudienceFocus").get()
local SequenceActionRegistry = require("scripts.ProceduralChatter.Local.SequenceActionRegistry")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local BareHead = require("scripts.ProceduralChatter.Local.BareHead")
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local EngineSimulation = require("scripts.ProceduralChatter.Local.EngineSimulation")
local DEFAULT_SIT_ANIMATION_ID = "pcdbssit5"

local SeatedSequenceActionOperator = mc.class("SeatedSequenceActionOperator", IOperator)


local function ensureSitLoop(ctx, seat)
    local animationId = seat.animationId or DEFAULT_SIT_ANIMATION_ID
    if anim.isPlaying(ctx.npc, animationId) then return end
    I.AnimationController.playBlendedAnimation(animationId, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Movement,
        blendDuration = 0,
    })
end

local function sameDispatch(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    return tostring(a.runId) == tostring(b.runId)
        and tostring(a.roleId) == tostring(b.roleId)
        and tostring(a.actionId) == tostring(b.actionId)
        and tonumber(a.dispatchGeneration) == tonumber(b.dispatchGeneration)
end

local function sendResult(event, ctx, action, reason)
    core.sendGlobalEvent(event, {
        npcId = ctx.npc.id,
        npc = ctx.npc,
        runId = action.runId,
        roleId = action.roleId,
        actionId = action.actionId,
        dispatchGeneration = action.dispatchGeneration,
        action = action.action,
        reason = reason,
    })
end

function SeatedSequenceActionOperator:restoreSeat(ctx)
    local seat = ctx and ctx.intent and ctx.intent.assignedSeat
    local live = PCIntentStore.get(selfActor.id)
    local owned = live and live.assignedSeat
    if not seat or not owned or not self.seatData or Block.isBlocked(selfActor.id) then return end
    if live.seatedSequence and not sameDispatch(self.action, live.seatedSequence) then return end
    for _, candidate in ipairs({ seat, owned }) do
        if candidate.stoolId ~= self.seatData.stoolId
            or candidate.slotIndex ~= self.seatData.slotIndex
            or candidate.authoredTrackToken ~= self.seatData.authoredTrackToken
            or candidate.exitRequested then return end
    end
    for _, key in ipairs({ 'hostile', 'assignedBed', 'wakeRequest', 'waitWrapUp',
        'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk',
        'pendingExteriorTravel', 'convPartner', 'convReturn', 'sequenceReturn' }) do
        if live[key] or ctx.intent[key] then return end
    end
    self.visualAngle = self.visualAngle or SeatPose.getVisualBaseYaw(seat)
    selfActor.controls.yawChange = 0
    SeatPose.sendSeatedPose(ctx.npc.id, seat, self.visualAngle, 'seated_sequence_restore')
end

function SeatedSequenceActionOperator:finishHandler(ctx)
    if self.handler then
        self.handler:stop()
        self.handler = nil
    end
    self:restoreSeat(ctx)
end

function SeatedSequenceActionOperator:Start(ctx)
    local action = ctx.intent and ctx.intent.seatedSequence
    if type(action) ~= "table" then
        return ETaskStatus.Failure
    end

    require("scripts.ProceduralChatter.Local.VfxPropManager").cleanupOtherRuns(action.runId)
    if not ctx.intent.assignedSeat then
        sendResult("PC_SequenceActionFailed", ctx, action, "seat_missing")
        return ETaskStatus.Failure
    end
    if self.handler and sameDispatch(self.action, action) then
        return ETaskStatus.Continue
    end
    if self.handler then
        self.handler:stop()
        self.handler = nil
    end
    ai.removePackages("Wander")
    ai.removePackages("Travel")
    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)

    local handler, err = SequenceActionRegistry.create(action.action)
    if not handler then
        sendResult("PC_SequenceActionFailed", ctx, action, err or "unsupported_action")
        return ETaskStatus.Failure
    end
    handler = BareHead.before(handler, action.payload and action.payload.bareHead)

    self.action = action
    self.startedAt = core.getSimulationTime()
    self.timeout = tonumber(action.payload and action.payload.timeout or action.timeout) or 30
    self.allowConversation = action.payload and action.payload.allowConversation == true
    self.seatData = ctx.intent.assignedSeat
    self.visualAngle = SeatPose.continuingAngle(ctx.npc.id, self.seatData)
    ensureSitLoop(ctx, self.seatData)


    do
        local payload = action.payload or {}
        if type(payload.restoreProps) == 'table' then
            local VfxPropManager = require('scripts.ProceduralChatter.Local.VfxPropManager')
            for _, entry in ipairs(payload.restoreProps) do
                if type(entry) == 'table' and type(entry.vfxId) == 'string'
                    and type(entry.spec) == 'table'
                    and not VfxPropManager.isActive(entry.vfxId) then
                    local spec = {}
                    for k, v in pairs(entry.spec) do spec[k] = v end
                    spec.vfxId = entry.vfxId
                    VfxPropManager.attach(spec)
                end
            end
        end
    end
    local ok, serr = handler:start(ctx, action.payload or {})
    if not ok then
        handler:stop()
        self:restoreSeat(ctx)
        sendResult("PC_SequenceActionFailed", ctx, action, serr or "start_failed")
        return ETaskStatus.Failure
    end
    self.handler = handler
    return ETaskStatus.Continue
end

function SeatedSequenceActionOperator:UpdateVisuals(ctx, dt)




    if self.handler and self.handler.updateVisuals then
        self.handler:updateVisuals(ctx, dt)
    end
    selfActor.controls.yawChange = 0



    local seatData = ctx.intent.assignedSeat
    if not seatData then return end
    self.seatData = seatData
    local offset = self.handler and self.handler.seatOffset
    if offset then SeatPose.holdSeatOffset(ctx.npc.id, seatData, offset.lift, offset.forward) end
    if self.visualAngle == nil then
        self.visualAngle = SeatPose.continuingAngle(ctx.npc.id, seatData)
    end


    local baseYaw = SeatPose.getVisualBaseYaw(seatData)
    local targetYaw = self.handler and (self.handler.targetYaw or self.handler.orientTargetYaw)


    targetYaw = targetYaw and SeatPose.capSequenceAngle(seatData, targetYaw)
        or not seatData.tableTop and AudienceFocusLocal.resolveAngle(ctx, seatData, core.getSimulationTime())
        or baseYaw
    self.visualAngle = SeatPose.lerpAngle(
        self.visualAngle, targetYaw, math.min(1.0, dt * 2.0))


    if not (self.handler and (self.handler.targetYaw or self.handler.orientTargetYaw))
        and SeatPose.angleNear(self.visualAngle, baseYaw, 0.01) then
        self.visualAngle = baseYaw
    end
    SeatPose.sendSeatedPose(ctx.npc.id, seatData, self.visualAngle, "seated_sequence")
end

function SeatedSequenceActionOperator:Update(ctx)
    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)
    local gate = self.action and self.action.payload and self.action.payload.whilePosture
    if gate == 'seated' or gate == 'standing' then
        local seated = require('scripts.ProceduralChatter.HTN.Utils.Posture').isSeated(ctx)
        if (gate == 'seated') ~= seated then
            self:finishHandler(ctx)
            sendResult('PC_SequenceActionCompleted', ctx, self.action, 'layer_ended')
            return ETaskStatus.Success
        end
    end
    if not ctx.intent.seatedSequence then


        self:finishHandler(ctx)
        return ETaskStatus.Success
    end
    if not ctx.intent.assignedSeat then


        if self.handler then
            self.handler:stop()
            self.handler = nil
        end
        return ETaskStatus.Success
    end

    local now = core.getSimulationTime()
    local status, err = self.handler:update(now)
    if status == "done" then
        self:finishHandler(ctx)
        sendResult("PC_SequenceActionCompleted", ctx, self.action)
        return ETaskStatus.Success
    elseif status == "failed" then
        self:finishHandler(ctx)
        sendResult("PC_SequenceActionFailed", ctx, self.action, err)
        return ETaskStatus.Failure
    end
    if self.allowConversation and PCIntentStore.getKey(selfActor.id, "convPartner") then
        self.startedAt = now
    end
    if EngineSimulation.isFrozen() then self.startedAt = now end
    if now - self.startedAt > self.timeout then
        self:finishHandler(ctx)
        sendResult("PC_SequenceActionFailed", ctx, self.action, "timeout")
        return ETaskStatus.Failure
    end
    return ETaskStatus.Continue
end

function SeatedSequenceActionOperator:Stop(ctx)


    local intent = PCIntentStore.get(selfActor.id)
    local plan = ctx and ctx.PlannerState and ctx.PlannerState.Plan
    if self.handler and not intent.hostile and sameDispatch(self.action, intent.seatedSequence) then
        for _, task in pairs(plan and plan.list or {}) do
            if task.Operator == self then return end
        end
    end
    self:finishHandler(ctx)
end

function SeatedSequenceActionOperator:Abort(ctx)


    self:finishHandler(ctx)
end

return SeatedSequenceActionOperator
