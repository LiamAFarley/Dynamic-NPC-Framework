

local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")

local Activities = {}
local ActivityApi = {}
local loaded = false
local hydratedFromCache = false
local importedGeneration = nil
local lastFileCount = 0



local revision = 0

local PREFIX = "scripts/proceduralchatter/data/activities/"

local function tableSize(t)
    local c = 0
    for _ in pairs(t) do c = c + 1 end
    return c
end

local function mergeFile(data)
    for id, entry in pairs(data) do
        if type(entry) == "table" then Activities[id] = entry end
    end
end

function ActivityApi.ensureLoaded()
    if loaded then



        if hydratedFromCache then
            local gen = SessionDataCache.currentGeneration()
            if gen and importedGeneration and gen > importedGeneration then
                ActivityApi.resetForPublish()
            else
                return
            end
        else
            return
        end
    end



    local bundle, cacheMeta = SessionDataCache.getDataset("activity")
    if bundle and type(bundle.entries) == "table" then
        ActivityApi.importFromPublish(bundle, cacheMeta)
        PCLog.info("[ActivityLibrary] Hydrated %d entries from session cache.", tableSize(Activities))
        return
    end

    loaded = true

    local count = JsonMergeLoader.scan(PREFIX, mergeFile)
    lastFileCount = count
    PCLog.info("[ActivityLibrary] Loaded %d activity JSON file(s), %d entries.", count, tableSize(Activities))
end



function ActivityApi.getRevision()
    return revision
end






function ActivityApi.exportForPublish()
    ActivityApi.ensureLoaded()
    local entries = {}
    for id, entry in pairs(Activities) do
        if type(entry) == "table" then entries[id] = entry end
    end
    return {
        entries = entries,
        fileCount = lastFileCount,
        entryCount = tableSize(entries),
    }
end


function ActivityApi.importFromPublish(bundle, cacheMeta)
    for id in pairs(Activities) do
        Activities[id] = nil
    end
    for id, entry in pairs(bundle.entries) do
        if type(entry) == "table" then Activities[id] = entry end
    end
    lastFileCount = bundle.fileCount or 0
    importedGeneration = cacheMeta and cacheMeta.generation or nil
    revision = revision + 1
    loaded = true
    hydratedFromCache = true
end


function ActivityApi.resetForPublish()
    for id in pairs(Activities) do
        Activities[id] = nil
    end
    loaded = false
    hydratedFromCache = false
    importedGeneration = nil
    lastFileCount = 0
    revision = revision + 1
end

function ActivityApi.isHydratedFromCache()
    return hydratedFromCache
end




setmetatable(Activities, {
    __index = function(_, key)
        local method = ActivityApi[key]
        if method then return method end
        ActivityApi.ensureLoaded()
        return rawget(Activities, key)
    end,
})

return Activities
