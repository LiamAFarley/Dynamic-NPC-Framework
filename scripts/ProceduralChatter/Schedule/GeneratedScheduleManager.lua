






local core = require("openmw.core")
local storage = require("openmw.storage")
local types = require("openmw.types")
local world = require("openmw.world")

local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local Config = require("scripts.ProceduralChatter.Data.Config.ScheduleGenerationConfig")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local json = require("scripts.ProceduralChatter.lib.json")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local Collector = require("scripts.ProceduralChatter.Schedule.ScheduleDestinationCollector")
local Generator = require("scripts.ProceduralChatter.Schedule.ScheduleGenerator")
local Ledger = require("scripts.ProceduralChatter.Schedule.ScheduleOccupancyLedger")
local Capacity = require("scripts.ProceduralChatter.Schedule.ScheduleCapacity")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")

Capacity.setOverrideResolver(function(cellName)
    local venue = ProfileResolver.getVenue({
        cellName = cellName, hour = 12, dayIndex = 0, period = "afternoon",
    }).venue
    return venue.scheduleCapacity
end)
local JSONScheduleManager = require("scripts.ProceduralChatter.Schedule.JSONScheduleManager")

local Manager = {}

local STORE_KEY = "root"
local SCHEDULE_KEY_PREFIX = "schedule:"
local SCHEDULE_INDEX_KEY = "scheduleIndex"
local store = storage.globalSection("PC_GeneratedSchedules")


local root = nil
local generatedByRecord = nil

local profileByEntry = setmetatable({}, { __mode = "k" })

local rootDirty = false




local cachedScheduleIndex = nil
local scheduleIndexSet = nil



local generationQueue = {}
local generationQueueSet = {}
local pendingGeneration = {}
local generationQueueDirty = false
local cityMisses = {}
local RETRY_COOLDOWN = 30.0


local TRANSIENT_REASONS = {
    no_destinations = true,
    quest_locked = true,
    generation_error = true,
    queue_full = true,
}



local function generationEnabled()
    return Config.GENERATED_SCHEDULES_ENABLED and ScheduleConfig.SCHEDULE_ENABLED == true
end

function Manager.isGenerationEnabled()
    return generationEnabled()
end

local function lower(value)
    return string.lower(tostring(value or ""))
end

local function countMap(map)
    local count = 0
    for _ in pairs(map or {}) do count = count + 1 end
    return count
end

local function isUsableGeneratedEntry(entry)
    if not entry or not entry.schedule or Blacklist.isDeclaredCompanion(entry.recordId) then return false end
    local baseExterior = entry.baseExterior or entry.schedule.BaseExterior or ""
    return baseExterior ~= ""
end

local function makeKey(recordId, contentFile)
    return lower(recordId) .. "|" .. lower(contentFile)
end

local function makeScheduleStoreKey(recordId)
    return SCHEDULE_KEY_PREFIX .. lower(recordId)
end

local function recordIdFromStoredKey(key)
    local raw = tostring(key or "")
    local recordId = raw:match("^(.-)|")
    if recordId and recordId ~= "" then
        return lower(recordId)
    end
    return lower(raw)
end

local sanitizeForStorage

local function jsonEscape(value)
    value = tostring(value or "")
    value = value:gsub("\\", "\\\\")
    value = value:gsub("\"", "\\\"")
    value = value:gsub("\b", "\\b")
    value = value:gsub("\f", "\\f")
    value = value:gsub("\n", "\\n")
    value = value:gsub("\r", "\\r")
    value = value:gsub("\t", "\\t")
    return "\"" .. value .. "\""
end

local jsonEncodeValue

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

local function sortedStringKeys(value)
    local keys = {}
    for key in pairs(value or {}) do
        if type(key) == "string" or type(key) == "number" then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

