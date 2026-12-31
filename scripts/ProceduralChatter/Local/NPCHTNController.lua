


local self              = require('openmw.self')
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCLog             = require("scripts.ProceduralChatter.Shared.PCLog")
local Utils             = require("scripts.ProceduralChatter.Shared.Utils")
local WaitRuntime       = require("scripts.ProceduralChatter.Shared.WaitRuntime")




local NPCHTNController  = {}

local DEBUG_LEVEL = ScheduleConfig.LOG_LEVEL_DEBUG or 4

local function htnDebugEnabled()
    return PCLog.isEnabled(DEBUG_LEVEL)
end

local htnPlanner             = nil
local htnCtx                 = nil
local htnDomain              = nil
local domainFactory
local planRequested          = false
local PCDomainBuilder        = nil
local HTN_OPERATOR_INTERVAL  = 0.2



local htnOperatorTimer       = Utils.stableOffset(self.id, HTN_OPERATOR_INTERVAL)

local _preActivityRegistrar  = nil
local _armTargetedTravelFn   = nil
local _clearTargetedTravelFn = nil
local _targetedTravelStatusFn = nil

local function requireDomain()
    if not PCDomainBuilder then
        PCDomainBuilder = require("scripts.ProceduralChatter.State.HTN.PCDomain")
    end
    return PCDomainBuilder
end


function NPCHTNController.setDomain(builder)
    PCDomainBuilder = builder
end

function NPCHTNController.primeDomain()
    if htnDomain then return end
    domainFactory = require("scripts.sb_htn.interface").interface.Factory.DefaultFactory:new()
    htnDomain = requireDomain()(require("scripts.ProceduralChatter.State.HTN.PCContext"), domainFactory)
end

function NPCHTNController.setPreActivityRegistrar(fn)
    _preActivityRegistrar = fn
    if fn then
        HTNActivityBridge.setReturnAnchorRegistrar(fn)
    end
end

function NPCHTNController.setTargetedTravelRegistrars(armFn, clearFn, statusFn)
    _armTargetedTravelFn = armFn
    _clearTargetedTravelFn = clearFn
    _targetedTravelStatusFn = statusFn
    if armFn and clearFn then
        HTNActivityBridge.setTargetedTravelRegistrars(armFn, clearFn, statusFn)
    end
end

function NPCHTNController.ensureHTNInitialized()
    if htnPlanner and htnCtx and htnDomain then return true end


    (function()
        local OdaiHTN = require("scripts.sb_htn.interface").interface
        local PCContext = require("scripts.ProceduralChatter.State.HTN.PCContext")
        NPCHTNController.primeDomain()
        htnCtx = PCContext:new(self.object, domainFactory)
        htnCtx:Init()
        htnPlanner = OdaiHTN.Planners.Planner:new(PCContext)

        local plannerState = htnCtx.PlannerState
        if plannerState then
            local function taskName(task)
                return task and task.Name or "<none>"
            end
            local function planSize(plan)
                local list = plan and plan.list
                if not list then return 0 end
                local count = 0
                for _ in pairs(list) do count = count + 1 end
                return count
            end

            plannerState.OnNewPlan = function(_, plan)

                if not htnDebugEnabled() then return end
                local queued = planSize(plan)
                PCLog.debug("[NPCHTNController] HTN new plan npc=%s queued=%d",
                    tostring(self.recordId), queued)
            end
            plannerState.OnReplacePlan = function(_, oldPlan, currentTask, newPlan)
                if not htnDebugEnabled() then return end
                local oldQueued = planSize(oldPlan)
                local newQueued = planSize(newPlan)
                PCLog.debug("[NPCHTNController] HTN replace plan npc=%s current=%s oldQueued=%d newQueued=%d",
                    tostring(self.recordId), taskName(currentTask), oldQueued, newQueued)
            end
            plannerState.OnNewTask = function(_, task)
                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN select task npc=%s task=%s",
                    tostring(self.recordId), taskName(task))
            end
            plannerState.OnCurrentTaskStarted = function(_, task)



                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN start task npc=%s task=%s",
                    tostring(self.recordId), taskName(task))
            end
            plannerState.OnCurrentTaskCompletedSuccessfully = function(_, task)



                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN complete task npc=%s task=%s",
                    tostring(self.recordId), taskName(task))
            end
            plannerState.OnCurrentTaskFailed = function(_, task)



                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN fail task npc=%s task=%s",
                    tostring(self.recordId), taskName(task))
            end
            plannerState.OnStopCurrentTask = function(_, task)



                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN stop task npc=%s task=%s",
                    tostring(self.recordId), taskName(task))
            end
            plannerState.OnNewTaskConditionFailed = function(_, task, condition)
                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN task condition failed npc=%s task=%s condition=%s",
                    tostring(self.recordId), taskName(task), tostring(condition and condition.Name))
            end
            plannerState.OnCurrentTaskExecutingConditionFailed = function(_, task, condition)
                if not htnDebugEnabled() then return end
                PCLog.debug("[NPCHTNController] HTN executing condition failed npc=%s task=%s condition=%s",
                    tostring(self.recordId), taskName(task), tostring(condition and condition.Name))
            end
        end


        htnCtx:markIntentDirty()
        planRequested = false

        if _preActivityRegistrar then
            HTNActivityBridge.setReturnAnchorRegistrar(_preActivityRegistrar)
        end

        local NPCCommon = require("scripts.ProceduralChatter.Local.NPCCommon")
        HTNActivityBridge.setHelloRegistrars(
            NPCCommon.suppressHello, NPCCommon.restoreHello,
            NPCCommon.pinHello, NPCCommon.maintainHello)
        if _armTargetedTravelFn and _clearTargetedTravelFn then
            HTNActivityBridge.setTargetedTravelRegistrars(_armTargetedTravelFn, _clearTargetedTravelFn,
                _targetedTravelStatusFn)
        end
    end)()

    return true
