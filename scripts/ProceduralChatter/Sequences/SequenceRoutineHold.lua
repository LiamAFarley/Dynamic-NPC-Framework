








local storage = require('openmw.storage')
local core = require('openmw.core')

local SequenceRoutineHold = {}

local section = storage.globalSection("PC_SequenceRoutineHold")

local CACHE_TTL = 0.5
local cache = { at = -1.0e9, held = nil }

local function heldSet()
    local now = core.getSimulationTime()
    if cache.held and (now - cache.at) < CACHE_TTL then
        return cache.held
    end
    local held = {}
    local entries = section:asTable()
    for key, entry in pairs(entries) do
        if type(entry) == "table" then
            local expiresAt = tonumber(entry.expiresAt) or 0
            if expiresAt > now then
                held[tostring(key)] = entry
            end
        end
    end
    cache.at = now
    cache.held = held
    return held
end


function SequenceRoutineHold.isHeld(npcId)
    if not npcId then return false end
    return heldSet()[tostring(npcId)] ~= nil
end


function SequenceRoutineHold.get(npcId)
    if not npcId then return nil end
    return heldSet()[tostring(npcId)]
end


function SequenceRoutineHold.set(npcId, info)
    if not npcId or type(info) ~= "table" then return end
    section:set(tostring(npcId), {
        token = info.token,
        definitionId = info.definitionId,
        expiresAt = tonumber(info.expiresAt) or (core.getSimulationTime() + 60),

        pendingClaim = info.pendingClaim == true or nil,
    })
    cache.at = -1.0e9
    cache.held = nil
end


function SequenceRoutineHold.clear(npcId)
    if not npcId then return end
    if section:get(tostring(npcId)) == nil then return end
    section:set(tostring(npcId), nil)
    cache.at = -1.0e9
    cache.held = nil
end

function SequenceRoutineHold.reset()
    cache.at = -1.0e9
    cache.held = nil
end

return SequenceRoutineHold
