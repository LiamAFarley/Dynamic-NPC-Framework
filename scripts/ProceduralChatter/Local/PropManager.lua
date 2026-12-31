
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local core = require('openmw.core')
local types = require('openmw.types')
local self = require('openmw.self')
local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SequenceCleanupEquipment = require("scripts.ProceduralChatter.Data.Libraries.SequenceCleanupEquipment")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local PropManager = {}





function PropManager.equipProp(propId, provenance)

    core.sendGlobalEvent('PropManager_EquipRequest', {
        actor = self,
        propId = propId,
        runId = provenance and provenance.runId,
        actionId = provenance and provenance.actionId,
        dispatchGeneration = provenance and provenance.dispatchGeneration,
    })
end

function PropManager.unequipProp(propId)
    core.sendGlobalEvent('PropManager_UnequipRequest', {
        actor = self,
        propId = propId
    })
end

function PropManager.cleanupProp(propId)
    if not propId then return end
    core.sendGlobalEvent('PropManager_RemoveRequest', {
        actor = self,
        propId = propId
    })
end

function PropManager.cleanupAllVfxProps()
    VfxPropManager.cleanupAll()
end





function PropManager.onEquipConfirm(data)
    if not data or not data.propId then return end
    if data.runId then
        local active = PCIntentStore.getKey(self.id, "sequenceAction")
            or PCIntentStore.getKey(self.id, "seatedSequence")
        if not active or tostring(active.runId) ~= tostring(data.runId)
            or tostring(active.actionId) ~= tostring(data.actionId)
            or tonumber(active.dispatchGeneration) ~= tonumber(data.dispatchGeneration) then
            return
        end
    end
    if Block.isBlocked(self.id) then
        PropManager.cleanupProp(data.propId)
        return
    end
    local itemId = data.propId

    local inv = types.Actor.inventory(self)
    local itemRef = inv:find(itemId)

    if itemRef then
        core.sendGlobalEvent('UseItem', {
            object = itemRef,
            actor = self,
            force = true
        })
    else
        print(string.format("[PropManager] ERROR: Item %s missing from inventory after Global Confirm.", itemId))
    end
end




function PropManager.onUnequipConfirm(data)
    local itemId = data.propId
    if not itemId then return end
    local wanted = string.lower(tostring(itemId))
    local equipment = types.Actor.getEquipment(self)
    local changed = false
    for slot, item in pairs(equipment) do
        if item and string.lower(tostring(item.recordId or "")) == wanted then
            equipment[slot] = nil
            changed = true
        end
    end
    if changed then
        types.Actor.setEquipment(self, equipment)
    end
end




local HAND_SLOTS = { "CarriedRight", "CarriedLeft" }
local strippedHands = nil

function PropManager.stripHands()
    local slots = types.Actor.EQUIPMENT_SLOT
    local equipment = types.Actor.getEquipment(self)
    local changed = false
    for _, name in ipairs(HAND_SLOTS) do
        local slot = slots[name]
        local item = equipment[slot]
        if item then
            strippedHands = strippedHands or {}
            strippedHands[slot] = item.recordId
            equipment[slot] = nil
            changed = true
        end
    end
    if changed then types.Actor.setEquipment(self, equipment) end
end

local function handsBack(equipment)
    if not strippedHands then return false end
    local inv = types.Actor.inventory(self)
    for slot, recordId in pairs(strippedHands) do
        if equipment[slot] == nil then equipment[slot] = inv:find(recordId) end
    end
    strippedHands = nil
    return true
end

function PropManager.restoreHands()
    if not strippedHands then return end
    local equipment = types.Actor.getEquipment(self)
    handsBack(equipment)
    types.Actor.setEquipment(self, equipment)
end





local strippedOutfit = nil





local outfitKeptRun = nil

local function isOutfit(item)
    return item:isValid()
end

function PropManager.stripOutfit(keepRunId)
    local equipment = types.Actor.getEquipment(self)
    local changed = false

    strippedOutfit = strippedOutfit or {}
    for slot, item in pairs(equipment) do
        if item and isOutfit(item) then
            strippedOutfit[slot] = item.recordId
            equipment[slot] = nil
            changed = true
        end
    end
    if changed then types.Actor.setEquipment(self, equipment) end
    if keepRunId then outfitKeptRun = tostring(keepRunId) end
