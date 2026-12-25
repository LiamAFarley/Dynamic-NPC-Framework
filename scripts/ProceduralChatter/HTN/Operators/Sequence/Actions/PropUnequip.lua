




local core = require('openmw.core')
local types = require('openmw.types')
local selfActor = require('openmw.self')
local PropManager = require("scripts.ProceduralChatter.Local.PropManager")

local PropUnequip = {}
PropUnequip.__index = PropUnequip

function PropUnequip.new()
    return setmetatable({ finished = false }, PropUnequip)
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

function PropUnequip:start(ctx, payload)
    local recordId = payload.recordId
    if type(recordId) ~= "string" or recordId == "" then
        return nil, "missing_record_id"
    end
    self.recordId = recordId
    self.deadline = core.getSimulationTime() + (tonumber(payload.timeout) or 4)
    if recordId == "@hands" then
        PropManager.stripHands()
        return true
    end
    if recordId == "@outfit" then
        PropManager.stripOutfit(payload.keepAfterRun and payload.runId or nil)
        return true
    end
    PropManager.unequipProp(recordId)
    return true
end

function PropUnequip:update(now)
    if self.recordId == "@hands" or self.recordId == "@outfit" then
        self.finished = true
        return "done"
    end
    if not isEquipped(self.recordId) then
        self.finished = true
        return "done"
    end
    if now > self.deadline then
        return "failed", "unequip_not_confirmed"
    end
    return "running"
end

function PropUnequip:stop() end

return PropUnequip
