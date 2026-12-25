




local storage = require('openmw.storage')
local json = require("scripts.ProceduralChatter.lib.json")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")

local FurnitureClaimIndex = {}

local bySlot = {}
local byNpc = {}

local function slotKey(objectId, slotIndex)
    return tostring(objectId) .. "#" .. tostring(tonumber(slotIndex) or 1)
end


function FurnitureClaimIndex.note(npcId, kind, objectId, slotIndex)
    local id = tostring(npcId)
    local rows = byNpc[id]
    local old = rows and rows[kind]
    if old then
        local owners = bySlot[old]
        local ids = owners[kind]
        ids[id] = nil
        if next(ids) == nil then owners[kind] = nil end
        if next(owners) == nil then bySlot[old] = nil end
        rows[kind] = nil
        if next(rows) == nil then byNpc[id] = nil end
    end
    if objectId == nil or tostring(objectId) == "" then return end
    local key = slotKey(objectId, slotIndex)
    rows = rows or {}
    byNpc[id] = rows
    rows[kind] = key
    local owners = bySlot[key] or {}
    bySlot[key] = owners
    local ids = owners[kind] or {}
    ids[id] = true
    owners[kind] = ids
end


function FurnitureClaimIndex.owner(objectId, slotIndex, exceptNpcId)
    local owners = bySlot[slotKey(objectId, slotIndex)]
    if not owners then return nil end
    local except = exceptNpcId and tostring(exceptNpcId)
    for kind, ids in pairs(owners) do
        for npcId in pairs(ids) do
            if npcId ~= except then return npcId, kind end
        end
    end
    return nil
end

local function noteSeat(npcId, seat)
    FurnitureClaimIndex.note(npcId, "seat", type(seat) == "table" and seat.stoolId or nil,
        type(seat) == "table" and seat.slotIndex or nil)
end

local function noteBed(npcId, bed)
    FurnitureClaimIndex.note(npcId, "bed", type(bed) == "table" and bed.bedId or nil,
        type(bed) == "table" and bed.slotIndex or nil)
end

function FurnitureClaimIndex.noteHold(npcId, row)
    FurnitureClaimIndex.note(npcId, "hold", type(row) == "table" and row.objectId or nil,
        type(row) == "table" and row.slotIndex or nil)
end

PCIntentStore.observe("assignedSeat", noteSeat)
PCIntentStore.observe("assignedBed", noteBed)

function FurnitureClaimIndex.reset()
    bySlot, byNpc = {}, {}
end


function FurnitureClaimIndex.rebuild()
    FurnitureClaimIndex.reset()
    for key, raw in pairs(storage.globalSection('PC_HTN_Assignments'):asTable()) do
        local npcId, field = tostring(key):match("^(.-)|(assigned%a+)$")
        if npcId and type(raw) == "string" and raw ~= "" then
            local value = json.decode(raw)
            if field == "assignedSeat" then noteSeat(npcId, value) elseif field == "assignedBed" then noteBed(npcId, value) end
        end
    end
    for npcId, row in pairs(storage.globalSection('PC_SeatHolds'):asTable()) do
        FurnitureClaimIndex.noteHold(npcId, row)
    end
end

return FurnitureClaimIndex
