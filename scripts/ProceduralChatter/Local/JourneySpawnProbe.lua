


local camera = require('openmw.camera')
local core = require('openmw.core')
local nearby = require('openmw.nearby')
local self = require('openmw.self')
local util = require('openmw.util')
local NavPath = require('scripts.ProceduralChatter.Local.NavPath')

local JourneySpawnProbe = {}


local UNNOTICED = 5500
local HEAD = util.vector3(0, 0, 100)

local FORMATION = { { 0, 0 }, { 110, 0 }, { 0, -170 }, { 110, -170 }, { 0, -340 }, { 110, -340 }, { 0, -510 }, { 110, -510 },
    { 0, -680 }, { 110, -680 } }
local REACH = 40

local function hidden(position)
    local eye = camera.getPosition()
    local target = position + HEAD
    local toTarget = target - eye
    if toTarget:length() >= UNNOTICED then return true end
    local forward = camera.viewportToWorldVector(util.vector2(0.5, 0.5))
    local flat, ahead = util.vector2(toTarget.x, toTarget.y), util.vector2(forward.x, forward.y)

    if flat:normalize():dot(ahead:normalize()) < 0.2 then return true end
    local ray = nearby.castRay(eye, target,
        { ignore = self.object, collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap })
    return ray.hit and (ray.hitPos - target):length() > 150
end

local function free(position)
    for _, actor in ipairs(nearby.actors) do
        if (actor.position - position):length() < 120 then return false end
    end
    return true
end

local function spotsAt(point, count)
    local options = NavPath.options(self)
    local center = NavPath.nearest(self, util.vector3(point.x, point.y, point.z), util.vector3(200, 200, 600))
    if not center then return nil end
    local spots = {}
    for _, offset in ipairs(FORMATION) do
        local wanted = center + util.vector3(offset[1], offset[2], 0)
        local spot = #spots == 0 and center or nearby.castNavigationRay(center, wanted, options)
        if spot and (util.vector2(spot.x - wanted.x, spot.y - wanted.y)):length() <= REACH and free(spot) and hidden(spot) then
            spots[#spots + 1] = { x = spot.x, y = spot.y, z = spot.z }
            if #spots == count then return spots end
        end
    end
    return nil
end

function JourneySpawnProbe.onRequest(data)
    for index, point in ipairs(data.points) do
        local spots = spotsAt(point, data.count)
        if spots then
            core.sendGlobalEvent('PC_JourneySpawnResolved', { token = data.token, index = index, spots = spots })
            return
        end
    end
    core.sendGlobalEvent('PC_JourneySpawnResolved', { token = data.token })
end

return JourneySpawnProbe
