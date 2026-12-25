












local storage = require('openmw.storage')
local util = require('openmw.util')

local NPCState = require("scripts.ProceduralChatter.State.NPCState")

local ReturnAnchor = {}

local SECTION = 'PC_ReturnAnchors'

local function mirrorKey(npcId, cellKey)
    return tostring(npcId) .. "|" .. string.lower(tostring(cellKey))
end

local function yawOf(rot)
    if not rot then return nil end
    local fwd = rot * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

function ReturnAnchor.publish(npcId, cellKey, pos, yaw, source)
    if not (npcId and cellKey and pos) then return end
    storage.globalSection(SECTION):set(mirrorKey(npcId, cellKey), {
        x = pos.x, y = pos.y, z = pos.z, yaw = yaw, source = source,
    })
end


function ReturnAnchor.clear(npcId, cellKey)
    if not (npcId and cellKey) then return end
    local section = storage.globalSection(SECTION)
    if section:get(mirrorKey(npcId, cellKey)) then section:set(mirrorKey(npcId, cellKey), nil) end
end


function ReturnAnchor.resolve(npc)
    local current = NPCState.currentCellNameForProfile(npc)
    if not current then return nil end
    local cell, pos, rot = NPCState.loadNativeOrigin(npc)
    if (cell == nil or cell == "") and npc.cell and npc.cell.isExterior then cell = current end
    if pos and string.lower(tostring(cell or "")) == string.lower(current) then
        return pos, yawOf(rot), "native"
    end
    local row = storage.globalSection(SECTION):getCopy(mirrorKey(npc.id, current))
    if row and row.x and row.y and row.z then
        return util.vector3(row.x, row.y, row.z), tonumber(row.yaw), row.source or "baked_anchor"
    end
    return nil
end

return ReturnAnchor
