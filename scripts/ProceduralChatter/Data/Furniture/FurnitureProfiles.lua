





local FurnitureProfiles = {}

local Catalog = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfileCatalog")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local types = require("openmw.types")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local ScopeMatcher = require("scripts.ProceduralChatter.Shared.FurnitureProfileScopeMatcher")

local _profileCache = {}
local _slotCache = {}
local _profileCacheGen = 0
local _profileCacheEntries = 0

local PROFILE_CACHE_CAP = 4096



local function enforceProfileCacheCap()
    if _profileCacheEntries < PROFILE_CACHE_CAP then return end
    _profileCache = {}
    _slotCache = {}
    _profileCacheEntries = 0
end



local _verifiedLocationsOnly = false
local _verifiedLocationsStale = Context.isPlayer
local verifiedSection = Context.isPlayer and require("openmw.storage").playerSection("05_Settings_Blacklist_Whitelist")
if verifiedSection then
    verifiedSection:subscribe(require("openmw.async"):callback(function() _verifiedLocationsStale = true end))
end

function FurnitureProfiles.refreshSettingsCache()
    if not verifiedSection then return end
    _verifiedLocationsStale = false
    _verifiedLocationsOnly = verifiedSection:get("05_VerifiedLocationsOnly") == true
end

function FurnitureProfiles.isVerifiedLocationsOnly()
    if _verifiedLocationsStale then FurnitureProfiles.refreshSettingsCache() end
    return _verifiedLocationsOnly
end



function FurnitureProfiles.applyVerifiedLocationsOnly(value)
    local changed = _verifiedLocationsOnly ~= (value == true)
    _verifiedLocationsOnly = value == true
    return changed
end

local function verifiedOnlySetting()
    return FurnitureProfiles.isVerifiedLocationsOnly()
end

local function mergeSettings(settings)
    if settings and settings.verifiedLocationsOnly ~= nil then return settings end
    local merged = {}
    if settings then
        for k, v in pairs(settings) do merged[k] = v end
    end
    merged.verifiedLocationsOnly = verifiedOnlySetting()
    return merged
end

local function normalize(recordId)
    return recordId and string.lower(tostring(recordId)) or ""
end

local function cellKey(cell)
    if not cell then return "" end
    local isExterior = cell.isExterior
    if isExterior then
        local gx = cell.gridX or 0
        local gy = cell.gridY or 0
        return string.format("ext_%d_%d", gx, gy)
    end
    return cell.name or ""
end

local function getLegacyProfile(recordId, interactionType)
    if not recordId then return nil end
    return Catalog.getProfileForRecord(normalize(recordId), interactionType)
end


function FurnitureProfiles.getChairOffsets(recordId)
    local profile = getLegacyProfile(recordId, "sit")
    if not profile then return nil end
    return {
        zOffset = profile.finalZOffset,
        forwardOffset = profile.finalForwardOffset,
    }
end

function FurnitureProfiles.getProfileForObject(obj, interactionType, settings, cell)
    if not obj then return nil end
    if not cell then
        cell = obj.cell
    end
    local merged = mergeSettings(settings)
    local resolvedCellKey = cellKey(cell)
    local cacheKey = string.format("%s|%s|%s|%s|%s|%d|%d",
        tostring(obj.id), tostring(interactionType),
        tostring(merged.verifiedLocationsOnly),
        resolvedCellKey, ScopeMatcher.currentScopeKey(), _profileCacheGen, Catalog.getGeneration())
    local cached = _profileCache[cacheKey]
    if cached ~= nil then

        return cached or nil
    end
    local profile = Catalog.getProfileForObject(obj, interactionType, merged, cell)
    enforceProfileCacheCap()
    _profileCache[cacheKey] = profile or false
    _profileCacheEntries = _profileCacheEntries + 1
    return profile
end

function FurnitureProfiles.getSlots(obj, interactionType, cell)
    if not obj then return nil end
    if not cell then
        cell = obj.cell
    end
    local merged = nil
    if cell then
        merged = { verifiedLocationsOnly = verifiedOnlySetting() }
    end
    local resolvedCellKey = cellKey(cell)


    local p, yaw, scale = obj.position, obj.rotation:getYaw(), FurnitureProfiles.getPlacementScale(obj)
    local cacheKey = string.format("%s|%s|%s|%s|%s|%d|%d|%.4f,%.4f,%.4f|%.6f|%.4f",
        tostring(obj.id), tostring(interactionType),
        tostring(merged and merged.verifiedLocationsOnly or ""),
        resolvedCellKey, ScopeMatcher.currentScopeKey(), _profileCacheGen, Catalog.getGeneration(),
        p.x, p.y, p.z, yaw, scale)
    local cached = _slotCache[cacheKey]

    if cached ~= nil and cached.x == p.x and cached.y == p.y and cached.z == p.z and cached.yaw == yaw
        and cached.scale == scale then


        return cached.slots or nil, cached.profile
    end
    local slots, profile = Catalog.getSlots(obj, interactionType, merged, cell)
    if cached == nil then
        enforceProfileCacheCap()
        _profileCacheEntries = _profileCacheEntries + 1
    end
    _slotCache[cacheKey] = { slots = slots or false, profile = profile, x = p.x, y = p.y, z = p.z, yaw = yaw,
        scale = scale }
    return slots, profile
end





