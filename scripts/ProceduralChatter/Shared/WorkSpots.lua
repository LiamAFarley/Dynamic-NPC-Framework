






local storage = require('openmw.storage')

local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local WorkSpots = {}


local LATERAL = 14
local SAME_FLOOR = 24
local OCCUPIED = 22
local OCCUPIED_HEIGHT = 48

local section = storage.globalSection("PC_SpatialBakeCache")

local leanClaims = storage.globalSection("PC_LeanClaims")
local held = { cellKey = nil, version = nil, epoch = nil, objects = nil }

local function matchesAny(recordId, list)
    if type(list) ~= "table" then return false end
    for _, needle in ipairs(list) do
        if recordId:find(string.lower(tostring(needle)), 1, true) then return true end
    end
    return false
end



function WorkSpots.objectsWithRevision(cell)
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "invalid_cell_key" end
    local version = section:get("v")
    local meta = section:getCopy("meta")
    local epoch = type(meta) == "table" and meta.activeEpoch or nil
    if held.cellKey == cellKey and held.version == version and held.epoch == epoch then
        return held.objects, held.status, epoch, version
    end
    local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
    local row, status = FurnitureBakeCodec.readWorkSpotsRow(section, cellKey, meta)
    held = {
        cellKey = cellKey, version = version, epoch = epoch,
        objects = row and row.canonical.objects or nil, status = status,
    }
    if WorkCounters.on then WorkCounters.add("work.decode", held.objects and #held.objects or 0) end
    return held.objects, status, epoch, version
end


function WorkSpots.objects(cell)
    local objects, status = WorkSpots.objectsWithRevision(cell)
    return objects, status
end


function WorkSpots.resetRuntimeState()
    held = { cellKey = nil, version = nil, epoch = nil, objects = nil }
end

local function occupied(x, y, z, others, selfId)
    for _, other in ipairs(others or {}) do
        if other.id ~= selfId then
            local p = other.position
            local dx, dy = p.x - x, p.y - y
            if dx * dx + dy * dy < OCCUPIED * OCCUPIED and math.abs(p.z - z) < OCCUPIED_HEIGHT then
                return true
            end
        end
    end
    return false
end






function WorkSpots.find(objects, position, selfId, sxy, sz, spec, others, cellKey)
    if type(objects) ~= "table" then return nil, "not_baked" end
    if WorkCounters.on then WorkCounters.add("work.find", #objects) end
    local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
    local LeanShape = require("scripts.ProceduralChatter.Shared.LeanShape")
    local variants = spec.variants or {}
    local reach = SurfaceFit.option(spec, "reach") * sxy
    local approach = tonumber(spec.approach)
    local best, bestVariant, bestCost = nil, nil, math.huge
    local reason = "no_spot_in_reach"
    local range = (approach or 0) + SurfaceFit.option(spec, "lookLen") * sxy
    for _, object in ipairs(objects) do
        local recordId = string.lower(tostring(object.recordId or ""))
        if (not spec.match or matchesAny(recordId, spec.match))
            and not (spec.exclude and matchesAny(recordId, spec.exclude)) then
            for index, spot in ipairs(object.spots) do
                local dx, dy = spot.x - position.x, spot.y - position.y
                local leaner = cellKey and leanClaims:get(LeanShape.slotKey(cellKey, object.objectId, index))
                if (leaner == nil or tostring(leaner) == tostring(selfId))
                    and math.abs(dx) <= range and math.abs(dy) <= range
                    and math.abs(spot.floor - position.z) <= SAME_FLOOR then
                    local fx, fy = math.sin(spot.yaw), math.cos(spot.yaw)
                    local along, lateral = dx * fx + dy * fy, dx * fy - dy * fx
                    local measured = {
                        fit = (spot.top - spot.floor) / sz,
                        step = (along - reach) / sxy,
                        yaw = spot.yaw,
                        objectId = object.objectId,
                        recordId = object.recordId,
                        source = "baked",
                    }
                    local tx, ty, cost = position.x, position.y, nil
                    local variant = nil
                    if along > 0 and math.abs(lateral) <= LATERAL then
                        variant = SurfaceFit.pick(variants, measured, spec)
                        cost = variant and math.abs(lateral) * 0.01 or nil
                    end
                    if not variant and approach then
                        variant = spec.mode == "above" and SurfaceFit.pick(variants, measured, spec)
                            or SurfaceFit.pickHeight(variants, measured.fit, spec)
                        if variant then
                            local standOff = reach + (tonumber(variant.step) or 0) * sxy
                            tx, ty = spot.x - fx * standOff, spot.y - fy * standOff
                            local move = math.sqrt((tx - position.x) ^ 2 + (ty - position.y) ^ 2)
                            if move <= approach then
                                cost = move
                                measured.to, measured.shift = { x = tx, y = ty }, move
                            else
                                variant = nil
                            end
                        end
                    end
                    if not variant then
                        if reason == "no_spot_in_reach" then
                            reason = string.format("no_variant(fit=%.1f step=%.1f)", measured.fit, measured.step)
                        end
                    elseif occupied(tx, ty, spot.floor, others, selfId) then
                        reason = "occupied"
                    elseif cost < bestCost then
                        best, bestVariant, bestCost = measured, variant, cost
                    end
                end
            end
        end
    end
    if not best then return nil, reason end
    return best, bestVariant
end



function WorkSpots.measure(actor, spec, others, objects)
    local status = "hit"
    if not objects then objects, status = WorkSpots.objects(actor.cell) end
    if not objects then return nil, "not_baked:" .. tostring(status) end
    local sxy, sz = require("scripts.ProceduralChatter.Shared.SurfaceFit").bodyScale(actor)
    return WorkSpots.find(objects, actor.position, actor.id, sxy, sz, spec, others,
        SpatialIdentity.normalizeCellKey(actor.cell))
end




function WorkSpots.chainsFit(actor, chains, others, known, objects)
    known = known or {}
    local lastMeasured, lastReason = nil, nil
    for _, chain in ipairs(chains) do
        local ok = false
        for _, spec in ipairs(chain) do
            local key = spec.signature or spec
            local fits = known[key]
            if fits == nil then

                if spec.probe == "top" then
                    fits, lastReason = false, "seated_spec"
                else
                    lastMeasured, lastReason = WorkSpots.measure(actor, spec, others, objects)
                    fits = lastMeasured ~= nil
                end
                known[key] = fits
            end
            if fits then
                ok = true
                break
            end
        end
        if not ok then return false, nil, lastReason end
    end
    return true, lastMeasured
end

return WorkSpots
