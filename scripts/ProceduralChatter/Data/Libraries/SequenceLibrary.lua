







local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local PlacedIds = require("scripts.ProceduralChatter.Shared.PlacedIds")
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local SequenceCompiler = require("scripts.ProceduralChatter.Sequences.SequenceCompiler")

local Sequences = {}
local SequenceApi = {}
local loaded = false
local hydratedFromCache = false
local importedGeneration = nil
local lastFileCount = 0
local lastRejectedCount = 0

local revision = 0

local PREFIX = "scripts/proceduralchatter/data/sequences/"

local function tableSize(t)
    local c = 0
    for _ in pairs(t) do c = c + 1 end
    return c
end

local pending = {}

local function mergeFile(data)
    PlacedIds.resolveAll(data)
    for id, def in pairs(data) do
        if type(id) == "string" then pending[#pending + 1] = { id = id, def = def } end
    end
end

local function copyTable(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copyTable(v) end
    return out
end




local function resolveSharedTemplates()
    local sources = {}
    for _, entry in ipairs(pending) do
        local templates = type(entry.def) == "table" and entry.def.stepTemplates or nil
        if type(templates) == "table" then sources[entry.id] = templates end
    end
    for _, entry in ipairs(pending) do
        local templates = type(entry.def) == "table" and entry.def.stepTemplates or nil
        for _, tpl in pairs(type(templates) == "table" and templates or {}) do
            if type(tpl) == "table" and type(tpl.stepsFrom) == "string" and tpl.steps == nil then
                local defId, name = tpl.stepsFrom:match("^([^%.]+)%.([^%.]+)$")
                local source = defId and sources[defId] and sources[defId][name]
                if type(source) == "table" and type(source.steps) == "table" and source.stepsFrom == nil then
                    tpl.steps = copyTable(source.steps)
                end
            end
        end
    end
end



local function resolveSharedKeys()
    local function keysOf(ref)
        local defId, tid = tostring(ref):match("^([^%.]+)%.([^%.]+)$")
        local source = defId and Sequences[defId] and Sequences[defId].targets and Sequences[defId].targets[tid]
        if source and type(source.keys) == "table" and #source.keys > 0 then return source.keys end
    end
    for id, def in pairs(Sequences) do
        for tname, target in pairs(def.targets or {}) do
            if type(target.keysFrom) == "string" and #target.keys == 0 then
                target.keys = keysOf(target.keysFrom) or target.keys
                if #target.keys == 0 then
                    PCLog.warn("[SequenceLibrary] %s target %s keysFrom '%s' has no keys", id, tname, target.keysFrom)
                end
            end
        end
    end
    for id, def in pairs(Sequences) do
        for tname, target in pairs(def.targets or {}) do
            if type(target.kinds) == "table" and #target.keys == 0 then
                for _, entry in ipairs(target.kinds) do
                    local keys = entry.keys or keysOf(entry.keysFrom)
                    if not keys then
                        PCLog.warn("[SequenceLibrary] %s target %s kind '%s' has no keys", id, tname, tostring(entry.kind))
                    end
                    for _, key in ipairs(keys or {}) do
                        local tagged = {}
                        for field, value in pairs(key) do tagged[field] = value end
                        tagged.kind = entry.kind
                        target.keys[#target.keys + 1] = tagged
                    end
                end
            end
        end
    end
end

local function compilePending()
    resolveSharedTemplates()
    for _, entry in ipairs(pending) do
        local id, def = entry.id, entry.def
        local compiled, diag = SequenceCompiler.compile(id, def)
        if diag then
            for _, w in ipairs(diag.warnings) do
                PCLog.warn("[SequenceLibrary] %s", w)
            end
            for _, e in ipairs(diag.errors) do
                PCLog.warn("[SequenceLibrary] rejected %s", e)
            end
        end
        if compiled then
            if Sequences[id] then
                PCLog.warn("[SequenceLibrary] duplicate definition id '%s' overwritten by a later file", tostring(id))
            end
            Sequences[id] = compiled
        else
            lastRejectedCount = lastRejectedCount + 1
        end
    end
    pending = {}
end

function SequenceApi.ensureLoaded()
    if loaded then
        if hydratedFromCache then
            local gen = SessionDataCache.currentGeneration()
            if gen and importedGeneration and gen > importedGeneration then
                SequenceApi.resetForPublish()
            else
                return
            end
        else
            return
        end
    end

    local bundle, cacheMeta = SessionDataCache.getDataset("sequence")
    if bundle and type(bundle.entries) == "table" then
        SequenceApi.importFromPublish(bundle, cacheMeta)
        PCLog.info("[SequenceLibrary] Hydrated %d definition(s) from session cache.", tableSize(Sequences))
        return
    end

    loaded = true
    revision = revision + 1
    lastRejectedCount = 0
    pending = {}
    local count = JsonMergeLoader.scan(PREFIX, mergeFile)
    compilePending()
    lastFileCount = count
    resolveSharedKeys()
    PCLog.info("[SequenceLibrary] Loaded %d sequence JSON file(s), %d definition(s), %d rejected.",
        count, tableSize(Sequences), lastRejectedCount)
end


function SequenceApi.exportForPublish()
    SequenceApi.ensureLoaded()
    local entries = {}
    for id, def in pairs(Sequences) do
        entries[id] = def
    end
    return {
        entries = entries,
        fileCount = lastFileCount,
        entryCount = tableSize(entries),
        rejectedCount = lastRejectedCount,
    }
end

function SequenceApi.importFromPublish(bundle, cacheMeta)
    for id in pairs(Sequences) do
        Sequences[id] = nil
    end
    for id, def in pairs(bundle.entries) do
        if type(def) == "table" then
            Sequences[id] = def
        end
    end
    lastFileCount = bundle.fileCount or 0
    lastRejectedCount = bundle.rejectedCount or 0
    importedGeneration = cacheMeta and cacheMeta.generation or nil
    loaded = true
    hydratedFromCache = true
    revision = revision + 1
end


function SequenceApi.resetForPublish()
    for id in pairs(Sequences) do
        Sequences[id] = nil
    end
    loaded = false
    hydratedFromCache = false
    importedGeneration = nil
    lastFileCount = 0
    lastRejectedCount = 0
    revision = revision + 1
end


function SequenceApi.getRevision()
    SequenceApi.ensureLoaded()
    return revision
end

function SequenceApi.isHydratedFromCache()
    return hydratedFromCache
end

setmetatable(Sequences, {
    __index = function(_, key)
        local method = SequenceApi[key]
        if method then return method end
        SequenceApi.ensureLoaded()
        return rawget(Sequences, key)
    end,
})

return Sequences
