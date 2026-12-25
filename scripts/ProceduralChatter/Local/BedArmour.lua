





local core = require("openmw.core")
local types = require("openmw.types")
local selfActor = require("openmw.self")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")

local BedArmour = {}

local off
local waiting = false


local SLOT = types.Actor.EQUIPMENT_SLOT
local NIGHT = { [SLOT.Shirt] = "common_shirt_01", [SLOT.Pants] = "common_pants_01" }
local UNDER = { [SLOT.Cuirass] = { SLOT.Shirt, SLOT.Robe }, [SLOT.Greaves] = { SLOT.Pants, SLOT.Skirt, SLOT.Robe } }

local function comesOff(slot, item)
    return item.type == types.Armor or slot == SLOT.CarriedRight or slot == SLOT.CarriedLeft
end


local function nightFor(equipment)
    local night = {}
    for piece, clothes in pairs(UNDER) do
        local bare = equipment[piece] ~= nil
        for _, slot in ipairs(clothes) do bare = bare and not equipment[slot] end
        if bare then night[clothes[1]] = NIGHT[clothes[1]] end
    end
    return night
end


function BedArmour.takeOff()
    local equipment = types.Actor.getEquipment(selfActor)
    local inventory = types.Actor.inventory(selfActor)
    local night, missing = nightFor(equipment), {}
    for _, recordId in pairs(night) do
        if inventory:countOf(recordId) == 0 then missing[#missing + 1] = recordId end
    end
    if missing[1] then
        if not waiting then core.sendGlobalEvent("PC_NightClothesQuery", { npc = selfActor.object, recordIds = missing }) end
        waiting = true
        return
    end
    waiting = false
    local taken = false
    for slot, item in pairs(equipment) do
        if comesOff(slot, item) then
            off = off or {}
            off[slot] = item.recordId
            equipment[slot] = nil
            taken = true
        end
    end
    if not taken then return end
    for slot, recordId in pairs(night) do
        off[slot] = false
        equipment[slot] = inventory:find(recordId)
    end
    types.Actor.setEquipment(selfActor, equipment)
end


function BedArmour.nightClothesCame()
    if waiting then BedArmour.takeOff() end
end


function BedArmour.putOn()
    waiting = false
    if not off then return end
    local equipment = types.Actor.getEquipment(selfActor)
    local inventory = types.Actor.inventory(selfActor)
    for slot, recordId in pairs(off) do
        local worn = equipment[slot]
        if not recordId then
            if worn and worn.recordId == NIGHT[slot] then equipment[slot] = nil end
        elseif not worn then
            equipment[slot] = inventory:find(recordId)
        end
    end
    off = nil
    types.Actor.setEquipment(selfActor, equipment)
end



function BedArmour.check()
    if PCIntentStore.getKey(selfActor.id, "assignedBed") or PCIntentStore.getKey(selfActor.id, "wakeRequest") then return end
    BedArmour.putOn()
end

function BedArmour.saveState() return off end

function BedArmour.loadState(saved)
    off, waiting = nil, false
    for slot, recordId in pairs(saved or {}) do
        off = off or {}
        off[slot] = recordId
    end
end

return BedArmour
