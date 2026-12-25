





local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")

local LeanShape = {}

LeanShape.STAND_OFF = 18
LeanShape.APPROACH = 48
LeanShape.MIN_HEIGHT = 52
LeanShape.MAX_HEIGHT = 82

LeanShape.DISPLACED = 24

function LeanShape.atFeet(position, feet)
    local dx, dy = position.x - feet.x, position.y - feet.y
    return dx * dx + dy * dy <= LeanShape.DISPLACED^2 and math.abs(position.z - feet.z) <= LeanShape.DISPLACED
end

function LeanShape.slotKey(cellKey, objectId, spotIndex)
    return tostring(cellKey) .. "|" .. tostring(objectId) .. "|" .. tostring(spotIndex)
end

local function matchesAny(recordId, list)
    if type(list) ~= "table" then return false end
    for _, needle in ipairs(list) do
        if recordId:find(string.lower(tostring(needle)), 1, true) then return true end
    end
    return false
end


function LeanShape.objectMatches(recordId, specs)
    local id = string.lower(tostring(recordId or ""))
    for _, spec in ipairs(specs or {}) do
        if spec.match and not matchesAny(id, spec.match) then return false end
        if spec.exclude and matchesAny(id, spec.exclude) then return false end
    end
    return true
end

local function inRange(height)
    return height and height % 2 == 0 and height >= LeanShape.MIN_HEIGHT and height <= LeanShape.MAX_HEIGHT
end


function LeanShape.heightSet(specs)
    local tolerance, counts = math.huge, {}
    for i, spec in ipairs(specs) do
        tolerance = math.min(tolerance, SurfaceFit.option(spec, "fitTolerance"))
        for _, v in ipairs(spec.variants or {}) do
            local h = tonumber(v.fit)
            if inRange(h) and (counts[h] or 0) == i - 1 then counts[h] = i end
        end
    end
    local heights = { tolerance = tolerance }
    for h = LeanShape.MIN_HEIGHT, LeanShape.MAX_HEIGHT, 2 do
        if counts[h] == #specs then heights[#heights + 1] = h end
    end
    return heights
end

function LeanShape.accepts(raw, heights)
    for _, h in ipairs(heights) do
        if math.abs(h - raw) <= heights.tolerance then return true end
    end
    return false
end



function LeanShape.height(raw, specs, heights)
    if not specs or #specs == 0 then
        local nearest = 2 * math.floor(raw / 2 + 0.5)
        return inRange(nearest) and nearest or nil
    end
    if heights then

        local best, distance = nil, math.huge
        for _, h in ipairs(heights) do
            local delta = math.abs(h - raw)
            if delta >= distance then break end
            best, distance = h, delta
        end
        if distance <= heights.tolerance then return best end
        return nil
    end
    local best, distance = nil, math.huge
    for _, variant in ipairs(specs[1].variants or {}) do
        local height = tonumber(variant.fit)
        local delta = height and math.abs(height - raw)
        if delta and (delta < distance or (delta == distance and height < best))
            and LeanShape.heightFits(height, specs, raw) then
            best, distance = height, delta
        end
    end
    return best
end


function LeanShape.heightFits(height, specs, raw)
    if not inRange(height) then return false end
    for _, spec in ipairs(specs or {}) do
        if raw and math.abs(height - raw) > SurfaceFit.option(spec, "fitTolerance") then return false end
        local found = false
        for _, variant in ipairs(spec.variants or {}) do
            if tonumber(variant.fit) == height then found = true end
        end
        if not found then return false end
    end
    return true
end

local function piece(text)
    return #text .. ":" .. text
end


local function listKey(list)
    if not list then return "-" end
    if type(list) ~= "table" then return "!" end
    local needles = {}
    for _, needle in ipairs(list) do needles[#needles + 1] = string.lower(tostring(needle)) end
    table.sort(needles)
    for i, needle in ipairs(needles) do needles[i] = piece(needle) end
    return "[" .. table.concat(needles)
end



function LeanShape.fitKey(specs)
    local keys, seen = {}, {}
    for _, spec in ipairs(specs or {}) do
        local fits = {}
        for _, variant in ipairs(spec.variants or {}) do fits[#fits + 1] = tonumber(variant.fit) end
        table.sort(fits)
        local parts = { piece(listKey(spec.match)), piece(listKey(spec.exclude)),
            string.format("%.17g", SurfaceFit.option(spec, "fitTolerance")) }
        for _, fit in ipairs(fits) do parts[#parts + 1] = string.format("%.17g", fit) end
        local key = table.concat(parts, ",")
        if not seen[key] then
            keys[#keys + 1] = key
            seen[key] = true
        end
    end
    table.sort(keys)
    for i, key in ipairs(keys) do keys[i] = piece(key) end
    return table.concat(keys)
end


function LeanShape.variantAt(spec, height)
    for _, variant in ipairs(spec and spec.variants or {}) do
        if tonumber(variant.fit) == height then return variant end
    end
    return nil
end



function LeanShape.place(spot, sxy)
    local fx, fy = math.sin(spot.yaw), math.cos(spot.yaw)
    local standOff = LeanShape.STAND_OFF * (sxy or 1)
    local back = (LeanShape.STAND_OFF + LeanShape.APPROACH) * (sxy or 1)
    return {
        feet = { x = spot.x - fx * standOff, y = spot.y - fy * standOff, z = spot.floor },
        approach = { x = spot.x - fx * back, y = spot.y - fy * back, z = spot.floor },
    }
end

return LeanShape
