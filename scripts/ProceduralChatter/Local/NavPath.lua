



local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')

local NavPath = {}



function NavPath.options(actor)
    local options = {}
    local bounds = types.Actor.getPathfindingAgentBounds(actor)
    if bounds then options.agentBounds = bounds end
    return options
end


function NavPath.nearest(actor, point, half)
    local options = NavPath.options(actor)
    options.searchAreaHalfExtents = half
    return nearby.findNearestNavMeshPosition(point, options)
end

local function routeLength(from, dest, options)
    local status, path = nearby.findPath(from, dest, options)
    if status ~= nearby.FIND_PATH_STATUS.Success or not path or #path < 2 then return nil end
    local total = 0
    for i = 1, #path - 1 do total = total + (path[i + 1] - path[i]):length() end
    return total > 0 and total or nil
end


function NavPath.length(actor, dest, from)
    return routeLength(from or actor.position, dest, NavPath.options(actor))
end


function NavPath.dryLength(actor, dest)
    local options = NavPath.options(actor)
    options.includeFlags = nearby.NAVIGATOR_FLAGS.Walk + nearby.NAVIGATOR_FLAGS.OpenDoor
    return routeLength(actor.position, dest, options)
end



function NavPath.halfway(walker, to, reach)
    local statuses = nearby.FIND_PATH_STATUS
    local options = NavPath.options(walker)
    options.destinationTolerance = reach / 2
    local status, path = nearby.findPath(walker.position, to, options)
    if status == statuses.FindPathOverPolygonsFailed then return false end
    if (status ~= statuses.Success and status ~= statuses.PartialPath) or #path < 2 then return nil end
    if (path[#path] - to):length() > reach then return false end
    local total = 0
    for i = 1, #path - 1 do total = total + (path[i + 1] - path[i]):length() end
    local left = total / 2
    for i = 1, #path - 1 do
        local leg = path[i + 1] - path[i]
        local long = leg:length()
        if long > 0 and long >= left then return total, path[i] + leg * (left / long) end
        left = left - long
    end
    return total, path[#path]
end


local ROUTE_SLACK = 1.5
local SLOWEST_PACE = 40


function NavPath.allowedSeconds(actor, distance)
    return ROUTE_SLACK * distance / math.max(types.Actor.getWalkSpeed(actor), SLOWEST_PACE)
end



function NavPath.routeLimit(actor, to, from, elapsed)
    local distance = NavPath.length(actor, to, from)
    local allowed = distance and NavPath.allowedSeconds(actor, distance)
    return allowed and allowed > elapsed and allowed or nil
end

local CLOSE_RINGS = { 24, 40, 56, 72, 96, 128 }

local CLOSE_SLACK = 24
local CLOSE_ROUTES = 8



function NavPath.closeTo(actor, point)
    local half = util.vector3(24, 24, 160)
    local spots, seen = {}, {}
    for _, radius in ipairs(CLOSE_RINGS) do
        for i = 0, 15 do
            local angle = (i / 16) * math.pi * 2
            local at = NavPath.nearest(actor, util.vector3(point.x + math.cos(angle) * radius,
                point.y + math.sin(angle) * radius, point.z), half)

            if at and at.z <= point.z + 32 then
                local key = math.floor(at.x / 8) .. ':' .. math.floor(at.y / 8)
                if not seen[key] then
                    seen[key] = true
                    local dx, dy = at.x - point.x, at.y - point.y
                    spots[#spots + 1] = { at = at, off = math.sqrt(dx * dx + dy * dy) }
                end
            end
        end
    end
    table.sort(spots, function(a, b) return a.off < b.off end)
    local best, bestLength, limit
    local tried = 0
    for _, spot in ipairs(spots) do
        if limit and (spot.off > limit or tried >= CLOSE_ROUTES) then break end
        local length = NavPath.length(actor, spot.at)
        if limit then tried = tried + 1 end
        if length then
            limit = limit or spot.off + CLOSE_SLACK
            if not bestLength or length < bestLength then best, bestLength = spot.at, length end
        end
    end
    return best
end

local AROUND_STEP = 25

local AROUND_BELOW, AROUND_ABOVE = 130, 40
local AROUND_ROOM = 45
local HAND_HEIGHT = 85


local SEEN_WITHIN = 30
local SEEN_ABOVE = { 0, 20, 40 }

local function flat(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function inSight(actor, spot, point)
    local from = spot + util.vector3(0, 0, HAND_HEIGHT * actor.scale)
    for _, up in ipairs(SEEN_ABOVE) do
        local aim = point + util.vector3(0, 0, up)
        local ray = nearby.castRay(from, aim, { ignore = actor, collisionType = nearby.COLLISION_TYPE.World })
        if not ray.hit or (ray.hitPos - aim):length() <= SEEN_WITHIN then return true end
    end
    return false
end

local function roomAt(actor, spot)
    for _, other in ipairs(nearby.actors) do
        if other.id ~= actor.id and flat(other.position, spot) < AROUND_ROOM then return false end
    end
    return true
end



function NavPath.around(actor, point, min, max)
    local half = util.vector3(20, 20, 160)
    for radius = min, max, AROUND_STEP do
        local ring = {}
        for i = 0, 15 do
            local angle = (i / 16) * math.pi * 2
            local at = NavPath.nearest(actor, util.vector3(point.x + math.cos(angle) * radius,
                point.y + math.sin(angle) * radius, point.z), half)
            if at and at.z <= point.z + AROUND_ABOVE and at.z >= point.z - AROUND_BELOW
                and flat(at, point) >= min - 15 then
                ring[#ring + 1] = { at = at, walk = (at - actor.position):length() }
            end
        end
        table.sort(ring, function(a, b) return a.walk < b.walk end)
        for _, spot in ipairs(ring) do
            if roomAt(actor, spot.at) and inSight(actor, spot.at, point) and NavPath.length(actor, spot.at) then
                return spot.at
            end
        end
    end
    return nil
end





function NavPath.nearestReachable(actor, point, opts)
    local preferClosest = opts and opts.preferClosest == true
    local from = actor.position
    local pathOptions = NavPath.options(actor)
    local halfExtents = util.vector3(256, 256, 256)
    local function reachable(candidate)
        local snapped = NavPath.nearest(actor, candidate, halfExtents)
        if snapped and nearby.findPath(from, snapped, pathOptions) == nearby.FIND_PATH_STATUS.Success then
            return snapped
        end
        return nil
    end

    if opts and opts.pointFirst then
        local snapped = reachable(point)
        if snapped then return snapped end
    end

    local best, bestDist = nil, math.huge
    for _, radius in ipairs({ 64, 128, 192, 256, 384, 512 }) do
        for i = 0, 15 do
            local angle = (i / 16) * math.pi * 2
            local snapped = reachable(util.vector3(
                point.x + math.cos(angle) * radius,
                point.y + math.sin(angle) * radius,
                point.z))
            if snapped then
                if not preferClosest then return snapped end
                local d = (snapped - from):length()
                if d < bestDist then best, bestDist = snapped, d end
            end
        end
        if best then return best end
    end
    return reachable(point)
end




function NavPath.standablePoint(actor, pos, maxDist)
    maxDist = maxDist or 250
    local navPos = NavPath.nearest(actor, pos, util.vector3(maxDist, maxDist, 80))
    if not navPos then return pos end
    local delta = navPos - pos
    local horizontal = math.sqrt(delta.x * delta.x + delta.y * delta.y)
    if math.abs(delta.z) > 80 or horizontal > maxDist then return pos end
    if horizontal <= 40 and math.abs(delta.z) <= 60 then return pos end
    return navPos
end

return NavPath
