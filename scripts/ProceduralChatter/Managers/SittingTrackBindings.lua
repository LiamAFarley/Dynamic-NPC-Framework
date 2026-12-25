







local world = require('openmw.world')
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SeatTargets = require("scripts.ProceduralChatter.Shared.SeatTargets")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local SittingTrackBindings = {}

local function liveChair(objectId)
    local chair = world.getObjectByFormId('FormId:' .. tostring(objectId))
    if not chair or not chair:isValid() or not chair.enabled then return nil end
    return chair
end



local function targetForRow(npc, row, cellKey)
    local placement, reason = FurnitureBakeCodec.decodeSeat(row)
    if not placement then return nil, 'decode:' .. tostring(reason) end
    local objectId = tostring(placement.object.objectId)
    local slotIndex = tonumber(placement.slotIndex) or 1
    local chair = liveChair(objectId)
    if not chair then return nil, 'missing_seat' end
    local matchOk, matchReason = FurnitureBakeCodec.matchesLiveSeat(row.canonical,
        SpatialPlacementResolver.liveObjectFacts(chair, 'sit', placement.profileId, slotIndex))
    if not matchOk then return nil, tostring(matchReason) end
    local conflict = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        .checkBakedSeatConflicts(npc.id, objectId, slotIndex, {})
    if conflict then return nil, conflict end
    local final = placement.final
    return { position = final.position, yaw = final.yaw, source = 'track_attend',
        seatBinding = { candidateId = row.identity, placementKey = SpatialIdentity.entryKey('seat', row.identity),
            cellKey = cellKey, objectId = objectId, slotIndex = slotIndex } }
end




function SittingTrackBindings.resolveTrackBinding(npc, cellKey, chair)
    cellKey = SpatialIdentity.normalizeCellKey(cellKey or npc.cell)
    if not cellKey then return nil, 'no_cell' end
    if not ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE then return nil, 'background_furniture_disabled' end
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return nil, 'sitting_disabled' end
    local rows, reason = SpatialBakeStore.findRowsForObject('seat', cellKey, chair.objectId,
        { slotIndex = tonumber(chair.slotIndex) or 1 })
    if not rows then return nil, 'no_seat_row:' .. tostring(reason) end
    local turned = chair.facing and SeatTargets.facingKey(chair.facing)
    local faced, plain = {}, {}
    for _, row in ipairs(rows) do
        local facing = SeatTargets.facingOf(row.canonical.targetHash)
        if not facing then plain[#plain + 1] = row elseif facing == turned then faced[#faced + 1] = row end
    end
    local why = 'no_seat_row'
    for _, list in ipairs({ faced, plain }) do
        for _, row in ipairs(list) do
            local target
            target, why = targetForRow(npc, row, cellKey)
            if target then return target end
        end
    end
    return nil, why
end



function SittingTrackBindings.reserveTrackBinding(npc, binding)
    if npc and Block.isBlocked(npc.id) then return false, 'foreign_control' end
    if not (npc and binding and binding.objectId) then return false, 'bad_binding' end
    local chair = liveChair(binding.objectId)
    if not chair then return false, 'missing_seat' end
    if not SittingSeatUtils.ensureSeatRegistered(chair) then return false, 'seat_not_registerable' end
    return FurnitureRegistry.reservePendingClaim(chair, npc.id, tonumber(binding.slotIndex) or 1)
end

function SittingTrackBindings.cancelPendingTrackBinding(npcId, binding)
    if not (binding and binding.objectId) then return false end
    FurnitureRegistry.releasePendingClaimById(tostring(binding.objectId), npcId, tonumber(binding.slotIndex) or 1)
    return true
end

return SittingTrackBindings
