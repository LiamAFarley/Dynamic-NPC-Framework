
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local FrameMemo = require("scripts.ProceduralChatter.Shared.FrameMemo")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local core = require('openmw.core')
local storage = require('openmw.storage')
local json = require("scripts.ProceduralChatter.lib.json")

local PCIntentStore = {}
local store = storage.globalSection('PC_HTN_Assignments')
local readStore = FrameMemo.getter(store)

local INTENT_KEYS = {
    "assignedSeat",
    "assignedBed",
    "wakeRequest",
    "waitWrapUp",
    "hostile",
    "scheduleDeparture",
    "pendingArrivalWalk",
    "pendingTransitionWalk",
    "pendingExteriorTravel",
    "journeyWalk",
    "preActivityPos",
    "convPartner",
    "convReturn",
    "nativeWander",
    "scheduleWander",
    "sequenceAction",
    "seatedSequence",
    "sequenceReturn",

    "attend",

    "floorSleep",

    "leanHold",
}

local SCHEDULE_MOVEMENT_KEYS = {
    "journeyWalk",
    "scheduleDeparture",
    "pendingTransitionWalk",
    "pendingArrivalWalk",
    "pendingExteriorTravel",
}
PCIntentStore.SCHEDULE_MOVEMENT_KEYS = SCHEDULE_MOVEMENT_KEYS



local OWNER_KEYS = {
    "assignedSeat", "assignedBed", "wakeRequest", "waitWrapUp", "hostile",
    "scheduleDeparture", "pendingArrivalWalk", "pendingTransitionWalk", "pendingExteriorTravel", "journeyWalk",
    "convPartner", "convReturn",
    "sequenceAction", "seatedSequence", "sequenceReturn", "attend", "floorSleep", "leanHold",
}
PCIntentStore.OWNER_KEYS = OWNER_KEYS



function PCIntentStore.firstOwnerKey(intent, skipA, skipB, skipC)
    for i = 1, #OWNER_KEYS do
        local key = OWNER_KEYS[i]
        if intent[key] ~= nil and key ~= skipA and key ~= skipB and key ~= skipC then return key end
    end
    return nil
end

local function now()
    return core.getSimulationTime() or 0
end

local _cache = {}


local observers = {}


