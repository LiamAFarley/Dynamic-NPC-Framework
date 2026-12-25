

local PropAlignment = {}

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local function triple(value)
    if type(value) ~= "table" or not (finite(value[1]) and finite(value[2]) and finite(value[3])) then
        return false
    end
    for key in pairs(value) do
        if key ~= 1 and key ~= 2 and key ~= 3 then return false end
    end
    return true
end

local function fitError(fit)
    if type(fit) ~= "table" then return "must be an object" end
    for field, value in pairs(fit) do
        if field == "translation" or field == "rotation" then
            if not triple(value) then return field .. " must contain three finite numbers" end
        elseif field == "scale" then
            if not finite(value) or value <= 0 then return "scale must be positive and finite" end
        elseif field == "bodyBasis" then
            if not triple(value) then return "bodyBasis must contain three finite numbers" end
        elseif field == "bodyScale" then
            if not triple(value) or value[1] <= 0 or value[2] <= 0 or value[3] <= 0 then
                return "bodyScale must contain three positive numbers"
            end
        elseif field == "autoTransform" then
            if type(value) ~= "boolean" then return "autoTransform must be boolean" end
        elseif field == "carry" then
            if type(value) ~= "table" or not (triple(value.refAnchor) and triple(value.anchor))
                or type(value.quarter) ~= "boolean" or not finite(value.scale) or value.scale <= 0 then
                return "carry needs refAnchor, anchor, quarter and a positive scale"
            end
        else
            return "unknown transform field '" .. tostring(field) .. "'"
        end
    end
end

local function meshKey(path)
    local key = path:gsub("\\", "/"):lower()
    return key:sub(1, 7) == "meshes/" and key or "meshes/" .. key
end

PropAlignment.meshKey = meshKey

function PropAlignment.validate(spec)
    if spec.transform ~= nil then
        local err = fitError(spec.transform)
        if err then return "transform " .. err end
    end
    if spec.meshTransforms ~= nil then
        if type(spec.meshTransforms) ~= "table" or next(spec.meshTransforms) == nil then
            return "meshTransforms must be a non-empty object"
        end
        local seen = {}
        for mesh, fit in pairs(spec.meshTransforms) do
            if type(mesh) ~= "string" or mesh == "" then return "meshTransforms keys must be mesh paths" end
            local key = meshKey(mesh)
            if seen[key] then return "meshTransforms repeats mesh path '" .. mesh .. "'" end
            seen[key] = true
            local err = fitError(fit)
            if err then return "meshTransforms[" .. mesh .. "] " .. err end
        end
    end
    local bf = spec.boundsFit
    if bf ~= nil then
        if type(bf) ~= "table" or type(bf.refs) ~= "table" or #bf.refs == 0 then return "boundsFit needs refs" end
        for i, ref in ipairs(bf.refs) do
            local where = "boundsFit.refs[" .. i .. "]"
            if type(ref.from) ~= "string" then return where .. " needs a from mesh" end
            if not PropAlignment.resolve({ mesh = ref.from, meshTransforms = spec.meshTransforms, transform = spec.transform }) then
                return where .. " from '" .. ref.from .. "' has no fit"
            end
            if ref.rule ~= "rest" and ref.rule ~= "top" and ref.rule ~= "origin" then
                return where .. " rule must be rest, top or origin"
            end
            if ref.rule ~= "origin" and not (triple(ref.centre) and triple(ref.size)) then
                return where .. " needs centre and size (three numbers each)"
            end
            if ref.type ~= nil and type(ref.type) ~= "string" then return where .. " type must be an item type name" end
        end
    end
end

function PropAlignment.resolve(spec)
    local byMesh = spec.meshTransforms
    if byMesh then
        if byMesh[spec.mesh] then return byMesh[spec.mesh] end
        local selected = meshKey(spec.mesh)
        for path, fit in pairs(byMesh) do
            if meshKey(path) == selected then return fit end
        end
    end
    return spec.transform
end

local function rotation(T, r)
    return T.rotateZ(-math.rad(r[3])) * T.rotateY(-math.rad(r[2])) * T.rotateX(-math.rad(r[1]))
end




function PropAlignment.refit(fit, refAnchor, anchor, quarter, scale)
    local out = {}
    for key, value in pairs(fit) do out[key] = value end
    out.carry = { refAnchor = refAnchor, anchor = anchor, quarter = quarter == true, scale = scale or 1 }
    return out
end

function PropAlignment.apply(options, fit)
    if not fit then return end
    local T = require("openmw.util").transform
    local offset, r, scale = fit.translation or {0, 0, 0}, fit.rotation or {0, 0, 0}, fit.scale or 1
    options.autoTransform = fit.autoTransform == true
    options.transform = T.move(offset[1], offset[2], offset[3]) * rotation(T, r) * T.scale(scale, scale, scale)
    local carry = fit.carry
    if carry then
        local p, q, k = carry.refAnchor, carry.anchor, carry.scale
        options.transform = options.transform * T.move(p[1], p[2], p[3])
            * (carry.quarter and rotation(T, { 0, 0, 90 }) or T.scale(1, 1, 1))
            * T.scale(k, k, k) * T.move(-q[1], -q[2], -q[3])
    end
    if fit.bodyScale and fit.bodyBasis then



        local s, basis = fit.bodyScale, rotation(T, fit.bodyBasis)
        options.transform = basis:inverse() * T.scale(1 / s[1], 1 / s[2], 1 / s[3]) * basis * options.transform
    end
end



function PropAlignment.bodyScale(actor)
    local types = require("openmw.types")
    local s = type(actor.scale) == "number" and actor.scale or 1
    if not types.NPC.objectIsInstance(actor) then return { s, s, s } end
    local record = types.NPC.record(actor)
    local race = types.NPC.races.record(record.race)
    local weight = record.isMale and race.weight.male or race.weight.female
    local height = record.isMale and race.height.male or race.height.female
    return { s * weight, s * weight, s * height }
end

return PropAlignment
