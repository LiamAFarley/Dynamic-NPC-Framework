






local util = require("openmw.util")
local types = require("openmw.types")

local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ScopeMatcher = require("scripts.ProceduralChatter.Shared.FurnitureProfileScopeMatcher")
local Fallbacks = require("scripts.ProceduralChatter.Shared.FurnitureProfileFallbacks")
local Diagnostics = require("scripts.ProceduralChatter.Shared.FurnitureProfileDiagnostics")
local ScalePolicy = require("scripts.ProceduralChatter.Shared.ScalePolicy")
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local GeometryConfig = require('scripts.ProceduralChatter.Data.Config.FurnitureGeometryConfig')
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local Catalog = {}

local loaded = false
local hydratedFromCache = false
local importedCacheGeneration = nil
local lastFileCount = 0
local diagnostics = Diagnostics.new()
local generation = 0

local profilesByRecord = { sit = {}, sleep = {} }
local profilesByModel = { sit = {}, sleep = {} }
local authoredByModel = { sit = {}, sleep = {} }
local scopedProfilesByRecord = { sit = {}, sleep = {} }
local scopedProfilesByModel = { sit = {}, sleep = {} }
local variants = { sit = {}, sleep = {} }
local objectOverrides = { sit = {}, sleep = {} }
local animationOffsets = {}
local tableRecords = {}
local tableModels = {}
local fallbackSettings = { allowFallbackSitting = true, allowFallbackBackedChairs = true }

local knownIds = nil

local function normalize(s)
    return s and string.lower(tostring(s)) or ""
end

local function basename(path)
    path = normalize(path)
    return path:match("([^/\\]+)$") or path
end

local function normalizeInteractionType(s)
    s = normalize(s)
    if s == "sitting" then return "sit" end
    if s == "sleeping" then return "sleep" end
    return s
end

local SEAT_KEYWORDS = { "bench", "stool", "chair", "barstool", "seat" }

local function looksLikeFurniture(id, keywords)
    if not id or id == "" then return false end
    for _, kw in ipairs(keywords) do
        if id:find(kw, 1, true) then return true end
    end
    return false
end

local function copyOffset(off)
    if not off then return nil end
    return { x = off.x or 0, y = off.y or 0, z = off.z or 0 }
end



local function copyPlain(value)
    local kind = type(value)
    if kind ~= "table" and kind ~= "userdata" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copyPlain(v) end
    return out
end

local function variantSummary(variant)
    if not variant then return nil end
    return {
        yawBucket90 = variant.yawBucket90,
        yawMinDeg = variant.yawMinDeg,
        yawMaxDeg = variant.yawMaxDeg,
        finalRightOffset = variant.finalRightOffset,
        finalForwardOffset = variant.finalForwardOffset,
        finalZOffset = variant.finalZOffset,
        yawOffset = variant.yawOffset,
        objectX = variant.objectX,
        objectY = variant.objectY,
        objectZ = variant.objectZ,
    }
end

local function cloneSlot(slot)
    return {
        slotId = slot.slotId,
        interactionType = slot.interactionType,
        profileId = slot.profileId,
        localOffset = copyOffset(slot.localOffset),
        localFacingYaw = slot.localFacingYaw,
        approachOffset = copyOffset(slot.approachOffset),
        exitOffset = copyOffset(slot.exitOffset),
        usesSharedSeatAnchor = slot.usesSharedSeatAnchor,
        flags = copyPlain(slot.flags) or {},
        root = copyOffset(slot.root),
        anchor = copyOffset(slot.anchor),
        poseDelta = copyOffset(slot.poseDelta),
        support = copyOffset(slot.support),
        yaw = slot.yaw,
    }
end

