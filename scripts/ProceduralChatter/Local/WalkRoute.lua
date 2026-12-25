






local self = require('openmw.self')
local core = require('openmw.core')
local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')
local ai = require('openmw.interfaces').AI
local NavPath = require('scripts.ProceduralChatter.Local.NavPath')

local WalkRoute = {}

local EXACT, BESIDE = 10, 100
local SEARCH = util.vector3(BESIDE, BESIDE, 100)
local DOOR_REACH = 300
local LEAF_LIFT = util.vector3(0, 0, 60)
local CHECK_SECONDS = 0.2
local NAVMESH_SECONDS = 3
local GONE_SECONDS = 1
local LEAF_REACH = 160
local SHUT_AGAIN = 15

local doors, doorsCell = {}, nil

local walk
local shutAt = {}
local sinceCheck = 0

local function horizontal(a, b)
    return util.vector2(a.x - b.x, a.y - b.y):length()
end


local function swinging()
    local cell = self.cell
    if doorsCell == cell.id then return doors end
    doors, doorsCell = {}, cell.id
    if cell.isExterior then return doors end
    for _, door in ipairs(nearby.doors) do
        if not types.Door.isTeleport(door) then doors[#doors + 1] = door end
    end
    return doors
end


local function endBeside(dest)
    local near = NavPath.nearest(self, dest, SEARCH)
    if not near or horizontal(near, dest) <= EXACT then return nil end
    local status, path = nearby.findPath(self.position, dest, NavPath.options(self))
    if status ~= nearby.FIND_PATH_STATUS.Success then return nil end
    local last = path[#path]
    return horizontal(last, dest) > EXACT and (last - dest):length() <= BESIDE and last or nil
end


function WalkRoute.begin(options)
    walk = { options = options, open = {}, seen = {}, gone = 0 }
    for i, door in ipairs(swinging()) do walk.open[i] = types.Door.isOpen(door) end
    walk.given = endBeside(options.destPosition)
    if not walk.given then return options end
    local given = {}
    for key, value in pairs(options) do given[key] = value end
    given.destPosition = walk.given
    return given
end


function WalkRoute.isGiven(point)
    return walk ~= nil and walk.given ~= nil and (walk.given - point):length() <= 1
end


function WalkRoute.isReplaced()
    local active = ai.getActivePackage()
    return walk ~= nil and active ~= nil and active.type == 'Travel'
        and (active.destPosition - (walk.given or walk.options.destPosition)):length() > 1
end

function WalkRoute.clear()
    walk = nil
end


local function leadsThrough(door)
    local _, path = nearby.findPath(self.position, walk.options.destPosition, NavPath.options(self))
    for i = 1, path and #path - 1 or 0 do
        if horizontal(path[i], door.position) > 2 * DOOR_REACH then return false end
        local hit = nearby.castRay(path[i] + LEAF_LIFT, path[i + 1] + LEAF_LIFT,
            { collisionType = nearby.COLLISION_TYPE.Door })
        if hit.hit and hit.hitObject == door then return true end
    end
    return false
end


local function isCutOff()
    return nearby.findPath(self.position, walk.options.destPosition, NavPath.options(self)) ~= nearby.FIND_PATH_STATUS.Success
end



local function shutLeaf(i, door)
    local now = core.getSimulationTime()
    if now < (walk.seen[i] or 0) or now - (shutAt[door.id] or -SHUT_AGAIN) < SHUT_AGAIN
        or horizontal(self.position, door:getBoundingBox().center) > LEAF_REACH then return end
    walk.seen[i] = now + NAVMESH_SECONDS
    if not isCutOff() then return end
    shutAt[door.id] = now
    walk.shutting, walk.waited = i, 0
    core.sendGlobalEvent('PC_ShutDoor', { npc = self.object, door = door })
end


function WalkRoute.update(dt, start)
    if not walk then return end
    sinceCheck = sinceCheck + dt
    if sinceCheck < CHECK_SECONDS then return end
    local passed = sinceCheck
    sinceCheck = 0
    if doorsCell ~= self.cell.id then
        walk = nil
        return
    end
    if #doors == 0 or WalkRoute.isReplaced() then return end
    local active = ai.getActivePackage()
    walk.gone = active and active.type == 'Travel' and 0 or walk.gone + passed
    if walk.gone >= GONE_SECONDS then
        walk = nil
        return
    end
    for i, door in ipairs(doors) do
        if walk.open[i] then

            if types.Door.isClosed(door) then
                if walk.shutting == i then
                    walk.waited = walk.waited + passed
                    if walk.gone > 0 or walk.waited < NAVMESH_SECONDS and isCutOff() then return end
                    start(walk.options)
                    return
                end
                walk.open[i] = false
            elseif types.Door.isOpen(door) then
                if walk.gone == 0 then shutLeaf(i, door) end
            end
        elseif horizontal(self.position, door.position) <= DOOR_REACH and types.Door.isOpen(door) then
            if walk.waitingFor ~= i then walk.waitingFor, walk.waited = i, 0 end
            walk.waited = walk.waited + passed
            if walk.gone > 0 or walk.waited < NAVMESH_SECONDS and leadsThrough(door) then return end
            start(walk.options)
            return
        end
    end
end

return WalkRoute