function PCIntentStore.observe(key, fn)
    local list = observers[key]
    if not list then
        list = {}
        observers[key] = list
    end
    list[#list + 1] = fn
end

local function notify(id, key, value)
    local list = observers[key]
    if not list then return end
    for i = 1, #list do list[i](id, value) end
end

local function storageKey(npcId, key)
    return tostring(npcId) .. "|" .. tostring(key)
end

local versionKeys, updatedAtKeys = {}, {}

local function versionKey(npcId)
    local id = tostring(npcId)
    local key = versionKeys[id]
    if not key then
        key = id .. "|version"
        versionKeys[id] = key
    end
    return key
end

local function updatedAtKey(npcId)
    local id = tostring(npcId)
    local key = updatedAtKeys[id]
    if not key then
        key = id .. "|updatedAt"
        updatedAtKeys[id] = key
    end
    return key
end

local function readVersion(npcId)
    return readStore(versionKey(npcId)) or 0
end

local function readUpdatedAt(npcId)
    return readStore(updatedAtKey(npcId)) or 0
end

local function readVersionAndUpdatedAt(npcId)
    local id = tostring(npcId)
    return readVersion(id), readUpdatedAt(id)
end

local ESCAPES = { ["\\"] = "\\\\", ["\""] = "\\\"", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local ESCAPE_PATTERN = "[\\\"\b\f\n\r\t]"

local function pushString(buf, n, value)
    value = tostring(value or "")
    if value:find(ESCAPE_PATTERN) then value = value:gsub(ESCAPE_PATTERN, ESCAPES) end
    buf[n + 1], buf[n + 2], buf[n + 3] = "\"", value, "\""
    return n + 3
end

local function isArrayTable(value)
    if type(value) ~= "table" then return false end
    local maxIndex = 0
    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
            return false
        end
        if key > maxIndex then maxIndex = key end
        count = count + 1
    end
    return count == maxIndex
end

local function byKeyString(a, b) return tostring(a) < tostring(b) end

local function sortedKeys(value)
    local keys = {}
    for key in pairs(value) do
        if type(key) == "string" or type(key) == "number" then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys, byKeyString)
    return keys
end



local encodeInto
encodeInto = function(buf, n, value)
    local valueType = type(value)
    if valueType == "nil" then
        buf[n + 1] = "null"
        return n + 1
    end
    if valueType == "boolean" then
        buf[n + 1] = value and "true" or "false"
        return n + 1
    end
    if valueType == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            buf[n + 1] = "null"
        else
            buf[n + 1] = tostring(value)
        end
        return n + 1
    end
    if valueType == "string" then return pushString(buf, n, value) end
    if valueType ~= "table" then

        local x, y, z = value.x, value.y, value.z
        if x ~= nil and y ~= nil and z ~= nil then
            return encodeInto(buf, n, { x = x, y = y, z = z })
        end
        buf[n + 1] = "null"
        return n + 1
    end

    if isArrayTable(value) then
        n = n + 1
        buf[n] = "["
        for index = 1, #value do
            if index > 1 then
                n = n + 1
                buf[n] = ","
            end
            n = encodeInto(buf, n, value[index])
        end
        buf[n + 1] = "]"
        return n + 1
    end

    n = n + 1
    buf[n] = "{"
    local empty = true
    local keys = sortedKeys(value)
    for i = 1, #keys do
        local key = keys[i]
        local mark = n
        if not empty then
            n = n + 1
            buf[n] = ","
        end
        n = pushString(buf, n, key)
        n = n + 1
        buf[n] = ":"
        local before = n
        n = encodeInto(buf, n, value[key])
        if n == before + 1 and buf[n] == "null" then
            n = mark
        else
            empty = false
        end
    end
    buf[n + 1] = "}"
    return n + 1
end

local encodeBuffer = {}
local function encodeValue(value)
    local n = encodeInto(encodeBuffer, 0, value)
    local encoded = table.concat(encodeBuffer, "", 1, n)
    for i = 1, n do encodeBuffer[i] = nil end
    return encoded
end

local function decodeValue(value)
    if type(value) ~= "string" or value == "" then return nil end
    return json.decode(value)
end

local function rawStored(npcId, key)
    return store:get(storageKey(tostring(npcId), key))
end

local DECLARED = {}
for _, key in ipairs(INTENT_KEYS) do DECLARED[key] = true end


local ABSENT = {}
local DECODED_NIL = {}


local function storedPresent(raw)
    return type(raw) == "string" and raw ~= "" and raw ~= "null"
end

local function copyValue(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copyValue(v) end
    return out
end

local function buildData(id, newVersion, newUpdatedAt)
    local data = {
        version = newVersion,
        updatedAt = newUpdatedAt,
    }
    for _, key in ipairs(INTENT_KEYS) do
        local value = decodeValue(store:get(storageKey(id, key)))
        if value ~= nil then data[key] = value end
    end
    return data
end



local function newEntry(version, updatedAt)
    return { version = version, updatedAt = updatedAt, raw = {}, decoded = {} }
end

local function refreshCache(id, newVersion, newUpdatedAt, data)
    local entry = newEntry(newVersion, newUpdatedAt)
    entry.data = data
    _cache[id] = entry
end


local function entryFor(id)
    local version, updatedAt = readVersionAndUpdatedAt(id)
    local entry = _cache[id]
    if entry and entry.version == version and entry.updatedAt == updatedAt then return entry end
    entry = newEntry(version, updatedAt)
    _cache[id] = entry
    return entry
end



local function privateValue(entry, id, key)
    local raw = store:get(storageKey(id, key))
    local mark = raw == nil and ABSENT or raw
    local decoded = entry.decoded[key]
    if decoded ~= nil and entry.raw[key] == mark then
        if decoded == DECODED_NIL then return nil end
        return decoded
    end
    local value = decodeValue(raw)
    entry.raw[key] = mark
    entry.decoded[key] = value == nil and DECODED_NIL or value
    return value
end


local function wholeRow(id, entry)
    if entry.data then return entry.data end
    local data = { version = entry.version, updatedAt = entry.updatedAt }
    for _, key in ipairs(INTENT_KEYS) do
        local value = privateValue(entry, id, key)
        if value ~= nil then data[key] = value end
    end
    entry.data, entry.raw, entry.decoded = data, {}, {}
    return data
end



local function valueOf(id, entry, key)
    if entry.data then return entry.data[key] end
    if DECLARED[key] then return privateValue(entry, id, key) end
    return decodeValue(store:get(storageKey(id, key)))
end



local function commitEncodedChanges(id, changes)
    if not changes or #changes == 0 then
        return false, readVersion(id)
    end

    for i = 1, #changes do
        local entry = changes[i]
        store:set(storageKey(id, entry.key), entry.encoded)
    end

    local newVersion = (readVersion(id) or 0) + 1
    local t = now()
    store:set(versionKey(id), newVersion)
    store:set(updatedAtKey(id), t)
    store:set(id, nil)

    PCIntentStore.invalidate(id)
    return true, newVersion
end

function PCIntentStore.get(npcId)
    local id = tostring(npcId)
    return wholeRow(id, entryFor(id))
end


function PCIntentStore.getSnapshot(npcId)
    local id = tostring(npcId)
    local entry = entryFor(id)
    return wholeRow(id, entry), entry.version, entry.updatedAt
end

function PCIntentStore.hasKey(npcId, key)
    if key == nil then return false end
    local id = tostring(npcId)
    local entry = entryFor(id)
    if entry.data then return entry.data[key] ~= nil end
    local raw = store:get(storageKey(id, key))
    if DECLARED[key] then return storedPresent(raw) end
    return decodeValue(raw) ~= nil
end


function PCIntentStore.getKey(npcId, key)
    if key == nil then return nil end
    local id = tostring(npcId)
    local entry = entryFor(id)
    if entry.data then return entry.data[key] end
    return copyValue(valueOf(id, entry, key))
end


function PCIntentStore.field(npcId, key, name)
    if key == nil or name == nil then return nil end
    local id = tostring(npcId)
    local value = valueOf(id, entryFor(id), key)
    if type(value) ~= "table" then return nil end
    local field = value[name]
    if type(field) == "table" then return nil end
    return field
end

function PCIntentStore.conversationSession(npcId)
    local id = tostring(npcId)
    local entry = entryFor(id)
    local owner = valueOf(id, entry, "convPartner") or valueOf(id, entry, "convReturn")
    return owner and owner.sessionId or nil
end


function PCIntentStore.truthy(npcId, key)
    if key == nil then return false end
    local id = tostring(npcId)
    return valueOf(id, entryFor(id), key) and true or false
end



function PCIntentStore.firstStoredOwnerKey(npcId, skipA, skipB, skipC, skipD)
    local id = tostring(npcId)
    local entry = entryFor(id)
    for i = 1, #OWNER_KEYS do
        local key = OWNER_KEYS[i]
        if key ~= skipA and key ~= skipB and key ~= skipC and key ~= skipD then
            local present
            if entry.data then
                present = entry.data[key] ~= nil
            else
                present = storedPresent(store:get(storageKey(id, key)))
            end
            if present then return key end
        end
    end
    return nil
end

function PCIntentStore.getVersion(npcId)
    local id = tostring(npcId)
    return readVersion(id)
end

function PCIntentStore.invalidate(npcId)
    _cache[tostring(npcId)] = nil
end

function PCIntentStore.invalidateAll()
    _cache = {}
    versionKeys, updatedAtKeys = {}, {}
end


function PCIntentStore.set(npcId, key, value)
    if value ~= nil and Block.isBlocked(npcId) then return false, readVersion(tostring(npcId)) end
    if key == nil then return false, readVersion(tostring(npcId or "")) end
    local id = tostring(npcId)
    if value == nil then
        return PCIntentStore.clearKey(id, key)
    end
    if key == "pendingArrivalWalk" and type(value) == "table" and value.gameTime == nil then
        local copy = {}
        for k, v in pairs(value) do copy[k] = v end
        local previous = PCIntentStore.getKey(id, key)
        copy.gameTime = previous and previous.createdAt == value.createdAt and previous.gameTime
            or core.getGameTime()
        value = copy
    end
    local t = FrameTiming.mark()
    local encoded = encodeValue(value)
    t = FrameTiming.part("intent.encode", t)
    local existing = rawStored(id, key)
    if existing == encoded then
        FrameTiming.part("intent.compare", t)
        return false, readVersion(id)
    end
    t = FrameTiming.part("intent.compare", t)
    local changed, version = commitEncodedChanges(id, { { key = key, encoded = encoded } })
    t = FrameTiming.part("intent.commit", t)
    notify(id, key, value)
    FrameTiming.part("intent.notify", t)
    return changed, version
end



function PCIntentStore.setSilent(npcId, key, value)
    if value ~= nil and Block.isBlocked(npcId) then return false, readVersion(tostring(npcId)) end
    if key == nil then return false, readVersion(tostring(npcId or "")) end
    local id = tostring(npcId)
    local encoded = (value == nil) and nil or encodeValue(value)
    local existing = rawStored(id, key)
    if existing == encoded then
        return false, readVersion(id)
    end
    local changed, version = commitEncodedChanges(id, { { key = key, encoded = encoded } })
    if not changed then
        return false, version
    end


    local t = readUpdatedAt(id)
    local marker = newEntry(version, t)
    _cache[id] = marker
    notify(id, key, value)

    if _cache[id] == marker and readVersion(id) == version and readUpdatedAt(id) == t then
        local data = buildData(id, version, t)
        if value ~= nil then
            data[key] = value
        else
            data[key] = nil
        end
        refreshCache(id, version, t, data)
    end
    return true, version
end

function PCIntentStore.clear(npcId)
    local id = tostring(npcId)
    local cleared = {}
    for _, key in ipairs(INTENT_KEYS) do
        if observers[key] and rawStored(id, key) ~= nil then cleared[#cleared + 1] = key end
        store:set(storageKey(id, key), nil)
    end
    store:set(versionKey(id), nil)
    store:set(updatedAtKey(id), nil)
    PCIntentStore.invalidate(id)
    for _, key in ipairs(cleared) do notify(id, key, nil) end
end


function PCIntentStore.clearKey(npcId, key)
    if key == nil then return false, readVersion(tostring(npcId or "")) end
    local id = tostring(npcId)
    local existing = rawStored(id, key)
    if existing == nil then
        return false, readVersion(id)
    end
    local changed, version = commitEncodedChanges(id, { { key = key, encoded = nil } })
    notify(id, key, nil)
    return changed, version
end



function PCIntentStore.clearKeys(npcId, keys)
    local id = tostring(npcId)
    if not keys or #keys == 0 then
        return false, readVersion(id)
    end
    local seen = {}
    local changes = {}
    for i = 1, #keys do
        local key = keys[i]
        if key ~= nil and not seen[key] then
            seen[key] = true
            if rawStored(id, key) ~= nil then
                changes[#changes + 1] = { key = key, encoded = nil }
            end
        end
    end
    local changed, version = commitEncodedChanges(id, changes)
    for i = 1, #changes do notify(id, changes[i].key, nil) end
    return changed, version
end


function PCIntentStore.clearScheduleMovementKeys(npcId)
    return PCIntentStore.clearKeys(npcId, SCHEDULE_MOVEMENT_KEYS)
end

return PCIntentStore
