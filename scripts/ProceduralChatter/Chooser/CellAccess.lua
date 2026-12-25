






local storage = require('openmw.storage')

local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
local SeatPolicy = require("scripts.ProceduralChatter.Shared.SeatPolicy")
local SeatTargets = require("scripts.ProceduralChatter.Shared.SeatTargets")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local CellAccess = {}

local PARTS = { "seats", "work" }
local PART_OF_KIND = { seat = "seats", workSpots = "work" }

local bakeSection = storage.globalSection("PC_SpatialBakeCache")
local views = {}
local dirty = {}
local expectedVersion = 0
local revision = 0


local function keyOf(cellKey, cell)
    local worldSpace = cell and cell.isExterior and tostring(cell.worldSpaceId or "") or ""
    return string.lower(cellKey) .. "|" .. string.lower(worldSpace)
end

local function markRoom(cellKey, part, entryKey)
    local lower = string.lower(cellKey)
    for key, view in pairs(views) do
        if string.lower(view.cellKey) == lower then
            dirty[key] = dirty[key] or {}
            local parts = dirty[key]

            if part == "seats" and entryKey and parts.seats ~= true then
                parts.seats = parts.seats or {}
                parts.seats[entryKey] = true
            else
                parts[part] = true
            end
        end
    end
end

local function invalidateAll()
    for key in pairs(views) do dirty[key] = { seats = true, work = true, all = true } end
end

local function checkVersion(observed)
    local version = bakeSection:get("v") or 0
    if version ~= expectedVersion and not (observed and version == expectedVersion + 1) then
        invalidateAll()
    end
    expectedVersion = version
end

local function markDirty(kind, cellKey, reason, entryKey)
    checkVersion(reason ~= "meta" and kind ~= "binding")
    if reason == "meta" then invalidateAll() end
    if reason == "meta" or reason == "evidence" then return end
    local part = PART_OF_KIND[kind]
    if not part or type(cellKey) ~= "string" then return end
    markRoom(cellKey, part, entryKey)
end

SpatialBakeStore.observe(markDirty)

function CellAccess.resetRuntimeState()
    views, dirty, expectedVersion, revision = {}, {}, 0, 0
end

local function buildSeats(view, changes)
    local changed = type(changes) == "table" and changes or nil
    local byKey = changed and view.seatsByKey or {}
    if changed then
        for key in pairs(changed) do byKey[key] = nil end
    end
    local seats, seen = {}, {}
    local rows = SpatialBakeStore.servableRows("seat", view.cellKey, changed)
    for _, row in ipairs(rows) do
        local placement = FurnitureBakeCodec.decodeSeat(row)
        if placement and placement.exit and not SeatTargets.facingOf(placement.targetHash) then
            local object = placement.object
            local objectId = tostring(object.objectId)
            local slotIndex = tonumber(placement.slotIndex) or 1
            byKey[SpatialIdentity.entryKey("seat", row.identity)] = {
                candidateId = row.identity, objectId = objectId, slotIndex = slotIndex,
                position = object.position,
                ident = SeatPolicy.identity(placement.profileId, object.recordId, object.model),
                snapshot = SittingSeatUtils.bakedSeatIntent(row, placement),
            }
        end
    end


    view.seatsByKey = byKey
    local keys = {}
    for key in pairs(byKey) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local seat = byKey[key]
        local slot = seat.objectId .. "#" .. seat.slotIndex
        if not seen[slot] then
            seen[slot] = true
            seats[#seats + 1] = seat
        end
    end
    view.seats = seats
    if WorkCounters.on then WorkCounters.add("access.seats", #rows) end
end

local function buildWork(view)
    local row, status = FurnitureBakeCodec.readWorkSpotsRow(bakeSection, view.cellKey,
        SpatialBakeStore.getMeta())
    view.workObjects = row and row.canonical.objects or nil
    view.workStatus = status
    if WorkCounters.on then WorkCounters.add("access.work", view.workObjects and #view.workObjects or 0) end
end

local BUILD = { seats = buildSeats, work = buildWork }

local function build(view, parts)
    for _, part in ipairs(PARTS) do
        if parts[part] then BUILD[part](view, parts[part]) end
    end
    revision = revision + 1
    view.revision = revision
    local geometry = view.geometry
    if not geometry then return end
    if parts.all then
        view.geometry = nil
        return
    end


    for _, byZ in pairs(geometry.sizes) do
        for _, size in pairs(byZ) do
            if parts.seats then size.seats = {} end
            if parts.work then size.lean = {} end
        end
    end
end

local function refreshView(key, view)
    local parts = dirty[key]
    if parts then

        if type(parts.seats) == "table" and SpatialBakeStore.syncSessionFingerprints() then
            parts = dirty[key]
        end
        dirty[key] = nil
        build(view, parts)
    end
end



function CellAccess.syncData()
    SpatialBakeStore.syncSessionFingerprints()
end



function CellAccess.refresh(cellKey)
    checkVersion(false)
    if cellKey then
        local lower = string.lower(cellKey)
        for key, view in pairs(views) do
            if string.lower(view.cellKey) == lower then refreshView(key, view) end
        end
    else
        for key, view in pairs(views) do refreshView(key, view) end
    end
end

function CellAccess.view(cell)
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil end
    local key = keyOf(cellKey, cell)
    local view = views[key]
    if view then
        checkVersion(false)
        refreshView(key, view)
        return view
    end
    checkVersion(false)
    view = { cell = cell, cellKey = cellKey }
    views[key] = view
    build(view, { seats = true, work = true, all = true })
    if WorkCounters.on then WorkCounters.add("access.build") end
    return view
end


function CellAccess.retain(keep)
    for key, view in pairs(views) do
        if not SpatialIdentity.inNeighbourhood(view.cellKey, keep) then
            views[key] = nil
            dirty[key] = nil
        end
    end
end




function CellAccess.geometry(view, sequenceRevision)
    local geometry = view.geometry
    if not geometry or geometry.sequenceRevision ~= sequenceRevision then
        geometry = { sequenceRevision = sequenceRevision, sizes = {} }
        view.geometry = geometry
    end
    return geometry
end



function CellAccess.sizeEntry(geometry, sxy, sz)
    local byZ = geometry.sizes[sxy]
    if not byZ then
        byZ = {}
        geometry.sizes[sxy] = byZ
    end
    local size = byZ[sz]
    if not size then
        size = { seats = {}, lean = {}, fits = {} }
        byZ[sz] = size
    end
    return size
end




function CellAccess.targetMatches(view, targetDef)
    local room = RoomView.peek(view.cell, "CellAccess.targetMatches")
    if not room then return nil end
    if view.targetsRoom ~= room then view.targetsRoom, view.matches = room, {} end
    local matches = view.matches[targetDef]
    if matches == nil then
        matches = require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")
            .presenceMatches(targetDef, room)
        view.matches[targetDef] = matches
    end
    return matches
end



function CellAccess.firstLive(view, matches)
    for _, match in ipairs(matches) do
        if WorkCounters.on then WorkCounters.add("lookup.id") end
        local obj = RoomView.resolve(view.targetsRoom, match.facts, true)
        if obj then return obj end
    end
    return nil
end

return CellAccess
