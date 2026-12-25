





local Approach = require("scripts.ProceduralChatter.Local.DoorWalk.Approach")
local Entrance = require("scripts.ProceduralChatter.Local.DoorWalk.Entrance")
local LockedDoorDetour = require("scripts.ProceduralChatter.Local.DoorWalk.LockedDoorDetour")
local WaypointRoute = require("scripts.ProceduralChatter.Local.WaypointRoute")

local DoorWalk = {}

DoorWalk.doorTarget = Approach.target
DoorWalk.selectEntrance = Entrance.select



function DoorWalk.route(actor, dest)
    return LockedDoorDetour.plan(actor, dest) or WaypointRoute.legs(actor, dest)
end

return DoorWalk
