




local mc = require("scripts.sb_htn.Utils.middleclass")
local Selector = require("scripts.sb_htn.Tasks.CompoundTasks.Selector")
local EDecompositionStatus = require("scripts.sb_htn.Tasks.CompoundTasks.EDecompositionStatus")

local Draw = mc.class("Draw", Selector)



function Draw.pick(weights, random)
    local total, last = 0, nil
    for i = 1, #weights do
        if weights[i] > 0 then
            total = total + weights[i]
            last = i
        end
    end
    if not last then return nil end
    local r = random() * total
    for i = 1, #weights do
        if weights[i] > 0 then
            r = r - weights[i]
            if r <= 0 then return i end
        end
    end
    return last
end


function Draw:weightFor(ctx, child)
    local weight = self.WeightOf and self.WeightOf(ctx, child)
    return weight or child.Weight or 1
end


function Draw:OnDecompose(ctx, _startIndex, result)
    self.Plan:clear()
    local count = #self.Subtasks
    local weights = {}
    for i = 1, count do weights[i] = self:weightFor(ctx, self.Subtasks[i]) end
    local random = ctx.random or math.random
    for _ = 1, self.Limit or count do
        local index = Draw.pick(weights, random)
        if not index then break end
        weights[index] = 0
        local status = self:OnDecomposeTask(ctx, self.Subtasks[index], index, nil, result)
        if status == EDecompositionStatus.Rejected or status == EDecompositionStatus.Succeeded
            or status == EDecompositionStatus.Partial then
            return status
        end
    end
    result:copy(self.Plan)
    return EDecompositionStatus.Failed
end

return Draw