local function cloneProfile(profile)
    local copy = {}
    for k, v in pairs(profile) do
        if k ~= "slots" and k ~= "flags" and k ~= "approachOffsets" then
            copy[k] = copyPlain(v)
        end
    end
    copy.flags = copyPlain(profile.flags) or {}
    copy.approachOffsets = copyPlain(profile.approachOffsets) or {}
    copy.slots = {}
    for _, slot in ipairs(profile.slots or {}) do
        copy.slots[#copy.slots + 1] = cloneSlot(slot)
    end
    return copy
end

local function mergeProfileSlots(existing, incoming)
    if not existing then return incoming end
    if not incoming then return existing end
    local slotMap = {}
    for i, slot in ipairs(existing.slots or {}) do
        slotMap[slot.slotId] = i
    end
    for _, slot in ipairs(incoming.slots or {}) do
        local idx = slotMap[slot.slotId]
        if idx then
            existing.slots[idx] = cloneSlot(slot)
        else
            table.insert(existing.slots, cloneSlot(slot))
            slotMap[slot.slotId] = #existing.slots
        end
    end

    for k, v in pairs(incoming) do
        if k ~= "slots" and k ~= "flags" and k ~= "approachOffsets" and v ~= nil then
            existing[k] = v
        end
    end
    return existing
end

local function mergeLegacyProfile(existing, profile)
    if not existing then return profile end
    for _, slot in ipairs(profile.slots or {}) do
        existing.slots[#existing.slots + 1] = slot
    end
    return existing
end

local function addProfile(profile, allowSlotMerge)
    local kind = profile.interactionType
    if kind ~= "sit" and kind ~= "sleep" then return end

    local rid = normalize(profile.recordId)
    local model = normalize(profile.model)

    if profile.source == "legacy" and rid ~= "" and profilesByRecord[kind][rid]
        and profilesByRecord[kind][rid].source == "legacy" then
        mergeLegacyProfile(profilesByRecord[kind][rid], profile)
        return
    end

    if rid ~= "" then
        if profilesByRecord[kind][rid] and allowSlotMerge then
            profilesByRecord[kind][rid] = mergeProfileSlots(profilesByRecord[kind][rid], profile)
        else
            if profilesByRecord[kind][rid] then
                diagnostics.duplicateRowsDetected = diagnostics.duplicateRowsDetected + 1
            end
            profilesByRecord[kind][rid] = cloneProfile(profile)
        end
    end
    if model ~= "" then
        if profilesByModel[kind][model] and allowSlotMerge then
            profilesByModel[kind][model] = mergeProfileSlots(profilesByModel[kind][model], profile)
        else
            profilesByModel[kind][model] = cloneProfile(profile)
        end
    end
end

local function parseScopedPlaceKey(path)
    local norm = normalize(path)
    local key = norm:match("furnitureprofiles/sdp/places/([^/\\]+)/")
    return key or ""
end

local function addScopedProfile(profile, scope)
    local kind = profile.interactionType
    if kind ~= "sit" and kind ~= "sleep" then return end
    local entry = { profile = cloneProfile(profile), scope = scope or {} }
    local rid = normalize(profile.recordId)
    local model = normalize(profile.model)
    if rid ~= "" then
        scopedProfilesByRecord[kind][rid] = scopedProfilesByRecord[kind][rid] or {}
        table.insert(scopedProfilesByRecord[kind][rid], entry)
    end
    if model ~= "" then
        scopedProfilesByModel[kind][model] = scopedProfilesByModel[kind][model] or {}
        table.insert(scopedProfilesByModel[kind][model], entry)
    end
end

local function getObjectRecordId(obj)
    return normalize(obj and obj.recordId or "")
end

local function getObjectModel(obj)
    local model = ""
    local rec = obj.type.record(obj)
    model = rec and rec.model or ""
    if model == "" and types.Static.objectIsInstance(obj) then
        local rec2 = types.Static.record(obj)
        model = rec2 and rec2.model or ""
    end
    if model == "" and types.Activator.objectIsInstance(obj) then
        local rec2 = types.Activator.record(obj)
        model = rec2 and rec2.model or ""
    end
    return normalize(model)
end

local function yawDeg(obj)
    local yaw = obj.rotation:getYaw()
    local deg = yaw * 180 / math.pi
    while deg < 0 do deg = deg + 360 end
    while deg >= 360 do deg = deg - 360 end
    return deg
end

local function yawBucket90(deg)
    return math.floor((deg + 45) / 90) * 90 % 360
end

local function objectPositionMatches(variant, obj)
    if not variant.objectX and not variant.objectY and not variant.objectZ then return true end
    if not variant.objectX or not variant.objectY or not variant.objectZ then return false end
    local p = obj.position
    if not p then return false end
    local dx = math.abs((p.x or 0) - variant.objectX)
    local dy = math.abs((p.y or 0) - variant.objectY)
    local dz = math.abs((p.z or 0) - variant.objectZ)
    return dx <= 2 and dy <= 2 and dz <= 2
end

local function yawMatches(variant, deg)
    if variant.yawMinDeg and variant.yawMaxDeg then
        return deg >= variant.yawMinDeg and deg <= variant.yawMaxDeg
    end
    if variant.yawBucket90 then
        return yawBucket90(deg) == variant.yawBucket90
    end
    return true
end

local function variantMatches(variant, profile, obj, slot)
    local rid = getObjectRecordId(obj)
    local model = getObjectModel(obj)
    if variant.recordId ~= "" and variant.recordId ~= rid then return false end
    if variant.model ~= "" and model ~= "" and variant.model ~= model then return false end
    if variant.profileId ~= "" and variant.profileId ~= profile.profileId then return false end
    if variant.slotId ~= "" and slot and variant.slotId ~= slot.slotId then return false end
    if not objectPositionMatches(variant, obj) then return false end
    return yawMatches(variant, yawDeg(obj))
end

local function applyVariant(slot, variant)
    if not variant then return slot end
    local s = cloneSlot(slot)
    if variant.sleepRootLocalOffset then
        s.localOffset = copyOffset(variant.sleepRootLocalOffset)
        s.usesSharedSeatAnchor = false
    elseif variant.finalRightOffset or variant.finalForwardOffset or variant.finalZOffset then
        s.localOffset = {
            x = variant.finalRightOffset or s.localOffset.x,
            y = variant.finalForwardOffset or s.localOffset.y,
            z = variant.finalZOffset or s.localOffset.z,
        }
        s.usesSharedSeatAnchor = false
    end
    if variant.yawOffset then s.localFacingYaw = variant.yawOffset end
    return s
end





local function classifyFile(path)
    local norm = normalize(path)
    local name = basename(path)
    if norm:find("furnitureprofiles/sdp/global/", 1, true) then
        if name == "chairobjectoverrides.txt" or name == "bedobjectoverrides.txt" then
            return "object_override"
        end
        return "global"
    end
    if norm:find("furnitureprofiles/sdp/places/", 1, true) then
        return "scoped"
    end
    if norm:find("furnitureprofiles/", 1, true) then
        if name == "chairobjectoverrides.txt" or name == "bedobjectoverrides.txt" then
            return "object_override"
        end
        return "addon"
    end
    return "unknown"
end

local LAYER_ORDER = { global = 1, scoped = 2, object_override = 3, addon = 4 }

local function sortFiles(files)
    local list = {}
    for path, _ in pairs(files) do
        table.insert(list, path)
    end
    table.sort(list, function(a, b)
        local la, lb = LAYER_ORDER[classifyFile(a)] or 99, LAYER_ORDER[classifyFile(b)] or 99
        if la ~= lb then return la < lb end
        return a < b
    end)
    return list
end





local function loadProfileFile(path, layer, Loader)
    local name = basename(path)
    local kind = name:find("bed") and "sleep" or "sit"
    local profiles = nil
    local diag = nil

    if name == "chairprofiles.txt" then
        profiles, diag = Loader.loadChairProfiles(path)
        diagnostics.chairProfilesLoaded = diagnostics.chairProfilesLoaded + #profiles
    elseif name == "bedprofiles.txt" then
        profiles, diag = Loader.loadBedProfiles(path)
        diagnostics.bedProfilesLoaded = diagnostics.bedProfilesLoaded + #profiles
    elseif name == "chairprofilevariants.txt" then
        local list
        list, diag = Loader.loadChairVariants(path)
        for _, v in ipairs(list) do table.insert(variants.sit, v) end
        diagnostics.chairVariantsLoaded = diagnostics.chairVariantsLoaded + #list
        profiles = nil
    elseif name == "bedprofilevariants.txt" then
        local list
        list, diag = Loader.loadBedVariants(path)
        for _, v in ipairs(list) do table.insert(variants.sleep, v) end
        diagnostics.bedVariantsLoaded = diagnostics.bedVariantsLoaded + #list
        profiles = nil
    elseif name == "chairobjectoverrides.txt" then
        local list
        list, diag = Loader.loadChairVariants(path)
        for _, v in ipairs(list) do table.insert(objectOverrides.sit, v) end
        profiles = nil
    elseif name == "bedobjectoverrides.txt" then
        local list
        list, diag = Loader.loadBedVariants(path)
        for _, v in ipairs(list) do table.insert(objectOverrides.sleep, v) end
        profiles = nil
    end

    if diag then
        diag.path = path
        Diagnostics.addFile(diagnostics, diag)
    end

    if profiles then
        local allowSlotMerge = (layer == "addon")
        for _, profile in ipairs(profiles) do
            if layer == "scoped" then
                addScopedProfile(profile, { placeKey = parseScopedPlaceKey(path) })
            else
                addProfile(profile, allowSlotMerge)
            end
        end
    end
end

local function loadAnimationOffsetsFile(path, Loader)
    local list, diag = Loader.loadAnimationOffsets(path)
    for _, row in ipairs(list) do
        animationOffsets[#animationOffsets + 1] = row
    end
    diagnostics.animationOffsetsLoaded = diagnostics.animationOffsetsLoaded + #list
    if diag then
        diag.path = path
        Diagnostics.addFile(diagnostics, diag)
    end
end

local function loadTableObjectsFile(path, Loader)
    local records, models, diag = Loader.loadObjectList(path)
    for k, _ in pairs(records) do tableRecords[k] = true end
    for k, _ in pairs(models) do tableModels[k] = true end
    diagnostics.tableObjectsLoaded = diagnostics.tableObjectsLoaded + (diag and diag.loaded or 0)
    if diag then
        diag.path = path
        Diagnostics.addFile(diagnostics, diag)
    end
end

local function buildKnownIds()
    local known = {
        profiles = {},
        variants = {},
        objectOverrides = {},
        recordIds = {},
        models = {},
    }
    local function addKnownProfile(profile)
        if not profile then return end
        if profile.profileId and profile.profileId ~= "" then
            known.profiles[normalize(profile.profileId)] = true
        end
        if profile.recordId and profile.recordId ~= "" then
            known.recordIds[normalize(profile.recordId)] = true
        end
        if profile.model and profile.model ~= "" then
            known.models[normalize(profile.model)] = true
        end
        for _, slot in ipairs(profile.slots or {}) do
            if slot.profileId and slot.profileId ~= "" then
                known.profiles[normalize(slot.profileId)] = true
            end
            if slot.slotId and slot.slotId ~= "" then
                known.profiles[normalize(slot.slotId)] = true
            end
        end
    end
    for _, byRecord in pairs(profilesByRecord) do
        for _, profile in pairs(byRecord) do addKnownProfile(profile) end
    end
    for _, byModel in pairs(profilesByModel) do
        for _, profile in pairs(byModel) do addKnownProfile(profile) end
    end
    for _, byRecord in pairs(scopedProfilesByRecord) do
        for _, entries in pairs(byRecord) do
            for _, entry in ipairs(entries) do addKnownProfile(entry.profile) end
        end
    end
    for _, byModel in pairs(scopedProfilesByModel) do
        for _, entries in pairs(byModel) do
            for _, entry in ipairs(entries) do addKnownProfile(entry.profile) end
        end
    end
    for _, list in pairs(variants) do
        for _, variant in ipairs(list) do
            if variant.profileId and variant.profileId ~= "" then
                known.variants[normalize(variant.profileId)] = true
            end
            if variant.slotId and variant.slotId ~= "" then
                known.variants[normalize(variant.slotId)] = true
            end
            if variant.recordId and variant.recordId ~= "" then
                known.recordIds[normalize(variant.recordId)] = true
            end
            if variant.model and variant.model ~= "" then
                known.models[normalize(variant.model)] = true
            end
        end
    end
    for _, list in pairs(objectOverrides) do
        for _, variant in ipairs(list) do
            if variant.profileId and variant.profileId ~= "" then
                known.objectOverrides[normalize(variant.profileId)] = true
            end
            if variant.slotId and variant.slotId ~= "" then
                known.objectOverrides[normalize(variant.slotId)] = true
            end
            if variant.recordId and variant.recordId ~= "" then
                known.recordIds[normalize(variant.recordId)] = true
            end
            if variant.model and variant.model ~= "" then
                known.models[normalize(variant.model)] = true
            end
        end
    end
    return known
end

local function loadAll()
    if loaded then



        if hydratedFromCache then
            local gen = SessionDataCache.currentGeneration()
            if gen and importedCacheGeneration and gen > importedCacheGeneration then
                Catalog.resetForPublish()
            else
                return
            end
        else
            return
        end
    end



    local t = FrameTiming.mark()
    local bundle, cacheMeta = SessionDataCache.getReadonly("furniture")
    if bundle then
        Catalog.importFromPublish(bundle, cacheMeta)
        FrameTiming.part("catalog.import", t)
        print(string.format(
            "[FurnitureProfiles] hydrated from session cache (generation=%s)",
            tostring(cacheMeta and cacheMeta.generation or "?")
        ))
        return
    end

    generation = generation + 1

    local Loader = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfileLoader")
    local discovered = Loader.discoverProfileFiles("furnitureProfiles/")
    local files = sortFiles(discovered)
    lastFileCount = #files

    for _, path in ipairs(files) do
        local layer = classifyFile(path)
        local name = basename(path)
        if name == "animationnormalizationoffsets.txt" then
            loadAnimationOffsetsFile(path, Loader)
        elseif name == "table_objects.txt" then
            loadTableObjectsFile(path, Loader)
        elseif layer == "legacy" then

        else
            loadProfileFile(path, layer, Loader)
        end
    end

    authoredByModel = require('scripts.ProceduralChatter.Data.Furniture.AuthoredFurnitureLoader').load()
    knownIds = buildKnownIds()
    for kind, models in pairs(authoredByModel) do
        if GeometryConfig.mode(kind) ~= 'legacy' then
            for model in pairs(models) do knownIds.models[model] = true end
        end
    end
    loaded = true
    FrameTiming.part("catalog.vfs", t)

    print(string.format(
        "[FurnitureProfiles] loaded chairs=%d beds=%d variants=%d animOffsets=%d legacy=%d scoped=%d dupes=%d",
        diagnostics.chairProfilesLoaded or 0,
        diagnostics.bedProfilesLoaded or 0,
        (diagnostics.chairVariantsLoaded or 0) + (diagnostics.bedVariantsLoaded or 0),
        diagnostics.animationOffsetsLoaded or 0,
        diagnostics.legacyRowsLoaded or 0,
        ((scopedProfilesByRecord.sit and next(scopedProfilesByRecord.sit) and 1 or 0)
            + (scopedProfilesByRecord.sleep and next(scopedProfilesByRecord.sleep) and 1 or 0)),
        diagnostics.duplicateRowsDetected or 0
    ))
end







function Catalog.getLegacyProfileForRecordModel(rid, model, interactionType, settings, cell)
    loadAll()
    local kind = interactionType == "sleep" and "sleep" or "sit"
    if Blacklist.isObjectBlacklisted(rid, model) then return nil end


    local cellVerified = nil
    local function isCurrentCellVerified()
        if cellVerified ~= nil then return cellVerified end
        if cell then
            cellVerified = Blacklist.isCellVerifiedObj(cell)
        else
            cellVerified = false
        end
        return cellVerified
    end

    local function isWhitelisted(profile)
        if not profile or not profile.flags then return true end
        if profile.flags.whitelistonly ~= true then return true end
        return Blacklist.isFurnitureWhitelisted(rid, model)
    end

    local function pickScoped(entries)
        if not entries then return nil end
        for i = #entries, 1, -1 do
            local e = entries[i]
            if ScopeMatcher.matches(e.scope) then
                local p = cloneProfile(e.profile)
                if isWhitelisted(p) then return p end
            end
        end
        return nil
    end

    local scoped = pickScoped(scopedProfilesByRecord[kind][rid])
    if not scoped and model ~= "" then
        scoped = pickScoped(scopedProfilesByModel[kind][model])
    end
    if scoped then
        if kind == "sleep" and #(scoped.slots or {}) == 0 then return nil end
        return scoped
    end

    local profile = profilesByRecord[kind][rid]
    if not profile and model ~= "" then
        profile = profilesByModel[kind][model]
    end
    if profile then
        local p = cloneProfile(profile)
        if kind == "sleep" and #(p.slots or {}) == 0 then return nil end
        if isWhitelisted(p) then return p end
        return nil
    end


    settings = settings or fallbackSettings
    local allowBacked = settings.allowFallbackBackedChairs
    if allowBacked == nil then allowBacked = fallbackSettings.allowFallbackBackedChairs end
    local allowSitting = settings.allowFallbackSitting
    if allowSitting == nil then allowSitting = fallbackSettings.allowFallbackSitting end
    local verifiedOnly = false
    if settings and settings.verifiedLocationsOnly ~= nil then
        verifiedOnly = settings.verifiedLocationsOnly == true
    end
    if kind == "sit" then

        if not looksLikeFurniture(rid, SEAT_KEYWORDS)
            and not looksLikeFurniture(model, SEAT_KEYWORDS) then
            return nil
        end
        local inferredSeatType = "stool"
        if rid:find("chair", 1, true) ~= nil or model:find("chair", 1, true) ~= nil then
            inferredSeatType = "backed_chair"
        elseif rid:find("bench", 1, true) ~= nil or model:find("bench", 1, true) ~= nil then
            inferredSeatType = "bench"
        elseif rid:find("barstool", 1, true) ~= nil or model:find("barstool", 1, true) ~= nil then
            inferredSeatType = "barstool"
        end

        if verifiedOnly and not isCurrentCellVerified() then
            return nil
        end
        if allowBacked and inferredSeatType == "backed_chair" then
            return Fallbacks.getSittingFallback("backed_chair")
        end
        if allowSitting then
            return Fallbacks.getSittingFallback(inferredSeatType)
        end
    end


    return nil
end

function Catalog.getLegacyProfileForObject(obj, interactionType, settings, cell)
    if not obj then return nil end
    return Catalog.getLegacyProfileForRecordModel(getObjectRecordId(obj), getObjectModel(obj), interactionType,
        settings, cell)
end




function Catalog.getAuthoredProfileForRecordModel(rid, model, interactionType)
    loadAll()
    local kind = interactionType == 'sleep' and 'sleep' or 'sit'
    if GeometryConfig.mode(kind) == 'legacy' then return nil end
    model = model:gsub('\\', '/')
    if next(GeometryConfig.testModels) and not GeometryConfig.testModels[model] then return nil end
    if Blacklist.isObjectBlacklisted(rid, model) then return nil end



    local row = authoredByModel[kind][model]
    if not row then return nil end
    local profile = cloneProfile(row)
    profile.geometryProvider = 'authored'
    if kind == 'sit' and row.facingPolicy == 'fixed' then
        profile.seatType = 'backed_chair'
    end
    profile.surfaceMode = 'origin'
    profile.rotationMode = row.facingPolicy == 'fixed' and 'respectFurnitureForward' or
        (row.facingPolicy == 'two_sided' and 'faceOpenSide' or 'faceNearestTableOrCounter')

    profile.finalForwardOffset = 0
    profile.finalZOffset = 0
    return profile
end

function Catalog.getAuthoredProfileForObject(obj, interactionType, settings, cell)
    if not obj then return nil end
    return Catalog.getAuthoredProfileForRecordModel(getObjectRecordId(obj), getObjectModel(obj), interactionType)
end

function Catalog.getProfileForObject(obj, interactionType, settings, cell)
    return Catalog.getAuthoredProfileForObject(obj, interactionType, settings, cell)
        or Catalog.getLegacyProfileForObject(obj, interactionType, settings, cell)
end


function Catalog.getProfileForRecordModel(rid, model, interactionType, settings, cell)
    return Catalog.getAuthoredProfileForRecordModel(rid, model, interactionType)
        or Catalog.getLegacyProfileForRecordModel(rid, model, interactionType, settings, cell)
end

function Catalog.getProfileForRecord(recordId, interactionType)
    loadAll()
    local kind = interactionType == "sleep" and "sleep" or "sit"
    local profile = profilesByRecord[kind][normalize(recordId)]
    return profile and cloneProfile(profile) or nil
end

function Catalog.getVariantForObject(profile, obj, slot)
    loadAll()
    if not profile or not obj then return nil end
    if profile.geometryProvider == 'authored' then return nil end
    local list = variants[profile.interactionType] or {}
    local best = nil
    for _, variant in ipairs(list) do
        if variantMatches(variant, profile, obj, slot) then
            if variant.objectX then
                return copyPlain(variant)
            end
            best = best or variant
        end
    end
    return copyPlain(best)
end

function Catalog.getObjectOverrideForObject(profile, obj, slot)
    loadAll()
    if not profile or not obj then return nil end
    if profile.geometryProvider == 'authored' then return nil end
    local list = objectOverrides[profile.interactionType] or {}
    local best = nil
    for _, variant in ipairs(list) do
        if variantMatches(variant, profile, obj, slot) then
            if variant.objectX then
                return copyPlain(variant)
            end
            best = best or variant
        end
    end
    return copyPlain(best)
end



function Catalog.getProfileSource(obj, interactionType, settings, cell)
    local profile = Catalog.getProfileForObject(obj, interactionType, settings, cell)
    if not profile then return "none" end
    if profile.source == "fallback" then return "fallback" end
    if profile.scope or (profile.sourcePath and profile.sourcePath:find("places/", 1, true)) then
        return "scoped"
    end
    return "explicit"
end

function Catalog.localOffsetToWorld(obj, offset)
    local base = obj.position
    local scale = ScalePolicy.placementScale(obj)
    local localVec = util.vector3((offset.x or 0) * scale, (offset.y or 0) * scale, (offset.z or 0) * scale)
    local rotated = obj.rotation * localVec
    return base + rotated
end

function Catalog.localYawToFacing(obj, yawOffset)
    local yaw = obj.rotation:getYaw()
    yaw = yaw + ((yawOffset or 0) * math.pi / 180)
    return util.vector3(math.sin(yaw), math.cos(yaw), 0)
end

local function actorSpaceSlotPosition(obj, offset, scale)
    offset = offset or {}
    scale = scale or 1.0
    local base = obj.position
    return util.vector3(base.x, base.y, base.z + ((offset.z or 0) * scale))
end

function Catalog.getSlots(obj, interactionType, settings, cell, provider)
    local profile
    if provider == 'legacy' then
        profile = Catalog.getLegacyProfileForObject(obj, interactionType, settings, cell)
    elseif provider == 'authored' then
        profile = Catalog.getAuthoredProfileForObject(obj, interactionType, settings, cell)
    else
        profile = Catalog.getProfileForObject(obj, interactionType, settings, cell)
    end
    if not profile then return nil end
    if profile.geometryProvider == 'authored' then
        local slots = {}
        for _, definition in ipairs(profile.slots) do
            slots[#slots + 1] = {
                pos = Catalog.localOffsetToWorld(obj, definition.root),
                facing = Catalog.localYawToFacing(obj, definition.yaw),
                anchorPos = definition.anchor and Catalog.localOffsetToWorld(obj, definition.anchor),
                poseDelta = definition.poseDelta,
                supportPos = definition.support and Catalog.localOffsetToWorld(obj, definition.support),
                isOverride = true, profileId = profile.profileId, slotId = definition.slotId,
                localOffset = definition.root, localFacingYaw = definition.yaw,
                geometryProvider = 'authored', source = 'authored', interactionType = interactionType,
                scale = ScalePolicy.placementScale(obj), flags = {},
            }
        end
        return slots, profile
    end
    if interactionType ~= "sleep" and profile.source == "legacy" then
        return nil, profile
    end
    local resolvedScale = ScalePolicy.placementScale(obj)
    local out = {}
    for _, slot in ipairs(profile.slots or {}) do
        local variant = Catalog.getVariantForObject(profile, obj, slot)
        local resolved = applyVariant(slot, variant)
        local objectOverride = Catalog.getObjectOverrideForObject(profile, obj, resolved)
        resolved = applyVariant(resolved, objectOverride)
        local offset = resolved.localOffset or { x = 0, y = 0, z = 0 }
        local isActorSpaceSitOffset = interactionType ~= "sleep"
        local pos = isActorSpaceSitOffset and actorSpaceSlotPosition(obj, offset, resolvedScale) or
            Catalog.localOffsetToWorld(obj, offset)
        local facing = Catalog.localYawToFacing(obj, resolved.localFacingYaw or profile.yawOffset)
        out[#out + 1] = {
            pos = pos,
            facing = facing,
            actorSpaceOffset = isActorSpaceSitOffset and {
                x = (offset.x or 0) * resolvedScale,
                y = (offset.y or 0) * resolvedScale,
            } or nil,
            isOverride = true,
            profileId = profile.profileId,
            slotId = resolved.slotId,
            interactionType = interactionType,
            localOffset = copyOffset(offset),
            localFacingYaw = resolved.localFacingYaw or profile.yawOffset,
            approachPos = resolved.approachOffset and Catalog.localOffsetToWorld(obj, resolved.approachOffset) or nil,
            flags = resolved.flags or profile.flags,
            source = profile.source,
            usesSharedSeatAnchor = resolved.usesSharedSeatAnchor,
            surfaceMode = profile.surfaceMode,
            rotationMode = profile.rotationMode,
            seatType = profile.seatType,
            profileFinalForwardOffset = profile.finalForwardOffset,
            profileFinalZOffset = profile.finalZOffset,
            variant = variantSummary(variant),
            objectOverride = variantSummary(objectOverride),
            scale = resolvedScale,
        }
    end
    return out, profile
end

local function animationOffsetMatches(row, profile, obj, slot, context)
    if row.profileId ~= "" and row.profileId ~= profile.profileId then return false end
    if row.slotId ~= "" and (not slot or row.slotId ~= slot.slotId) then return false end
    if context ~= "" and normalizeInteractionType(row.interactionType) ~= "" and normalizeInteractionType(row.interactionType) ~= context then
        return false
    end
    if obj then
        local rid = getObjectRecordId(obj)
        local model = getObjectModel(obj)
        if row.recordId ~= "" and row.recordId ~= rid then return false end
        if row.model ~= "" and row.model ~= model then return false end
        if not yawMatches(row, yawDeg(obj)) then return false end
    else
        if row.recordId ~= "" or row.model ~= "" or row.yawBucket90 or row.yawMinDeg or row.yawMaxDeg then
            return false
        end
    end
    return true
end

local function animationOffsetSpecificity(row)
    local score = 0
    if row.recordId ~= "" then score = score + 8 end
    if row.model ~= "" then score = score + 8 end
    if row.profileId ~= "" then score = score + 4 end
    if row.slotId ~= "" then score = score + 4 end
    if row.yawBucket90 or row.yawMinDeg or row.yawMaxDeg then score = score + 2 end
    if normalizeInteractionType(row.interactionType) ~= "" then score = score + 1 end
    return score
end

function Catalog.getAnimationOffset(profile, animationId, poseContext, obj, slot)
    loadAll()
    if not profile or not animationId then return nil end


    if profile.geometryProvider == 'authored' then
        return { finalRightOffset = 0, finalForwardOffset = 0, finalZOffset = 0, yawOffset = 0 }
    end
    local anim = normalize(animationId)
    local context = normalizeInteractionType(poseContext)
    local best, bestScore = nil, -1
    for _, row in ipairs(animationOffsets) do
        if row.animationId == anim
            and animationOffsetMatches(row, profile, obj, slot, context) then
            local score = animationOffsetSpecificity(row)
            if score > bestScore then
                best = row
                bestScore = score
            end
        end
    end
    return copyPlain(best)
end

function Catalog.isTableObject(obj)
    if not obj then return false end
    return Catalog.isTableRecordModel(getObjectRecordId(obj), getObjectModel(obj))
end



function Catalog.hasScopedRows(rid, model)
    loadAll()
    for _, kind in ipairs({ "sit", "sleep" }) do
        if scopedProfilesByRecord[kind][rid] or (model ~= "" and scopedProfilesByModel[kind][model]) then
            return true
        end
    end
    return false
end


function Catalog.isTableRecordModel(rid, model)
    loadAll()
    local modelName = basename(model)
    return tableRecords[rid] == true
        or tableModels[model] == true
        or tableModels[modelName] == true
        or rid:find("table", 1, true) ~= nil
        or modelName:find("table", 1, true) ~= nil
end


function Catalog.getTableObjects()
    loadAll()
    return { records = tableRecords, models = tableModels }
end

function Catalog.getDiagnostics()
    loadAll()
    return Diagnostics.formatForLog(diagnostics)
end

function Catalog.getProfileLoadDiagnostics()
    loadAll()
    local copy = {}
    for k, v in pairs(diagnostics) do
        if type(v) == "table" then
            copy[k] = {}
            for kk, vv in pairs(v) do copy[k][kk] = vv end
        else
            copy[k] = v
        end
    end


    copy.hydratedFromCache = hydratedFromCache
    return copy
end



function Catalog.getKnownIds()
    loadAll()
    if not knownIds then
        knownIds = {
            profiles = {},
            variants = {},
            objectOverrides = {},
            recordIds = {},
            models = {},
        }
    end
    return knownIds
end
function Catalog.setFallbackSettings(settings)
    fallbackSettings.allowFallbackSitting = settings.allowFallbackSitting ~= false
    fallbackSettings.allowFallbackBackedChairs = settings.allowFallbackBackedChairs ~= false
    fallbackSettings.allowFallbackSleeping = settings.allowFallbackSleeping ~= false
    generation = generation + 1
end



function Catalog.getGeneration()
    loadAll()
    return generation
end





function Catalog.ensureLoaded()
    loadAll()
end

function Catalog.isHydratedFromCache()
    return hydratedFromCache
end




function Catalog.exportForPublish()
    loadAll()
    return {
        generation = generation,
        knownIds = knownIds,
        profilesByRecord = profilesByRecord,
        profilesByModel = profilesByModel,
        authoredByModel = authoredByModel,
        fallbackSettings = fallbackSettings,
        scopedProfilesByRecord = scopedProfilesByRecord,
        scopedProfilesByModel = scopedProfilesByModel,
        variants = variants,
        objectOverrides = objectOverrides,
        animationOffsets = animationOffsets,
        tableRecords = tableRecords,
        tableModels = tableModels,
        fileCount = lastFileCount,
    }
end





function Catalog.importFromPublish(bundle, cacheMeta)
    profilesByRecord = bundle.profilesByRecord or { sit = {}, sleep = {} }
    profilesByModel = bundle.profilesByModel or { sit = {}, sleep = {} }
    authoredByModel = bundle.authoredByModel or { sit = {}, sleep = {} }
    local published = bundle.fallbackSettings
    if published then
        local own = {}
        for k, v in pairs(published) do own[k] = v end
        fallbackSettings = own
    end
    scopedProfilesByRecord = bundle.scopedProfilesByRecord or { sit = {}, sleep = {} }
    scopedProfilesByModel = bundle.scopedProfilesByModel or { sit = {}, sleep = {} }
    variants = bundle.variants or { sit = {}, sleep = {} }
    objectOverrides = bundle.objectOverrides or { sit = {}, sleep = {} }
    animationOffsets = bundle.animationOffsets or {}
    tableRecords = bundle.tableRecords or {}
    tableModels = bundle.tableModels or {}
    knownIds = bundle.knownIds

    generation = math.max(bundle.generation or 0, generation + 1)
    importedCacheGeneration = cacheMeta and cacheMeta.generation or nil
    lastFileCount = bundle.fileCount or 0
    loaded = true
    hydratedFromCache = true
end



function Catalog.resetForPublish()
    loaded = false
    hydratedFromCache = false
    importedCacheGeneration = nil
    lastFileCount = 0
    diagnostics = Diagnostics.new()
    profilesByRecord = { sit = {}, sleep = {} }
    profilesByModel = { sit = {}, sleep = {} }
    authoredByModel = { sit = {}, sleep = {} }
    scopedProfilesByRecord = { sit = {}, sleep = {} }
    scopedProfilesByModel = { sit = {}, sleep = {} }
    variants = { sit = {}, sleep = {} }
    objectOverrides = { sit = {}, sleep = {} }
    animationOffsets = {}
    tableRecords = {}
    tableModels = {}
    knownIds = nil
end

return Catalog
