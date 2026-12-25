




local mc = require("scripts.sb_htn.Utils.middleclass")
local BaseContext = require("scripts.sb_htn.Contexts.BaseContext")
local DefaultFactory = require("scripts.sb_htn.Factory.DefaultFactory")
local EDecompositionStatus = require("scripts.sb_htn.Tasks.CompoundTasks.EDecompositionStatus")
local EEffectType = require("scripts.sb_htn.Effects.EEffectType")
local Queue = require("scripts.sb_htn.Utils.Queue")
local Stack = require("scripts.sb_htn.Utils.Stack")

local PlanFactory = mc.class("PlanFactory", DefaultFactory)


function PlanFactory:FreeArray()
    return true
end

local PlanContext = mc.class("PlanContext", BaseContext)

function PlanContext:initialize(factNames)
    BaseContext.initialize(self)
    self.Factory = PlanFactory:new()
    self.index = {}
    self.WorldState = {}
    self.WorldStateChangeStack = {}
    for i, name in ipairs(factNames) do
        self.index[name] = i
        self.WorldState[i] = 0
        self.WorldStateChangeStack[i] = Stack:new()
    end
    self.factCount = #factNames
    self.IsInitialized = true
end



function PlanContext:begin(facts, random)
    for i = 1, self.factCount do self.WorldState[i] = 0 end
    for name, value in pairs(facts) do self.WorldState[self.index[name]] = value end
    self.LastMTR = {}
    self.HasPausedPartialPlan = false
    self.PartialPlanQueue:clear()
    self.random = random
end


function PlanContext:fact(name)
    return self:GetState(self.index[name])
end


function PlanContext:project(name, value)
    self:SetState(self.index[name], value, false, EEffectType.PlanOnly)
end


function PlanContext:GetWorldStateChangeDepth()
    local depth = {}
    for i = 1, self.factCount do depth[i] = #self.WorldStateChangeStack[i].list end
    return depth
end


function PlanContext:plan(domain)
    local queue = Queue:new()
    local status = domain:FindPlan(self, queue)
    if status ~= EDecompositionStatus.Succeeded and status ~= EDecompositionStatus.Partial then return nil end
    local tasks = {}
    local task = queue:pop()
    while task do
        tasks[#tasks + 1] = task
        task = queue:pop()
    end
    return tasks
end

return PlanContext
