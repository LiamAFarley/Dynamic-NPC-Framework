




local M = {}


local KEEPS_POSE = { ["object.disable"] = true, ["object.enable"] = true, ["object.restock"] = true, orient = true }
local MAX_JUMPS = 8

function M.startsClip(step)
    if type(step) ~= "table" then return false end
    local action = step.action
    if action == "animate" then return true end
    if (action == "pose" or action == "moveTo") and step.animation then return true end
    if action == "group" then return M.startsClip(step.steps and step.steps[1]) end
    if action == "parallel" then
        for _, child in ipairs(step.steps or {}) do
            if M.startsClip(child) then return true end
        end
    end
    return false
end

local function indexOf(def, stepId)
    for i, id in ipairs(def.stepOrder) do
        if id == stepId then return i end
    end
end


local function reachesClip(def, role, from, jumps)
    if not from or jumps > MAX_JUMPS then return false end
    for i = from, #def.stepOrder do
        local step = def.stepById[def.stepOrder[i]]
        if step and step.action == "branch" then
            local branches = step.choose and step.choose.branches
            if not branches or #branches == 0 then return false end
            for _, branch in ipairs(branches) do
                if not reachesClip(def, role, indexOf(def, branch.next), jumps + 1) then return false end
            end
            return true
        end
        if step and step.role == role then
            if M.startsClip(step) then return true end
            if not KEEPS_POSE[step.action] then return false end
            if step.next then return reachesClip(def, role, indexOf(def, step.next), jumps + 1) end
        elseif step and not step.role and step.next then
            return reachesClip(def, role, indexOf(def, step.next), jumps + 1)
        end
    end
    return false
end


function M.holds(def, step, repeating)
    if repeating then return M.startsClip(step) end
    local from
    if step.next then
        from = indexOf(def, step.next)
    else
        local here = indexOf(def, step.id)
        from = here and here + 1
    end
    return reachesClip(def, step.role, from, 0)
end

return M
