




































local core = require("openmw.core")
local storage = require("openmw.storage")

local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")

local SpatialBakeStore = {}

local SECTION_NAME = "PC_SpatialBakeCache"
local BINDING_SECTION_NAME = "PC_SpatialBindings"
local SESSION_SECTION_NAME = "PC_SessionDataCache"
local META_KEY = "meta"
local VERSION_KEY = "v"
local ENTRY_PREFIX = "entry:"

local SCHEMA_VERSION = 1
local DATA_FINGERPRINT_KINDS = { "furniture", "profiles", "sequences" }
local DEFAULT_RESOLVER_VERSIONS = {

    door = 2,














    sitting = 14,







    sleep = 5,
    sequence = 1,



    idle = 1,
    workSpot = 1,
    interior = 1,
}

local VALID_KINDS = {
    door = true,
    seat = true,
    bed = true,
    sequenceTarget = true,
    pointSet = true,
    idleSet = true,
    binding = true,
    doorWalk = true,
    workSpots = true,
    interior = true,
}


local KIND_RESOLVER = {
    door = "door",
    seat = "sitting",
    bed = "sleep",
    sequenceTarget = "sequence",
    pointSet = "sequence",
    idleSet = "idle",
    binding = nil,
    workSpots = "workSpot",
    interior = "interior",
}











local KIND_DATA_FINGERPRINT = {
    door = nil,
    seat = "furniture",
    bed = "furniture",
    sequenceTarget = "sequences",
    pointSet = nil,
    idleSet = "profiles",
    binding = "profiles",
}



local BINDING_OWNER_TYPES = {
    npc = true, role = true, sequence = true, routine = true, sermon = true,
    gathering = true, idle = true,
}
local BINDING_PURPOSES = { seat = true, bed = true, target = true, arrival = true, idle = true }
local BINDING_MODES = { hard = true, preferred = true }
local BINDING_FALLBACKS = { live = true, ordinary_assignment = true, fail_step = true, door = true }
local BINDING_POINTED_KINDS = { seat = true, bed = true, sequenceTarget = true, pointSet = true }

local DEFAULT_DELETE_BUDGET = 256




SpatialBakeStore.IDLE_SOLVER_VERSION = 1

SpatialBakeStore.SCHEMA_VERSION = SCHEMA_VERSION

local section = storage.globalSection(SECTION_NAME)
local bindingSection = storage.globalSection(BINDING_SECTION_NAME)


local cachedGeometryVersion = nil
local cachedBindingVersion = nil
local entryIndex = {}
local cellIndex = {}
local doorDestIndex = {}

local doorSourceIndex = {}

local npcRefIndex = {}
local npcRefKeys = {}
local npcRefGeneration = 0
local metaCache = nil
local lastSessionGeneration = nil

local observers = {}

local function notify(kind, cellKey, reason, entryKey)
    for _, observer in ipairs(observers) do observer(kind, cellKey, reason, entryKey) end
end



