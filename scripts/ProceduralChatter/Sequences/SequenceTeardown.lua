









local SequenceTeardown = {}


function SequenceTeardown.fromStep(def)
    if type(def) ~= "table" then return nil end
    local teardown = def.teardown
    if type(teardown) == "table" and type(teardown.from) == "string" then return teardown.from end
    return nil
end

local reclaimCache = setmetatable({}, { __mode = "k" })


local function stepsReclaim(steps, roleId, inherited)
    for _, step in ipairs(steps or {}) do
        local role = step.role or inherited
        if step.action == "pose" and step.seat == "held" and (roleId == nil or role == roleId) then return true end
        if stepsReclaim(step.steps, roleId, role) then return true end
    end
    return false
end




function SequenceTeardown.reclaimsSeat(def, roleId)
    if type(def) ~= "table" then return false end
    local byRole = reclaimCache[def]
    if byRole == nil then
        byRole = {}
        reclaimCache[def] = byRole
    end
    local key = roleId == nil and "" or tostring(roleId)
    local cached = byRole[key]
    if cached == nil then
        cached = stepsReclaim(def.steps, roleId, nil)
        byRole[key] = cached
    end
    return cached
end

local sectionCache = setmetatable({}, { __mode = "k" })




function SequenceTeardown.sectionFor(def, stepId)
    if type(def) ~= "table" or type(def.teardown) ~= "table" or type(def.teardown.sections) ~= "table" then
        return nil
    end
    local byStep = sectionCache[def]
    if byStep == nil then
        byStep = {}
        local index = {}
        for i, step in ipairs(def.steps or {}) do
            if step.id then index[step.id] = i end
        end
        for _, section in ipairs(def.teardown.sections) do
            for i = index[section.from], index[section.through] do byStep[def.steps[i].id or i] = section.to end
        end
        sectionCache[def] = byStep
    end
    return byStep[stepId]
end


function SequenceTeardown.mode(def)
    if type(def) ~= "table" then return nil end
    if type(def.teardown) == "string" then return def.teardown end
    if SequenceTeardown.fromStep(def) then return "delayed" end
    return nil
end

return SequenceTeardown