function FurnitureProfiles.getGeometryCandidates(obj, interactionType, slotIndex, cell, ranked)
    local GeometryConfig = require('scripts.ProceduralChatter.Data.Config.FurnitureGeometryConfig')
    cell = cell or obj.cell
    local logicalSlots, logicalProfile
    if cell and ranked and ranked.object == obj then
        logicalSlots, logicalProfile = ranked.slots, ranked.profile
    elseif cell then
        logicalSlots, logicalProfile = FurnitureProfiles.getSlots(obj, interactionType, cell)
    else
        logicalSlots, logicalProfile = Catalog.getSlots(obj, interactionType, mergeSettings(nil), cell)
    end
    local index = slotIndex or 1
    if not logicalProfile then return {} end
    if logicalProfile.geometryProvider ~= 'authored' then
        return { { slots = logicalSlots, profile = logicalProfile, slotIndex = index, provider = 'legacy' } }
    end
    if not (logicalSlots and logicalSlots[index]) then return {} end
    local authored = { slots = logicalSlots, profile = logicalProfile, slotIndex = index, provider = 'authored' }

    if #logicalSlots ~= 1
        or (interactionType == 'sit' and GeometryConfig.mode(interactionType) == 'authored_primary') then
        return { authored }
    end
    local legacySlots, legacyProfile = Catalog.getSlots(obj, interactionType, mergeSettings(nil), cell, 'legacy')
    local legacy


    if #logicalSlots == 1 and legacyProfile and (not legacySlots or #legacySlots == 1) then
        legacy = { slots = legacySlots, profile = legacyProfile, slotIndex = 1, provider = 'legacy' }
    end
    if not legacy then return { authored } end
    if GeometryConfig.mode(interactionType) == 'authored_fallback' then return { legacy, authored } end
    return { authored, legacy }
end

function FurnitureProfiles.invalidateProfileCache()
    _profileCache = {}
    _slotCache = {}
    _profileCacheEntries = 0
    _profileCacheGen = _profileCacheGen + 1
end


function FurnitureProfiles.resetRuntimeState()
    FurnitureProfiles.invalidateProfileCache()
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register("FurnitureProfiles.resetRuntimeState",
    FurnitureProfiles.resetRuntimeState)






local _genString, _genProfile, _genCatalog = nil, nil, nil
function FurnitureProfiles.getCacheGeneration()
    local catalog = Catalog.getGeneration()
    if _genProfile ~= _profileCacheGen or _genCatalog ~= catalog then
        _genProfile, _genCatalog = _profileCacheGen, catalog
        _genString = string.format("%d.%d", _profileCacheGen, catalog)
    end
    return _genString
end

function FurnitureProfiles.getVariantForObject(profile, obj)
    return Catalog.getVariantForObject(profile, obj)
end

function FurnitureProfiles.getAnimationOffset(profile, animationId, poseContext, obj, slot)
    return Catalog.getAnimationOffset(profile, animationId, poseContext, obj, slot)
end

function FurnitureProfiles.isTableObject(obj)
    return Catalog.isTableObject(obj)
end





function FurnitureProfiles.isSeatRecord(recordId, model, seatType, cell)
    if not seatType or Blacklist.isObjectBlacklisted(recordId, model) then return false end
    return Catalog.getProfileForRecordModel(normalize(recordId), normalize(model), "sit", mergeSettings(nil), cell)
        ~= nil
end

function FurnitureProfiles.isBedRecord(recordId, model, cell)
    if Blacklist.isObjectBlacklisted(recordId, model) then return false end
    local profile = Catalog.getProfileForRecordModel(normalize(recordId), normalize(model), "sleep",
        mergeSettings(nil), cell)
    return profile ~= nil and profile.source ~= "fallback" and #(profile.slots or {}) > 0
end

function FurnitureProfiles.hasScopedRows(recordId, model)
    return Catalog.hasScopedRows(normalize(recordId), normalize(model))
end

function FurnitureProfiles.isTableRecord(recordId, model)
    return Catalog.isTableRecordModel(normalize(recordId), normalize(model))
end

function FurnitureProfiles.getTableObjects()
    return Catalog.getTableObjects()
end

function FurnitureProfiles.isFurnitureObjectBlacklisted(obj)
    if not obj then return true end
    local rid = obj.recordId or ""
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
    return Blacklist.isObjectBlacklisted(rid, model)
end


function FurnitureProfiles.getKnownIds()
    return Catalog.getKnownIds()
end
function FurnitureProfiles.getDiagnostics()
    return Catalog.getDiagnostics()
end

function FurnitureProfiles.getProfileLoadDiagnostics()
    return Catalog.getProfileLoadDiagnostics()
end

function FurnitureProfiles.getPlacementScale(obj)
    local ScalePolicy = require("scripts.ProceduralChatter.Shared.ScalePolicy")
    return ScalePolicy.placementScale(obj)
end

function FurnitureProfiles.getProfileSource(obj, interactionType, settings, cell)
    return Catalog.getProfileSource(obj, interactionType, settings, cell)
end

function FurnitureProfiles.setFallbackSettings(settings)
    return Catalog.setFallbackSettings(settings)
end

local LEAN_COUNTERS_PATH = "scripts/ProceduralChatter/Data/Furniture/lean-counters.json"
local leanCounters



function FurnitureProfiles.leanCounters()
    if leanCounters == nil then
        local stream = require("openmw.vfs").open(LEAN_COUNTERS_PATH)
        local contents = stream:read("*all")
        stream:close()
        local ok, data = require("scripts.ProceduralChatter.lib.json").tryDecode(contents)
        if ok and type(data) == "table" and type(data.match) == "table" and type(data.exclude) == "table" then
            leanCounters = data
        else
            print("[FurnitureProfiles] rejected " .. LEAN_COUNTERS_PATH)
            leanCounters = false
        end
    end
    return leanCounters or nil
end

return FurnitureProfiles
