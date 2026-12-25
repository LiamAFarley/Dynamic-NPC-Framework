









local nearby = require('openmw.nearby')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")

local WaypointRoute = {}



WaypointRoute.WAYPOINT_DIST = 96
WaypointRoute.LOOSE_DIST = 200

WaypointRoute.LEG_RANGE = 5000

function WaypointRoute.new(waypoints)
    return { waypoints = waypoints, index = 1 }
end




function WaypointRoute.legs(actor, dest)
    if (dest - actor.position):length() <= WaypointRoute.LEG_RANGE then return nil end
    local status, path = nearby.findPath(actor.position, dest, NavPath.options(actor))
    if status ~= nearby.FIND_PATH_STATUS.Success or not path then return nil end
    local waypoints = {}
    local legStart = actor.position
    for i = 2, #path - 1 do
        if (path[i + 1] - legStart):length() > WaypointRoute.LEG_RANGE and path[i] ~= legStart then
            waypoints[#waypoints + 1] = path[i]
            legStart = path[i]
        end
    end
    waypoints[#waypoints + 1] = dest
    PCLog.debug("[WaypointRoute] npc=%s dest beyond travel range, legs=%d", tostring(actor.recordId), #waypoints)
    return WaypointRoute.new(waypoints)
end


function WaypointRoute.target(route, dest)
    return route and route.waypoints[route.index] or dest
end


function WaypointRoute.onWaypoint(route)
    return route ~= nil and route.index < #route.waypoints
end



function WaypointRoute.advance(route, actor, travelling)
    if not WaypointRoute.onWaypoint(route) then return false end
    local dist = (actor.position - route.waypoints[route.index]):length()
    if dist > WaypointRoute.WAYPOINT_DIST and (travelling or dist > WaypointRoute.LOOSE_DIST) then
        return false
    end
    route.index = route.index + 1
    return true
end

return WaypointRoute
