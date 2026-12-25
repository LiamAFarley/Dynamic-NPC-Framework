




local core = require('openmw.core')
local types = require('openmw.types')
local selfActor = require('openmw.self')
local PropManager = require("scripts.ProceduralChatter.Local.PropManager")

local PropEquip = {}
PropEquip.__index = PropEquip

function PropEquip.new()
    return setmetatable({ finished = false }, PropEquip)
end

local function isEquipped(recordId)
    local wanted = string.lower(recordId)
    local equipment = types.Actor.getEquipment(selfActor)
    for _, item in pairs(equipment) do
        if item and string.lower(tostring(item.recordId or "")) == wanted then
            return true
        end
    end
    return false
end

function PropEquip:start(ctx, payload)
    local recordId = payload.recordId
    if type(recordId) ~= "string" or recordId == "" then
        return nil, "missing_record_id"
    end
    self.recordId = recordId
    self.deadline = core.getSimulationTime() + (tonumber(payload.timeout) or 4)
    if recordId == "@hands" then
        PropManager.restoreHands()
        return true
    end
    if recordId == "@outfit" then
        PropManager.restoreOutfit()
        return true
    end
    PropManager.equipProp(recordId, {
        runId = payload.runId,
        actionId = payload.stepActionId or payload.actionId,
        dispatchGeneration = payload.dispatchGeneration,
    })
    return true
end

function PropEquip:update(now)
    if self.recordId == "@hands" or self.recordId == "@outfit" then
        self.finished = true
        return "done"
    end
    if isEquipped(self.recordId) then
        self.finished = true
        return "done"
    end
    if now > self.deadline then
        return "failed", "equip_not_confirmed"
    end
    return "running"
end

function PropEquip:stop() end

return PropEquip
