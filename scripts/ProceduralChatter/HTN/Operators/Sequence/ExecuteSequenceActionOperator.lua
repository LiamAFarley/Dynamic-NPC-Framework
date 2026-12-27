






local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local selfActor = require('openmw.self')
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local SequenceActionRegistry = require("scripts.ProceduralChatter.Local.SequenceActionRegistry")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local BareHead = require("scripts.ProceduralChatter.Local.BareHead")
local SequenceKeptOverlay = require("scripts.ProceduralChatter.Local.SequenceKeptOverlay")
local EngineSimulation = require("scripts.ProceduralChatter.Local.EngineSimulation")
local LeanPose = require("scripts.ProceduralChatter.Local.LeanPose")

local ExecuteSequenceActionOperator = mc.class("ExecuteSequenceActionOperator", IOperator)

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

function ExecuteSequenceActionOperator:Start(ctx)
    local action = ctx.intent and ctx.intent.sequenceAction
    if type(action) ~= "table" then
        return ETaskStatus.Failure
    end



    require("scripts.ProceduralChatter.Local.VfxPropManager").cleanupOtherRuns(action.runId)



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
    local payload = action.payload or {}
    self.timeout = tonumber(payload.timeout) or 30
    self.allowConversation = payload.allowConversation == true



    if type(payload.restoreProps) == "table" then
        local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")
        for _, entry in ipairs(payload.restoreProps) do
            if type(entry) == "table" and type(entry.vfxId) == "string"
                and type(entry.spec) == "table"
                and not VfxPropManager.isActive(entry.vfxId) then
                local spec = {}
                for k, v in pairs(entry.spec) do spec[k] = v end
                spec.vfxId = entry.vfxId

                spec.ref = spec.ref or entry.ref
                VfxPropManager.attach(spec)
            end
        end
    end

    if payload.restoreBase then SequenceKeptOverlay.restoreBase(payload.restoreBase, action.runId) end


    if not payload.lean then LeanPose.keepHold() end

    local ok, startErr = handler:start(ctx, payload)
    if not ok then



        sendResult("PC_SequenceActionFailed", ctx, action, startErr or "handler_start_failed")
        return ETaskStatus.Failure
    end
    self.handler = handler
    return ETaskStatus.Continue
end

function ExecuteSequenceActionOperator:Update(ctx)


    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)
    local gate = self.action and self.action.payload and self.action.payload.whilePosture
    if gate == 'seated' or gate == 'standing' then
        local seated = require('scripts.ProceduralChatter.HTN.Utils.Posture').isSeated(ctx)
        if (gate == 'seated') ~= seated then
            if self.handler then self.handler:stop(); self.handler = nil end
            sendResult('PC_SequenceActionCompleted', ctx, self.action, 'layer_ended')
            return ETaskStatus.Success
        end
    end
    if not self.handler then
        return ETaskStatus.Failure
    end



    local live = ctx.intent and ctx.intent.sequenceAction
    if not sameDispatch(self.action, live) then
        self.handler:stop()
        self.handler = nil
        if not (live and tostring(live.runId) == tostring(self.action.runId)) then
            SequenceKeptOverlay.release()
        end
        return ETaskStatus.Success
    end
    local now = core.getSimulationTime()
    local status, err = self.handler:update(now)
    if status == "done" then
        sendResult("PC_SequenceActionCompleted", ctx, self.action, nil)
        return ETaskStatus.Success
    elseif status == "failed" then
        sendResult("PC_SequenceActionFailed", ctx, self.action, err or "handler_failed")
        return ETaskStatus.Failure
    end
    if self.allowConversation and PCIntentStore.getKey(selfActor.id, "convPartner") then


        self.startedAt = now
    end
    if EngineSimulation.isFrozen() then self.startedAt = now end
    if now - self.startedAt > self.timeout then
        sendResult("PC_SequenceActionFailed", ctx, self.action, "timeout")
        return ETaskStatus.Failure
    end
    return ETaskStatus.Continue
end

function ExecuteSequenceActionOperator:UpdateVisuals(ctx, dt)



    local handler = self.handler
    if handler and handler.updateVisuals then
        handler:updateVisuals(ctx, dt)
    end
end



local function releaseKeptUnlessRunPlays(self, intent)
    local pending = intent.sequenceAction
    if intent.hostile or not (pending and self.action and tostring(pending.runId) == tostring(self.action.runId)) then
        SequenceKeptOverlay.release()
    end
end

function ExecuteSequenceActionOperator:Stop(ctx)


    local intent = PCIntentStore.get(selfActor.id)
    local plan = ctx and ctx.PlannerState and ctx.PlannerState.Plan
    if self.handler and not intent.hostile and sameDispatch(self.action, intent.sequenceAction) then
        for _, task in pairs(plan and plan.list or {}) do
            if task.Operator == self then return end
        end
    end
    if self.handler then
        self.handler:stop()
        self.handler = nil
    end
    releaseKeptUnlessRunPlays(self, intent)
end

function ExecuteSequenceActionOperator:Abort(ctx)


    if self.handler then
        self.handler:stop()
        self.handler = nil
    end
    releaseKeptUnlessRunPlays(self, PCIntentStore.get(selfActor.id))
end

return ExecuteSequenceActionOperator
