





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
    local center = nearby.players[1].cell
    if not (selfActor.cell.isExterior and center.isExterior) then return false end
    local p = selfActor.position
    local x, y = p.x - center.gridX * 8192, p.y - center.gridY * 8192
    return x < -7992 or x > 16184 or y < -7992 or y > 16184
end


function EngineSimulation.snapYaw(yaw)
    return Utils.requestTeleport(selfActor, selfActor.cell, selfActor.position,
        { rotation = util.transform.rotateZ(yaw), reason = "engine_frozen_turn" })
end

return EngineSimulation