end

local function outfitBack(equipment)
    outfitKeptRun = nil
    if not strippedOutfit then return false end
    local inv = types.Actor.inventory(self)
    for slot, recordId in pairs(strippedOutfit) do
        if equipment[slot] == nil then equipment[slot] = inv:find(recordId) end
    end
    strippedOutfit = nil
    return true
end

function PropManager.restoreOutfit()
    local equipment = types.Actor.getEquipment(self)
    if outfitBack(equipment) then types.Actor.setEquipment(self, equipment) end
end


local function takeOff(equipment, lent)
    local changed = false
    for slot, item in pairs(equipment) do
        if item and lent[string.lower(tostring(item.recordId or ""))] then
            equipment[slot] = nil
            changed = true
        end
    end
    return changed
end

local CLOTHING_SLOTS = { Pants = "Pants", Shoes = "Boots", Shirt = "Shirt", Belt = "Belt", Robe = "Robe",
    RGlove = "RightGauntlet", LGlove = "LeftGauntlet", Skirt = "Skirt", Ring = "LeftRing", Amulet = "Amulet" }


function PropManager.dress(recordIds)
    local slots, kinds = types.Actor.EQUIPMENT_SLOT, types.Clothing.TYPE
    local equipment, inventory = types.Actor.getEquipment(self), types.Actor.inventory(self)
    for _, recordId in ipairs(recordIds) do
        local kind = types.Clothing.record(recordId).type
        for name, slotName in pairs(CLOTHING_SLOTS) do
            local slot = slots[slotName]
            if kinds[name] == kind then
                if strippedOutfit then
                    strippedOutfit[slot] = recordId
                elseif not equipment[slot] then
                    equipment[slot] = inventory:find(recordId)
                end
            end
        end
    end
    if not strippedOutfit then types.Actor.setEquipment(self, equipment) end
end

function PropManager.outfitSaveState()
    return strippedOutfit
end

function PropManager.handsSaveState()
    return strippedHands
end

function PropManager.outfitKeptRun()
    return outfitKeptRun
end



function PropManager.endRun(runId, lentIds)
    local lent = {}
    for _, recordId in ipairs(lentIds or {}) do lent[string.lower(tostring(recordId))] = true end
    local equipment = types.Actor.getEquipment(self)
    local changed = takeOff(equipment, lent)
    changed = handsBack(equipment) or changed
    if not (outfitKeptRun and outfitKeptRun == tostring(runId)) then changed = outfitBack(equipment) or changed end
    if changed then types.Actor.setEquipment(self, equipment) end
end


function PropManager.restoreKeptOutfit()
    if outfitKeptRun then PropManager.restoreOutfit() end
end

local function loadedSlots(saved)
    if type(saved) ~= "table" then return nil end
    local slots = {}
    for slot, recordId in pairs(saved) do slots[tonumber(slot) or slot] = recordId end
    return next(slots) ~= nil and slots or nil
end

function PropManager.loadOutfitState(saved, keptRun, hands)
    outfitKeptRun = type(keptRun) == "string" and keptRun or nil
    strippedOutfit, strippedHands = loadedSlots(saved), loadedSlots(hands)
end




function PropManager.reconcileSequenceProps()
    local activeRunId = SequenceRunQuery.owningRunIdForNpc(self.id)
    VfxPropManager.cleanupOtherRuns(activeRunId)
    if activeRunId then return end
    local equipment = types.Actor.getEquipment(self)
    local orphaned = takeOff(equipment, SequenceCleanupEquipment.get())
    local armed = handsBack(equipment)
    local dressed = not outfitKeptRun and outfitBack(equipment)
    if orphaned or armed or dressed then types.Actor.setEquipment(self, equipment) end
    if orphaned then
        PCLog.debug("[PropManager] cleared orphaned sequence equipment npc=%s", tostring(self.recordId))
    end
end

return PropManager
