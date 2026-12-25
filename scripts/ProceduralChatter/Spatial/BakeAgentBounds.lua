





local nearby = require("openmw.nearby")
local types = require("openmw.types")
local self = require("openmw.self")

local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")

local BakeAgentBounds = {}

local cached, cachedCell = nil, nil

function BakeAgentBounds.get()
    local cellKey = SpatialIdentity.normalizeCellKey(self.cell)
    if cached and cachedCell == cellKey then return cached end
    cached, cachedCell = nil, cellKey
    for _, actor in ipairs(nearby.actors) do

        local isPlayer = types.Player.objectIsInstance(actor) or tostring(actor.id) == tostring(self.id)
        if not isPlayer and types.NPC.objectIsInstance(actor) then
            local bounds = types.Actor.getPathfindingAgentBounds(actor)
            if bounds then
                cached = bounds
                return bounds
            end
        end
    end
    cached = types.Actor.getPathfindingAgentBounds(self)
    return cached
end

function BakeAgentBounds.reset()
    cached, cachedCell = nil, nil
end

return BakeAgentBounds
