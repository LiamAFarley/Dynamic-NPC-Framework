

local ProfileMerge = {}

local function clone(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = clone(v) end
    return out
end

local function deepMerge(dst, src)
    dst = dst or {}
    if type(src) ~= "table" then return dst end
    for k, v in pairs(src) do
        if type(v) == "table" and type(dst[k]) == "table" then
            deepMerge(dst[k], v)
        else
            dst[k] = clone(v)
        end
    end
    return dst
end

local function applyRemove(base, remove)
    if type(remove) ~= "table" then return end
    for _, id in ipairs(remove) do
        base[string.lower(tostring(id))] = nil
        base[tostring(id)] = nil
    end
end

local function applyAdd(base, add)
    if type(add) ~= "table" then return end
    for id, entry in pairs(add) do
        local key = string.lower(tostring(id))
        if type(base[key]) == "table" and type(entry) == "table" then
            deepMerge(base[key], entry)
        else
            base[key] = clone(entry)
        end
    end
end



local function applyPatch(base, patch, library)
    if type(patch) ~= "table" then return end
    for id, entry in pairs(patch) do
        local key = string.lower(tostring(id))
        if base[key] == nil and base[tostring(id)] == nil and type(library) == "table" then
            local seed = library[key] or library[tostring(id)]
            if type(seed) == "table" then base[key] = clone(seed) end
        end
        if base[key] ~= nil then
            if type(base[key]) == "table" and type(entry) == "table" then
                deepMerge(base[key], entry)
            else
                base[key] = clone(entry)
            end
        end
    end
end



local function applyScale(base, op)
    if op.groups then
        for _, entry in pairs(base) do
            local factor = type(entry) == "table" and entry.group and op.groups[entry.group]
            if factor then entry.factor = factor end
        end
        return
    end
    local scale = tonumber(op.scale) or 1
    local ids = op.ids or op.entries or op.pool
    if type(ids) == "table" then
        for id, _ in pairs(ids) do
            local key = string.lower(tostring(id))
            local entry = base[key]
            if type(entry) == "table" then
                if entry.frequency then entry.frequency = entry.frequency * scale end
                if entry.weight then entry.weight = entry.weight * scale end
            end
        end
    else
        for _, entry in pairs(base) do
            if type(entry) == "table" then
                if entry.frequency then entry.frequency = entry.frequency * scale end
                if entry.weight then entry.weight = entry.weight * scale end
            end
        end
    end
end

local function applyDisable(base, op)
    local ids = op.disable or op.ids or op.entries or op.pool
    if type(ids) ~= "table" then return end
    for _, id in ipairs(ids) do
        local key = string.lower(tostring(id))
        if type(base[key]) == "table" then
            base[key].enabled = false
        end
    end
end

local function applyOwned(result, op, library)
    if type(op) ~= "table" then return result end
    local mode = string.lower(tostring(op.mode or "patch"))
    if mode == "replace" then
        result = clone(op.pool or op.entries or op.patch or {})
        if op.default ~= nil then
            result.default = clone(op.default)
        end
        return result
    end
    if mode == "add" then
        applyAdd(result, op.pool or op.entries or op.add)
    elseif mode == "remove" then
        applyRemove(result, op.remove or op.entries or op.pool)
    elseif mode == "patch" then
        applyPatch(result, op.patch, library)
        applyAdd(result, op.add)
        applyRemove(result, op.remove)
    elseif mode == "scale" then
        applyScale(result, op)
    elseif mode == "disable" then
        applyDisable(result, op)
    else
        applyPatch(result, op.patch, library)
        applyAdd(result, op.add)
        applyRemove(result, op.remove)
    end
    return result
end

function ProfileMerge.apply(base, op, kind, library)
    if type(op) == "table" and string.lower(tostring(op.mode)) == "replace" then
        return applyOwned(nil, op, library)
    end
    return applyOwned(clone(base or {}), op, library)
end

local function foldFactors(pool)
    for _, entry in pairs(pool) do
        local factor = type(entry) == "table" and entry.factor
        if factor then
            if factor == 0 then entry.enabled = false end
            entry.frequency = (entry.frequency or 1) * factor
            entry.factor = nil
        end
    end
    return pool
end


function ProfileMerge.activityPool(library, ops, resolve, pools)
    local first = 1
    for i = #ops, 2, -1 do
        local op = ops[i]
        if type(op) == "table" and string.lower(tostring(op.mode)) == "replace" then
            first = i
            break
        end
    end
    local result = ProfileMerge.apply(library, resolve(ops[first], pools), "activities", library)
    for i = first + 1, #ops do
        result = applyOwned(result, resolve(ops[i], pools), library)
    end
    return foldFactors(result)
end

ProfileMerge.clone = clone
ProfileMerge.deepMerge = deepMerge

return ProfileMerge