end

function NPCHTNController.htnHasQueuedTasks()
    local plan = htnCtx
        and htnCtx.PlannerState
        and htnCtx.PlannerState.Plan
    local list = plan and plan.list
    if not list then return false end
    for _ in pairs(list) do return true end
    return false
end

function NPCHTNController.resetPlan(reason)

    if not htnPlanner then
        planRequested = true
        return
    end
    if htnPlanner and htnCtx and htnDomain then
        htnPlanner:Reset(htnCtx)
        htnCtx:markIntentDirty()
        if htnDebugEnabled() then
            PCLog.debug("[NPCHTNController] HTN reset plan npc=%s reason=%s",
                tostring(self.recordId), tostring(reason or "reset"))
        end
    end
end


function NPCHTNController.resetRuntimeState()
    planRequested = false
    htnPlanner, htnCtx, htnDomain = nil, nil, nil
    domainFactory = nil
    htnOperatorTimer = Utils.stableOffset(self.id, HTN_OPERATOR_INTERVAL)
    PCIntentStore.invalidateAll()
    HTNActivityBridge.clearPreActivityPos()
end


function NPCHTNController.abortCurrentPlan(reason)
    if not htnPlanner or not htnCtx then return end
    local ps = htnCtx.PlannerState
    local task = ps.CurrentTask
    if task then
        task:Abort(htnCtx)
        ps.CurrentTask = nil
    end
    htnPlanner:Reset(htnCtx)
    htnCtx:markIntentDirty()
end

function NPCHTNController.tick(dt)
    if htnPlanner and htnCtx and not htnCtx.IsDirty
        and not (htnCtx.PlannerState and htnCtx.PlannerState.CurrentTask)
        and not NPCHTNController.htnHasQueuedTasks() then
        htnOperatorTimer = htnOperatorTimer + dt
        return
    end
    if WaitRuntime.isHolding(self.id) then
        local intent = PCIntentStore.get(self.id)


        if not intent.waitWrapUp and not (intent.convReturn and intent.convReturn.waitResolved)
            and not (intent.sequenceReturn and intent.sequenceReturn.waitResolved) then return end
    end
    if not htnPlanner or not htnCtx then
        htnOperatorTimer = htnOperatorTimer + dt
        if not planRequested and htnOperatorTimer < HTN_OPERATOR_INTERVAL then return end


        local intent = PCIntentStore.get(self.id)
        if not PCIntentStore.firstOwnerKey(intent) and not intent.scheduleWander and not intent.nativeWander then
            planRequested = false
            htnOperatorTimer = 0
            return
        end
        if not NPCHTNController.ensureHTNInitialized() then
            htnOperatorTimer = 0
            return
        end
    end

    if htnPlanner and htnCtx then
        local currentTask = htnCtx.PlannerState and htnCtx.PlannerState.CurrentTask
        if currentTask and currentTask.Operator and currentTask.Operator.UpdateVisuals then
            currentTask.Operator:UpdateVisuals(htnCtx, dt)
        end

        htnOperatorTimer = htnOperatorTimer + dt
        if htnCtx.IsDirty or NPCHTNController.htnHasQueuedTasks() or (currentTask and htnOperatorTimer >= HTN_OPERATOR_INTERVAL) then
            local beforeTask = htnCtx.PlannerState and htnCtx.PlannerState.CurrentTask
            htnCtx:UpdateWorldState()
            htnPlanner:Tick(htnDomain, htnCtx, false)
            local afterTask = htnCtx.PlannerState and htnCtx.PlannerState.CurrentTask
            if afterTask
                and afterTask ~= beforeTask
                and afterTask.Operator
                and afterTask.Operator.UpdateVisuals then
                afterTask.Operator:UpdateVisuals(htnCtx, dt)
            end
            htnOperatorTimer = 0
        end
    end
end

function NPCHTNController.onIntentDirty(ev)
    require("scripts.ProceduralChatter.Local.NPCCommon").syncConversationHello()
    if ev and ev.key == "convReturn" and ev.returnCompleted == true then


        local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
        if not ArrivalTurn.hasConflict() then
            HTNActivityBridge.restorePostActivityWander()
        end
    end
    if htnPlanner and htnCtx and htnDomain then
        htnCtx:markIntentDirty()
    else
        planRequested = true
    end
end




























return NPCHTNController
