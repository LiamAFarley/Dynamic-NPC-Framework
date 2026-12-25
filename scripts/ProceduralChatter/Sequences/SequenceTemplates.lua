







local SequenceTemplates = {}

local TOKEN = "{([%w_]+)%.?([%w_]*)}"

local function scalar(value)
    if type(value) == "number" then return string.format("%g", value) end
    return value
end



local function substitute(value, key, row)
    if type(value) == "table" then
        local out = {}
        for k, v in pairs(value) do
            local s, why = substitute(v, key, row)
            if why then return nil, why end
            out[k] = s
        end
        return out
    end
    if type(value) ~= "string" or not value:find("{", 1, true) then return value end
    local whole = value:match("^{row%.([%w_]+)}$")
    if whole then
        if row[whole] == nil then return nil, "unknown row field '" .. whole .. "'" end
        return row[whole]
    end
    local missing
    local out = value:gsub(TOKEN, function(head, field)
        if head == "key" and field == "" then return key end
        if head ~= "row" then return nil end
        local v = scalar(row[field])
        if type(v) ~= "string" then
            missing = missing or field
            return nil
        end
        return v
    end)
    if missing then return nil, "row field '" .. missing .. "' is not a string or number" end
    return out
end



local function omitSteps(chain, key, omit)
    if type(omit) ~= "table" then return nil, "omit must be a list of step id suffixes" end
    local dropped = {}
    for _, suffix in ipairs(omit) do
        if type(suffix) ~= "string" or suffix == "" then return nil, "omit must be a list of step id suffixes" end
        dropped[key .. "_" .. suffix] = false
    end
    local kept = {}
    for _, step in ipairs(chain) do
        if dropped[step.id] ~= nil then dropped[step.id] = true else kept[#kept + 1] = step end
    end
    for id, found in pairs(dropped) do
        if not found then return nil, "omits unknown step '" .. id .. "'" end
    end
    return kept
end

local function isPlaceholder(step)
    return type(step) == "table" and step.template ~= nil and next(step, next(step)) == nil
end


function SequenceTemplates.expand(def)
    local errors = {}
    local templates = def.stepTemplates
    if templates == nil then return errors end
    if type(templates) ~= "table" then return { "stepTemplates must be an object" } end
    local used = {}
    local steps = {}
    local firstIds = {}
    for _, step in ipairs(type(def.steps) == "table" and def.steps or {}) do
        if isPlaceholder(step) then
            local name = step.template
            local tpl = templates[name]
            if type(tpl) == "table" and tpl.stepsFrom ~= nil and tpl.steps == nil then
                errors[#errors + 1] = "template '" .. tostring(name) .. "' stepsFrom '" .. tostring(tpl.stepsFrom)
                    .. "' names no template of another definition"
            elseif type(tpl) ~= "table" or type(tpl.steps) ~= "table" or #tpl.steps == 0 or type(tpl.rows) ~= "table"
                or #tpl.rows == 0 then
                errors[#errors + 1] = "template '" .. tostring(name) .. "' needs non-empty steps and rows arrays"
            elseif used[name] then
                errors[#errors + 1] = "template '" .. tostring(name) .. "' is placed twice"
            else
                used[name] = true
                local keys = {}
                for i, row in ipairs(tpl.rows) do
                    local key = type(row) == "table" and row.key or nil
                    if type(key) ~= "string" or not key:find("^[%w_]+$") then
                        errors[#errors + 1] = "template '" .. name .. "' row " .. i .. " needs a word key"
                    elseif keys[key] then
                        errors[#errors + 1] = "template '" .. name .. "' row key '" .. key .. "' repeats"
                    else
                        keys[key] = true
                        local copy, why = substitute(tpl.steps, key, row)
                        if not why and row.omit ~= nil then copy, why = omitSteps(copy, key, row.omit) end
                        if why then
                            errors[#errors + 1] = "template '" .. name .. "' row '" .. key .. "': " .. why
                        else
                            for _, s in ipairs(copy) do steps[#steps + 1] = s end
                            firstIds[#firstIds + 1] = { template = name, row = row, id = copy[1].id }
                        end
                    end
                end
            end
        else
            steps[#steps + 1] = step
        end
    end
    for name in pairs(templates) do
        if not used[name] then errors[#errors + 1] = "template '" .. tostring(name) .. "' is never placed" end
    end
    if #errors > 0 then return errors end
    def.steps = steps
    for _, entry in ipairs(firstIds) do
        local tpl = templates[entry.template]
        if tpl.branch ~= nil and entry.row.weight ~= nil then
            local target
            for _, s in ipairs(steps) do
                if s.id == tpl.branch then target = s break end
            end
            local choose = target and target.action == "branch" and target.choose
            if type(choose) ~= "table" or (choose.type ~= nil and choose.type ~= "weighted")
                or type(choose.branches) ~= "table" then
                errors[#errors + 1] = "template '" .. entry.template .. "' branch '" .. tostring(tpl.branch)
                    .. "' is not a weighted branch step"
                return errors
            end
            if not ((tonumber(entry.row.weight) or 0) > 0) or type(entry.id) ~= "string" then
                errors[#errors + 1] = "template '" .. entry.template .. "' row '" .. entry.row.key
                    .. "' needs a positive weight and a first step id"
                return errors
            end
            choose.branches[#choose.branches + 1] = { weight = tonumber(entry.row.weight), next = entry.id,
                consumes = tpl.consumes }
        end
    end
    def.stepTemplates = nil
    return errors
end

return SequenceTemplates
