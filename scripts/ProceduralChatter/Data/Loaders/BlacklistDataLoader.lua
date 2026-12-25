






local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local BlacklistDataLoader = {}

local PREFIX = "scripts/proceduralchatter/data/blacklists/"

local loaded = false
local hydratedFromCache = false
local importedGeneration = nil
local lastScanCount = 0
local BlacklistData = {}

local function normalizeSet(set)
    local out = {}
    for key, value in pairs(set or {}) do
        if type(key) == "string" then
            out[string.lower(key)] = value == nil and true or value
        else
            out[key] = value
        end
    end
    return out
end

local MERGE_RULES = {
    bannedIds                = "mapMerge",
    sitBannedIds             = "mapMerge",
    sleepBannedIds           = "mapMerge",
    conversationTravelBanIds = "mapMerge",
    objectBlacklistIds       = "mapMerge",
    blacklistedInteriors     = "mapMerge",
    safeShelterExactCells    = "mapMerge",
    safeShelterKeywords      = "arrayConcat",
    religiousExactCells      = "mapMerge",
    templeExactCells         = "mapMerge",
    imperialShrineExactCells = "mapMerge",
    religiousKeywords        = "arrayConcat",
    militaryExactCells       = "mapMerge",
    militaryKeywords         = "arrayConcat",
    shopExactCells           = "mapMerge",
    shopKeywords             = "arrayConcat",
    shopNpcIds               = "mapMerge",
    doorOverrides            = "deepMerge",
    doorOverridesBcom        = "deepMerge",
    scheduleBannedIds        = "mapMerge",
    exemptPatterns           = "arrayConcat",
    exemptMods               = "mapMerge",
    exemptClasses            = "mapMerge",
    travelClasses            = "mapMerge",
    allowedAnimModels        = "arrayConcat",
    namedCellWhitelist       = "mapMerge",
    gridCellWhitelist        = "arrayConcat",
    scriptWhitelist          = "mapMerge",
    questExceptions          = "deepMerge",
    idPrefixBans             = "deepMerge",
    cityCells                = "mapMerge",
    streetCells              = "mapMerge",
    badWeatherCodes          = "mapMerge",

    actorBlacklists          = "deepMerge",
    actorWhitelists          = "deepMerge",
    exclusiveWhitelists      = "deepMerge",
    cellBlacklists           = "deepMerge",
    cellWhitelists           = "deepMerge",
    furnitureWhitelists      = "mapMerge",
    verifiedCellNames        = "mapMerge",
    verifiedGridCells        = "arrayConcat",
}

local function mergeFile(data, path)
    local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")
    for key, value in pairs(data) do
        local rule = MERGE_RULES[key]
        if rule == "mapMerge" then
            if not BlacklistData[key] then BlacklistData[key] = {} end
            JsonMergeLoader.mapMerge(BlacklistData[key], value)
        elseif rule == "arrayConcat" then
            if not BlacklistData[key] then BlacklistData[key] = {} end
            JsonMergeLoader.arrayConcat(BlacklistData[key], value)
        elseif rule == "deepMerge" then
            if not BlacklistData[key] then BlacklistData[key] = {} end
            JsonMergeLoader.deepMerge(BlacklistData[key], value)
        else

            if type(value) == "table" then
                if #value > 0 then
                    if not BlacklistData[key] then BlacklistData[key] = {} end
                    JsonMergeLoader.arrayConcat(BlacklistData[key], value)
                else
                    if not BlacklistData[key] then BlacklistData[key] = {} end
                    JsonMergeLoader.mapMerge(BlacklistData[key], value)
                end
            else
                BlacklistData[key] = value
            end
        end
    end
end

