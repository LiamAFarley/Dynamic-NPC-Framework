


local self                = require('openmw.self')
local PoseHold             = require("scripts.ProceduralChatter.Local.PoseHold")
local DefaultHostility    = require("scripts.ProceduralChatter.Shared.DefaultHostility")

local NPCFurnitureBridges = {}
local SittingLogic        = nil

local function getSittingLogic()
    if not SittingLogic then
        SittingLogic = require("scripts.ProceduralChatter.Local.SittingLogic")
    end
    return SittingLogic
end

local function grid(key)
    local x, y = tostring(key):match("^Exterior: (%-?%d+), (%-?%d+)$")
    return tonumber(x), tonumber(y)
end





function NPCFurnitureBridges.primeOnArrival()
    local cell = self.cell
    if not cell then return end
    local hint = require('openmw.storage').globalSection('PC_InteriorLoadHint')
    local previous = hint:get("previous")
    local identity = require("scripts.ProceduralChatter.Shared.CellIdentity")
    if not previous or identity.same(previous, cell) then return end
    local player = require("openmw.nearby").players[1]
    if not player then return end
    if cell.isExterior then
        local px, py = grid(identity.key(player.cell))
        local nx, ny = grid(identity.key(cell))
        if not px or math.max(math.abs(px - nx), math.abs(py - ny)) > 1 then return end
        local ox, oy = grid(identity.key(previous))
        if ox and math.max(math.abs(px - ox), math.abs(py - oy)) <= 1 then return end
    elseif not identity.same(player.cell, cell) then
        return
    end
    if DefaultHostility.isHostileByDefault(self.object) then return end
    require("scripts.ProceduralChatter.Local.NPCHTNController").primeDomain()
    require("scripts.ProceduralChatter.HTN.Operators.Sequence.Actions.Animate")
    if not cell.isExterior and hint:get("sitting") then
        require("scripts.ProceduralChatter.Local.SeatRouteRank")
        require("scripts.ProceduralChatter.HTN.Operators.Furniture.WalkToFurnitureOperator")
        require("scripts.ProceduralChatter.Local.TargetedTravelUnstuck")
    end
end

function NPCFurnitureBridges.onVerifySitState(_data)
    return getSittingLogic().onVerifySitState()
end

function NPCFurnitureBridges.onDied()
    return getSittingLogic().onDied()
end




function NPCFurnitureBridges.onSittingDisabled(data)
    getSittingLogic().stopSittingAnim(data and data.animationId)
    PoseHold.releaseAll()
    require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI.removePackages("Travel")



end

return NPCFurnitureBridges
