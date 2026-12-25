








local nearby = require('openmw.nearby')
local util = require('openmw.util')
local FurnitureRouteScorer = require("scripts.ProceduralChatter.Shared.FurnitureRouteScorer")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local WaypointRoute = require("scripts.ProceduralChatter.Local.WaypointRoute")

local LockedDoorDetour = {}



function LockedDoorDetour.plan(actor, dest)
    local options = NavPath.options(actor)
    local status, path = nearby.findPath(actor.position, dest, options)
    local points = {}
    for i = 1, path and #path or 0 do
        points[#points + 1] = string.format("(%.0f,%.0f,%.0f)", path[i].x, path[i].y, path[i].z)
    end
    PCLog.debug("[LockedDoorDetour] npc=%s route from=(%.0f,%.0f,%.0f) to=(%.0f,%.0f,%.0f) status=%s points=%s",
        tostring(actor.recordId), actor.position.x, actor.position.y, actor.position.z,
        dest.x, dest.y, dest.z, tostring(status), table.concat(points, " "))
    if status ~= nearby.FIND_PATH_STATUS.Success then

        local nearest = nearby.findNearestNavMeshPosition(dest, {
            agentBounds = options.agentBounds,
            searchAreaHalfExtents = util.vector3(256, 256, 256),
        })
        local backStatus, backPath
        if nearest then
            backStatus, backPath = nearby.findPath(nearest, actor.position, options)
        end
        local backEnd = backPath and backPath[#backPath]
        PCLog.debug("[LockedDoorDetour] npc=%s no full route status=%s destNavMesh=%s backStatus=%s backEnd=%s",
            tostring(actor.recordId), tostring(status),
            nearest and string.format("(%.0f,%.0f,%.0f)", nearest.x, nearest.y, nearest.z) or "none",
            tostring(backStatus),
            backEnd and string.format("(%.0f,%.0f,%.0f)", backEnd.x, backEnd.y, backEnd.z) or "none")
        return nil
    end
    local door = FurnitureRouteScorer.lockedDoorOnPath(path, actor)
    if not door then return nil end

    local flags = nearby.NAVIGATOR_FLAGS
    options.includeFlags = flags.Walk + flags.Swim
    local detourStatus, detour = nearby.findPath(actor.position, dest, options)
    local usable = (detourStatus == nearby.FIND_PATH_STATUS.Success
            or detourStatus == nearby.FIND_PATH_STATUS.PartialPath)
        and detour and #detour >= 2
        and (detour[#detour] - dest):length() <= WaypointRoute.LOOSE_DIST
    if not usable then
        PCLog.debug("[LockedDoorDetour] npc=%s locked door=%s on route, no door-free route status=%s",
            tostring(actor.recordId), tostring(door.recordId), tostring(detourStatus))
        return nil
    end
    local waypoints = {}
    for i = 2, #detour do waypoints[#waypoints + 1] = detour[i] end
    waypoints[#waypoints] = dest
    PCLog.debug("[LockedDoorDetour] npc=%s avoiding locked door=%s waypoints=%d",
        tostring(actor.recordId), tostring(door.recordId), #waypoints)
    return WaypointRoute.new(waypoints)
end

return LockedDoorDetour
