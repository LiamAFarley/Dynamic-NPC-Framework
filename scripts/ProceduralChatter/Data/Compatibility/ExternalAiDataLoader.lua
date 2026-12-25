








local vfs = require("openmw.vfs")
local json = require("scripts.ProceduralChatter.lib.json")
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")

local ExternalAiDataLoader = {}

local CONFIG_PATH = "scripts/ProceduralChatter/Data/Compatibility/ExternalAiScripts.json"

local loaded = false
local hydratedFromCache = false
local importedGeneration = nil
local generation = 0
local scripts = {}
local fileCount = 0

local function normalize(s)
    return s and string.lower(tostring(s)) or ""
end

local function readVfsJson(path)
    local stream = vfs.open(path)
    if not stream then return nil end
    local chunks = {}
    for line in stream:lines() do
        chunks[#chunks + 1] = line .. "\n"
    end
    stream:close()
    if #chunks == 0 then return nil end
    local text = table.concat(chunks)
    local decOk, decoded = json.tryDecode(text)
    if decOk and type(decoded) == "table" then
        return decoded
    end
    print(string.format("[ExternalAiMonitor] WARNING: failed to parse '%s'", path))
    return nil
end

local function reset()
    scripts = {}
    fileCount = 0
end

function ExternalAiDataLoader.ensureLoaded()
    if loaded then
        if hydratedFromCache then



            local gen = SessionDataCache.currentGeneration()
            if gen and importedGeneration and gen > importedGeneration then
                ExternalAiDataLoader.resetForPublish()
            else
                return
            end
        else
            return
        end
    end



    local bundle, cacheMeta = SessionDataCache.getDataset("externalAi")
    if bundle and ExternalAiDataLoader.importFromPublish(bundle, cacheMeta) then
        return
    end

    generation = generation + 1
    reset()
    local data = readVfsJson(CONFIG_PATH)
    if data and type(data.externalControlScripts) == "table" then
        for _, s in ipairs(data.externalControlScripts) do
            scripts[normalize(s)] = true
        end
        fileCount = 1
    end
    loaded = true
end

function ExternalAiDataLoader.exportForPublish()
    ExternalAiDataLoader.ensureLoaded()
    return { scripts = scripts, fileCount = fileCount }
end

function ExternalAiDataLoader.importFromPublish(bundle, cacheMeta)
    if type(bundle) ~= "table" or type(bundle.scripts) ~= "table" then
        return false
    end
    if bundle.fileCount ~= nil and type(bundle.fileCount) ~= "number" then
        return false
    end
    if type(cacheMeta) ~= "table" or type(cacheMeta.generation) ~= "number" then
        return false
    end
    for key, value in pairs(bundle.scripts) do
        if type(key) ~= "string" or value ~= true then
            return false
        end
    end
    scripts = bundle.scripts
    fileCount = bundle.fileCount or 0
    loaded = true
    hydratedFromCache = true
    importedGeneration = cacheMeta.generation
    return true
end

function ExternalAiDataLoader.resetForPublish()
    loaded = false
    hydratedFromCache = false
    importedGeneration = nil
    reset()
end

function ExternalAiDataLoader.isHydratedFromCache()
    return hydratedFromCache
end

function ExternalAiDataLoader.getGeneration()
    return generation
end

return ExternalAiDataLoader