local function orderedUniqueLowerStrings(arr)
    local out = {}
    local seen = {}
    if type(arr) ~= "table" then return out end
    for _, value in ipairs(arr) do
        local key = string.lower(tostring(value))
        if not seen[key] then
            seen[key] = true
            out[#out + 1] = key
        end
    end
    return out
end

local function canonicalizeActorSubset(src)
    local out = {
        ids = normalizeSet(src and src.ids),
        classes = normalizeSet(src and src.classes),
        races = normalizeSet(src and src.races),
        factions = normalizeSet(src and src.factions),
        mods = normalizeSet(src and src.mods),
    }
    return out
end

local function canonicalizeCellSubset(src)
    local names = normalizeSet(src and src.names)
    local gridCells = {}
    if type(src) == "table" and type(src.gridCells) == "table" then
        for key, value in pairs(src.gridCells) do
            if type(key) == "string" then
                gridCells[key] = value == nil and true or value
            elseif type(value) == "table" then
                local gx, gy = tonumber(value.x), tonumber(value.y)
                if gx ~= nil and gy ~= nil then
                    gridCells[string.format("%d,%d", gx, gy)] = true
                end
            end
        end
    end

    local namePrefixes = {}
    local seenPrefix = {}
    if type(src) == "table" and type(src.namePrefixes) == "table" then

        local asArray = #src.namePrefixes > 0
        if asArray then
            for _, prefix in ipairs(src.namePrefixes) do
                local p = string.lower(tostring(prefix))
                if p ~= "" and not seenPrefix[p] then
                    seenPrefix[p] = true
                    namePrefixes[#namePrefixes + 1] = p
                end
            end
        else
            for prefix, _ in pairs(src.namePrefixes) do
                local p = string.lower(tostring(prefix))
                if p ~= "" and not seenPrefix[p] then
                    seenPrefix[p] = true
                    namePrefixes[#namePrefixes + 1] = p
                end
            end
        end
    end
    return {
        names = names,
        namePrefixes = namePrefixes,
        gridCells = gridCells,
    }
end

local function compileContextMaps(root, kind)
    local out = {}
    if type(root) ~= "table" then return out end
    for context, subset in pairs(root) do
        if kind == "actor" then
            out[context] = canonicalizeActorSubset(subset)
        else
            out[context] = canonicalizeCellSubset(subset)
        end
    end
    return out
end

local function compileHasExclusive(exclusiveRoot)
    local hasExclusive = {}
    if type(exclusiveRoot) ~= "table" then return hasExclusive end
    for context, exclusive in pairs(exclusiveRoot) do
        local present = false
        if type(exclusive) == "table" then
            for _, subset in pairs(exclusive) do

                if subset and type(subset) == "table" and next(subset) ~= nil then
                    present = true
                    break
                end
            end
        end
        hasExclusive[context] = present
    end
    return hasExclusive
end

local function compileGridSet(arr)
    local set = {}
    if type(arr) ~= "table" then return set end
    for _, g in ipairs(arr) do
        if type(g) == "table" then
            local gx, gy = tonumber(g.x), tonumber(g.y)
            if gx ~= nil and gy ~= nil then
                set[string.format("%d,%d", gx, gy)] = true
            end
        end
    end
    return set
end

local function namedCellWhitelistLower(src)
    local out = {}
    for name, _ in pairs(src or {}) do
        out[string.lower(tostring(name))] = true
    end
    return out
end


local function compileIdPrefixBans(src)
    local out = {}
    for context, prefixes in pairs(src or {}) do
        local list = {}
        for prefix, banned in pairs(prefixes) do
            if banned then list[#list + 1] = string.lower(tostring(prefix)) end
        end
        table.sort(list)
        out[context] = list
    end
    return out
end

local function finalizeCompiled()
    local compiled = {
        idPrefixBans = compileIdPrefixBans(BlacklistData.idPrefixBans),
        bannedIds = normalizeSet(BlacklistData.bannedIds),
        sitBannedIds = normalizeSet(BlacklistData.sitBannedIds),
        sleepBannedIds = normalizeSet(BlacklistData.sleepBannedIds),
        conversationTravelBanIds = normalizeSet(BlacklistData.conversationTravelBanIds),
        scheduleBannedIds = normalizeSet(BlacklistData.scheduleBannedIds),
        declaredCompanions = require("scripts.ProceduralChatter.Companion.CompanionDialogueFiles").declared(),
        objectBlacklistIds = normalizeSet(BlacklistData.objectBlacklistIds),
        blacklistedInteriors = normalizeSet(BlacklistData.blacklistedInteriors),
        safeShelterExactCells = normalizeSet(BlacklistData.safeShelterExactCells),
        religiousExactCells = normalizeSet(BlacklistData.religiousExactCells),
        templeExactCells = normalizeSet(BlacklistData.templeExactCells),
        imperialShrineExactCells = normalizeSet(BlacklistData.imperialShrineExactCells),
        militaryExactCells = normalizeSet(BlacklistData.militaryExactCells),
        shopExactCells = normalizeSet(BlacklistData.shopExactCells),
        exemptMods = normalizeSet(BlacklistData.exemptMods),
        exemptClasses = normalizeSet(BlacklistData.exemptClasses),
        travelClasses = normalizeSet(BlacklistData.travelClasses),
        scriptWhitelist = normalizeSet(BlacklistData.scriptWhitelist),
        furnitureWhitelists = normalizeSet(BlacklistData.furnitureWhitelists),
        verifiedCellNames = normalizeSet(BlacklistData.verifiedCellNames),
        cityCells = normalizeSet(BlacklistData.cityCells),
        streetCells = BlacklistData.streetCells,
        badWeatherCodes = normalizeSet(BlacklistData.badWeatherCodes),
        namedCellWhitelistLower = namedCellWhitelistLower(BlacklistData.namedCellWhitelist),

        safeShelterKeywords = orderedUniqueLowerStrings(BlacklistData.safeShelterKeywords),
        religiousKeywords = orderedUniqueLowerStrings(BlacklistData.religiousKeywords),
        militaryKeywords = orderedUniqueLowerStrings(BlacklistData.militaryKeywords),
        shopKeywords = orderedUniqueLowerStrings(BlacklistData.shopKeywords),
        exemptPatterns = orderedUniqueLowerStrings(BlacklistData.exemptPatterns),
        allowedAnimModels = orderedUniqueLowerStrings(BlacklistData.allowedAnimModels),

        gridCellWhitelistSet = compileGridSet(BlacklistData.gridCellWhitelist),
        verifiedGridCellSet = compileGridSet(BlacklistData.verifiedGridCells),

        actorBlacklists = compileContextMaps(BlacklistData.actorBlacklists, "actor"),
        actorWhitelists = compileContextMaps(BlacklistData.actorWhitelists, "actor"),
        exclusiveWhitelists = compileContextMaps(BlacklistData.exclusiveWhitelists, "actor"),
        cellBlacklists = compileContextMaps(BlacklistData.cellBlacklists, "cell"),
        cellWhitelists = compileContextMaps(BlacklistData.cellWhitelists, "cell"),
        hasExclusive = compileHasExclusive(BlacklistData.exclusiveWhitelists),
    }
    BlacklistData.compiled = compiled
end

function BlacklistDataLoader.ensureLoaded()
    if loaded then




        if hydratedFromCache then
            local gen = SessionDataCache.currentGeneration()
            if gen and importedGeneration and gen > importedGeneration then
                BlacklistDataLoader.resetForPublish()
            else
                return
            end
        else
            return
        end
    end



    local t = FrameTiming.mark()
    local bundle, cacheMeta = SessionDataCache.getDataset("blacklist")
    if bundle then
        BlacklistDataLoader.importFromPublish(bundle, cacheMeta)
        FrameTiming.part("blacklist.import", t)
        return
    end

    loaded = true

    local count = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader").scan(PREFIX, mergeFile)
    lastScanCount = count
    finalizeCompiled()
    FrameTiming.part("blacklist.vfs", t)

    print(string.format("[BlacklistDataLoader] Scan complete: %d json file(s)", count))
end

function BlacklistDataLoader.getData()
    BlacklistDataLoader.ensureLoaded()
    return BlacklistData
end


function BlacklistDataLoader.exportForPublish()
    BlacklistDataLoader.ensureLoaded()
    return {
        raw = {
            doorOverrides = BlacklistData.doorOverrides,
            doorOverridesBcom = BlacklistData.doorOverridesBcom,
            questExceptions = BlacklistData.questExceptions,
        },
        compiled = BlacklistData.compiled or {},
        fileCount = lastScanCount,
    }
end




function BlacklistDataLoader.importFromPublish(bundle, cacheMeta)
    local data = {}
    if type(bundle.raw) == "table" then
        for key, value in pairs(bundle.raw) do
            data[key] = value
        end
    end
    data.compiled = bundle.compiled or {}
    BlacklistData = data
    lastScanCount = bundle.fileCount or 0
    importedGeneration = cacheMeta and cacheMeta.generation or nil
    loaded = true
    hydratedFromCache = true
end


function BlacklistDataLoader.resetForPublish()
    BlacklistData = {}
    loaded = false
    hydratedFromCache = false
    importedGeneration = nil
    lastScanCount = 0
end

function BlacklistDataLoader.isHydratedFromCache()
    return hydratedFromCache
end

return BlacklistDataLoader
