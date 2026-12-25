


local mc = require("scripts.sb_htn.Utils.middleclass")
local BaseDomainBuilder = require("scripts.sb_htn.BaseDomainBuilder")
local EEffectType = require("scripts.sb_htn.Effects.EEffectType")
local Draw = require("scripts.ProceduralChatter.Chooser.Planner.Draw")

local PlanBuilder = mc.class("PlanBuilder", BaseDomainBuilder)

function PlanBuilder:initialize(T, domainName, factory)
    BaseDomainBuilder.initialize(self, T, domainName, factory, PlanBuilder)
end



function PlanBuilder:Draw(name, weightOf, limit)
    self:Compound(name, Draw)
    local task = self:Pointer()
    task.WeightOf, task.Limit = weightOf, limit
    return self
end


function PlanBuilder:Weight(value)
    self:Pointer().Weight = value
    return self
end



function PlanBuilder:Gives(name, project)
    return self:Effect(name, EEffectType.PlanOnly, project)
end

return PlanBuilder
