










local world = require('openmw.world')
local storage = require('openmw.storage')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")

local HeldAssets = {}

local section = storage.globalSection("PC_SequenceLedger")
local PREFIX = "hold:"
local RESTOCK = "restock:"

local function key(npcId)
    return PREFIX .. tostring(npcId)
end

local function readRecord(npcId)
    local record = section:getCopy(key(npcId))
    if type(record) == "table" then return record end
    return nil
end

local function writeRecord(npcId, record)
    if #(record.objects or {}) == 0 and not record.seat then
        section:set(key(npcId), nil)
    else
        section:set(key(npcId), record)
    end
end

local function eachRecord()
    local out = {}
    for k, record in pairs(section:asTable()) do
        local name = tostring(k)
        if type(record) == "table" and name:sub(1, #PREFIX) == PREFIX then
            out[name:sub(#PREFIX + 1)] = record
        end
    end
    return out
end

local function resolve(objectId)
    local obj = world.getObjectByFormId("FormId:" .. tostring(objectId))
    if obj and obj:isValid() then return obj end
    return nil
end





function HeldAssets.disable(npcId, runId, scope, objectId, recordId)
    local obj = resolve(objectId)
    if not obj then return false, "object_unresolved" end
    local record = readRecord(npcId) or { objects = {} }
    local known = false
    for _, entry in ipairs(record.objects) do
        if tostring(entry.objectId) == tostring(objectId) then known = true end
    end
    if not known then
        record.objects[#record.objects + 1] = {
            objectId = tostring(objectId),
            recordId = tostring(recordId or obj.recordId or ""),
            scope = scope == "run" and "run" or "routine",
            runId = scope == "run" and runId or nil,
        }
        writeRecord(npcId, record)
    end
    obj.enabled = false
    PCLog.info("[SequenceHeldAssets] npc=%s disabled object=%s record=%s scope=%s",
        tostring(npcId), tostring(objectId), tostring(recordId), tostring(scope))
    return true
end


local function takeRunEntry(runId, objectId)
    for npcId, record in pairs(eachRecord()) do
        for i, entry in ipairs(record.objects or {}) do
            if entry.scope == "run" and tostring(entry.runId) == tostring(runId)
                and tostring(entry.objectId) == tostring(objectId) then
                table.remove(record.objects, i)
                return entry, npcId, record
            end
        end
    end
    return nil
end


function HeldAssets.enableHeld(runId, objectId)
    local entry, npcId, record = takeRunEntry(runId, objectId)
    if not entry then return false, "object_not_held" end
    local obj = resolve(objectId)
    if obj then obj.enabled = true end
    writeRecord(npcId, record)
    return true
end



function HeldAssets.restockLater(runId, objectId, hours)
    local entry, npcId, record = takeRunEntry(runId, objectId)
    if not entry then return false, "object_not_held" end
    local obj = resolve(objectId)
    section:set(RESTOCK .. tostring(objectId), {
        objectId = tostring(objectId),
        recordId = entry.recordId,
        cellKey = obj and NPCState.currentCellNameForProfile(obj) or nil,
        restockAt = world.getGameTime() + hours * 3600,
    })
    writeRecord(npcId, record)
    PCLog.info("[SequenceHeldAssets] sold object=%s record=%s restock in %gh", tostring(objectId),
        tostring(entry.recordId), hours)
    return true
end




function HeldAssets.restockDue(now, playerCellKey)
    local due = {}
    for k, entry in pairs(section:asTable()) do
        local name = tostring(k)
        if name:sub(1, #RESTOCK) == RESTOCK and type(entry) == "table"
            and (tonumber(entry.restockAt) or 0) <= now then
            due[#due + 1] = { key = name, entry = entry }
        end
    end
    for _, item in ipairs(due) do
        local entry = item.entry
        local obj = resolve(entry.objectId)
        if not obj then
            if entry.cellKey == nil or entry.cellKey == playerCellKey then section:set(item.key, nil) end
        elseif obj.cell == nil or tostring(obj.recordId) ~= tostring(entry.recordId)
            or (entry.cellKey and NPCState.currentCellNameForProfile(obj) ~= entry.cellKey) then
            section:set(item.key, nil)
        elseif NPCState.currentCellNameForProfile(obj) ~= playerCellKey then
            obj.enabled = true
            section:set(item.key, nil)
            PCLog.info("[SequenceHeldAssets] restocked object=%s record=%s", tostring(entry.objectId),
                tostring(entry.recordId))
        end
    end
end



function HeldAssets.holdSeat(npcId, runId)
    local record = readRecord(npcId) or { objects = {} }
    record.seat = { runId = runId }
    writeRecord(npcId, record)
end

local function enableEntries(record, keep)
    local remaining = {}
    for _, entry in ipairs(record.objects or {}) do
        local obj = not keep(entry) and resolve(entry.objectId) or nil
        if obj then
            obj.enabled = true
            PCLog.info("[SequenceHeldAssets] enabled object=%s record=%s", tostring(entry.objectId),
                tostring(entry.recordId))
        else
            remaining[#remaining + 1] = entry
        end
    end
    record.objects = remaining
end


function HeldAssets.releaseRun(runId)
    for npcId, record in pairs(eachRecord()) do
        local touched = false
        for _, entry in ipairs(record.objects or {}) do
            if entry.scope == "run" and tostring(entry.runId) == tostring(runId) then touched = true end
        end
        if touched then
            enableEntries(record, function(entry)
                return not (entry.scope == "run" and tostring(entry.runId) == tostring(runId))
            end)
            writeRecord(npcId, record)
        end
    end
end




function HeldAssets.releaseOwner(npcId)
    local record = readRecord(npcId)
    if not record then return nil end
    enableEntries(record, function() return false end)
    local seat = record.seat
    record.seat = nil
    writeRecord(npcId, record)
    return seat
end

local function ownerLive(npcId)
    return SequenceRoutineHold.isHeld(npcId) or #SequenceRunStore.listByNpc(npcId) > 0
end




function HeldAssets.reconcile(releaseSeat)
    for npcId, record in pairs(eachRecord()) do
        if ownerLive(npcId) then
            local runScoped = false
            for _, entry in ipairs(record.objects or {}) do
                if entry.scope == "run" and not SequenceRunStore.get(entry.runId) then runScoped = true end
            end
            if runScoped then
                enableEntries(record, function(entry)
                    return not (entry.scope == "run" and not SequenceRunStore.get(entry.runId))
                end)
                writeRecord(npcId, record)
            end
        else
            local seat = HeldAssets.releaseOwner(npcId)
            if seat then releaseSeat(npcId, seat) end
        end
    end
end



function HeldAssets.returnAll(load)
    for npcId in pairs(eachRecord()) do HeldAssets.releaseOwner(npcId) end
    for k, entry in pairs(section:asTable()) do
        local name = tostring(k)
        if name:sub(1, #RESTOCK) == RESTOCK then
            local obj = resolve(entry.objectId)
            if not obj then
                load(entry.cellKey)
                obj = resolve(entry.objectId)
            end
            if obj and tostring(obj.recordId) == tostring(entry.recordId) then obj.enabled = true end
            section:set(name, nil)
        end
    end
end

function HeldAssets.list()
    local out = {}
    for npcId, record in pairs(eachRecord()) do
        out[#out + 1] = { npcId = npcId, objects = record.objects, seat = record.seat }
    end
    table.sort(out, function(a, b) return a.npcId < b.npcId end)
    return out
end

return HeldAssets
