




























local storage = require("openmw.storage")
local core = require("openmw.core")
local Context = require("scripts.ProceduralChatter.Shared.Context")

local SessionDataCache = {}

SessionDataCache.SECTION_NAME = "PC_SessionDataCache"
SessionDataCache.SCHEMA_VERSION = 2

local section = storage.globalSection(SessionDataCache.SECTION_NAME)



local _globalReader = false


function SessionDataCache.allowGlobalRead()
    _globalReader = true
end

local function bypassed()
    return Context.isGlobal and not _globalReader
end


local counters = { hits = 0, misses = 0, globalBypass = 0 }





function SessionDataCache.getDataset(name)
    if bypassed() then
        counters.globalBypass = counters.globalBypass + 1
        return nil
    end



    if section:get("ready") ~= true then
        counters.misses = counters.misses + 1
        return nil
    end
    local meta = section:getCopy("meta")
    if type(meta) ~= "table" or meta.schemaVersion ~= SessionDataCache.SCHEMA_VERSION then
        counters.misses = counters.misses + 1
        return nil
    end
    local data = section:getCopy(name)
    if type(data) ~= "table" then
        counters.misses = counters.misses + 1
        return nil
    end
    counters.hits = counters.hits + 1
    return data, meta
end




function SessionDataCache.getReadonly(name)
    if bypassed() then
        counters.globalBypass = counters.globalBypass + 1
        return nil
    end
    if section:get("ready") ~= true then
        counters.misses = counters.misses + 1
        return nil
    end
    local meta = section:getCopy("meta")
    if type(meta) ~= "table" or meta.schemaVersion ~= SessionDataCache.SCHEMA_VERSION then
        counters.misses = counters.misses + 1
        return nil
    end
    local view = section:get(name)
    if view == nil then
        counters.misses = counters.misses + 1
        return nil
    end
    counters.hits = counters.hits + 1
    return view, meta
end


function SessionDataCache.getMeta()
    local meta = section:getCopy("meta")
    if type(meta) ~= "table" then return nil end
    return meta
end






local GEN_CHECK_INTERVAL = 5.0
local _genProbe = { ts = -1.0e9, value = nil }




function SessionDataCache.currentGeneration()
    if bypassed() then return nil end
    local now = core.getSimulationTime()
    if (now - _genProbe.ts) < GEN_CHECK_INTERVAL then
        return _genProbe.value
    end
    local gen = nil
    if section:get("ready") == true then
        local meta = section:getCopy("meta")
        if type(meta) == "table" and type(meta.generation) == "number" then
            gen = meta.generation
        end
    end
    _genProbe.ts = now
    _genProbe.value = gen
    return gen
end


function SessionDataCache.getCounters()
    return counters
end



function SessionDataCache.resetRuntimeState()
    _genProbe.ts, _genProbe.value = -1.0e9, nil
    counters.hits, counters.misses, counters.globalBypass = 0, 0, 0
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register("SessionDataCache.resetRuntimeState",
    SessionDataCache.resetRuntimeState)

return SessionDataCache
