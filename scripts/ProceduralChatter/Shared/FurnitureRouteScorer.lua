







local nearby = require('openmw.nearby')
local util = require('openmw.util')
local types = require('openmw.types')
local core = require('openmw.core')
local DoorAccess = require("scripts.ProceduralChatter.Shared.DoorAccess")
local DoorEntitlement = require("scripts.ProceduralChatter.Local.DoorEntitlement")
local Intents = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local FurnitureRouteScorer = {}


local POINT_REACHED = 48


local SNAP_MAX, SNAP_UNSEEN_MAX = 150, 42
local SNAP_AREA = util.vector3(150, 150, 120)
local CHEST = util.vector3(0, 0, 54)

local SEATED_WITHIN = 24

local DOOR_NEAR, DOOR_NEAR_HEIGHT = 150, 180







local routeDoorFrame, routeDoorList = nil, {}
local function routeDoors()
    local now = core.getSimulationTime()
    if routeDoorFrame ~= now then
        routeDoorFrame, routeDoorList = now, {}
        for _, door in ipairs(nearby.doors) do
            if types.Door.objectIsInstance(door) and not types.Door.isTeleport(door) then
                local at = door.position
                routeDoorList[#routeDoorList + 1] = { door = door, x = at.x, y = at.y, z = at.z }
            end
        end
    end
    return routeDoorList
end


local function distanceToSegment(px, py, a, b)
    local dx, dy = b.x - a.x, b.y - a.y
    local length2 = dx * dx + dy * dy
    local t = length2 > 1 and math.max(0, math.min(1, ((px - a.x) * dx + (py - a.y) * dy) / length2)) or 0
    return math.sqrt((px - a.x - t * dx) ^ 2 + (py - a.y - t * dy) ^ 2)
end



local function leafBetween(a, b)
    local options = { collisionType = nearby.COLLISION_TYPE.Door }
    return nearby.castRay(a + CHEST, b + CHEST, options).hitObject
        or nearby.castRay(b + CHEST, a + CHEST, options).hitObject
end



local function throughOpening(door, a, b)
    local hinge, swung = door.position, door.rotation * door.startingRotation:inverse()
    local leaf = leafBetween(hinge + swung * (a - hinge), hinge + swung * (b - hinge))
    return leaf ~= nil and leaf.id == door.id
end



local function lockedDoorWhere(path, visit)
    local seen = {}
    for i = 1, #path - 1 do
        local a, b = path[i], path[i + 1]
        local low, high = math.min(a.z, b.z) - DOOR_NEAR_HEIGHT, math.max(a.z, b.z) + DOOR_NEAR_HEIGHT
        local leaf, cast
        for _, entry in ipairs(routeDoors()) do
            local door = entry.door
            if not seen[entry] and entry.z >= low and entry.z <= high
                and distanceToSegment(entry.x, entry.y, a, b) <= DOOR_NEAR then
                local onWay
                if types.Door.isClosed(door) then
                    onWay = DoorAccess.isLocked(door)
                    if onWay and not cast then leaf, cast = leafBetween(a, b), true end
                    onWay = onWay and leaf ~= nil and leaf.id == door.id
                else
                    onWay = DoorAccess.awaitingRelock(door) and throughOpening(door, a, b)
                end
                if onWay then
                    seen[entry] = true
                    if visit(door) then return door end
                end
            end
        end
    end
    return nil
end


function FurnitureRouteScorer.lockedDoorOnPath(path, actor, entitled)
    if entitled == nil then entitled = DoorEntitlement.held end
    if entitled then return nil end
    return lockedDoorWhere(path, function(door) return not DoorAccess.holdsKey(actor, door) end)
end





local function pathLength(path)
    local total = 0
    for i = 1, #path - 1 do total = total + (path[i + 1] - path[i]):length() end
    return total
end


local function ontoNavmesh(at, flags, bounds)
    local near = nearby.findNearestNavMeshPosition(at,
            { includeFlags = flags, searchAreaHalfExtents = SNAP_AREA, agentBounds = bounds })

        or nearby.findNearestNavMeshPosition(at, { agentBounds = bounds })
    local off = near and (near - at):length()
    if not off or off > SNAP_MAX then return at end
    if off > SNAP_UNSEEN_MAX then
        local hit = nearby.castRay(at + CHEST, near + CHEST, { collisionType = nearby.COLLISION_TYPE.World })
        if hit.hit and (hit.hitPos - at - CHEST):length() < math.max(24, off - 18) then return at end
    end
    return near
end



local function standsAt(actor)
    local at, seat = actor.position, Intents.getKey(actor.id, 'assignedSeat')
    local pose, exit = seat and seat.finalPos, seat and seat.exitPos
    if not (pose and exit) or (util.vector3(pose.x, pose.y, pose.z) - at):length() > SEATED_WITHIN then return at end
    return util.vector3(exit.x, exit.y, exit.z)
end



local function router(actor)
    local flags, statuses = nearby.NAVIGATOR_FLAGS, nearby.FIND_PATH_STATUS
    local walk = flags.Walk + flags.UsePathgrid + flags.OpenDoor
    local options = { includeFlags = walk, destinationTolerance = 0,
        agentBounds = types.Actor.getPathfindingAgentBounds(actor) }
    local source, snapped = standsAt(actor), false
    return function(dest)
        local status, path = nearby.findPath(source, dest, options)
        if status == statuses.StartPolygonNotFound and not snapped then
            source, snapped = ontoNavmesh(source, walk, options.agentBounds), true
            status, path = nearby.findPath(source, dest, options)
        end
        return status, path
    end
end







function FurnitureRouteScorer.rankPoints(actor, points, entitled, enough)
    local statuses = nearby.FIND_PATH_STATUS
    local route = router(actor)
    local t = FrameTiming.mark()
    local scored, refused = {}, {}
    for i, point in ipairs(points) do
        local status, path = route(point.pos)

        if (status == statuses.Success or status == statuses.PartialPath) and #path > 0
            and (path[#path] - point.pos):length() <= POINT_REACHED then
            scored[#scored + 1] = { id = point.id, index = i, path = path, length = pathLength(path) }
        else
            refused[#refused + 1] = point.id
        end
    end
    t = FrameTiming.part("route.points", t)
    table.sort(scored, function(a, b)
        if a.length ~= b.length then return a.length < b.length end
        return a.index < b.index
    end)
    local ids, lengths = {}, {}
    for _, entry in ipairs(scored) do
        if FurnitureRouteScorer.lockedDoorOnPath(entry.path, actor, entitled) then
            refused[#refused + 1] = entry.id
        else
            ids[#ids + 1], lengths[entry.id] = entry.id, entry.length
            if #ids == enough then break end
        end
    end
    FrameTiming.part("route.doors", t)
    PCLog.debug("[FurnitureRouteScorer] npc=%s points=%d routes=%d refused=%d nearest=%s length=%s",
        tostring(actor.recordId), #points, #scored, #refused, tostring(ids[1]), tostring(lengths[ids[1]]))
    return ids, lengths, refused
end



function FurnitureRouteScorer.requestDoorKeys(actor, dest)
    local anyLocked = false
    for _, entry in ipairs(routeDoors()) do anyLocked = anyLocked or DoorAccess.isLocked(entry.door) end
    if not anyLocked then return false end
    local _, path = router(actor)(dest)
    local asked = false
    lockedDoorWhere(path, function(door)
        if DoorEntitlement.held or DoorAccess.holdsKey(actor, door) then
            core.sendGlobalEvent('PC_RequestDoorKey', { npc = actor, door = door, walk = true })
            asked = true
        end
    end)
    return asked
end


function FurnitureRouteScorer.resetRuntimeState()
    routeDoorFrame, routeDoorList = nil, {}
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register("FurnitureRouteScorer.resetRuntimeState",
    FurnitureRouteScorer.resetRuntimeState)

return FurnitureRouteScorer
