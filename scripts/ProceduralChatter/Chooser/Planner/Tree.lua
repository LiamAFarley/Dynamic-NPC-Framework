












local mc = require("scripts.sb_htn.Utils.middleclass")
local DefaultFactory = require("scripts.sb_htn.Factory.DefaultFactory")
local EDecompositionStatus = require("scripts.sb_htn.Tasks.CompoundTasks.EDecompositionStatus")
local Draw = require("scripts.ProceduralChatter.Chooser.Planner.Draw")
local PlanBuilder = require("scripts.ProceduralChatter.Chooser.Planner.PlanBuilder")
local PlanContext = require("scripts.ProceduralChatter.Chooser.Planner.PlanContext")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")

local Tree = {}



local Ways = mc.class("Ways", Draw)

function Ways:OnDecompose(ctx, _startIndex, result)
    self.Plan:clear()
    local decision = ctx.decision
    local ways = decision.goals[self.Name] or {}
    local weights = {}
    for i, way in ipairs(ways) do
        weights[i] = decision.excluded and decision.excluded[way] and 0 or way.weight
    end
    local random = ctx.random or math.random
    while decision.triesLeft > 0 do
        local index = Draw.pick(weights, random)
        if not index then break end
        weights[index] = 0
        decision.triesLeft = decision.triesLeft - 1
        decision.candidate = ways[index]
        local status = self:OnDecomposeTask(ctx, self.Subtasks[1], 1, nil, result)
        if status == EDecompositionStatus.Rejected or status == EDecompositionStatus.Succeeded
            or status == EDecompositionStatus.Partial then
            return status
        end
    end
    result:copy(self.Plan)
    return EDecompositionStatus.Failed
end

local goalNames = {}
for name in pairs(UrgeConfig.urges) do goalNames[#goalNames + 1] = name end
table.sort(goalNames)
goalNames[#goalNames + 1] = "serve"
goalNames[#goalNames + 1] = "pastime"

local function canStart(ctx)
    local decision = ctx.decision
    if not decision.try(decision.candidate) then return false end
    decision.chosen = decision.candidate
    return true
end

local builder = PlanBuilder:new(PlanContext, "NextThing", DefaultFactory:new())
builder:Draw("next thing", function(ctx, child) return ctx.decision.goalWeights[child.Name] or 0 end)
for _, name in ipairs(goalNames) do
    builder:Compound(name, Ways):Action("start"):Condition("can start", canStart):End():End()
end
builder:Action("rest"):End():End()
local domain = builder:Build()
local context = PlanContext:new({})

Tree.goalNames = goalNames





function Tree.plan(decision, random)
    context:begin({}, random)
    context.decision = decision
    local tasks = context:plan(domain)
    context.decision = nil
    local first = tasks and tasks[1]
    if not first then return nil end
    if first.Name == "rest" then return "rest" end
    return decision.chosen
end

return Tree
