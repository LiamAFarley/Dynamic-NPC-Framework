








local nearby = require('openmw.nearby')
local util = require('openmw.util')

local WorkSpotKernel = {}

local STRIDE = 8
local OUTSIDE = 32
local EDGE_GAP = 7
local BISECTIONS = 4
local TOP_IN = 8
local STAND_OFF = 12
local BODY_DEPTH = 16

local SPOT_GAP = 56
local SAME_FLOOR = 48

local OVER = 40
local FOOT = 30
local FLOOR_DROP = 130
local HEIGHT_MIN, HEIGHT_MAX = 25, 110
local MIN_SQUARE = 0.5
local NAV_REACH = 32
local NAV_VERTICAL = 24


local GROUND_OFFSET = 1

WorkSpotKernel.STAND_OFF = STAND_OFF

WorkSpotKernel.MAX_SPOTS = { table = 4, counter = 2 }

local function sameObject(a, b)
    if not (a and b) then return false end
    if a == b then return true end
    return a.id ~= nil and a.id == b.id
end

local function flat(v)
    return util.vector3(v.x, v.y, 0)
end


local function onNavmesh(point, agentBounds)
    if not agentBounds then return false end
    local snapped = nearby.findNearestNavMeshPosition(point, {
        agentBounds = agentBounds,
        searchAreaHalfExtents = util.vector3(NAV_REACH, NAV_REACH, NAV_VERTICAL),
    })
    if not snapped then return false end
    local dx, dy = snapped.x - point.x, snapped.y - point.y
    return dx * dx + dy * dy <= NAV_REACH * NAV_REACH and math.abs(snapped.z - point.z) <= NAV_VERTICAL
end






function WorkSpotKernel.solve(obj, opts)
    opts = opts or {}
    local box = obj:getBoundingBox()
    local c, h = box.center, box.halfSize
    local zHi, zLo = c.z + h.z + OVER, c.z - h.z + FOOT
    local rayOpts = { collisionType = nearby.COLLISION_TYPE.World }
    local rejects = {}
    local spots = {}

    local function down(p)
        return nearby.castRay(util.vector3(p.x, p.y, zHi), util.vector3(p.x, p.y, zLo), rayOpts)
    end
    local function onSurface(p)
        local hit = down(p)
        return hit.hit and sameObject(hit.hitObject, obj), hit
    end
    local function edgeOn(origin, dir, lo, hi)
        if not onSurface(origin + dir * hi) then return nil end
        for _ = 1, BISECTIONS do
            local mid = (lo + hi) * 0.5
            if onSurface(origin + dir * mid) then hi = mid else lo = mid end
        end
        return origin + dir * hi
    end

    local function solveLine(origin, dir, reach)
        local near, far, first = 0, nil, nil
        for s = 0, reach, STRIDE do
            local hit = down(origin + dir * s)
            if hit.hit and hit.hitObject then
                first, far = hit.hitObject, s
                break
            end
            near = s
        end
        if not first then return nil, "nothing_met" end

        if not sameObject(first, obj) then return nil, "approach_closed" end
        if far == 0 then return nil, "no_standing_room" end
        local edge = edgeOn(origin, dir, near, far)
        if not edge then return nil, "no_edge" end
        local side = util.vector3(-dir.y, dir.x, 0) * EDGE_GAP
        local lo, hi = math.max(0, near - STRIDE), far + STRIDE
        local a, b = edgeOn(origin + side, dir, lo, hi), edgeOn(origin - side, dir, lo, hi)
        if not (a and b) then return nil, "corner" end
        local along = flat(a - b)
        if along:length() < 0.5 then return nil, "corner" end
        along = along:normalize()
        local face = util.vector3(-along.y, along.x, 0)
        if face:dot(dir) < 0 then face = face * -1 end
        if face:dot(dir) < MIN_SQUARE then return nil, "oblique" end
        local onTop, top = onSurface(edge + face * TOP_IN)
        if not top.hit then return nil, "no_top" end
        if not onTop then return nil, "cluttered_top" end
        local stand = edge - face * STAND_OFF
        if down(stand).hit or down(stand - face * BODY_DEPTH).hit then return nil, "approach_closed" end
        local floor = nearby.castRay(util.vector3(stand.x, stand.y, zLo),
            util.vector3(stand.x, stand.y, top.hitPos.z - FLOOR_DROP), rayOpts)
        if not (floor.hit and floor.hitPos) then return nil, "no_floor" end
        if sameObject(floor.hitObject, obj) then return nil, "stands_on_surface" end
        local feet = floor.hitPos.z + GROUND_OFFSET
        local height = top.hitPos.z - feet
        if height < HEIGHT_MIN or height > HEIGHT_MAX then return nil, "height_out_of_range" end
        if not onNavmesh(util.vector3(stand.x, stand.y, feet), opts.agentBounds) then
            return nil, "no_navmesh"
        end
        return {
            x = edge.x, y = edge.y, yaw = math.atan2(face.x, face.y),
            top = top.hitPos.z, floor = feet,
        }
    end

    local function tooClose(spot)
        local sx, sy = spot.x - math.sin(spot.yaw) * STAND_OFF, spot.y - math.cos(spot.yaw) * STAND_OFF
        for _, list in ipairs({ spots, opts.taken or {} }) do
            for _, other in ipairs(list) do
                local ox = other.x - math.sin(other.yaw) * STAND_OFF
                local oy = other.y - math.cos(other.yaw) * STAND_OFF
                if (sx - ox) ^ 2 + (sy - oy) ^ 2 < SPOT_GAP * SPOT_GAP
                    and math.abs(other.floor - spot.floor) < SAME_FLOOR then
                    return true
                end
            end
        end
        return false
    end

    local sides = {
        { dir = util.vector3(1, 0, 0), depth = h.x, span = h.y },
        { dir = util.vector3(-1, 0, 0), depth = h.x, span = h.y },
        { dir = util.vector3(0, 1, 0), depth = h.y, span = h.x },
        { dir = util.vector3(0, -1, 0), depth = h.y, span = h.x },
    }
    table.sort(sides, function(a, b) return a.span > b.span end)
    local maxSpots = opts.maxSpots or #sides
    for _, side in ipairs(sides) do
        if #spots >= maxSpots then break end
        local origin = util.vector3(c.x, c.y, 0) - side.dir * (side.depth + OUTSIDE)
        local spot, why = solveLine(origin, side.dir, OUTSIDE + side.depth)
        if spot and tooClose(spot) then spot, why = nil, "too_close" end
        if spot then
            spots[#spots + 1] = spot
        else
            rejects[why] = (rejects[why] or 0) + 1
        end
    end
    return spots, rejects
end

return WorkSpotKernel
