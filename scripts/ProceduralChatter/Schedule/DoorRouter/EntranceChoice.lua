






local types = require('openmw.types')
local world = require('openmw.world')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local SpatialPlacementResolver = require('scripts.ProceduralChatter.Spatial.SpatialPlacementResolver')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local section = nil

local EntranceChoice = {}

local function store()
    section = section or require('openmw.storage').globalSection('PC_EntranceChoices')
    return section
end

local function keyFor(destCellName)
    local canonical = ScheduleUtils.canonicalIdentityString(destCellName)
    return canonical and string.lower(canonical)
end

local function leadsTo(door, destCellName)
    if not (door and door:isValid() and types.Door.objectIsInstance(door) and door.cell
        and door.cell.isExterior and types.Door.isTeleport(door)) then
        return false
    end
    local destCell = types.Door.destCell(door)
    return destCell ~= nil and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(destCell), destCellName)
end



function EntranceChoice.record(destCellName, door, approach, floorZ)
    local key = keyFor(destCellName)
    if not key or not leadsTo(door, destCellName) then return false end
    local point = approach and tonumber(approach.x) and tonumber(approach.y) and tonumber(approach.z)
        and { x = approach.x, y = approach.y, z = approach.z } or nil
    store():set(key, {
        doorId = tostring(door.id),
        approach = point,
        floorZ = tonumber(floorZ),
        epoch = SpatialPlacementResolver.currentEpoch(),
    })
    PCLog.debug("[EntranceChoice] dest='%s' door=%s approach=%s", tostring(destCellName),
        tostring(door.id), point and string.format("(%.0f,%.0f,%.0f)", point.x, point.y, point.z) or "none")
    return true
end




function EntranceChoice.get(destCellName)
    local key = keyFor(destCellName)
    local row = key and store():getCopy(key)
    if type(row) ~= 'table' or row.epoch ~= SpatialPlacementResolver.currentEpoch() or not row.doorId then
        return nil
    end
    local door = world.getObjectByFormId('FormId:' .. row.doorId)
    if not leadsTo(door, destCellName) then return nil end
    return door, row.approach, row.floorZ
end

return EntranceChoice
