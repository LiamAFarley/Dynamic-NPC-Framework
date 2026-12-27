



local types = require('openmw.types')

local SurfaceFit = {}

SurfaceFit.DEFAULTS = {
    lookZ = 40,
    lookLen = 120,
    topIn = 8,
    topMin = 30,
    topMax = 110,
    reach = 32,
    fitTolerance = 2.0,
    stepTolerance = 2.6,
    nearer = 8.0,
    overMin = 1.0,
    overMax = 5.0,
    ahead = 22,
    edge = 3.9,
    edgeTolerance = 3.5,
    reachBeyond = 10,


    seatLift = 3,
    seatForward = 6,
}

local DEFAULTS = SurfaceFit.DEFAULTS
local HEIGHT_EPSILON = 0.0001

local function opt(spec, key)
    local v = spec[key]
    if v == nil then return DEFAULTS[key] end
    return tonumber(v) or DEFAULTS[key]
end

SurfaceFit.option = opt

function SurfaceFit.bodyScale(actor)
    local rec = types.NPC.record(actor)
    local race = rec and rec.race and types.NPC.races.record(rec.race)
    local w, h = 1, 1
    if race and race.weight and race.height then
        w = (rec.isMale and race.weight.male or race.weight.female) or 1
        h = (rec.isMale and race.height.male or race.height.female) or 1
    end
    local k = actor.scale or 1
    return w * k, h * k
end







function SurfaceFit.reachOf(seat, sxy)
    local near, far = tonumber(seat.tableReachNear), tonumber(seat.tableReachFar)
    if not (near and far) then return nil end
    return { near = near / sxy, far = far / sxy }
end



local PATCH_NEAR, PATCH_FAR = 6, 18

local function patchCovered(edge, near, far)
    if not (near and far) then return false end
    edge = edge or near
    return near <= edge + PATCH_NEAR and far >= edge + PATCH_FAR
end


function SurfaceFit.workTop(seat)
    local covered = patchCovered(tonumber(seat.tableEdge), tonumber(seat.tableReachNear), tonumber(seat.tableReachFar))
    return covered and tonumber(seat.tableTop) or nil
end

function SurfaceFit.seated(actor, seat)
    local top = type(seat) == "table" and tonumber(seat.tableTop) or nil
    if not top then return nil, "no_table" end
    local sxy, sz = SurfaceFit.bodyScale(actor)
    local edge = tonumber(seat.tableEdge)
    local z = type(seat.finalPos) == "table" and tonumber(seat.finalPos.z) or actor.position.z
    return { fit = (top - z) / sz, step = 0, edge = edge and edge / sxy or nil,
        reach = SurfaceFit.reachOf(seat, sxy) }
end


function SurfaceFit.claimed(actor, seat)
    if not SurfaceFit.claimedInputs(seat) then return nil end
    return SurfaceFit.claimedScaled(seat, SurfaceFit.bodyScale(actor))
end


function SurfaceFit.claimedInputs(seat)
    local z = type(seat) == "table" and type(seat.finalPos) == "table" and tonumber(seat.finalPos.z) or nil
    local top = type(seat) == "table" and tonumber(seat.tableTop) or nil
    return z ~= nil and top ~= nil
end


function SurfaceFit.claimedScaled(seat, sxy, sz)
    if not SurfaceFit.claimedInputs(seat) then return nil end
    local z, top = tonumber(seat.finalPos.z), tonumber(seat.tableTop)
    local edge = tonumber(seat.tableEdge)
    return { fit = (top - z) / sz, step = 0, edge = edge and edge / sxy or nil, reach = SurfaceFit.reachOf(seat, sxy) }
end








local function farthestEdge(variants, spec)
    local far = nil
    for _, v in ipairs(variants) do
        local ve = tonumber(v.edge) or (spec and opt(spec, "edge"))
        if ve and (far == nil or ve > far) then far = ve end
    end
    return far
