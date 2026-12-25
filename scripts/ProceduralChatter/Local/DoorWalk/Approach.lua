





local nearby = require('openmw.nearby')
local util = require('openmw.util')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local DoorGeometry = require("scripts.ProceduralChatter.Shared.DoorGeometry")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")

local Approach = {}



local APPROACH_CLEARANCE = 48
local APPROACH_SNAP = 64
local APPROACH_DIRECTIONS = 8

local STAIR_DROP = 144


local function pointsAround(actor, ring, center, band)
    local options = NavPath.options(actor)
    options.searchAreaHalfExtents = util.vector3(APPROACH_SNAP, APPROACH_SNAP, band)
    local probes = { center }
    for i = 1, APPROACH_DIRECTIONS do
        local angle = 2 * math.pi * i / APPROACH_DIRECTIONS
        probes[#probes + 1] = center + util.vector3(math.cos(angle) * ring, math.sin(angle) * ring, 0)
    end
    local points = {}
    for _, probe in ipairs(probes) do
        local point = nearby.findNearestNavMeshPosition(probe, options)
        if point and math.abs(point.z - center.z) <= band then points[#points + 1] = point end
    end
    table.sort(points, function(a, b)
        return DoorGeometry.horizontalDistance(a, center) < DoorGeometry.horizontalDistance(b, center)
    end)
    return points
end





function Approach.point(actor, door)
    local box = door:getBoundingBox()
    local floorZ = DoorGeometry.floorZ(door)
    local center = util.vector3(door.position.x, door.position.y, floorZ)
    local ring = math.max(box.halfSize.x, box.halfSize.y) + APPROACH_CLEARANCE
    local candidates = pointsAround(actor, ring, center, DoorGeometry.FLOOR_BAND)
    local onStairs = #candidates == 0
    if onStairs then
        local half = (STAIR_DROP - DoorGeometry.FLOOR_BAND) / 2
        candidates = pointsAround(actor, ring, center - util.vector3(0, 0, DoorGeometry.FLOOR_BAND + half), half)
    end
    for _, point in ipairs(candidates) do
        if onStairs then floorZ = point.z end
        if nearby.findPath(actor.position, point, NavPath.options(actor)) == nearby.FIND_PATH_STATUS.Success then
            PCLog.debug("[DoorApproach] npc=%s door=%s approach=(%.0f,%.0f,%.0f) floorZ=%.0f",
                tostring(actor.recordId), tostring(door.recordId), point.x, point.y, point.z, floorZ)
            return point, floorZ, true
        end
    end
    local fallback = candidates[1]
    PCLog.debug("[DoorApproach] npc=%s door=%s no reachable approach candidates=%d fallback=%s",
        tostring(actor.recordId), tostring(door.recordId), #candidates,
        fallback and string.format("(%.0f,%.0f,%.0f)", fallback.x, fallback.y, fallback.z) or "none")
    if fallback then return fallback, onStairs and fallback.z or floorZ, false end
end




function Approach.target(actor, doorPos)
    local door = DoorGeometry.find(nearby.doors, doorPos)
    if not door then return doorPos, nil end
    local point, floorZ, reachable = Approach.point(actor, door)
    if not point then return doorPos, nil, door end
    return point, floorZ, door, reachable
end

return Approach
