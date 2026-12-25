





local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')
local selfActor = require('openmw.self')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')

local EngineSimulation = {}

function EngineSimulation.isFrozen()
    return not types.Actor.isInActorsProcessingRange(selfActor)
end



function EngineSimulation.isWalkHalted()
    local here, center = selfActor.cell, nearby.players[1].cell
    if not (here.isExterior and center.isExterior) then return false end
    return math.abs(here.gridX - center.gridX) > 1 or math.abs(here.gridY - center.gridY) > 1
end


function EngineSimulation.snapYaw(yaw)
    return Utils.requestTeleport(selfActor, selfActor.cell, selfActor.position,
        { rotation = util.transform.rotateZ(yaw), reason = "engine_frozen_turn" })
end

return EngineSimulation
