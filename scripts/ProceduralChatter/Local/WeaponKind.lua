



local types = require('openmw.types')

local WT = types.Weapon.TYPE
local KIND = {
    [WT.ShortBladeOneHand] = "oneHand",
    [WT.LongBladeOneHand] = "oneHand",
    [WT.BluntOneHand] = "oneHand",
    [WT.AxeOneHand] = "oneHand",
    [WT.LongBladeTwoHand] = "twoClose",
    [WT.BluntTwoClose] = "twoClose",
    [WT.AxeTwoHand] = "twoClose",
    [WT.BluntTwoWide] = "twoWide",
    [WT.SpearTwoWide] = "twoWide",
}

local WeaponKind = {}

WeaponKind.KINDS = { oneHand = true, twoClose = true, twoWide = true, none = true }

local function kindOf(item)
    if not (item and types.Weapon.objectIsInstance(item)) then return nil end
    return KIND[types.Weapon.record(item).type]
end

function WeaponKind.held(actor)
    return kindOf(types.Actor.getEquipment(actor, types.Actor.EQUIPMENT_SLOT.CarriedRight)) or "none"
end



function WeaponKind.armMelee(actor)
    local slot = types.Actor.EQUIPMENT_SLOT.CarriedRight
    local equipment = types.Actor.getEquipment(actor)
    if kindOf(equipment[slot]) then return end
    local best, bestValue = nil, -1
    for _, item in ipairs(types.Actor.inventory(actor):getAll(types.Weapon)) do
        local value = types.Weapon.record(item).value or 0
        if kindOf(item) and value > bestValue then
            best, bestValue = item, value
        end
    end
    equipment[slot] = best
    types.Actor.setEquipment(actor, equipment)
end

return WeaponKind