end


function SurfaceFit.seatOffsetLimits(spec)
    if not (spec and spec.probe == "top" and spec.mode == "atOrAbove") then return 0, 0 end
    return math.max(0, opt(spec, "seatLift")), math.max(0, opt(spec, "seatForward"))
end




local PLACE_FOOTPRINT = 2.5

local function placementFits(place, measured, edge, forward)
    if type(place) ~= "table" then return true end
    local reach = measured.reach
    if not reach then return false end
    local ahead = math.max(tonumber(place.minAhead) or 0, (edge or 0) + (tonumber(place.ahead) or 0)) + forward
    local footprint = tonumber(place.footprint) or PLACE_FOOTPRINT
    return ahead - footprint >= reach.near and ahead + footprint <= reach.far
end

local function pickAtOrAbove(variants, measured, spec, firstFit)
    local fitTol = opt(spec, "fitTolerance")
    local liftMax, forwardMax = SurfaceFit.seatOffsetLimits(spec)
    local edge = measured.edge
    local far = edge and ((firstFit and spec.farthestEdge) or farthestEdge(variants))
    local beyond = opt(spec, "reachBeyond")
    if far and edge - forwardMax > far + beyond then return nil end
    local byEdge = {}
    for _, v in ipairs(variants) do
        local fit, ve = tonumber(v.fit), tonumber(v.edge)
        local forward
        if edge == nil then
            forward = ve == nil and 0 or nil
        elseif ve ~= nil then
            forward = math.max(0, edge - ve - (ve == far and beyond or 0))
            if forward > forwardMax + HEIGHT_EPSILON then forward = nil end
        end
        if fit and forward and not placementFits(spec.placement, measured, ve, forward) then forward = nil end
        if fit and forward then

            local top = v.lean and measured.tableFit or measured.fit
            local lift = math.min(liftMax, math.max(0, top - fit))
            local float = fit - (top - lift)
            if float >= -HEIGHT_EPSILON and float <= fitTol then
                if firstFit then return v end
                ve = ve or 0
                local at = byEdge[ve]
                if not at or float < at.float - HEIGHT_EPSILON
                    or (math.abs(float - at.float) <= HEIGHT_EPSILON and lift < at.lift) then
                    byEdge[ve] = { variant = v, forward = forward, float = float, lift = lift }
                end
            end
        end
    end
    local best, bestEdge
    for ve, at in pairs(byEdge) do
        local leaned, bestLeaned = at.variant.lean == true, best and best.variant.lean == true
        if not best or (leaned ~= bestLeaned and bestLeaned)
            or (leaned == bestLeaned and (at.forward < best.forward or (at.forward == best.forward and ve < bestEdge))) then
            best, bestEdge = at, ve
        end
    end
    if not best then return nil end
    return best.variant, { lift = best.lift, forward = best.forward }
end







local function pick(variants, measured, spec, firstFit)
    spec = spec or {}
    local best, score = nil, math.huge
    local reach = measured.reach
    if spec.probe == "top" and not patchCovered(measured.edge, reach and reach.near, reach and reach.far) then
        return nil
    end
    if spec.mode == "atOrAbove" then return pickAtOrAbove(variants, measured, spec, firstFit) end
    if spec.mode == "above" then
        local lo, hi = measured.fit + opt(spec, "overMin"), measured.fit + opt(spec, "overMax")
        for _, v in ipairs(variants) do
            local fit = tonumber(v.fit)
            if fit and fit >= lo and fit <= hi and fit < score then best, score = v, fit end
        end
        return best
    end
    local fitTol, stepTol, nearer = opt(spec, "fitTolerance"), opt(spec, "stepTolerance"), opt(spec, "nearer")


    local edge = measured.edge and math.max(measured.edge, opt(spec, "edge")) or nil
    local far = edge and ((firstFit and spec.farthestEdge) or farthestEdge(variants, spec))
    if far and edge > far + opt(spec, "reachBeyond") then return nil end
    if far and edge > far then edge = far end
    local edgeTol = opt(spec, "edgeTolerance")
    for _, v in ipairs(variants) do
        local fit = tonumber(v.fit)
        local vs = tonumber(v.step) or 0
        local ve = tonumber(v.edge) or opt(spec, "edge")
        local eg = edge and math.abs(ve - edge) or (v.edge == nil and 0 or math.huge)
        if fit and math.abs(fit - measured.fit) <= fitTol and eg <= edgeTol then
            local sg = math.abs(vs - measured.step)
            if sg <= stepTol or (vs == 0 and measured.step < 0 and measured.step >= -nearer) then
                if firstFit then return v end
                local s = math.abs(fit - measured.fit) + sg + eg
                if s < score then best, score = v, s end
            end
        end
    end
    return best
