


local core = require('openmw.core')
local nearby = require('openmw.nearby')
local self = require('openmw.self')
local types = require('openmw.types')
local util = require('openmw.util')
local NavPath = require('scripts.ProceduralChatter.Local.NavPath')

local JourneySpreadLocal = {}


local REACH = 16

function JourneySpreadLocal.onRequest(data)
    local options = NavPath.options(self)
    local half = types.Actor.getPathfindingAgentBounds(self).halfExtents

    local clear = 2 * math.max(half.x, half.y)
    local found = {}
    for _, p in ipairs(data.points) do
        local spot = util.vector3(p.x, p.y, p.z)
        local hit = nearby.castNavigationRay(self.position, spot, options)
        local dx, dy = hit and hit.x - spot.x, hit and hit.y - spot.y
        if hit and dx * dx + dy * dy <= REACH * REACH then
            local free = true
            for _, actor in ipairs(nearby.actors) do
                local q = actor.position
                if actor.id ~= self.id and (q.x - hit.x) ^ 2 + (q.y - hit.y) ^ 2 < clear * clear then
                    free = false
                    break
                end
            end
            if free then
                found[#found + 1] = { x = hit.x, y = hit.y, z = hit.z }
                if not data.all then break end
            end
        end
    end
    core.sendGlobalEvent('PC_JourneySpreadResolved', { requestId = data.requestId,
        position = found[1], positions = data.all and found or nil })
end

return JourneySpreadLocal