jsonEncodeValue = function(value)
    local valueType = type(value)
    if valueType == "nil" then return "null" end
    if valueType == "boolean" then return value and "true" or "false" end
    if valueType == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            return "null"
        end
        return tostring(value)
    end
    if valueType == "string" then return jsonEscape(value) end
    if valueType ~= "table" then return "null" end

    if isArrayTable(value) then
        local parts = {}
        for index = 1, #value do
            parts[#parts + 1] = jsonEncodeValue(value[index])
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end

    local parts = {}
    for _, key in ipairs(sortedStringKeys(value)) do
        local encodedValue = jsonEncodeValue(value[key])
        if encodedValue ~= "null" then
            parts[#parts + 1] = jsonEscape(key) .. ":" .. encodedValue
        end
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function encodeStoredTable(value)
    return jsonEncodeValue(sanitizeForStorage(value))
end

local function decodeStoredTable(value)
    if type(value) == "table" then return value end
    if type(value) ~= "string" or value == "" then return nil end
    local decoded = json.decode(value)
    if type(decoded) == "table" then
        return decoded
    end
    return nil
end

function sanitizeForStorage(value, seen)
    local valueType = type(value)
    if valueType == "nil"
            or valueType == "string"
            or valueType == "boolean" then
        return value
    end
    if valueType == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            return nil
        end
        return value
    end
    if valueType ~= "table" then
        return nil
    end

    seen = seen or {}
    if seen[value] then return nil end
    seen[value] = true

    local out = {}
    for key, child in pairs(value) do
        local keyType = type(key)
        if keyType == "string" or keyType == "number" then
            local cleanChild = sanitizeForStorage(child, seen)
            if cleanChild ~= nil then
                out[key] = cleanChild
            end
        end
    end

    seen[value] = nil
    return out
end






local function loadScheduleIndexFromStore()
    local index = store:getCopy(SCHEDULE_INDEX_KEY)
    if type(index) == "table" then return index end
    if type(index) ~= "string" or index == "" then return {} end
    local out = {}
    for recordId in string.gmatch(index, "([^\n]+)") do
        out[#out + 1] = recordId
    end
    return out
end

local function sortedArraysEqual(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

local function ensureIndexCache()
    if cachedScheduleIndex then return end
    local raw = loadScheduleIndexFromStore()
    local set = {}
    local list = {}
    for _, recordId in ipairs(raw) do
        local loRecordId = lower(recordId)
        if loRecordId ~= "" and not set[loRecordId] then
            set[loRecordId] = true
            list[#list + 1] = loRecordId
        end
    end
    table.sort(list)
    cachedScheduleIndex = list
    scheduleIndexSet = set
end

local function persistIndexCache()
    store:set(SCHEDULE_INDEX_KEY, table.concat(cachedScheduleIndex, "\n"))
end

local function indexContains(recordId)
    ensureIndexCache()
    return scheduleIndexSet[lower(recordId)] == true
end

local function addScheduleIndexRecord(recordId)
    if not recordId or recordId == "" then return end
    ensureIndexCache()
    local loRecordId = lower(recordId)
    if not indexContains(loRecordId) then
        scheduleIndexSet[loRecordId] = true
        cachedScheduleIndex[#cachedScheduleIndex + 1] = loRecordId
        table.sort(cachedScheduleIndex)
        persistIndexCache()
    end
end

local function removeScheduleIndexRecord(recordId)
    if not recordId or recordId == "" then return end
    ensureIndexCache()
    local loRecordId = lower(recordId)
    if scheduleIndexSet[loRecordId] then
        scheduleIndexSet[loRecordId] = nil
        local kept = {}
        for _, existing in ipairs(cachedScheduleIndex) do
            if existing ~= loRecordId then
                kept[#kept + 1] = existing
            end
        end
        cachedScheduleIndex = kept
        persistIndexCache()
    end
end

local function rebuildGeneratedLedger()
    if not root then return end
    root.occupancyLedger = {}
    for _, entry in pairs(root.schedules or {}) do
        if isUsableGeneratedEntry(entry) and entry.meta and entry.meta.reservations then
            Ledger.applyReservations(root.occupancyLedger, entry.meta.reservations)
        end
    end
end




local function pruneInteriorNativeSchedules()
    if not root or root.prunedInteriorNativeV1 then return false end
    local removed = 0
    for key, entry in pairs(root.schedules or {}) do
        if not isUsableGeneratedEntry(entry) then
            local recordId = entry and entry.recordId or recordIdFromStoredKey(key)
            root.schedules[key] = nil
            root.rejections[key] = {
                recordId = recordId,
                reason = "interior_native",
                generationVersion = Config.GENERATION_VERSION,
                gameDay = 0,
            }
            if recordId and recordId ~= "" then
                store:set(makeScheduleStoreKey(recordId), nil)
                removeScheduleIndexRecord(recordId)
                if generatedByRecord then
                    generatedByRecord[lower(recordId)] = nil
                end
            end
            removed = removed + 1
        end
    end
    if removed > 0 then
        rebuildGeneratedLedger()
        print(string.format("[GeneratedScheduleManager] pruned %d interior-native generated schedules", removed))
    end
    root.prunedInteriorNativeV1 = true
    return true
end

local function isValidActor(actor)
    if not actor then return false end
    if not types.NPC.objectIsInstance(actor) then return false end
    if actor.enabled == false then return false end
    if not actor.position then return false end
    return true
end

local function actorCellKey(actor)
    local cell = actor and actor.cell
    if not cell then return nil end
    if cell.isExterior then return string.format("%d,%d", cell.gridX, cell.gridY) end
    return cell.name
end

local function isRetryableRejection(reason)
    return reason == "no_city_context"
        or reason == "no_destinations"
        or reason == "quest_locked"
        or reason == "generation_error"
        or reason == "npc_disabled"
        or reason == "queue_full"
end

local function saveRoot()
    rootDirty = true
end



function Manager.writeRoot()
    if not (root and rootDirty) then return end
    rootDirty = false
    local persistRoot = {}
    for key, value in pairs(root) do
        if key ~= "schedules" then persistRoot[key] = value end
    end
    persistRoot.schedules = {}
    store:set(STORE_KEY, sanitizeForStorage(persistRoot))
end






local ensureRoot
local enforceEveningCapacity
local rebuildGeneratedIndex



local function writeEntryBlob(entry)
    if not entry or not entry.recordId then return end
    profileByEntry[entry] = nil
    store:set(makeScheduleStoreKey(entry.recordId), encodeStoredTable(entry))
    addScheduleIndexRecord(entry.recordId)


    local homeCell = entry.homeCell or (entry.meta and entry.meta.homeOrShelter) or nil
    if homeCell and homeCell ~= "" then
        ensureRoot()
        if root then
            root.npcHomes = root.npcHomes or {}
            root.npcHomes[lower(entry.recordId)] = {
                homeCell = homeCell,
                name = entry.name,
                city = entry.city,
            }
        end
    end
end






local VENUE_POOL_TYPES = {
    { "taverns", "tavern" },
    { "shops", "store" },
    { "religious", "temple" },
    { "temples", "temple" },
    { "imperialShrines", "temple" },
    { "military", "hall" },
}

local function rememberVenuePools(pools, city)
    if type(pools) ~= "table" then return end
    ensureRoot()
    if not root then return end
    root.venues = root.venues or {}
    for _, pair in ipairs(VENUE_POOL_TYPES) do
        local poolName, venueType = pair[1], pair[2]
        local list = pools[poolName]
        if type(list) == "table" then
            for i = 1, #list do
                local item = list[i]
                local name = item and item.name
                if name and name ~= "" then
                    local key = lower(tostring(name))
                    local row = root.venues[key]
                    if not row then
                        profileByEntry = setmetatable({}, { __mode = "k" })
                        root.venues[key] = {
                            venueType = venueType,
                            city = city or "",
                            source = item.source,
                        }
                    elseif not row.source and item.source then
                        row.source = item.source
                    end
                end
            end
        end
    end
end




local function registerRestoredEntry(entry)
    if not isUsableGeneratedEntry(entry) then return nil end
    ensureRoot()
    local key = makeKey(entry.recordId, entry.contentFile or "")
    root.schedules[key] = entry
    if generatedByRecord then
        generatedByRecord[lower(entry.recordId)] = key
    end
    addScheduleIndexRecord(entry.recordId)
    return key
end




local function createGeneratedEntry(key, entry)
    ensureRoot()
    root.schedules[key] = entry
    if not generatedByRecord then generatedByRecord = {} end
    generatedByRecord[lower(entry.recordId)] = key
    writeEntryBlob(entry)
    Ledger.applyReservations(root.occupancyLedger, entry.meta and entry.meta.reservations or {})
    root.rejections[key] = nil
    saveRoot()
end





local function persistExistingGeneratedEntry(entry)
    writeEntryBlob(entry)
end




local function deleteGeneratedEntry(key, entry)
    if not key then return end
    ensureRoot()
    if entry and entry.meta and entry.meta.reservations then
        for _, res in ipairs(entry.meta.reservations) do
            Ledger.release(root.occupancyLedger, res.city, res.day, res.timeBlock, res.destination, res.amount or 1)
        end
    end
    local recordId = entry and entry.recordId or recordIdFromStoredKey(key)
    if recordId and recordId ~= "" then
        store:set(makeScheduleStoreKey(recordId), nil)
        removeScheduleIndexRecord(recordId)
        if generatedByRecord then
            generatedByRecord[lower(recordId)] = nil
        end
        JSONScheduleManager.invalidateEffectiveSchedules(recordId)
    end
    root.schedules[key] = nil
    saveRoot()
end





local function restoreIndexedSchedules()
    ensureIndexCache()
    root.schedules = root.schedules or {}
    local restored = 0
    local prunedOrMissing = {}
    for _, recordId in ipairs(cachedScheduleIndex) do
        local rawStored = store:getCopy(makeScheduleStoreKey(recordId))
        if rawStored == nil then
            prunedOrMissing[#prunedOrMissing + 1] = recordId
        else
            local stored = decodeStoredTable(rawStored)
            if stored ~= nil then
                if isUsableGeneratedEntry(stored) then
                    local key = makeKey(stored.recordId, stored.contentFile or "")
                    if not root.schedules[key] then
                        registerRestoredEntry(stored)
                        restored = restored + 1
                    end
                else
                    prunedOrMissing[#prunedOrMissing + 1] = recordId
                    store:set(makeScheduleStoreKey(recordId), nil)
                end
            end

        end
    end
    for _, recordId in ipairs(prunedOrMissing) do
        removeScheduleIndexRecord(recordId)
    end
    if restored > 0 then
        print(string.format("[GeneratedScheduleManager] restored %d generated schedules from persisted index", restored))
    end
    return restored, #prunedOrMissing
end



rebuildGeneratedIndex = function()
    ensureRoot()
    generatedByRecord = {}
    for key, entry in pairs(root.schedules or {}) do
        if entry and entry.recordId and isUsableGeneratedEntry(entry) then
            local recordId = lower(entry.recordId)
            if not generatedByRecord[recordId] then
                generatedByRecord[recordId] = key
            end
        end
    end
end

local function ensureGeneratedIndex()
    if not generatedByRecord then rebuildGeneratedIndex() end
end





ensureRoot = function()
    if root then return root end
    root = store:getCopy(STORE_KEY)
    if type(root) ~= "table" then
        root = {}
    end
    local dirty = root.version == nil
    root.version = root.version or Config.GENERATION_VERSION
    root.schedules = root.schedules or {}
    root.occupancyLedger = root.occupancyLedger or {}
    root.rejections = root.rejections or {}

    local restored, prunedFromIndex = restoreIndexedSchedules()
    if restored > 0 or prunedFromIndex > 0 then dirty = true end

    if pruneInteriorNativeSchedules() then dirty = true end

    if restored > 0 then
        rebuildGeneratedLedger()
    end

    rebuildGeneratedIndex()



    ensureIndexCache()
    local finalIds = {}
    local finalSet = {}
    for _, entry in pairs(root.schedules) do
        if entry and entry.recordId and isUsableGeneratedEntry(entry) then
            local loRecordId = lower(entry.recordId)
            if not finalSet[loRecordId] then
                finalSet[loRecordId] = true
                finalIds[#finalIds + 1] = loRecordId
            end
        end
    end
    table.sort(finalIds)
    if not sortedArraysEqual(cachedScheduleIndex, finalIds) then
        cachedScheduleIndex = finalIds
        scheduleIndexSet = finalSet
        persistIndexCache()
        dirty = true
    end

    if dirty then
        saveRoot()
    end

    enforceEveningCapacity()
    return root
end

local function getRecord(actor)
    return actor.type.record(actor)
end

local function getActorRecordId(actor)
    local recordId = actor.recordId
    if not recordId or recordId == "" then
        local rec = getRecord(actor)
        recordId = rec and rec.id or nil
    end
    return lower(recordId)
end

local function getContentFile(actor)
    return lower(actor.contentFile or "")
end


local function getBaseExterior(actor)
    local cell = actor.cell
    if not cell then return "" end
    if not cell.isExterior then return Blacklist.isStreetCell(cell.name) and cell.name or "" end
    local gx, gy = cell.gridX, cell.gridY
    if gx ~= nil and gy ~= nil then
        return string.format("Exterior: %d, %d", gx, gy)
    end
    return ""
end

local function gameDay()
    return math.floor(core.getGameTime() / 86400)
end




local function buildActiveActorMap()
    local map = {}
    local actors = world.activeActors
    if not actors then return map end
    for _, actor in ipairs(actors) do
        if types.NPC.objectIsInstance(actor) then
            local id = getActorRecordId(actor)
            if id and id ~= "" and not map[id] then
                map[id] = actor
            end
        end
    end
    return map
end




local function resolveActiveActor(recordId, activeMap)
    local target = lower(recordId)
    if activeMap then
        return activeMap[target]
    end
    return buildActiveActorMap()[target]
end




function Manager.forget(recordId, actor)
    ensureRoot()
    local key = generatedByRecord and generatedByRecord[recordId] or makeKey(recordId, getContentFile(actor))
    deleteGeneratedEntry(key, root.schedules[key] or { recordId = recordId })
    root.rejections[key] = nil
    cityMisses[key] = nil
    saveRoot()
end

function Manager.requestGeneration(actor)
    local player = world.players[1]
    return Manager.ensureGeneratedForActor(actor, player)
end

local function buildSummary(actor, player)
    local recordId = getActorRecordId(actor)
    if not recordId or recordId == "" then return nil, "generation_error" end

    local rec = getRecord(actor)
    local name = rec and rec.name or actor.recordId or recordId
    local className = rec and rec.class or ""
    local race = rec and rec.race or ""

    local city = Collector.getCityForActor(actor)
    if not city then return nil, "no_city_context" end

    local nativeCell = NPCState.loadNativeOrigin(actor)

    local summary = {
        recordId = recordId,
        contentFile = getContentFile(actor),
        name = name,
        className = className,
        race = race,
        city = city,
        baseExterior = getBaseExterior(actor),
        nativeCell = nativeCell,
        generatedAtGameDay = gameDay(),
        generationVersion = Config.GENERATION_VERSION,
    }
    summary.homeCell = Collector.resolveHome(actor, summary)
    summary.seed = Generator.makeSeed(summary.recordId, summary.contentFile, summary.city, summary.generationVersion)
    return summary, nil
end

local function rememberRejection(key, recordId, reason)
    ensureRoot()
    local entry = {
        recordId = recordId,
        reason = reason,
        generationVersion = Config.GENERATION_VERSION,
        gameDay = gameDay(),
    }
    if isRetryableRejection(reason) then
        entry.rejectionCooldownUntil = core.getSimulationTime() + RETRY_COOLDOWN
    end
    root.rejections[key] = entry
    saveRoot()
end

function Manager.isGenerationPending(recordId)
    if not recordId or recordId == "" then return false end
    local key = lower(recordId)
    return pendingGeneration[key] == true or generationQueueSet[key] == true
end

function Manager.hasStaticSchedule(recordId)
    local profiles = ProfileDataLoader.getNpcs()
    local profile = profiles and profiles[lower(recordId)]
    return profile ~= nil and type(profile.schedule) == "table"
end




function Manager.getHomeCell(recordId)
    ensureRoot()
    local key = lower(tostring(recordId or ""))
    if key == "" then return nil end
    local row = root and root.npcHomes and root.npcHomes[key]
    if row and row.homeCell and row.homeCell ~= "" then return row.homeCell end
    local entry = Manager.getSchedule(key)
    if type(entry) == "table" then
        local home = entry.homeCell or (entry.meta and entry.meta.homeOrShelter)
        if home and home ~= "" then return home end
    end
    return nil
end

function Manager.getSchedule(recordId)
    if not generationEnabled() then return nil end
    return Manager.getStoredSchedule(recordId)
end


function Manager.getStoredSchedule(recordId)
    ensureRoot()
    local loRecordId = lower(recordId)
    local key = generatedByRecord[loRecordId]
    local entry = key and root.schedules[key] or nil
    if not entry then
        local stored = decodeStoredTable(store:getCopy(makeScheduleStoreKey(loRecordId)))
        if isUsableGeneratedEntry(stored) then
            registerRestoredEntry(stored)
            JSONScheduleManager.invalidateEffectiveSchedules(loRecordId)
            entry = stored
        end
    end
    if not isUsableGeneratedEntry(entry) then return nil end
    return require('scripts.ProceduralChatter.Schedule.Track.GeneratedTracks').decorate(entry, root.venues)
end



function Manager.getGeneratedProfile(recordId)
    if not generationEnabled() then return nil end
    ensureRoot()
    ensureGeneratedIndex()
    local key = generatedByRecord[recordId]
    local entry = key and root.schedules[key]
    if not isUsableGeneratedEntry(entry) then return nil end

    local generation = ProfileDataLoader.getGeneration()
    local cached = profileByEntry[entry]
    if not cached or cached.generation ~= generation then
        cached = { generation = generation,
            profile = require('scripts.ProceduralChatter.Schedule.Track.GeneratedTracks').profile(entry, root.venues) or false }
        profileByEntry[entry] = cached
    end
    return cached.profile or nil
end



function Manager.forEachSchedule(callback)
    if not generationEnabled() then return end
    ensureRoot()
    for _, entry in pairs(root.schedules or {}) do
        if entry and entry.recordId and isUsableGeneratedEntry(entry) then
            callback(lower(entry.recordId), require('scripts.ProceduralChatter.Schedule.Track.GeneratedTracks').decorate(entry, root.venues))
        end
    end
end



local function isHomelessHolder(entry, tavernName)
    local target = lower(tavernName or "")
    local home = entry and entry.homeCell or ""
    if home ~= "" and lower(home) ~= target then return false end
    local shelter = entry and entry.meta and entry.meta.homeOrShelter or ""
    if shelter ~= "" and lower(shelter) ~= target then return false end
    return true
end

local function findHomelessOccupant(tavernName, city, excludeRecordId)
    if not tavernName or tavernName == "" then return nil end
    ensureRoot()
    local targetTavern = lower(tavernName)
    local targetCity = lower(city or "")
    for key, entry in pairs(root.schedules or {}) do
        if not isUsableGeneratedEntry(entry) then goto continue end
        local recordId = lower(entry.recordId or "")
        if recordId == "" or recordId == lower(excludeRecordId or "") then goto continue end
        if entry.meta and entry.meta.eveningTavern
                and lower(entry.meta.eveningTavern) == targetTavern then

            if entry.meta.homeOrShelter
                    and lower(entry.meta.homeOrShelter) == targetTavern then
                return { key = key, entry = entry, recordId = entry.recordId }
            end
        end
        ::continue::
    end
    return nil
end

local function removeEveningTavernFromEntry(entry, tavernName)
    if not entry or not entry.schedule or not entry.schedule.Schedule then return end
    if not entry.meta then return end
    local targetTavern = lower(tavernName)
    for _, block in ipairs({ Generator.eveningBlockFor(entry.recordId), Generator.stayOnBlockFor(entry.recordId) }) do
        for _, dayName in ipairs(Config.DAYS) do
            local daySchedule = entry.schedule.Schedule[dayName]
            local value = daySchedule and daySchedule[block]
            if value and lower(type(value) == "table" and value.cell or value) == targetTavern then
                daySchedule[block] = nil
                entry.schedule.trackVersion = nil
            end
        end
    end

    if entry.meta.reservations then
        local kept = {}
        for _, res in ipairs(entry.meta.reservations) do
            if res.timeBlock == Config.EVENING_BLOCK
                    and lower(res.destination or "") == targetTavern then
                Ledger.release(root.occupancyLedger, res.city, res.day, res.timeBlock, res.destination, res.amount or 1)
            else
                kept[#kept + 1] = res
            end
        end
        entry.meta.reservations = kept
    end
    if entry.meta.eveningTavern and lower(entry.meta.eveningTavern) == targetTavern then
        entry.meta.eveningTavern = nil
    end
end


enforceEveningCapacity = function()
    local byTavern = {}
    for key, entry in pairs(root.schedules or {}) do
        if isUsableGeneratedEntry(entry) and entry.meta and entry.meta.eveningTavern
                and not Manager.hasStaticSchedule(entry.recordId) then
            local tavern = entry.meta.eveningTavern
            local bucket = byTavern[lower(tavern)]
            if not bucket then
                bucket = { tavern = tavern, holders = {} }
                byTavern[lower(tavern)] = bucket
            end
            bucket.holders[#bucket.holders + 1] = {
                key = key,
                entry = entry,
                recordId = lower(entry.recordId or ""),
                homeless = isHomelessHolder(entry, tavern),
            }
        end
    end
    local changed = false
    for _, bucket in pairs(byTavern) do
        local slots = Capacity.limit(bucket.tavern, Config.EVENING_TAVERN_CAP) or math.huge
        table.sort(bucket.holders, function(a, b)
            if a.homeless ~= b.homeless then return not a.homeless end
            return a.recordId < b.recordId
        end)
        for index = slots + 1, #bucket.holders do
            local holder = bucket.holders[index]
            removeEveningTavernFromEntry(holder.entry, bucket.tavern)
            persistExistingGeneratedEntry(holder.entry)
            JSONScheduleManager.invalidateEffectiveSchedules(holder.recordId)
            print(string.format(
                "[GeneratedScheduleManager] BOOT npc='%s' tavern='%s' reason=over_cap slots=%d",
                holder.recordId, bucket.tavern, slots))
            changed = true
        end
    end
    if changed then saveRoot() end
    return changed
end

local function addEveningTavernToCurrent(entry, meta, tavernName, summary)
    if not entry or not entry.schedule or not meta then return end
    local block = Generator.eveningBlockFor(entry.recordId or summary.recordId)
    for _, dayName in ipairs(Config.DAYS) do
        if not entry.schedule.Schedule[dayName] then
            entry.schedule.Schedule[dayName] = {}
        end
        entry.schedule.Schedule[dayName][block] = tavernName
        entry.schedule.trackVersion = nil
    end

    local newReservations = Ledger.reserveAll(root.occupancyLedger, summary.city, Config.DAYS, { Config.EVENING_BLOCK }, tavernName, 1)
    for _, res in ipairs(newReservations) do
        meta.reservations[#meta.reservations + 1] = res
    end
    meta.eveningTavern = tavernName
end

local function runGenerationForItem(item)
    if not item or not isValidActor(item.actor) then
        return false, "actor_invalid"
    end

    local actor = item.actor
    local player = item.player
    local recordId = item.recordId
    local key = item.key


    if Manager.getSchedule(recordId) then
        return true, "generated_schedule_exists"
    end
    if root.schedules[key] or generatedByRecord[recordId] then
        return true, "generated_schedule_exists"
    end

    local rejection = root.rejections[key]
    if rejection and not isRetryableRejection(rejection.reason) then
        return false, rejection.reason
    end

    local stage = FrameTiming.mark()
    local summary, summaryReason = buildSummary(actor, player)
    stage = FrameTiming.part("generate.summary", stage)
    if not summary then
        if summaryReason == "no_city_context" then cityMisses[key] = actorCellKey(actor) end
        rememberRejection(key, recordId, summaryReason or "generation_error")
        return false, summaryReason or "generation_error"
    end
    if not summary.baseExterior or summary.baseExterior == "" then
        rememberRejection(key, recordId, "interior_native")
        return false, "interior_native"
    end

    if not actor.cell.isExterior and Blacklist.hasService(getRecord(actor), "offersBarter") then
        rememberRejection(key, recordId, "street_trader")
        return false, "street_trader"
    end



    if summary.baseExterior and summary.baseExterior ~= "" then
        local rec = getRecord(actor)
        local hasAny = false
        if rec and rec.services then
            for _, val in pairs(rec.services) do
                if val then hasAny = true; break end
            end
        end
        if not hasAny and rec and rec.servicesOffered then
            for _, val in pairs(rec.servicesOffered) do
                if val then hasAny = true; break end
            end
        end
        if hasAny then
            summary.noShopping = true
        end
    end

    local pools, poolReason = Collector.collect(actor, summary)
    rememberVenuePools(pools, summary.city)
    stage = FrameTiming.part("generate.pools", stage)
    if not pools then
        rememberRejection(key, recordId, poolReason or "no_destinations")
        return false, poolReason or "no_destinations"
    end




    if summary.homeCell and pools.taverns and pools.taverns[1] and pools.taverns[1].name then
        local nearestTavern = pools.taverns[1].name
        if not Ledger.canReserveAll(root.occupancyLedger, summary.city, Config.DAYS, { Config.EVENING_BLOCK },
                nearestTavern, Capacity.limit(nearestTavern, Config.EVENING_TAVERN_CAP)) then
            local booted = findHomelessOccupant(nearestTavern, summary.city, summary.recordId)
            if booted then
                removeEveningTavernFromEntry(booted.entry, nearestTavern)
                persistExistingGeneratedEntry(booted.entry)
                saveRoot()
                JSONScheduleManager.invalidateEffectiveSchedules(booted.recordId)
                print(string.format(
                    "[GeneratedScheduleManager] BOOT npc='%s' booted='%s' tavern='%s' reason=homed_priority",
                    recordId, lower(booted.recordId or "?"), nearestTavern))
            end
        end
    end

    local generatedSchedule, meta = Generator.generate(summary, pools, Ledger.overlay(root.occupancyLedger))
    stage = FrameTiming.part("generate.schedule", stage)
    if not generatedSchedule then
        rememberRejection(key, recordId, meta or "no_destinations")
        return false, meta or "no_destinations"
    end

    local newEntry = {
        recordId = summary.recordId,
        contentFile = summary.contentFile,
        name = summary.name,
        city = summary.city,
        baseExterior = summary.baseExterior,
        source = "generated",
        generatedAtGameDay = summary.generatedAtGameDay,
        generationVersion = summary.generationVersion,
        seed = summary.seed,
        schedule = generatedSchedule,
        meta = meta,



        homeCell = summary.homeCell or nil,
    }
    createGeneratedEntry(key, newEntry)
    FrameTiming.part("generate.store", stage)


    if summary.homeCell and meta and not meta.eveningTavern and pools.taverns and pools.taverns[1] then
        local nearestTavern = pools.taverns[1].name
        if nearestTavern and nearestTavern ~= "" then
            local booted = findHomelessOccupant(nearestTavern, summary.city, summary.recordId)
            if booted then

                removeEveningTavernFromEntry(booted.entry, nearestTavern)


                addEveningTavernToCurrent(newEntry, meta, nearestTavern, summary)
                persistExistingGeneratedEntry(newEntry)
                saveRoot()

                print(string.format("[GeneratedScheduleManager] BOOT npc='%s' booted='%s' tavern='%s'",
                    recordId, lower(booted.recordId or "?"), nearestTavern))



                deleteGeneratedEntry(booted.key, booted.entry)

                local bootedActor = resolveActiveActor(booted.recordId, item.activeMap)
                if bootedActor then
                    Manager.ensureGeneratedForActor(bootedActor, player)
                end
            end
        end
    end

    print(string.format("[GeneratedScheduleManager] generated npc='%s' city='%s'", recordId, tostring(summary.city)))
    core.sendGlobalEvent("PC_GeneratedScheduleAdded", { recordId = recordId })
    return true, "generated"
end

function Manager.ensureGeneratedForActor(actor, player)
    if not generationEnabled() then
        return "skipped", "generation_disabled"
    end
    if not actor then return "failed", "generation_error" end

    if not types.NPC.objectIsInstance(actor) then return "skipped", "not_npc" end

    if not isValidActor(actor) then
        return "failed", "npc_disabled"
    end

    local recordId = getActorRecordId(actor)
    if not recordId or recordId == "" then return "failed", "generation_error" end
    if Manager.hasStaticSchedule(recordId) then return "skipped", "static_schedule_exists" end

    local contentFile = getContentFile(actor)
    local key = makeKey(recordId, contentFile)
    ensureRoot()




    if Blacklist.hasProfileOverride(actor) and not ProfileResolver.isSubsystemEnabled({
            actor = actor, actorRecordId = recordId, subsystem = "schedule" }) then
        if Manager.getSchedule(recordId) or root.schedules[key] then
            local existingKey = generatedByRecord[recordId] or key
            deleteGeneratedEntry(existingKey, root.schedules[existingKey])
        end
        return "skipped", "profile_schedule_off"
    end

    if Manager.getSchedule(recordId) then
        return "ready", "generated_schedule_exists"
    end
    if root.schedules[key] and not isUsableGeneratedEntry(root.schedules[key]) then
        deleteGeneratedEntry(key, root.schedules[key])
    end
    if root.schedules[key] or generatedByRecord[recordId] then
        return "ready", "generated_schedule_exists"
    end
    if cityMisses[key] ~= nil and cityMisses[key] == actorCellKey(actor) then
        return "skipped", "no_city_context"
    end

    local rejection = root.rejections[key]
    if rejection then
        if rejection.rejectionCooldownUntil
            and core.getSimulationTime() < rejection.rejectionCooldownUntil then
            return "skipped", rejection.reason
        end
        if not isRetryableRejection(rejection.reason) then
            return "skipped", rejection.reason
        end
    end

    if Blacklist.isScheduleBlacklisted(actor, player) then
        rememberRejection(key, recordId, "blacklisted_actor")
        return "skipped", "blacklisted_actor"
    end
    if player and Blacklist.isQuestLocked(actor, player) then
        rememberRejection(key, recordId, "quest_locked")
        return "skipped", "quest_locked"
    end

    if generationQueueSet[recordId] or pendingGeneration[recordId] then
        return "pending", "queued"
    end


    if #generationQueue >= (Config.MAX_QUEUE_SIZE or 256) then
        return "failed", "queue_full"
    end

    table.insert(generationQueue, {
        recordId = recordId,
        key = key,
        queuedAt = core.getSimulationTime(),
    })
    generationQueueSet[recordId] = true
    pendingGeneration[recordId] = true
    generationQueueDirty = true
    return "queued", "queued"
end

function Manager.processQueue(player, maxPerFrame)
    if not generationEnabled() then
        return 0
    end
    if #generationQueue == 0 then return 0 end
    ensureRoot()
    ensureGeneratedIndex()

    maxPerFrame = maxPerFrame or Config.MAX_QUEUE_PER_FRAME or 2
    if maxPerFrame < 1 then maxPerFrame = 1 end
    local processed = 0
    local completed = 0
    local generatedActors = {}
    local now = core.getSimulationTime()
    local budget = tonumber(Config.FRAME_BUDGET_MS)
    local deadline = budget and budget > 0 and core.getRealTime() + budget / 1000 or nil

    if generationQueueDirty then

        table.sort(generationQueue, function(a, b)
            return a.recordId < b.recordId
        end)
        generationQueueDirty = false
    end


    local due = false
    for _, item in ipairs(generationQueue) do
        if now >= (item.retryAfter or 0) then
            due = true
            break
        end
    end
    if not due then return 0 end



    local activeByRecordId = buildActiveActorMap()

    local i = 1
    while processed < maxPerFrame and i <= #generationQueue do
        local item = generationQueue[i]
        if now < (item.retryAfter or 0) then
            i = i + 1
        else
            table.remove(generationQueue, i)
            generationQueueSet[item.recordId] = nil
            local requeue = false
            local actor = activeByRecordId[item.recordId]
            if actor and isValidActor(actor) then
                local tempItem = {
                    actor = actor,
                    player = player or world.players[1],
                    recordId = item.recordId,
                    key = item.key,
                    activeMap = activeByRecordId,
                }

                local success, reason = runGenerationForItem(tempItem)
                if not success then
                    if TRANSIENT_REASONS[reason] then
                        requeue = true
                    else
                        pendingGeneration[item.recordId] = nil
                    end
                else
                    pendingGeneration[item.recordId] = nil
                    completed = completed + 1
                    generatedActors[#generatedActors + 1] = actor
                end
            else
                requeue = true
            end
            if requeue then
                if #generationQueue < (Config.MAX_QUEUE_SIZE or 256) then
                    table.insert(generationQueue, {
                        recordId = item.recordId,
                        key = item.key,
                        queuedAt = now,
                        retryAfter = now + RETRY_COOLDOWN,
                    })
                    generationQueueSet[item.recordId] = true
                    pendingGeneration[item.recordId] = true
                    generationQueueDirty = true
                else
                    pendingGeneration[item.recordId] = nil
                    rememberRejection(item.key, item.recordId, "queue_full")
                end
            end
            processed = processed + 1
            if deadline and core.getRealTime() >= deadline then break end
        end
    end

    return completed, generatedActors
end

function Manager.getDiagnostics()
    ensureRoot()
    ensureIndexCache()
    return {
        version = root.version,
        generationVersion = Config.GENERATION_VERSION,
        staticSchedules = 0,
        generatedSchedules = countMap(root.schedules),
        rejected = countMap(root.rejections),
        indexedSchedules = #cachedScheduleIndex,
        occupancyEntries = countMap(root.occupancyLedger),
    }
end

function Manager.getQueueDiagnostics()
    local pendingCount = 0
    for _ in pairs(pendingGeneration) do
        pendingCount = pendingCount + 1
    end
    return {
        queued = #generationQueue,
        pending = pendingCount,
    }
end

function Manager.dumpNpc(recordId)
    ensureRoot()
    ensureGeneratedIndex()
    local key = generatedByRecord[lower(recordId)]
    if key then return root.schedules[key] end
    return nil
end

function Manager.clearGeneratedSchedules()
    ensureRoot()
    ensureIndexCache()



    local recordIds = {}
    local seen = {}
    for _, recordId in ipairs(cachedScheduleIndex) do
        if not seen[recordId] then
            seen[recordId] = true
            recordIds[#recordIds + 1] = recordId
        end
    end
    for _, entry in pairs(root.schedules or {}) do
        if entry and entry.recordId then
            local loRecordId = lower(entry.recordId)
            if not seen[loRecordId] then
                seen[loRecordId] = true
                recordIds[#recordIds + 1] = loRecordId
            end
        end
    end
    for _, recordId in ipairs(recordIds) do
        store:set(makeScheduleStoreKey(recordId), nil)
    end

    root = {
        version = Config.GENERATION_VERSION,
        schedules = {},
        occupancyLedger = {},
        rejections = {},
    }
    generatedByRecord = {}
    profileByEntry = setmetatable({}, { __mode = "k" })
    cachedScheduleIndex = {}
    scheduleIndexSet = {}
    persistIndexCache()

    generationQueue = {}
    generationQueueSet = {}
    pendingGeneration = {}
    generationQueueDirty = false
    cityMisses = {}

    saveRoot()
    JSONScheduleManager.invalidateEffectiveSchedules()
end

function Manager.clearRejectedCache()
    ensureRoot()
    root.rejections = {}
    saveRoot()
end

local DAYS_ORDER = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

local function sortedKeys(map)
    local keys = {}
    for key in pairs(map or {}) do
        keys[#keys + 1] = tostring(key)
    end
    table.sort(keys)
    return keys
end

function Manager.getRejectionKeys()
    ensureRoot()
    return sortedKeys(root.rejections)
end





function Manager.getHomeOwners(cellName)
    ensureRoot()
    local target = lower(tostring(cellName or ""))
    if target == "" then return {} end
    local owners = {}
    local seen = {}
    local registry = root and root.npcHomes or {}
    for recordId, row in pairs(registry) do
        if row and row.homeCell and lower(tostring(row.homeCell)) == target then
            owners[#owners + 1] = { recordId = recordId, name = row.name, homeCell = row.homeCell }
            seen[recordId] = true
        end
    end
    if root and root.schedules then
        for key, entry in pairs(root.schedules) do
            local recordId = lower(tostring(entry and entry.recordId or key))
            local homeCell = entry and entry.homeCell
            if homeCell and homeCell ~= "" and not seen[recordId]
                and lower(tostring(homeCell)) == target then
                owners[#owners + 1] = { recordId = recordId, name = entry.name, homeCell = homeCell }
                seen[recordId] = true
            end
        end
    end
    return owners
end

function Manager.isHomeCell(cellName)
    local owners = Manager.getHomeOwners(cellName)
    return #owners > 0, owners
end



function Manager.getVenue(cellName)
    ensureRoot()
    local key = lower(tostring(cellName or ""))
    if key == "" then return nil end
    local row = root and root.venues and root.venues[key]
    if not row then return nil end
    return { venueType = row.venueType, city = row.city, source = row.source }
end

function Manager.dumpAllSchedulesToLog()
    ensureRoot()
    ensureIndexCache()
    local entries = {}
    local rawCount = 0
    local unusableCount = 0
    for _, entry in pairs(root.schedules or {}) do
        rawCount = rawCount + 1
        if entry.recordId and entry.schedule and isUsableGeneratedEntry(entry) then
            table.insert(entries, entry)
        else
            unusableCount = unusableCount + 1
        end
    end

    print(string.format("[PC_GEN_SCHED_DUMP] BEGIN count=%d", #entries))
    print(string.format("[PC_GEN_SCHED_DUMP_META] raw=%d unusable=%d rejected=%d indexed=%d prunedInteriorNativeV1=%s",
        rawCount, unusableCount, countMap(root.rejections), #cachedScheduleIndex, tostring(root.prunedInteriorNativeV1 == true)))
    local rejectionReasons = {}
    for _, rejection in pairs(root.rejections or {}) do
        local reason = tostring((type(rejection) == "table" and rejection.reason) or "unknown")
        rejectionReasons[reason] = (rejectionReasons[reason] or 0) + 1
    end
    for _, reason in ipairs(sortedKeys(rejectionReasons)) do
        print(string.format("[PC_GEN_SCHED_REJECTION_SUMMARY] reason=%s count=%d",
            reason, rejectionReasons[reason] or 0))
    end
    for _, recordId in ipairs(cachedScheduleIndex) do
        local rawStored = store:getCopy(makeScheduleStoreKey(recordId))
        local decoded = decodeStoredTable(rawStored)
        print(string.format("[PC_GEN_SCHED_STORE] recordId=%s rawType=%s rawLen=%s decoded=%s usable=%s",
            tostring(recordId),
            type(rawStored),
            type(rawStored) == "string" and tostring(#rawStored) or "",
            tostring(type(decoded) == "table"),
            tostring(isUsableGeneratedEntry(decoded))))
    end
    for _, key in ipairs(sortedKeys(root.rejections)) do
        local rejection = root.rejections[key]
        if type(rejection) == "table" then
            print(string.format("[PC_GEN_SCHED_REJECTION] key=%s recordId=%s reason=%s gameDay=%s generationVersion=%s",
                key,
                tostring(rejection.recordId or ""),
                tostring(rejection.reason or "unknown"),
                tostring(rejection.gameDay or ""),
                tostring(rejection.generationVersion or "")))
        else
            print(string.format("[PC_GEN_SCHED_REJECTION] key=%s recordId= reason=%s gameDay= generationVersion=",
                key, tostring(rejection or "unknown")))
        end
    end
    for _, entry in ipairs(entries) do
        local sched = entry.schedule
        print(string.format("[PC_GEN_SCHED_DUMP_START] %s", entry.recordId))
        print(string.format("Name=%s", sched.Name or entry.name or entry.recordId))
        print(string.format("City=%s", sched.City or entry.city or ""))
        print(string.format("BaseExterior=%s", sched.BaseExterior or entry.baseExterior or ""))
        if sched.Schedule then
            for _, day in ipairs(DAYS_ORDER) do
                local blocks = sched.Schedule[day]
                if blocks then
                    for timeBlock, dest in pairs(blocks) do
                        print(string.format("SCHEDULE|%s|%s|%s", day, timeBlock, dest))
                    end
                end
            end
        end
        print(string.format("[PC_GEN_SCHED_DUMP_END] %s", entry.recordId))
    end
    print("[PC_GEN_SCHED_DUMP] COMPLETE")
end




function Manager.resetRuntimeCaches()
    root = nil
    generatedByRecord = nil
    profileByEntry = setmetatable({}, { __mode = "k" })
    rootDirty = false
    cachedScheduleIndex = nil
    scheduleIndexSet = nil
    generationQueue = {}
    generationQueueSet = {}
    pendingGeneration = {}
    generationQueueDirty = false
    cityMisses = {}
end

function Manager.debugWriteRootMetadataFixture(token)
    ensureRoot()
    local key = tostring(token or "fixture")
    root.npcHomes = root.npcHomes or {}
    root.venues = root.venues or {}
    root.rejections = root.rejections or {}
    root.npcHomes[key] = { homeCell = "Fixture: " .. key, name = key, city = "Fixture" }
    root.venues[key] = { venueType = "harness", city = "Fixture", source = key }
    root.rejections[key] = { recordId = key, reason = "harness_fixture", generationVersion = Config.GENERATION_VERSION }
    saveRoot()
    return Manager.debugReadRootMetadataFixture(key)
end

function Manager.debugReadRootMetadataFixture(token)
    ensureRoot()
    local key = tostring(token or "fixture")
    return {
        npcHomes = root.npcHomes and root.npcHomes[key] or nil,
        venues = root.venues and root.venues[key] or nil,
        rejections = root.rejections and root.rejections[key] or nil,
    }
end


function Manager.getEntryMeta(recordId)
    ensureRoot()
    local key = generatedByRecord[lower(recordId)]
    local entry = key and root.schedules[key] or nil
    if not entry then return nil end
    return { name = entry.name, city = entry.city,
        baseExterior = entry.baseExterior, nativeCell = entry.nativeCell, homeCell = Manager.getHomeCell(recordId) }
end

return Manager