end

function SurfaceFit.pick(variants, measured, spec)
    return pick(variants, measured, spec, false)
end



function SurfaceFit.tableClip(surface, spec)
    if not (surface and surface.stoolId and spec.probe == "top")
        or spec.sameAs or spec.spineOffsets or spec.approach then return nil end
    local variant, offset = SurfaceFit.pick(spec.variants, surface, spec)
    if not variant then return nil end
    return variant.animation, {
        stoolId = surface.stoolId, slotIndex = surface.slotIndex,
        fit = surface.fit, edge = surface.edge, reach = surface.reach,
        seatOffset = offset, lean = variant.lean,
    }
end


function SurfaceFit.pickHeight(variants, fit, spec)
    local best, score = nil, math.huge
    for _, v in ipairs(variants) do
        local d = tonumber(v.fit) and math.abs(v.fit - fit)
        if d and d <= opt(spec, "fitTolerance") and d < score then best, score = v, d end
    end
    return best
end




function SurfaceFit.pickApproach(variants, measured, spec, sxy)
    local max = tonumber(spec.approach)
    if not max then return nil end
    local best = SurfaceFit.pickHeight(variants, measured.fit, spec)
    if not best then return nil end
    local shift = (measured.step - (tonumber(best.step) or 0)) * sxy
    if math.abs(shift) > max then return nil end
    return best, shift
end


function SurfaceFit.variantFor(actor, spec, measured, sxy)
    local variant, seatOffset = SurfaceFit.pick(spec.variants or {}, measured, spec)
    measured.seatOffset = seatOffset
    if not variant then
        local shift
        variant, shift = SurfaceFit.pickApproach(spec.variants or {}, measured, spec,
            sxy or (SurfaceFit.bodyScale(actor)))
        measured.shift = shift
    end
    if not variant then
        return nil, string.format("no_variant(fit=%.1f step=%.1f)", measured.fit, measured.step)
    end
    return variant
end




function SurfaceFit.fitsEveryEntry(variants, measured, spec, offsets)
    if not measured then return false end
    local function fits(offset)
        return SurfaceFit.pick(variants, { fit = measured.fit - offset, tableFit = measured.fit, step = measured.step,
            edge = measured.edge, reach = measured.reach }, spec) ~= nil
    end
    if not fits(0) then return false end
    for _, offset in pairs(offsets or {}) do
        if not fits(tonumber(offset) or 0) then return false end
    end
    return true
end



function SurfaceFit.chainsFit(actor, chains, measured, probe, sxy)
    if not measured then return false end
    for _, chain in ipairs(chains) do
        local ok = false
        for _, spec in ipairs(chain) do
            if probe == nil or spec.probe == probe then

                local variants = spec.variants or {}
                if pick(variants, measured, spec, true) or (spec.approach ~= nil
                    and SurfaceFit.pickApproach(variants, measured, spec, sxy or SurfaceFit.bodyScale(actor))) then
                    ok = true
                    break
                end
            end
        end
        if not ok then return false end
    end
    return true
end

return SurfaceFit
