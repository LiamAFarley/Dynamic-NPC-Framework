







local nearby = require('openmw.nearby')
local util = require('openmw.util')

local SurfaceProbe = {}

local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
local WorkSpots = require("scripts.ProceduralChatter.Shared.WorkSpots")
local DEFAULTS = SurfaceFit.DEFAULTS

SurfaceProbe.bodyScale = SurfaceFit.bodyScale

local function lowerId(obj)
    return string.lower(tostring(obj and obj.recordId or ""))
end

local function matchesAny(obj, list)
    if type(list) ~= "table" then return false end
    local id = lowerId(obj)
    for _, needle in ipairs(list) do
        if id:find(string.lower(tostring(needle)), 1, true) then return true end
    end
    return false
end

local function sameObject(a, b)
    if not (a and b) then return false end
    if a == b then return true end
    return a.id ~= nil and a.id == b.id
end

local function opt(spec, key)
    local v = spec[key]
    if v == nil then return DEFAULTS[key] end
    return tonumber(v) or DEFAULTS[key]
end

local SEARCH_DEGREES = { 0, 20, -20, 45, -45, 90, -90, 135, -135, 180 }
local EDGE_GAP = 7

local function flat(v)
    return util.vector3(v.x, v.y, 0)
end

local function probeDirection(actor, spec, dir, sxy, sz, rayOpts)
    local pos = actor.position
    local from = pos + util.vector3(0, 0, opt(spec, "lookZ") * sz)
    local len = opt(spec, "lookLen") * sxy
    local ahead = nearby.castRay(from, from + dir * len, rayOpts)
    if not (ahead.hit and ahead.hitPos and ahead.hitObject) then return nil, "nothing_ahead" end
    local surface = ahead.hitObject
    if spec.match and not matchesAny(surface, spec.match) then return nil, "not_a_surface:" .. lowerId(surface) end
    if spec.exclude and matchesAny(surface, spec.exclude) then return nil, "excluded:" .. lowerId(surface) end

    local face = dir
    local side = util.vector3(-dir.y, dir.x, 0) * (EDGE_GAP * sxy)
    local a = nearby.castRay(from + side, from + side + dir * len, rayOpts)
    local b = nearby.castRay(from - side, from - side + dir * len, rayOpts)
    if a.hit and b.hit and a.hitPos and b.hitPos and sameObject(a.hitObject, surface) and sameObject(b.hitObject, surface) then
        local along = flat(a.hitPos - b.hitPos)
        if along:length() > 0.5 then
            along = along:normalize()
            local n = util.vector3(-along.y, along.x, 0)
            if n:dot(dir) < 0 then n = n * -1 end
            face = n
        end
    end
    local q = ahead.hitPos + face * (opt(spec, "topIn") * sxy)
    local top = nearby.castRay(util.vector3(q.x, q.y, pos.z + opt(spec, "topMax") * sz),
        util.vector3(q.x, q.y, pos.z + opt(spec, "topMin") * sz), rayOpts)
    if not (top.hit and top.hitPos) then return nil, "no_top" end
    if not sameObject(top.hitObject, surface) then return nil, "cluttered_top" end
    local edge = flat(ahead.hitPos - pos):dot(face)
    return {
        fit = (top.hitPos.z - pos.z) / sz,
        step = (edge - opt(spec, "reach") * sxy) / sxy,
        recordId = surface.recordId,
        source = "ray",
        yaw = math.atan2(face.x, face.y),
    }
end






function SurfaceProbe.front(actor, spec)
    spec = spec or {}
    local sxy, sz = SurfaceProbe.bodyScale(actor)
    local yaw = actor.rotation:getYaw()

    local rayOpts = { ignore = actor, collisionType = nearby.COLLISION_TYPE.World }
    local firstReason = nil
    for _, deg in ipairs(spec.searchDegrees or SEARCH_DEGREES) do
        local r = yaw + math.rad(deg)
        local measured, why = probeDirection(actor, spec, util.vector3(math.sin(r), math.cos(r), 0), sxy, sz, rayOpts)
        if measured then return measured end
        firstReason = firstReason or why
    end
    return nil, firstReason
end


function SurfaceProbe.authoredFit(definitionId, actionId)
    local fits = require("scripts.ProceduralChatter.Shared.SessionDataCache").getReadonly("sequenceFits")
    local spec
    if fits then
        local steps = fits[definitionId]
        spec = steps and steps[actionId]
    else
        local def = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")[definitionId]
        local step = def and def.stepById[actionId]
        spec = step and step.fitVariants
    end
    if not spec then return nil end

    local fit = {}
    for key, value in pairs(spec) do
        if key == "match" or key == "exclude" or key == "placement" then
            local fields = {}
            for k, v in pairs(value) do fields[k] = v end
            fit[key] = fields
        else
            fit[key] = value
        end
    end
    return fit
end

SurfaceProbe.pick = SurfaceFit.pick
SurfaceProbe.pickApproach = SurfaceFit.pickApproach
SurfaceProbe.variantFor = SurfaceFit.variantFor





function SurfaceProbe.chooseVariant(actor, spec, seat)
    if spec.probe == "edge" then
        local measured, variant = WorkSpots.measure(actor, spec, nearby.actors)
        if not measured then return nil, variant end
        return variant, nil, measured
    end
    local measured, why
    if spec.probe == "top" then
        measured, why = SurfaceFit.seated(actor, seat)
        if measured and spec.spineOffsets then


            local offset = require("scripts.ProceduralChatter.Local.SeatEntryPlan").spineOffset(actor, seat,
                spec.spineOffsets)
            if not offset then return nil, "overlay_set_missing:" .. tostring(spec.spineOffsets) end
            measured.tableFit = measured.fit
            measured.fit = measured.fit - offset
        end
    else
        measured, why = SurfaceProbe.front(actor, spec)
    end
    if not measured then return nil, why end
    local variant, reason = SurfaceProbe.variantFor(actor, spec, measured)
    if not variant then return nil, reason end
    return variant, nil, measured
end


function SurfaceProbe.chooseAnimation(actor, spec, seat)
    local variant, why, measured = SurfaceProbe.chooseVariant(actor, spec, seat)
    if not variant then return nil, why end
    return variant.animation, nil, measured
end

return SurfaceProbe
