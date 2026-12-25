local mc = require("scripts.sb_htn.Utils.middleclass")
local IPrimitiveTask = require("scripts.sb_htn.Tasks.PrimitiveTasks.IPrimitiveTask")
local IContext = require("scripts.sb_htn.Contexts.IContext")
local EDecompositionStatus = require("scripts.sb_htn.Tasks.CompoundTasks.EDecompositionStatus")
require("scripts.sb_htn.Utils.TableExt")


local PrimitiveTask = mc.class("PrimitiveTask", IPrimitiveTask)







function PrimitiveTask:initialize(params)
    self.Name = params and params.Name or ""
    self.Parent = params and params.Parent or nil
    self.Conditions = {}
    self.ExecutingConditions = {}
    self.Operator = params and params.Operator or nil
    self.Effects = {}
end



function PrimitiveTask:OnIsValidFailed(ctx)
    return EDecompositionStatus.Failed
end



function PrimitiveTask:AddCondition(condition)
    table.insert(self.Conditions, condition)
    return self
end



function PrimitiveTask:AddExecutingCondition(condition)
    table.insert(self.ExecutingConditions, condition)
    return self
end



function PrimitiveTask:AddEffect(effect)
    table.insert(self.Effects, effect)
    return self
end


function PrimitiveTask:SetOperator(action)
    assert(self.Operator == nil, "A Primitive Task can only contain a single Operator!")

    self.Operator = action
end


function PrimitiveTask:ApplyEffects(ctx)
    if (ctx.LogDecomposition) then
        ctx.CurrentDecompositionDepth = ctx.CurrentDecompositionDepth + 1
        if (ctx.ContextState == IContext.EContextState.Planning) then
            log("%i - PrimitiveTask.ApplyEffects", ctx.CurrentDecompositionDepth)
        end
    end
    for _, effect in ipairs(self.Effects) do
        effect:Apply(ctx)
    end
    if (ctx.LogDecomposition) then ctx.CurrentDecompositionDepth = ctx.CurrentDecompositionDepth - 1 end
end


function PrimitiveTask:Stop(ctx)
    if (self.Operator) then self.Operator:Stop(ctx) end
end


function PrimitiveTask:Abort(ctx)
    if (self.Operator) then self.Operator:Abort(ctx) end
end



function PrimitiveTask:IsValid(ctx)
    if (ctx.LogDecomposition) then
        log(table.size(self.Conditions) > 0 and "%i - PrimitiveTask.IsValid check" or "%i - PrimitiveTask.IsValid check", ctx.CurrentDecompositionDepth + 1)
    end
    for _, condition in ipairs(self.Conditions) do
        if (ctx.LogDecomposition) then
            ctx.CurrentDecompositionDepth = ctx.CurrentDecompositionDepth + 1
            log("\t- %i", ctx.CurrentDecompositionDepth)
        end
        local result = condition:IsValid(ctx)
        if (ctx.LogDecomposition) then
            log("%i - PrimitiveTask.IsValid:%s:%s is%s valid!", ctx.CurrentDecompositionDepth, result and "Success" or "Failed", condition.Name, result and "" or " not")
            ctx.CurrentDecompositionDepth = ctx.CurrentDecompositionDepth - 1
        end
        if (result == false) then
            if (ctx.LogDecomposition) then
                log("%i - PrimitiveTask.IsValid:Failed:Preconditions not met!", ctx.CurrentDecompositionDepth + 1)
            end
            return false
        end
    end

    if (ctx.LogDecomposition) then
        log("%i - PrimitiveTask.IsValid:Success!", ctx.CurrentDecompositionDepth + 1)
    end
    return true
end

return PrimitiveTask
