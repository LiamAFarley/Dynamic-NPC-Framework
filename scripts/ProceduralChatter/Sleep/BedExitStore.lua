







local util         = require('openmw.util')
local storage      = require('openmw.storage')

local NPCState     = require("scripts.ProceduralChatter.State.NPCState")

local bedExitStore = storage.globalSection('PC_BedExits')
local bedExitCache = {}

local BedExitStore = {}

function BedExitStore.saveBedExit(bed, pos, rot)
    local key = tostring(bed.id)
    local fwd = rot * util.vector3(0, 1, 0)
    local yaw = math.atan2(fwd.x, fwd.y)
    bedExitCache[key] = { pos = pos, rot = rot }
    bedExitStore:set(key, { x = pos.x, y = pos.y, z = pos.z, yaw = yaw })
end

function BedExitStore.loadBedExit(bed)
    local key = tostring(bed.id)
    if bedExitCache[key] then
        return bedExitCache[key].pos, bedExitCache[key].rot
    end
    local data = bedExitStore:get(key)
    if not data then return nil, nil end
    local pos = util.vector3(data.x, data.y, data.z)
    local rot = util.transform.rotateZ(data.yaw or 0)
    bedExitCache[key] = { pos = pos, rot = rot }
    return pos, rot
end

function BedExitStore.yawFromRotation(rot)
    if not rot then return 0 end
    local fwd = rot * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

function BedExitStore.tableToVec3(pos)
    if not pos then return nil end
    if pos.x and pos.y and pos.z then
        return util.vector3(pos.x, pos.y, pos.z)
    end
    return nil
end



function BedExitStore.resolveWakeReturnAnchor(npc)
    local NPCState = require('scripts.ProceduralChatter.State.NPCState')
    require('scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator').resolveCellPosition(
        tostring(npc.id), NPCState.currentCellNameForProfile(npc), { npc = npc, existingOnly = true })
    local pos, yaw, source = require('scripts.ProceduralChatter.Shared.ReturnAnchor').resolve(npc)
    if not pos then return nil end
    return { x = pos.x, y = pos.y, z = pos.z, yaw = yaw, source = source }
end

function BedExitStore.resolveWakeReturnTarget(npc)
    local anchor = BedExitStore.resolveWakeReturnAnchor(npc)
    if not anchor then return nil end
    return util.vector3(anchor.x, anchor.y, anchor.z),
        anchor.yaw ~= nil and util.transform.rotateZ(anchor.yaw) or nil, anchor.source
end



function BedExitStore.resetRuntimeState()
    bedExitCache = {}
end

return BedExitStore
