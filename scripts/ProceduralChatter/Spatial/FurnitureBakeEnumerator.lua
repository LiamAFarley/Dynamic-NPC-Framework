

local util                     = require("openmw.util")
local world                    = require("openmw.world")
local FurnitureProfiles        = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local ProfileDataLoader        = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local PCLog                    = require("scripts.ProceduralChatter.Shared.PCLog")
local SpatialCounters          = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity          = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialBakeStore         = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local FurnitureBakeCodec       = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local FurnitureBakeQueue       = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")
local CellSnapshot             = require("scripts.ProceduralChatter.Shared.CellSnapshot")







local MAX_BAKE_DESCRIPTORS_PER_CELL = 512



local lastEnqueuedFurnitureCellKey = nil

local SeatTargets = require("scripts.ProceduralChatter.Shared.SeatTargets")
local seatTypeOf = require("scripts.ProceduralChatter.Shared.FurnitureProfileFallbacks").inferSeatType
local BACKED = { backed_chair = true, single_seat_bench = true }

local function seatTargetContext(stool, layout)
    local row = SeatTargets.forSeat(layout, stool)
    return SeatTargets.hash(row.bar, row.surface), row.bar and row.bar.id, row.surface and row.surface.id
end




local function bakedRowStatus(kind, cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    local row, status
    if kind == "seat" then
        row, status = SpatialBakeStore.getSeat(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    else
        row, status = SpatialBakeStore.getBed(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    end
    if row then return "hit" end
    return status or "miss"
end

local function placementAlreadyLearned(status)
    return status == "hit" or status == "rejected"
end

local NOT_A_WORK_SURFACE = { "barrel", "barstool" }



local function workSurfaces(snap)
    local byId, ordered, kinds = {}, {}, {}
    local function add(list, kind)
        for i = 1, #(list or {}) do
            local obj = list[i]
            local id = obj and obj.position and tostring(obj.id)
            if id and not byId[id] then
                local recordId = string.lower(tostring(obj.recordId or ""))
                local skip = false
                for _, word in ipairs(NOT_A_WORK_SURFACE) do
                    if recordId:find(word, 1, true) then skip = true end
                end
                if not skip then
                    kinds[id] = kind
                    byId[id] = obj
                    ordered[#ordered + 1] = obj
                end
            end
        end
    end
    add(snap.bars, "counter")
    add(snap.censusObjects.counters, "counter")
    add(snap.tables, "table")
    return byId, ordered, kinds
end



local function collectWorkSpotDescriptors(snap, cellKey, push)
    local _, ordered, kinds = workSurfaces(snap)
    local learned = {}
    local row = SpatialBakeStore.getWorkSpots(cellKey)
    for _, entry in ipairs(row and row.canonical.objects or {}) do learned[entry.objectId] = true end
    for i = 1, #ordered do
        local obj = ordered[i]
        local objectId = tostring(obj.id)
        if not learned[objectId] then
            local identity = SpatialIdentity.workSpotObjectKey(cellKey, objectId)
            if not push({
                cellKey = cellKey,
                objectId = objectId,
                recordId = obj.recordId,
                interaction = "workSpot",
                surface = kinds[objectId],
                identity = identity,
                placementKey = SpatialIdentity.entryKey("workSpot", identity),
            }) then break end
        end
    end
end




local function collectFurnitureDescriptors(cell, cellKey)
    local snap = CellSnapshot.build(cell, "FurnitureBakeEnumerator.collectFurnitureDescriptors",
        { seats = true, beds = true, bars = true, tables = true, censusObjects = true })
    if not snap then return nil, false end
    local descriptors = {}
    local truncated = false
    local function push(descriptor)
        if #descriptors >= MAX_BAKE_DESCRIPTORS_PER_CELL then
            truncated = true
            return false
        end
        descriptors[#descriptors + 1] = descriptor
        return true
    end

    local layout = SeatTargets.layout(snap)

    local faced = {}
    if not cell.isExterior then
        for _, seat in ipairs(require("scripts.ProceduralChatter.Managers.SermonAudience").facedSeats(cell, cellKey)) do
            faced[seat.objectId] = faced[seat.objectId] or {}
            table.insert(faced[seat.objectId], seat)
        end
    end
    for i = 1, #snap.seats do
        if truncated then break end
        local stool = snap.seats[i]

        if stool and stool.position and (stool.rotation * util.vector3(0, 0, 1)).z >= 0.7 then
            local slots, profile = FurnitureProfiles.getSlots(stool, "sit")
            if profile and slots and #slots > 0 then
                local profileId = tostring(profile.profileId or "")
                local targetHash, barTargetId, tableTargetId = seatTargetContext(stool, layout)
                local objectId = tostring(stool.id)
                local named = ProfileDataLoader.namesObject(objectId)
                local function add(slotIndex, hash, facePoint)
                    local status = bakedRowStatus("seat", cellKey, objectId, "sit", profileId, slotIndex, hash)

                    if truncated or status == "hit" or (status == "rejected" and not named) then return end
                    local identity = FurnitureBakeCodec.seatIdentity(cellKey, objectId, "sit", profileId, slotIndex, hash)
                    push({
                        cellKey = cellKey,
                        objectId = objectId,
                        recordId = stool.recordId,
                        interaction = "sit",
                        profileId = profileId,
                        slotIndex = slotIndex,
                        slotId = slots[slotIndex] and slots[slotIndex].slotId or nil,
                        targetHash = hash,
                        barTargetId = barTargetId,
                        tableTargetId = tableTargetId,
                        facePoint = facePoint,
                        named = named or nil,
                        identity = identity,
                        placementKey = SpatialIdentity.entryKey("seat", identity),
                    })
                end
                for s = 1, #slots do add(s, targetHash) end

                if not BACKED[profile.seatType or seatTypeOf(stool.recordId)] then
                    for _, seat in ipairs(faced[objectId] or {}) do
                        if slots[seat.slotIndex] then
                            add(seat.slotIndex, targetHash .. SeatTargets.facingKey(seat.facing), seat.facing)
                        end
                    end
                end
            end
        end
    end

    for i = 1, #snap.beds do
        if truncated then break end
        local bed = snap.beds[i]
        if bed and bed.position then
            local slots, profile = FurnitureProfiles.getSlots(bed, "sleep")




            local profileId = profile and tostring(profile.profileId or "") or ""
            local objectId = tostring(bed.id)
            for s = 1, math.max(1, slots and #slots or 0) do
                local status = bakedRowStatus("bed", cellKey, objectId, "sleep", profileId, s, nil)
                if not placementAlreadyLearned(status) then
                    local identity = FurnitureBakeCodec.bedIdentity(
                        cellKey, objectId, "sleep", profileId, s, nil)
                    if not push({
                        cellKey = cellKey,
                        objectId = objectId,
                        recordId = bed.recordId,
                        interaction = "sleep",
                        profileId = profileId,
                        slotIndex = s,
                        slotId = slots and slots[s] and slots[s].slotId or nil,
                        identity = identity,
                        placementKey = SpatialIdentity.entryKey("bed", identity),
                    }) then break end
                end
            end
        end
    end

    if not truncated and not cell.isExterior then collectWorkSpotDescriptors(snap, cellKey, push) end
    return descriptors, truncated
end





local function enqueueFurnitureDescriptorsForCell(cell, priority)
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end
    local descriptors, truncated = collectFurnitureDescriptors(cell, cellKey)
    if not descriptors then return nil, "cell_snapshot_failed" end
    local queued, skipped = 0, 0
    for i = 1, #descriptors do
        local result = FurnitureBakeQueue.request(descriptors[i], priority)
        if result and result.queued then
            queued = queued + 1
        elseif result and result.duplicate then
            skipped = skipped + 1
        else
            skipped = skipped + 1
        end
    end
    if truncated then FurnitureBakeQueue.noteTruncatedCell() end
    PCLog.debug("[global] proactive furniture enqueue cell='%s' eligible=%d queued=%d skipped=%d depth=%d",
        tostring(cellKey), #descriptors, queued, skipped, FurnitureBakeQueue.depth())
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("spatialBakeQueue.enumerated", #descriptors)
        SpatialCounters.add("spatialBakeQueue.queued", queued)
    end
    return queued, nil, { cellKey = cellKey, eligible = #descriptors, queued = queued,
        skipped = skipped, truncated = truncated, depth = FurnitureBakeQueue.depth() }
end




local function enqueueFurnitureBakeForCell(cell)
    if not cell then return 0 end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey or cellKey == lastEnqueuedFurnitureCellKey then return 0 end
    lastEnqueuedFurnitureCellKey = cellKey
    local queued = enqueueFurnitureDescriptorsForCell(cell, FurnitureBakeQueue.PRIORITY_PROACTIVE)
    return queued or 0
end





local function enqueueFurnitureBakeForInterface(opts)
    opts = opts or {}
    local players = world.players
    local player = players and players[1]
    local cell = player and player.cell
    if not cell then return nil, "no_player_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end
    local priority = opts.priority

    if opts.objectId == nil and opts.oneEligible == true then



        local descriptors = collectFurnitureDescriptors(cell, cellKey)
        if not descriptors or #descriptors == 0 then return nil, "no_eligible" end
        local result, err, reason = FurnitureBakeQueue.request(descriptors[1], priority)
        if not result then return nil, err or "request_failed", reason end
        return {
            cellKey = cellKey,
            eligible = #descriptors,
            queued = result.queued and 1 or 0,
            skipped = result.duplicate and 1 or 0,
            duplicate = result.duplicate == true,
            priority = result.priority,
            depth = result.depth,
        }
    end

    if opts.objectId == nil then
        local queued, err, detail = enqueueFurnitureDescriptorsForCell(cell, priority)
        if not queued then return nil, err end
        detail.priority = priority or FurnitureBakeQueue.PRIORITY_PROACTIVE
        return detail
    end

    local objectId = tostring(opts.objectId)
    local obj = world.getObjectByFormId("FormId:" .. objectId)
    if not obj or not obj:isValid() then return nil, "object_not_loaded" end
    local interaction = opts.interaction == "sleep" and "sleep" or "sit"
    local slots, profile = FurnitureProfiles.getSlots(obj, interaction)
    if not profile and interaction ~= "sleep" then return nil, "no_profile" end
    local profileId = tostring(opts.profileId or (profile and profile.profileId) or "")
    local slotIndex = math.floor(tonumber(opts.slotIndex) or 1)
    if slotIndex < 1 then slotIndex = 1 end
    local targetHash = opts.targetHash
    local barTargetId, tableTargetId = nil, nil
    if interaction == "sit" then
        local snap = CellSnapshot.build(cell, "FurnitureBakeEnumerator.interfaceEnqueue", { bars = true, tables = true })
        if snap then
            local computedHash, barId, tableId = seatTargetContext(obj, SeatTargets.layout(snap))
            targetHash = targetHash or computedHash
            barTargetId, tableTargetId = barId, tableId
        end
    end
    local identity
    if interaction == "sleep" then
        identity = FurnitureBakeCodec.bedIdentity(cellKey, objectId, "sleep", profileId, slotIndex, nil)
    else
        identity = FurnitureBakeCodec.seatIdentity(cellKey, objectId, "sit", profileId, slotIndex, targetHash)
    end
    local descriptor = {
        cellKey = cellKey,
        objectId = objectId,
        recordId = obj.recordId,
        interaction = interaction,
        profileId = profileId,
        slotIndex = slotIndex,
        slotId = opts.slotId or (slots and slots[slotIndex] and slots[slotIndex].slotId)
            or (slots and slots[1] and slots[1].slotId) or nil,
        targetHash = interaction == "sit" and targetHash or nil,
        barTargetId = barTargetId,
        tableTargetId = tableTargetId,
        identity = identity,
        placementKey = SpatialIdentity.entryKey(interaction == "sleep" and "bed" or "seat", identity),
    }
    local result, err, reason = FurnitureBakeQueue.request(descriptor, priority)
    if not result then return nil, err or "request_failed", reason end
    return {
        cellKey = cellKey,
        eligible = 1,
        queued = result.queued and 1 or 0,
        skipped = result.duplicate and 1 or 0,
        duplicate = result.duplicate == true,
        priority = result.priority,
        depth = result.depth,
    }
end

return {
    enqueueForCell = enqueueFurnitureBakeForCell,
    enqueueForInterface = enqueueFurnitureBakeForInterface,
    resetRuntimeState = function() lastEnqueuedFurnitureCellKey = nil end,
}
