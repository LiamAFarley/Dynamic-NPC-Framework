


local async = require('openmw.async')
local self = require('openmw.self')
local types = require('openmw.types')

local MadePerson = {}

local SLOT = types.Actor.EQUIPMENT_SLOT
local ARMOR, CLOTHING = types.Armor.TYPE, types.Clothing.TYPE
local ARMOR_SLOTS = {
    [ARMOR.Helmet] = SLOT.Helmet, [ARMOR.Cuirass] = SLOT.Cuirass, [ARMOR.LPauldron] = SLOT.LeftPauldron,
    [ARMOR.RPauldron] = SLOT.RightPauldron, [ARMOR.Greaves] = SLOT.Greaves, [ARMOR.Boots] = SLOT.Boots,
    [ARMOR.LGauntlet] = SLOT.LeftGauntlet, [ARMOR.RGauntlet] = SLOT.RightGauntlet, [ARMOR.LBracer] = SLOT.LeftGauntlet,
    [ARMOR.RBracer] = SLOT.RightGauntlet, [ARMOR.Shield] = SLOT.CarriedLeft,
}
local CLOTHING_SLOTS = {
    [CLOTHING.Pants] = SLOT.Pants, [CLOTHING.Shoes] = SLOT.Boots, [CLOTHING.Shirt] = SLOT.Shirt, [CLOTHING.Belt] = SLOT.Belt,
    [CLOTHING.Robe] = SLOT.Robe, [CLOTHING.RGlove] = SLOT.RightGauntlet, [CLOTHING.LGlove] = SLOT.LeftGauntlet,
    [CLOTHING.Skirt] = SLOT.Skirt, [CLOTHING.Ring] = SLOT.LeftRing, [CLOTHING.Amulet] = SLOT.Amulet,
}

local PACE, STEP_SPEED = 150, 100
local AMMUNITION = { [types.Weapon.TYPE.Arrow] = true, [types.Weapon.TYPE.Bolt] = true }

local function slotOf(item)
    if types.Armor.objectIsInstance(item) then return ARMOR_SLOTS[types.Armor.record(item).type] end
    if types.Clothing.objectIsInstance(item) then return CLOTHING_SLOTS[types.Clothing.record(item).type] end
    if types.Weapon.objectIsInstance(item) then
        return AMMUNITION[types.Weapon.record(item).type] and SLOT.Ammunition or SLOT.CarriedRight
    end
end


local function keepPace()
    local speed = types.Actor.stats.attributes.speed(self)
    local light = types.Actor.getWalkSpeed(self) / (STEP_SPEED + speed.modified)
    speed.base = math.floor(PACE / light - STEP_SPEED + 0.5)
end


function MadePerson.onSetup(data)
    async:newUnsavableSimulationTimer(1, keepPace)
    if data.pace then return end
    local stats, inventory, on = types.Actor.stats, types.Actor.inventory(self), {}
    for _, recordId in ipairs(data.wear) do
        local item = inventory:find(recordId)
        local slot = item and slotOf(item)
        if slot then on[slot] = item end
    end
    types.Actor.setEquipment(self, on)
    stats.level(self).current = data.level
    for name, value in pairs(data.attributes) do stats.attributes[name](self).base = value end
    for name, value in pairs(data.skills) do types.NPC.stats.skills[name](self).base = value end
    local health = stats.dynamic.health(self)
    health.base, health.current = data.health, data.health
    if data.alarm then stats.ai.alarm(self).base = data.alarm end
    if data.fight then stats.ai.fight(self).base = data.fight end
    for _, id in ipairs(data.spells or {}) do types.Actor.spells(self):add(id) end
end


function MadePerson.onDefend(data)
    local target = data.target
    if not target:isValid() or types.Actor.isDead(target) or types.Actor.isDead(self) then return end
    require('scripts.ProceduralChatter.Local.BehaviorControl').interfaces.AI.startPackage({ type = 'Combat', target = target,
        cancelOther = false })
end

return MadePerson
