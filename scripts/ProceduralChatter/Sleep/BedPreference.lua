





local storage = require('openmw.storage')
local types = require('openmw.types')
local world = require('openmw.world')
local BedRegistry = require('scripts.ProceduralChatter.Sleep.BedRegistry')
local Identity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local SleepConfig = require('scripts.ProceduralChatter.Sleep.Config')
local BedPose = require('scripts.ProceduralChatter.Sleep.BedPose')
local bindings = storage.globalSection('PC_SpatialBindings')
local BedPreference = {}
local function key(npcId, cell)
    local cellKey = Identity.normalizeCellKey(cell)
    if cellKey then return 'sleepBed|' .. tostring(npcId) .. '|' .. cellKey end
end
function BedPreference.get(npcId, cell)
    local k = key(npcId, cell)
    return k and bindings:getCopy(k) or nil
end
local function pickBlock(npcId, cellKey, objectId)
    local count = SleepConfig.bedtimeBlocks()
    local load, mates = {}, {}
    for k, row in pairs(bindings:asTable()) do
        if tostring(k):sub(1, 9) == 'sleepBed|' and row.cellKey == cellKey and row.npcId ~= tostring(npcId) then
            local block = tonumber(row.block)
            if block and block < count then
                load[block] = (load[block] or 0) + 1
                if tostring(row.objectId) == objectId then mates[#mates + 1] = block end
            end
        end
    end
    local bed = world.getObjectByFormId('FormId:' .. objectId)
    local bunk = bed and bed:isValid() and BedPose.isBunk(bed)
    if not bunk and mates[1] then return mates[1] end
    local taken = {}
    if bunk then for _, block in ipairs(mates) do taken[block] = true end end
    local best
    for block = 0, count - 1 do
        if not taken[block] and (not best or (load[block] or 0) < (load[best] or 0)) then best = block end
    end
    return best or 0
end

function BedPreference.rememberId(npcId, cell, objectId, slotIndex)
    local k = key(npcId, cell)
    if not k then return end
    local cellKey = Identity.normalizeCellKey(cell)
    objectId = tostring(objectId)
    local previous = bindings:getCopy(k)
    local block = previous and previous.objectId == objectId and tonumber(previous.block) or nil
    if not block or block >= SleepConfig.bedtimeBlocks() then block = pickBlock(npcId, cellKey, objectId) end
    bindings:set(k, {
        objectId = objectId, slotIndex = slotIndex, block = block,
        npcId = tostring(npcId), cellKey = cellKey,
    })
end


local function ownerGone(npcId, cellKey)
    local npc = require('scripts.ProceduralChatter.Shared.ScheduleUtils').findNpcByFormId(npcId)
    if not npc then return false end
    if types.Actor.isDead(npc) or not npc.enabled then return true end
    return Identity.normalizeCellKey(npc.cell) ~= cellKey
        and require('scripts.ProceduralChatter.Managers.Blacklist').isQuestLocked(npc, world.players[1])
end


function BedPreference.releaseAll(npcId)
    npcId = tostring(npcId)
    for k, row in pairs(bindings:asTable()) do
        if tostring(k):sub(1, 9) == 'sleepBed|' and row.npcId == npcId then bindings:set(k, nil) end
    end
end



function BedPreference.pruneForCell(cell)
    local cellKey = Identity.normalizeCellKey(cell)
    if not cellKey then return end
    for k, row in pairs(bindings:asTable()) do
        if tostring(k):sub(1, 9) == 'sleepBed|' and row.cellKey == cellKey then
            local bed = world.getObjectByFormId('FormId:' .. tostring(row.objectId))
            if (bed and bed:isValid() and Identity.normalizeCellKey(bed.cell) == cellKey
                and not BedRegistry.isBedObject(bed)) or ownerGone(tostring(row.npcId), cellKey) then
                bindings:set(k, nil)
            end
        end
    end
end
function BedPreference.ownersForCell(cell)
    local cellKey = Identity.normalizeCellKey(cell)
    local owners = {}
    for k, row in pairs(bindings:asTable()) do
        if tostring(k):sub(1, 9) == 'sleepBed|' and row.cellKey == cellKey then
            local id = tostring(row.objectId)
            owners[id] = owners[id] or {}
            owners[id][tonumber(row.slotIndex) or 1] = tostring(row.npcId)
        end
    end
    return owners
end
return BedPreference
