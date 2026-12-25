

local core = require('openmw.core')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local ArrivalIntent = {}
function ArrivalIntent.isCurrent(intent, npc)
    if not intent then return false end
    local created = tonumber(intent.createdAt)
    local age = created and core.getSimulationTime() - created
    if not age or age < -1 or age > 300 then return false end
    local gameTime = tonumber(intent.gameTime)
    if gameTime then
        local elapsed = core.getGameTime() - gameTime
        if elapsed < -1 or elapsed > 3600 then return false end
    end
    if npc and intent.cellKey and string.lower(intent.cellKey)
        ~= string.lower(NPCState.currentCellNameForProfile(npc)) then return false end
    local pos = intent.slotPos
    return pos ~= nil and tonumber(pos.x) ~= nil and tonumber(pos.y) ~= nil and tonumber(pos.z) ~= nil
end
return ArrivalIntent
