



local nearby = require('openmw.nearby')
local types = require('openmw.types')
local FurnitureRouteScorer = require("scripts.ProceduralChatter.Shared.FurnitureRouteScorer")
local DoorAccess = require("scripts.ProceduralChatter.Shared.DoorAccess")
local DoorEntitlement = require("scripts.ProceduralChatter.Local.DoorEntitlement")
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local WaypointRoute = require("scripts.ProceduralChatter.Local.WaypointRoute")
local Approach = require("scripts.ProceduralChatter.Local.DoorWalk.Approach")
local LockedDoorDetour = require("scripts.ProceduralChatter.Local.DoorWalk.LockedDoorDetour")

local Entrance = {}

local function leadsTo(actor, door, destination)
    if not ((Utils.sameCellIdentity(actor.cell, door.cell)
        or (actor.cell.isExterior and door.cell.isExterior)) and types.Door.isTeleport(door)) then
        return false
    end
    local cell = types.Door.destCell(door)
    return cell ~= nil and not cell.isExterior and cell.name:lower() == destination:lower()
end


local function canPass(actor, door)
    return DoorEntitlement.held or DoorAccess.actorCanPass(actor, door)
end


local function tryDoor(actor, door, approach)
    local point, floorZ, reachable
    if approach then
        point, floorZ, reachable = approach.point, approach.floorZ, approach.reachable
    else
        point, floorZ, reachable = Approach.point(actor, door)
    end
    if not reachable then return nil end
    local _, path = nearby.findPath(actor.position, point, NavPath.options(actor))
    local locked = FurnitureRouteScorer.lockedDoorOnPath(path, actor)
    if not locked then return door, point, floorZ, WaypointRoute.legs(actor, point) end
    local detour = LockedDoorDetour.plan(actor, point)
    if detour then return door, point, floorZ, detour end
end









function Entrance.select(actor, destination, preferredPosition, preferred)
    local tried = nil
    if preferred and preferred.door and preferred.door:isValid() and leadsTo(actor, preferred.door, destination)
        and canPass(actor, preferred.door) then
        local door, point, floorZ, route = tryDoor(actor, preferred.door, preferred.approach)
        if door then return door, point, floorZ, route end
        tried = preferred.door
    end
    local passable, locked = {}, {}
    for _, door in ipairs(nearby.doors) do
        if leadsTo(actor, door, destination) then
            local list = canPass(actor, door) and passable or locked
            list[#list + 1] = door
        end
    end
    local candidates = passable[1] and passable or locked
    table.sort(candidates, function(a, b)
        local ap = (a.position - preferredPosition):length() < 1
        local bp = (b.position - preferredPosition):length() < 1
        if ap ~= bp then return ap end
        local ad, bd = (a.position - actor.position):length(), (b.position - actor.position):length()
        if ad ~= bd then return ad < bd end
        return tostring(a.id) < tostring(b.id)
    end)
    for _, door in ipairs(candidates) do
        if door ~= tried then
            local known = preferred and door == preferred.door and preferred.approach or nil
            local found, point, floorZ, route = tryDoor(actor, door, known)
            if found then return found, point, floorZ, route end
        end
    end
end

return Entrance