function SpatialBakeStore.observe(fn)
    observers[#observers + 1] = fn
end

local function isBindingKey(key)
    local prefix = ENTRY_PREFIX .. "binding:"
    return tostring(key):sub(1, #prefix) == prefix
end

local function sectionForKind(kind)
    return kind == "binding" and bindingSection or section
end

local function cacheVersion(kind, version)
    if kind == "binding" then
        cachedBindingVersion = version
    else
        cachedGeometryVersion = version
    end
end

local stats = {
    hits = 0,
    misses = 0,
    stales = 0,
    unsupported = 0,
    corrupt = 0,
    puts = 0,
    deletes = 0,
    reasons = {},
}

local function bumpStat(field)
    stats[field] = (stats[field] or 0) + 1
end

local function countReason(reason)
    if reason == nil then return end
    stats.reasons[reason] = (stats.reasons[reason] or 0) + 1
end

local function bumpVersion(kind)
    local target = sectionForKind(kind)
    local v = tonumber(target:get(VERSION_KEY)) or 0
    v = v + 1
    target:set(VERSION_KEY, v)
    return v
end

local function addCellIndex(key, cellKey)
    if type(cellKey) ~= "string" or cellKey == "" then return end
    local h = SpatialIdentity.cellHash(cellKey)
    local set = cellIndex[h]
    if not set then
        set = {}
        cellIndex[h] = set
    end
    set[key] = true
end

local function removeCellIndex(key, cellKey)
    if type(cellKey) ~= "string" or cellKey == "" then return end
    local h = SpatialIdentity.cellHash(cellKey)
    local set = cellIndex[h]
    if not set then return end
    set[key] = nil
    if next(set) == nil then
        cellIndex[h] = nil
    end
end



local function destinationIndexKey(cellKey)
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    return normalized and string.lower(normalized) or nil
end

local function doorDestinationKey(row)
    if type(row) ~= "table" or row.kind ~= "door" or type(row.canonical) ~= "table" then return nil end
    return destinationIndexKey(row.canonical.destinationCellKey)
end

local function addDoorDestIndex(key, row)
    local dest = doorDestinationKey(row)
    if not dest then return end
    local set = doorDestIndex[dest]
    if not set then
        set = {}
        doorDestIndex[dest] = set
    end
    if set[key] then return end
    set[key] = true
    local source = destinationIndexKey(row.cellKey)
    if source then
        local sources = doorSourceIndex[dest]
        if not sources then
            sources = {}
            doorSourceIndex[dest] = sources
        end
        sources[source] = (sources[source] or 0) + 1
    end
end

local function removeDoorDestIndex(key, row)
    local dest = doorDestinationKey(row)
    local set = dest and doorDestIndex[dest]
    if not set or not set[key] then return end
    set[key] = nil
    if next(set) == nil then
        doorDestIndex[dest] = nil
    end
    local source = destinationIndexKey(row.cellKey)
    local sources = source and doorSourceIndex[dest]
    if sources and sources[source] then
        sources[source] = sources[source] - 1
        if sources[source] <= 0 then sources[source] = nil end
        if next(sources) == nil then doorSourceIndex[dest] = nil end
    end
end

local function interiorNpcs(row)
    if type(row) ~= "table" or row.kind ~= "interior" or type(row.canonical) ~= "table" then return nil end
    return type(row.canonical.npcs) == "table" and row.canonical.npcs or nil
end

local function removeNpcRefIndex(key)
    for _, rid in ipairs(npcRefKeys[key] or {}) do
        local refs = npcRefIndex[rid]
        if refs then
            refs[key] = nil
            if next(refs) == nil then npcRefIndex[rid] = nil end
        end
    end
    npcRefKeys[key] = nil
end

local function addNpcRefIndex(key, row)
    local npcs = interiorNpcs(row)
    if not npcs then return end
    for _, npc in ipairs(npcs) do
        local rid = type(npc) == "table" and type(npc.recordId) == "string" and string.lower(npc.recordId) or nil
        if rid and rid ~= "" and npc.id ~= nil then
            local refs = npcRefIndex[rid]
            if not refs then
                refs = {}
                npcRefIndex[rid] = refs
            end
            if not refs[key] then
                local keys = npcRefKeys[key] or {}
                npcRefKeys[key] = keys
                keys[#keys + 1] = rid
                npcRefGeneration = npcRefGeneration + 1
            end
            refs[key] = { id = tostring(npc.id), cellKey = row.cellKey, epoch = row.epoch }
        end
    end
end

local function ensureIndex()
    local geometryVersion = tonumber(section:get(VERSION_KEY)) or 0
    local bindingVersion = tonumber(bindingSection:get(VERSION_KEY)) or 0
    if cachedGeometryVersion == geometryVersion and cachedBindingVersion == bindingVersion then
        return
    end
    local entries = section:asTable()
    local bindingEntries = bindingSection:asTable()
    cachedGeometryVersion = geometryVersion
    cachedBindingVersion = bindingVersion
    entryIndex = {}
    cellIndex = {}
    doorDestIndex = {}
    doorSourceIndex = {}
    npcRefIndex = {}
    npcRefKeys = {}
    for _, source in ipairs({ entries, bindingEntries }) do
        for key, row in pairs(source) do
            local keyStr = tostring(key)
            if type(row) == "table" and keyStr:sub(1, #ENTRY_PREFIX) == ENTRY_PREFIX then
                entryIndex[keyStr] = true
                addCellIndex(keyStr, row.cellKey)
                addDoorDestIndex(keyStr, row)
                addNpcRefIndex(keyStr, row)
            end
        end
    end
end





local function defaultResolvers()
    local out = {}
    for kind, version in pairs(DEFAULT_RESOLVER_VERSIONS) do out[kind] = version end
    return out
end

local function defaultMeta()
    return {
        schemaVersion = SCHEMA_VERSION,
        activeEpoch = 1,
        loadOrderFingerprint = nil,
        dataFingerprints = {},
        resolverVersions = defaultResolvers(),
        createdAt = core.getSimulationTime(),
        updatedAt = core.getSimulationTime(),
    }
end



local function computeLoadOrderFingerprint()
    local list = core.contentFiles.list
    local parts = {}
    for i = 1, #list do
        parts[i] = tostring(list[i])
    end
    return SpatialIdentity.stableHash(table.concat(parts, "|"))
end

SpatialBakeStore.loadOrderFingerprint = computeLoadOrderFingerprint

local function normalizeMeta(raw)
    local meta = type(raw) == "table" and raw or defaultMeta()
    if type(meta.schemaVersion) ~= "number" then meta.schemaVersion = SCHEMA_VERSION end
    if type(meta.activeEpoch) ~= "number" or meta.activeEpoch < 1 then meta.activeEpoch = 1 end
    if type(meta.dataFingerprints) ~= "table" then meta.dataFingerprints = {} end
    if type(meta.resolverVersions) ~= "table" then meta.resolverVersions = defaultResolvers() end
    for kind, version in pairs(DEFAULT_RESOLVER_VERSIONS) do
        local stored = meta.resolverVersions[kind]
        if type(stored) ~= "number" then
            meta.resolverVersions[kind] = version
        elseif stored < version then





            meta.resolverVersions[kind] = version
        end
    end
    return meta
end


function SpatialBakeStore.ensureMeta()
    if metaCache then return metaCache end
    local raw = section:getCopy(META_KEY)
    local meta = normalizeMeta(raw)

    if type(raw) == "table" and type(raw.schemaVersion) == "number" and raw.schemaVersion ~= SCHEMA_VERSION then
        meta.activeEpoch = meta.activeEpoch + 1
        PCLog.info("[SpatialBakeStore] schema %s -> %s: new epoch %d",
            tostring(raw.schemaVersion), tostring(SCHEMA_VERSION), meta.activeEpoch)
    end
    local liveLoadOrder = computeLoadOrderFingerprint()
    if liveLoadOrder then
        if meta.loadOrderFingerprint ~= nil and meta.loadOrderFingerprint ~= liveLoadOrder then
            meta.activeEpoch = meta.activeEpoch + 1
            PCLog.info("[SpatialBakeStore] load order changed: new epoch %d", meta.activeEpoch)
        end
        meta.loadOrderFingerprint = liveLoadOrder
    end
    meta.schemaVersion = SCHEMA_VERSION
    meta.updatedAt = core.getSimulationTime()
    metaCache = meta
    section:set(META_KEY, meta)
    notify(nil, nil, "meta")
    return meta
end

function SpatialBakeStore.getMeta()
    return SpatialBakeStore.ensureMeta()
end




function SpatialBakeStore.syncSessionFingerprints()
    local sessionMeta = storage.globalSection(SESSION_SECTION_NAME):getCopy("meta")
    local generation = sessionMeta and sessionMeta.generation
    if generation ~= nil and generation == lastSessionGeneration then return false end
    lastSessionGeneration = generation
    local dataFps = sessionMeta and sessionMeta.dataFingerprints
    if type(dataFps) ~= "table" then return false end
    local meta = SpatialBakeStore.ensureMeta()
    local changed = false
    for _, kind in ipairs(DATA_FINGERPRINT_KINDS) do
        local value = dataFps[kind]
        if value ~= nil and value ~= meta.dataFingerprints[kind] then
            meta.dataFingerprints[kind] = value
            changed = true
        end
    end
    if changed then
        meta.updatedAt = core.getSimulationTime()
        section:set(META_KEY, meta)
        notify(nil, nil, "meta")
    end
    return changed
end



function SpatialBakeStore.bumpEpoch(reason)
    local meta = SpatialBakeStore.ensureMeta()
    meta.activeEpoch = meta.activeEpoch + 1
    meta.updatedAt = core.getSimulationTime()
    section:set(META_KEY, meta)
    PCLog.info("[SpatialBakeStore] epoch %d (%s)", meta.activeEpoch, tostring(reason or "manual_clear"))
    notify(nil, nil, "meta")
    return meta.activeEpoch
end

function SpatialBakeStore.setResolverVersion(kind, version)
    local meta = SpatialBakeStore.ensureMeta()
    meta.resolverVersions[kind] = version
    meta.updatedAt = core.getSimulationTime()
    section:set(META_KEY, meta)
    notify(nil, nil, "meta")
    return true
end





local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function isFiniteVector(value)
    return type(value) == "table"
        and isFiniteNumber(value.x) and isFiniteNumber(value.y) and isFiniteNumber(value.z)
end

local function isArrayLike(value)
    if type(value) ~= "table" then return false end
    local n = 0
    for k in pairs(value) do
        if type(k) ~= "number" or k % 1 ~= 0 or k < 1 then return false end
        if k > n then n = k end
    end
    return n == #value
end

local function validateIdleCandidate(candidate, index)
    if type(candidate) ~= "table" then
        return false, string.format("candidate[%d]:not_table", index)
    end
    if type(candidate.id) ~= "string" or candidate.id == "" then
        return false, string.format("candidate[%d]:missing_id", index)
    end
    if not isFiniteVector(candidate.position) then
        return false, string.format("candidate[%d]:invalid_position", index)
    end


    if not isFiniteNumber(candidate.yaw) then
        return false, string.format("candidate[%d]:missing_yaw", index)
    end
    if candidate.radius ~= nil and not isFiniteNumber(candidate.radius) then
        return false, string.format("candidate[%d]:invalid_radius", index)
    end
    if candidate.floorBand ~= nil and not isFiniteNumber(candidate.floorBand) then
        return false, string.format("candidate[%d]:invalid_floor_band", index)
    end
    if candidate.tags ~= nil and type(candidate.tags) ~= "table" then
        return false, string.format("candidate[%d]:invalid_tags", index)
    end
    if candidate.faceTarget ~= nil and not isFiniteVector(candidate.faceTarget) then
        return false, string.format("candidate[%d]:invalid_face_target", index)
    end
    if candidate.clearance ~= nil and type(candidate.clearance) ~= "table" then
        return false, string.format("candidate[%d]:invalid_clearance", index)
    end
    if candidate.clusterId ~= nil and type(candidate.clusterId) ~= "string" then
        return false, string.format("candidate[%d]:invalid_cluster_id", index)
    end
    if candidate.provenance ~= nil and type(candidate.provenance) ~= "string" then
        return false, string.format("candidate[%d]:invalid_provenance", index)
    end
    return true
end


function SpatialBakeStore.validateIdleCanonical(canonical)
    if type(canonical) ~= "table" then return false, "canonical:not_table" end
    if not isFiniteNumber(canonical.solverVersion) or canonical.solverVersion < 1 then
        return false, "canonical:solver_version"
    end
    if type(canonical.areaFingerprint) ~= "string" or canonical.areaFingerprint == "" then
        return false, "canonical:area_fingerprint"
    end
    if type(canonical.venueType) ~= "string" or canonical.venueType == "" then
        return false, "canonical:venue_type"
    end
    if type(canonical.venueProvenance) ~= "string" or canonical.venueProvenance == "" then
        return false, "canonical:venue_provenance"
    end
    if type(canonical.candidates) ~= "table" then
        return false, "canonical:candidates_not_table"
    end
    if not isArrayLike(canonical.candidates) then
        return false, "canonical:candidates_not_array"
    end
    for i = 1, #canonical.candidates do
        local ok, err = validateIdleCandidate(canonical.candidates[i], i)
        if not ok then return false, err end
    end
    local ok, badPath, problem = FurnitureBakeCodec.scanPlainData(canonical, "canonical")
    if not ok then return false, string.format("%s:%s", badPath, problem) end
    return true
end





function SpatialBakeStore.validateDoorCanonical(canonical)
    if type(canonical) ~= "table" then return false, "canonical:not_table" end
    local rotation = canonical.destinationRotation
    if type(rotation) ~= "table" then return false, "canonical:destination_rotation" end
    if not isFiniteNumber(rotation.yaw) then return false, "canonical:missing_yaw" end
    if rotation.yawOnly ~= true then

        return true
    end

    local function validateSlot(slot, label)
        if type(slot) ~= "table" then return false, label .. ":not_table" end
        if not isFiniteVector(slot.position) then return false, label .. ":invalid_position" end
        if not isFiniteNumber(slot.yaw) then return false, label .. ":missing_yaw" end
        return true
    end

    local ok, err = validateSlot(canonical.solo, "canonical.solo")
    if not ok then return false, err end

    local spread = canonical.spread
    if type(spread) ~= "table" or type(spread.slots) ~= "table" then
        return false, "canonical:spread"
    end
    if not isArrayLike(spread.slots) then return false, "canonical:spread_not_array" end
    if #spread.slots == 0 then return false, "canonical:spread_empty" end
    for i = 1, #spread.slots do
        local slotOk, slotErr = validateSlot(spread.slots[i], "canonical.spread.slots[" .. i .. "]")
        if not slotOk then return false, slotErr end
    end
    local capacity = tonumber(spread.capacity)
    if capacity ~= nil and capacity ~= #spread.slots then
        return false, "canonical:capacity_mismatch"
    end
    return true
end






local function bindingPointedIdentity(cellKey, pointed)
    if type(pointed) ~= "table" then return nil, "pointed_not_table" end
    local kind = pointed.kind
    if not BINDING_POINTED_KINDS[kind] then return nil, "pointed_kind" end
    if kind == "seat" or kind == "bed" then
        if pointed.objectId == nil or tostring(pointed.objectId) == "" then
            return nil, "pointed_object_id"
        end
        local interaction = pointed.interaction or (kind == "seat" and "sit" or "sleep")
        if kind == "seat" and interaction ~= "sit" then return nil, "pointed_interaction" end
        if kind == "bed" and interaction ~= "sleep" then return nil, "pointed_interaction" end
        return SpatialIdentity.furnitureSlotKey(cellKey, tostring(pointed.objectId), interaction,
            pointed.profileId, tonumber(pointed.slotIndex) or 1, pointed.targetHash)
    end
    if type(pointed.identity) ~= "string" or pointed.identity == "" then
        return nil, "pointed_identity"
    end
    return pointed.identity
end







function SpatialBakeStore.validateBindingCanonical(canonical, cellKey)
    if type(canonical) ~= "table" then return false, "canonical:not_table" end



    local plainOk, plainPath, plainProblem = FurnitureBakeCodec.scanPlainData(canonical, "canonical")
    if not plainOk then
        return false, string.format("plain:%s:%s", tostring(plainPath), tostring(plainProblem))
    end
    local owner = canonical.owner
    if type(owner) ~= "table" or not BINDING_OWNER_TYPES[owner.type]
        or owner.id == nil or tostring(owner.id) == "" then
        return false, "owner"
    end
    if not BINDING_PURPOSES[canonical.purpose] then return false, "purpose" end
    if not BINDING_MODES[canonical.mode] then return false, "mode" end
    if canonical.fallback == nil or not BINDING_FALLBACKS[canonical.fallback] then
        return false, "fallback"
    end
    if canonical.stable ~= nil and type(canonical.stable) ~= "boolean" then
        return false, "stable"
    end
    if canonical.sourceFingerprint ~= nil and type(canonical.sourceFingerprint) ~= "string" then
        return false, "source_fingerprint"
    end
    if canonical.sourceName ~= nil and type(canonical.sourceName) ~= "string" then
        return false, "source_name"
    end
    if canonical.postPackage ~= nil then
        if type(canonical.postPackage) ~= "table" then return false, "post_package" end
        if canonical.postPackage.type ~= nil and type(canonical.postPackage.type) ~= "string" then
            return false, "post_package_type"
        end
    end
    if canonical.purpose == "idle" then
        if type(canonical.candidateId) ~= "string" or canonical.candidateId == "" then
            return false, "candidate_id"
        end
        if canonical.placementKey ~= nil
            and (type(canonical.placementKey) ~= "string" or canonical.placementKey == "") then
            return false, "placement_key"
        end
        return true
    end
    local identity, identityErr = bindingPointedIdentity(cellKey, canonical.pointed)
    if not identity then return false, identityErr end
    if type(canonical.pointed.cellKey) == "string" and canonical.pointed.cellKey ~= cellKey then
        return false, "pointed_cell_mismatch"
    end
    if tostring(canonical.candidateId or "") ~= identity then
        return false, "candidate_id_mismatch"
    end
    if tostring(canonical.placementKey or "")
        ~= SpatialIdentity.entryKey(canonical.pointed.kind, identity) then
        return false, "placement_key_mismatch"
    end
    return true
end






function SpatialBakeStore.validateInteriorCanonical(canonical)
    if type(canonical) ~= "table" then return false, "canonical:not_table" end
    if not isArrayLike(canonical.exits) then return false, "canonical:exits" end
    for i, exit in ipairs(canonical.exits) do
        if type(exit) ~= "table" or type(exit.id) ~= "string" or exit.id == ""
            or type(exit.dest) ~= "string" or exit.dest == ""
            or not isFiniteNumber(exit.x) or not isFiniteNumber(exit.y) or not isFiniteNumber(exit.z)
            or not isFiniteNumber(exit.lx) or not isFiniteNumber(exit.ly) or not isFiniteNumber(exit.lz) then
            return false, string.format("exit[%d]", i)
        end
    end
    if not isArrayLike(canonical.npcs) then return false, "canonical:npcs" end
    for i, npc in ipairs(canonical.npcs) do
        if type(npc) ~= "table" or type(npc.id) ~= "string" or type(npc.recordId) ~= "string" then
            return false, string.format("npc[%d]", i)
        end
    end
    local ok, badPath, problem = FurnitureBakeCodec.scanPlainData(canonical, "canonical")
    if not ok then return false, string.format("%s:%s", badPath, problem) end
    return true
end



function SpatialBakeStore.validateRow(row)
    if type(row) ~= "table" then return false, "row:not_table" end
    if row.schemaVersion ~= SCHEMA_VERSION then return false, "row:schema_version" end
    if not VALID_KINDS[row.kind] then return false, "row:kind" end
    if type(row.identity) ~= "string" or row.identity == "" then return false, "row:identity" end
    if type(row.cellKey) ~= "string" or row.cellKey == "" then return false, "row:cell_key" end
    if type(row.canonical) ~= "table" then return false, "row:canonical" end
    if row.status ~= nil and row.status ~= "valid" and row.status ~= "rejected" then
        return false, "row:status"
    end
    if row.status == "rejected" and (type(row.rejectionReason) ~= "string" or row.rejectionReason == "") then
        return false, "row:rejection_reason"
    end
    if row.kind == "idleSet" then
        local ok, err = SpatialBakeStore.validateIdleCanonical(row.canonical)
        if not ok then return false, "idle:" .. tostring(err) end
        return true
    end
    if row.kind == "door" then
        local ok, err = SpatialBakeStore.validateDoorCanonical(row.canonical)
        if not ok then return false, "door:" .. tostring(err) end
        return true
    end
    if row.kind == "bed" then
        local ok, err = FurnitureBakeCodec.validateBedPayload(row.canonical)
        if not ok then return false, "bed:" .. tostring(err) end
        return true
    end
    if row.kind == "seat" then
        local ok, err = FurnitureBakeCodec.validateSeatPayload(row.canonical)
        if not ok then return false, "seat:" .. tostring(err) end
        return true
    end
    if row.kind == "workSpots" then
        local ok, err = FurnitureBakeCodec.validateWorkSpotsCanonical(row.canonical)
        if not ok then return false, "workSpots:" .. tostring(err) end
        return true
    end
    if row.kind == "interior" then
        local ok, err = SpatialBakeStore.validateInteriorCanonical(row.canonical)
        if not ok then return false, "interior:" .. tostring(err) end
        return true
    end
    if row.kind == "binding" then
        local ok, err = SpatialBakeStore.validateBindingCanonical(row.canonical, row.cellKey)
        if not ok then return false, "binding:" .. tostring(err) end
        return true
    end
    local ok, badPath, problem = FurnitureBakeCodec.scanPlainData(row.canonical, "canonical")
    if not ok then return false, string.format("%s:%s", badPath, problem) end
    return true
end












function SpatialBakeStore.putRow(kind, opts)
    if not VALID_KINDS[kind] then return nil, "invalid_kind" end
    if type(opts) ~= "table" then return nil, "invalid_opts" end
    local meta = SpatialBakeStore.ensureMeta()
    SpatialBakeStore.syncSessionFingerprints()
    local resolverKind = KIND_RESOLVER[kind]
    local dataKind = opts.dataFingerprintKind
    if dataKind == nil then dataKind = KIND_DATA_FINGERPRINT[kind] end
    local row = {
        schemaVersion = SCHEMA_VERSION,
        epoch = meta.activeEpoch,
        kind = kind,
        identity = opts.identity,
        cellKey = opts.cellKey,
        loadOrderFingerprint = meta.loadOrderFingerprint,
        dataFingerprint = dataKind and meta.dataFingerprints[dataKind] or nil,
        dataFingerprintKind = dataKind,
        resolverVersion = resolverKind and meta.resolverVersions[resolverKind] or nil,
        status = opts.status or "valid",
        rejectionReason = opts.rejectionReason,
        canonical = opts.canonical,
        evidence = opts.evidence,
        bakedAt = opts.bakedAt or core.getSimulationTime(),
        lastValidatedAt = opts.lastValidatedAt,
    }
    local ok, err = SpatialBakeStore.validateRow(row)
    if not ok then return nil, "invalid_row", err end
    ensureIndex()
    local key = SpatialIdentity.entryKey(kind, row.identity)
    local target = sectionForKind(kind)
    target:set(key, row)
    entryIndex[key] = true
    addCellIndex(key, row.cellKey)
    addDoorDestIndex(key, row)
    if kind == "interior" then
        removeNpcRefIndex(key)
        addNpcRefIndex(key, row)
    end
    cacheVersion(kind, bumpVersion(kind))
    bumpStat("puts")
    notify(kind, row.cellKey, "put", key)
    return row
end








function SpatialBakeStore.updateEvidence(kind, identity, evidence)
    if not VALID_KINDS[kind] then return nil, "invalid_kind" end
    if type(identity) ~= "string" or identity == "" then return nil, "invalid_identity" end
    if type(evidence) ~= "table" then return nil, "invalid_evidence" end
    local plainOk, badPath, problem = FurnitureBakeCodec.scanPlainData(evidence, "evidence")
    if not plainOk then
        return nil, "invalid_evidence", string.format("%s:%s", tostring(badPath), tostring(problem))
    end
    ensureIndex()
    local key = SpatialIdentity.entryKey(kind, identity)
    local target = sectionForKind(kind)
    local raw = target:getCopy(key)
    if type(raw) ~= "table" then
        entryIndex[key] = nil
        bumpStat("misses")
        countReason("no_row")
        return nil, "miss", "no_row"
    end
    if raw.kind ~= kind then
        bumpStat("corrupt")
        countReason("corrupt_row")
        return nil, "corrupt", "kind_mismatch"
    end
    if tostring(raw.identity) ~= identity then
        bumpStat("corrupt")
        countReason("corrupt_row")
        return nil, "corrupt", "identity_mismatch"
    end
    local row = {}
    for field, value in pairs(raw) do row[field] = value end
    row.evidence = evidence
    local ok, err = SpatialBakeStore.validateRow(row)
    if not ok then return nil, "invalid_row", err end
    target:set(key, row)
    cacheVersion(kind, bumpVersion(kind))
    bumpStat("puts")
    notify(kind, row.cellKey, "evidence")
    return row
end

function SpatialBakeStore.putIdleSet(cellKey, canonical, opts)
    opts = opts or {}
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "invalid_cell_key" end
    if canonical == nil or canonical.solverVersion == nil then
        return nil, "missing_solver_version"
    end
    if canonical.solverVersion ~= SpatialBakeStore.IDLE_SOLVER_VERSION then
        return nil, "solver_version_mismatch"
    end
    local ok, err = SpatialBakeStore.validateIdleCanonical(canonical)
    if not ok then return nil, "invalid_canonical", err end
    return SpatialBakeStore.putRow("idleSet", {
        identity = SpatialIdentity.idleSetKey(key),
        cellKey = key,
        canonical = canonical,
        evidence = opts.evidence,
        bakedAt = opts.bakedAt,
        dataFingerprintKind = opts.dataFingerprintKind,
    })
end

















function SpatialBakeStore.putBinding(ownerType, ownerId, cellKey, purpose, canonical, opts)
    opts = opts or {}
    if type(canonical) ~= "table" then return nil, "invalid_canonical" end
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "invalid_cell_key" end

    local owner = canonical.owner
    if owner == nil then
        owner = { type = ownerType, id = ownerId }
    end
    if type(owner) ~= "table" or not BINDING_OWNER_TYPES[owner.type]
        or owner.id == nil or tostring(owner.id) == "" then
        return nil, "invalid_owner"
    end
    local resolvedPurpose = purpose or canonical.purpose
    if canonical.purpose ~= nil and purpose ~= nil and canonical.purpose ~= purpose then
        return nil, "purpose_mismatch"
    end
    if not BINDING_PURPOSES[resolvedPurpose] then return nil, "invalid_purpose" end

    local pointed = canonical.pointed
    local candidateId = canonical.candidateId
    local placementKey = canonical.placementKey
    if resolvedPurpose ~= "idle" then
        if type(pointed) ~= "table" then return nil, "missing_pointed" end
        local kind = pointed.kind
        if not BINDING_POINTED_KINDS[kind] then return nil, "invalid_pointed_kind" end
        if kind == "seat" or kind == "bed" then
            pointed = {
                kind = kind,
                cellKey = key,
                objectId = tostring(pointed.objectId),
                interaction = pointed.interaction or (kind == "seat" and "sit" or "sleep"),
                profileId = pointed.profileId,
                slotIndex = tonumber(pointed.slotIndex) or 1,
                targetHash = pointed.targetHash,
            }
        else
            pointed = {
                kind = kind,
                cellKey = key,
                identity = pointed.identity ~= nil and tostring(pointed.identity) or nil,
            }
        end
        local identity, identityErr = bindingPointedIdentity(key, pointed)
        if not identity then return nil, "invalid_pointed", identityErr end
        if candidateId ~= nil and tostring(candidateId) ~= identity then
            return nil, "candidate_id_mismatch"
        end
        candidateId = identity
        local expectedPlacementKey = SpatialIdentity.entryKey(kind, identity)
        if placementKey ~= nil and tostring(placementKey) ~= expectedPlacementKey then
            return nil, "placement_key_mismatch"
        end
        placementKey = expectedPlacementKey
    end

    local row = {
        owner = { type = owner.type, id = tostring(owner.id) },
        purpose = resolvedPurpose,
        placementKey = placementKey and tostring(placementKey) or nil,
        candidateId = candidateId and tostring(candidateId) or nil,
        pointed = pointed,
        mode = canonical.mode,
        stable = canonical.stable,
        postPackage = canonical.postPackage,
        fallback = canonical.fallback,
        sourceName = canonical.sourceName,
        sourceFingerprint = canonical.sourceFingerprint,
    }
    local ok, err = SpatialBakeStore.validateBindingCanonical(row, key)
    if not ok then return nil, "invalid_binding", err end

    local identity = opts.identity
        or SpatialIdentity.bindingKey(owner.type, tostring(owner.id), key, resolvedPurpose)
    return SpatialBakeStore.putRow("binding", {
        identity = identity,
        cellKey = key,
        canonical = row,
        evidence = opts.evidence,
        bakedAt = opts.bakedAt,
    })
end











function SpatialBakeStore.putDoor(opts)
    if type(opts) ~= "table" then return nil, "invalid_opts" end
    local sourceKey = SpatialIdentity.normalizeCellKey(opts.sourceCellKey)
    if not sourceKey then return nil, "invalid_source_cell" end
    local destKey = SpatialIdentity.normalizeCellKey(opts.destinationCellKey)
    if not destKey then return nil, "invalid_destination_cell" end
    if opts.sourceDoorId == nil or tostring(opts.sourceDoorId) == "" then
        return nil, "missing_source_door_id"
    end
    local identity = opts.identity
        or SpatialIdentity.doorRouteKey(sourceKey, destKey, tostring(opts.sourceDoorId))
    return SpatialBakeStore.putRow("door", {
        identity = identity,
        cellKey = sourceKey,
        canonical = opts.canonical,
        evidence = opts.evidence,
        status = opts.status,
        rejectionReason = opts.rejectionReason,
        bakedAt = opts.bakedAt,
        lastValidatedAt = opts.lastValidatedAt,
    })
end










function SpatialBakeStore.putBed(opts)
    if type(opts) ~= "table" then return nil, "invalid_opts" end
    local cellKey = SpatialIdentity.normalizeCellKey(opts.cellKey)
    if not cellKey then return nil, "invalid_cell_key" end
    if opts.objectId == nil or tostring(opts.objectId) == "" then
        return nil, "missing_object_id"
    end
    local interaction = opts.interaction or "sleep"
    local slotIndex = tonumber(opts.slotIndex) or 1
    local identity = opts.identity
        or SpatialIdentity.furnitureSlotKey(cellKey, tostring(opts.objectId), interaction,
            opts.profileId, slotIndex, opts.targetHash)
    return SpatialBakeStore.putRow("bed", {
        identity = identity,
        cellKey = cellKey,
        canonical = opts.canonical,
        evidence = opts.evidence,
        status = opts.status,
        rejectionReason = opts.rejectionReason,
        bakedAt = opts.bakedAt,
        lastValidatedAt = opts.lastValidatedAt,
    })
end













function SpatialBakeStore.putSeat(opts)
    if type(opts) ~= "table" then return nil, "invalid_opts" end
    local cellKey = SpatialIdentity.normalizeCellKey(opts.cellKey)
    if not cellKey then return nil, "invalid_cell_key" end
    if opts.objectId == nil or tostring(opts.objectId) == "" then
        return nil, "missing_object_id"
    end
    local interaction = opts.interaction or "sit"
    local slotIndex = tonumber(opts.slotIndex) or 1
    local identity = opts.identity
        or SpatialIdentity.furnitureSlotKey(cellKey, tostring(opts.objectId), interaction,
            opts.profileId, slotIndex, opts.targetHash)
    return SpatialBakeStore.putRow("seat", {
        identity = identity,
        cellKey = cellKey,
        canonical = opts.canonical,
        evidence = opts.evidence,
        status = opts.status,
        rejectionReason = opts.rejectionReason,
        bakedAt = opts.bakedAt,
        lastValidatedAt = opts.lastValidatedAt,
    })
end








local function unservable(raw, kind, meta)
    local structuralOk, structuralErr = SpatialBakeStore.validateRow(raw)
    if not structuralOk then return "corrupt", structuralErr or "corrupt_row", "corrupt" end
    if raw.epoch ~= meta.activeEpoch then return "stale", "epoch_mismatch", "stales" end
    if raw.loadOrderFingerprint ~= nil and raw.loadOrderFingerprint ~= meta.loadOrderFingerprint then
        return "stale", "load_order_mismatch", "stales"
    end
    if raw.dataFingerprintKind ~= nil then
        local expected = meta.dataFingerprints[raw.dataFingerprintKind]
        if raw.dataFingerprint ~= nil and expected ~= nil and raw.dataFingerprint ~= expected then
            return "stale", "data_fingerprint_mismatch", "stales"
        end
        if raw.dataFingerprint == nil and expected ~= nil then

            return "stale", "data_fingerprint_mismatch", "stales"
        end
    end
    local resolverKind = KIND_RESOLVER[kind]
    if resolverKind and raw.resolverVersion ~= meta.resolverVersions[resolverKind] then
        return "stale", "resolver_version_mismatch", "stales"
    end
    if raw.status == "rejected" then return "rejected", raw.rejectionReason or "rejected", nil end
    return nil
end


function SpatialBakeStore.servableRows(kind, cellKey, onlyKeys)
    SpatialBakeStore.syncSessionFingerprints()
    local meta = SpatialBakeStore.ensureMeta()
    local out = {}
    for _, raw in ipairs(SpatialBakeStore.listRows(kind, cellKey, math.huge, onlyKeys).rows) do
        if not unservable(raw, kind, meta) then out[#out + 1] = raw end
    end
    return out
end

function SpatialBakeStore.getRow(kind, identity)
    ensureIndex()
    SpatialBakeStore.syncSessionFingerprints()
    local meta = SpatialBakeStore.ensureMeta()
    local key = SpatialIdentity.entryKey(kind, identity)
    local raw = sectionForKind(kind):getCopy(key)
    if type(raw) ~= "table" then


        entryIndex[key] = nil
        bumpStat("misses")
        countReason("no_row")
        return nil, "miss", "no_row"
    end
    if raw.identity ~= tostring(identity) and SpatialBakeStore.validateRow(raw) then

        bumpStat("corrupt")
        countReason("corrupt_row")
        return nil, "corrupt", "identity_mismatch"
    end
    local status, reason, stat = unservable(raw, kind, meta)
    if status then
        if stat then bumpStat(stat) end
        countReason(status == "rejected" and reason or (status == "corrupt" and "corrupt_row" or reason))
        return nil, status, reason
    end
    bumpStat("hits")
    return raw, "hit"
end




function SpatialBakeStore.getIdleSet(cellKey)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    local meta = SpatialBakeStore.ensureMeta()
    if (meta.resolverVersions.idle or 0) <= 0 then
        bumpStat("unsupported")
        countReason("unsupported")
        return nil, "unsupported", "unsupported"
    end
    local row, status, reason = SpatialBakeStore.getRow("idleSet", SpatialIdentity.idleSetKey(key))
    if not row then return nil, status, reason end
    local solverVersion = row.canonical and row.canonical.solverVersion
    if type(solverVersion) ~= "number" or solverVersion <= 0 then
        bumpStat("unsupported")
        countReason("unsupported")
        return nil, "unsupported", "unsupported"
    end
    if solverVersion ~= SpatialBakeStore.IDLE_SOLVER_VERSION then
        bumpStat("stales")
        countReason("resolver_version_mismatch")
        return nil, "stale", "resolver_version_mismatch"
    end
    return row, "hit"
end


function SpatialBakeStore.getWorkSpots(cellKey)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    return SpatialBakeStore.getRow("workSpots", SpatialIdentity.workSpotsKey(key))
end

local function writeWorkSpots(key, objects, evidence)
    return SpatialBakeStore.putRow("workSpots", {
        identity = SpatialIdentity.workSpotsKey(key),
        cellKey = key,
        canonical = { version = FurnitureBakeCodec.WORK_SPOT_VERSION, cellKey = key, objects = objects },
        evidence = evidence,
    })
end



function SpatialBakeStore.putWorkSpotObjects(cellKey, solved, evidence)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "invalid_cell_key" end
    local latest = {}
    for i, object in ipairs(solved) do latest[object.objectId] = i end
    local row = SpatialBakeStore.getWorkSpots(key)
    local objects = {}
    for _, entry in ipairs(row and row.canonical.objects or {}) do
        if not latest[entry.objectId] then objects[#objects + 1] = entry end
    end
    for i, object in ipairs(solved) do
        if latest[object.objectId] == i then objects[#objects + 1] = object end
    end
    return writeWorkSpots(key, objects, evidence)
end



function SpatialBakeStore.keepWorkSpotObjects(cellKey, keep)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return 0 end
    local row = SpatialBakeStore.getWorkSpots(key)
    if not row then return 0 end
    local objects = {}
    for _, entry in ipairs(row.canonical.objects) do
        if keep(entry) then objects[#objects + 1] = entry end
    end
    local dropped = #row.canonical.objects - #objects
    if dropped > 0 then writeWorkSpots(key, objects, row.evidence) end
    return dropped
end



local function doorWalkIdentity(cellKey, fromDoorId, toDoorId, fromPos, toPos)
    local function at(p)
        return string.format("%d,%d,%d", math.floor(p.x / 16 + 0.5), math.floor(p.y / 16 + 0.5),
            math.floor(p.z / 16 + 0.5))
    end
    return table.concat({ "doorWalk", cellKey, tostring(fromDoorId), tostring(toDoorId), at(fromPos), at(toPos) }, "|")
end



function SpatialBakeStore.putDoorWalk(cellKey, fromDoorId, toDoorId, fromPos, toPos, distance)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "invalid_cell_key" end
    return SpatialBakeStore.putRow("doorWalk", {
        identity = doorWalkIdentity(key, fromDoorId, toDoorId, fromPos, toPos),
        cellKey = key,
        canonical = { distance = distance },
    })
end

function SpatialBakeStore.getDoorWalk(cellKey, fromDoorId, toDoorId, fromPos, toPos)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil end
    local row = SpatialBakeStore.getRow("doorWalk", doorWalkIdentity(key, fromDoorId, toDoorId, fromPos, toPos))
    return row and tonumber(row.canonical.distance) or nil
end

local function interiorIdentity(cellKey)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    return key and ("interior|" .. string.lower(key)) or nil, key
end


function SpatialBakeStore.putInterior(cellKey, canonical)
    local identity, key = interiorIdentity(cellKey)
    if not identity or SpatialIdentity.cellKeyIsExterior(key) then return nil, "invalid_cell_key" end
    return SpatialBakeStore.putRow("interior", { identity = identity, cellKey = key, canonical = canonical })
end


function SpatialBakeStore.getInterior(cellKey)
    local identity = interiorIdentity(cellKey)
    if not identity then return nil, "miss", "invalid_cell_key" end
    return SpatialBakeStore.getRow("interior", identity)
end



function SpatialBakeStore.npcRefGeneration()
    ensureIndex()
    return npcRefGeneration
end


function SpatialBakeStore.npcRefRecords()
    ensureIndex()
    return npcRefIndex
end



function SpatialBakeStore.findNpcRefs(recordId)
    ensureIndex()
    local rid = string.lower(tostring(recordId or ""))
    local refs = npcRefIndex[rid]
    if not refs then return {} end
    local epoch = SpatialBakeStore.ensureMeta().activeEpoch
    local out = {}
    for _, ref in pairs(refs) do
        if ref.epoch == epoch then out[#out + 1] = { id = ref.id, cellKey = ref.cellKey } end
    end
    table.sort(out, function(a, b)
        if a.cellKey ~= b.cellKey then return tostring(a.cellKey) < tostring(b.cellKey) end
        return a.id < b.id
    end)
    return out
end


function SpatialBakeStore.getDoor(sourceCellKey, destinationCellKey, sourceDoorId)
    local sourceKey = SpatialIdentity.normalizeCellKey(sourceCellKey)
    local destKey = SpatialIdentity.normalizeCellKey(destinationCellKey)
    if not sourceKey or not destKey then return nil, "miss", "invalid_cell_key" end
    if sourceDoorId == nil or tostring(sourceDoorId) == "" then
        return nil, "miss", "missing_source_door_id"
    end
    return SpatialBakeStore.getRow("door",
        SpatialIdentity.doorRouteKey(sourceKey, destKey, tostring(sourceDoorId)))
end


function SpatialBakeStore.getBed(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    if objectId == nil or tostring(objectId) == "" then
        return nil, "miss", "missing_object_id"
    end
    return SpatialBakeStore.getRow("bed",
        SpatialIdentity.furnitureSlotKey(key, tostring(objectId), interaction or "sleep",
            profileId, tonumber(slotIndex) or 1, targetHash))
end


function SpatialBakeStore.getSeat(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    if objectId == nil or tostring(objectId) == "" then
        return nil, "miss", "missing_object_id"
    end
    return SpatialBakeStore.getRow("seat",
        SpatialIdentity.furnitureSlotKey(key, tostring(objectId), interaction or "sit",
            profileId, tonumber(slotIndex) or 1, targetHash))
end


function SpatialBakeStore.getBinding(ownerType, ownerId, cellKey, purpose)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    return SpatialBakeStore.getRow("binding",
        SpatialIdentity.bindingKey(ownerType, ownerId, key, purpose))
end








function SpatialBakeStore.findRowsForObject(kind, cellKey, objectId, opts)
    if kind ~= "seat" and kind ~= "bed" then return nil, "invalid_kind" end
    opts = opts or {}
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "invalid_cell_key" end
    if objectId == nil or tostring(objectId) == "" then return nil, "missing_object_id" end
    local wantedObject = tostring(objectId)
    local listed = SpatialBakeStore.listRows(kind, key, tonumber(opts.limit) or 256)
    local rows = {}
    for _, candidate in ipairs(listed and listed.rows or {}) do
        local canonical = candidate.canonical
        local object = type(canonical) == "table" and canonical.object or nil
        if type(object) == "table" and tostring(object.objectId) == wantedObject then
            local slotOk = opts.slotIndex == nil
                or tonumber(opts.slotIndex) == tonumber(canonical.slotIndex)
            local profileOk = opts.profileId == nil
                or tostring(opts.profileId) == tostring(canonical.profileId)
            if slotOk and profileOk then
                local row = SpatialBakeStore.getRow(kind, candidate.identity)
                if row then rows[#rows + 1] = row end
            end
        end
    end
    if #rows == 0 then return nil, "no_row" end
    table.sort(rows, function(a, b)
        local sa = tonumber(a.canonical.slotIndex) or 1
        local sb = tonumber(b.canonical.slotIndex) or 1
        if sa ~= sb then return sa < sb end
        return tostring(a.identity) < tostring(b.identity)
    end)
    return rows
end



local function copyRows(keys, kind, limit)
    table.sort(keys)
    local rows = {}
    local truncated = false
    local cap = tonumber(limit) or 50
    if cap < 1 then cap = 1 end
    local sourceSection = sectionForKind(kind)
    for i = 1, #keys do
        local raw = sourceSection:getCopy(keys[i])
        if type(raw) == "table" and (kind == nil or raw.kind == kind) then
            if #rows >= cap then
                truncated = true
                break
            end
            rows[#rows + 1] = raw
        end
    end
    return { rows = rows, truncated = truncated }
end

function SpatialBakeStore.listRows(kind, cellKey, limit, onlyKeys)
    ensureIndex()
    local keys = {}
    local source
    if cellKey ~= nil then
        local normalized = SpatialIdentity.normalizeCellKey(cellKey)
        if not normalized then return { rows = {}, truncated = false, error = "invalid_cell_key" } end
        source = cellIndex[SpatialIdentity.cellHash(normalized)] or {}
    else
        source = entryIndex or {}
    end

    local prefix = kind ~= nil and (ENTRY_PREFIX .. tostring(kind) .. ":") or nil
    for key in pairs(source) do
        if (not onlyKeys or onlyKeys[key]) and (not prefix or key:sub(1, #prefix) == prefix) then
            keys[#keys + 1] = key
        end
    end
    return copyRows(keys, kind, limit)
end




function SpatialBakeStore.listDoorsTo(destinationCellKey, limit)
    ensureIndex()
    local dest = destinationIndexKey(destinationCellKey)
    if not dest then return { rows = {}, truncated = false, error = "invalid_cell_key" } end
    local keys = {}
    for key in pairs(doorDestIndex[dest] or {}) do keys[#keys + 1] = key end
    return copyRows(keys, "door", limit)
end



function SpatialBakeStore.doorSourcesTo(destinationCellKey)
    ensureIndex()
    local dest = destinationIndexKey(destinationCellKey)
    return dest and doorSourceIndex[dest] or nil
end

function SpatialBakeStore.countRows(kind, cellKey)
    local listed = SpatialBakeStore.listRows(kind, cellKey, 100000)
    return #listed.rows, listed.truncated
end


function SpatialBakeStore.hasRows(kind, cellKey)
    ensureIndex()
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    local set = normalized and cellIndex[SpatialIdentity.cellHash(normalized)]
    if not set then return false end
    local prefix = ENTRY_PREFIX .. tostring(kind) .. ":"
    for key in pairs(set) do
        if key:sub(1, #prefix) == prefix then return true end
    end
    return false
end





local function deleteEntries(kind, cellKey, predicate, budget, keyPrefix)
    ensureIndex()
    local cap = tonumber(budget) or DEFAULT_DELETE_BUDGET
    if cap < 1 then cap = 1 end



    local scanCap = cap * 4
    if scanCap < 256 then scanCap = 256 end
    local targetBinding = kind == "binding"
    local keys = {}
    for key in pairs(entryIndex) do
        local isBinding = isBindingKey(key)
        if isBinding == targetBinding and (keyPrefix == nil or key:sub(1, #keyPrefix) == keyPrefix) then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    local deleted = 0
    local truncated = false
    local scanned = 0
    local removed = {}
    local target = sectionForKind(kind)
    for i = 1, #keys do
        local key = keys[i]
        scanned = scanned + 1
        if scanned > scanCap then
            truncated = true
            break
        end
        local raw = target:getCopy(key)
        if type(raw) == "table" and (cellKey == nil or raw.cellKey == cellKey) and predicate(raw, key) then
            if deleted >= cap then
                truncated = true
                break
            end
            target:set(key, nil)
            entryIndex[key] = nil
            removeCellIndex(key, raw.cellKey)
            removeDoorDestIndex(key, raw)
            removeNpcRefIndex(key)
            deleted = deleted + 1
            removed[#removed + 1] = raw
        end
    end
    if deleted > 0 then
        cacheVersion(kind, bumpVersion(kind))
        stats.deletes = stats.deletes + deleted
        for _, raw in ipairs(removed) do notify(raw.kind, raw.cellKey, "delete") end
    end
    return { deleted = deleted, truncated = truncated }
end




function SpatialBakeStore.deleteScope(kind, cellKey, budget)
    if kind ~= nil and not VALID_KINDS[kind] then return nil, "invalid_kind" end
    local normalized = nil
    if cellKey ~= nil then
        normalized = SpatialIdentity.normalizeCellKey(cellKey)
        if not normalized then return nil, "invalid_cell_key" end
    end
    local scopeKind = kind == "binding" and "binding" or "geometry"
    return deleteEntries(scopeKind, normalized, function(row)
        if kind ~= nil and row.kind ~= kind then return false end
        return true
    end, budget)
end



function SpatialBakeStore.deleteEntry(kind, identity)
    if not VALID_KINDS[kind] then return nil, "invalid_kind" end
    ensureIndex()
    local key = SpatialIdentity.entryKey(kind, identity)
    local target = sectionForKind(kind)
    local raw = target:getCopy(key)
    if type(raw) ~= "table" then return { deleted = 0, truncated = false } end
    target:set(key, nil)
    entryIndex[key] = nil
    removeCellIndex(key, raw.cellKey)
    removeDoorDestIndex(key, raw)
    removeNpcRefIndex(key)
    cacheVersion(kind, bumpVersion(kind))
    stats.deletes = stats.deletes + 1
    notify(kind, raw.cellKey, "delete")
    return { deleted = 1, truncated = false }
end





function SpatialBakeStore.getStats()
    local reasons = {}
    for reason, count in pairs(stats.reasons) do
        reasons[#reasons + 1] = { reason = reason, count = count }
    end
    table.sort(reasons, function(a, b) return a.reason < b.reason end)
    return {
        hits = stats.hits,
        misses = stats.misses,
        stales = stats.stales,
        unsupported = stats.unsupported,
        corrupt = stats.corrupt,
        puts = stats.puts,
        deletes = stats.deletes,
        reasons = reasons,
    }
end




function SpatialBakeStore.resetRuntimeState()
    cachedGeometryVersion = nil
    cachedBindingVersion = nil
    entryIndex = {}
    cellIndex = {}
    doorDestIndex = {}
    doorSourceIndex = {}
    npcRefIndex = {}
    npcRefKeys = {}
    metaCache = nil
    lastSessionGeneration = nil
    SpatialBakeStore.resetStats()
end

function SpatialBakeStore.resetStats()
    stats = {
        hits = 0,
        misses = 0,
        stales = 0,
        unsupported = 0,
        corrupt = 0,
        puts = 0,
        deletes = 0,
        reasons = {},
    }
end


function SpatialBakeStore.debugWriteRawEntry(kind, identity, row)
    ensureIndex()
    local key = SpatialIdentity.entryKey(kind, identity)
    local target = sectionForKind(kind)
    target:set(key, row)
    entryIndex[key] = true
    addCellIndex(key, type(row) == "table" and row.cellKey or nil)
    addDoorDestIndex(key, row)
    removeNpcRefIndex(key)
    addNpcRefIndex(key, row)
    cacheVersion(kind, bumpVersion(kind))
    notify(kind, type(row) == "table" and row.cellKey or nil, "put")
    return true
end

return SpatialBakeStore
