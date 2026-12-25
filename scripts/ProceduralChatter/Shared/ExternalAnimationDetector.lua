









local vfs = require("openmw.vfs")
local json = require("scripts.ProceduralChatter.lib.json")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local types = require("openmw.types")

local ExternalAnimationDetector = {}

local CONFIG_PATH = "scripts/ProceduralChatter/Data/Compatibility/ExternalAnimations.json"
local data = nil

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
    print(string.format("[ExternalAnimationDetector] WARNING: failed to parse '%s'", path))
    return nil
end

local function loadData()
    if data then return data end
    local raw = readVfsJson(CONFIG_PATH) or {}


    local function normalizeKeys(source)
        local out = {}
        for key, value in pairs(source or {}) do
            out[normalize(key)] = value
        end
        return out
    end
    data = {
        exactRecordIds = normalizeKeys(raw.exactRecordIds),
        recordIdPrefixes = normalizeKeys(raw.recordIdPrefixes),
        modelPathTokens = normalizeKeys(raw.modelPathTokens),
        scriptTokens = normalizeKeys(raw.scriptTokens),
        seatCategoryMappings = raw.seatCategoryMappings or {},
    }
    return data
end

local function getRecordId(actor)
    return normalize(actor and actor.recordId or "")
end

local function getModelPath(actor)
    local model = ""
    local rec = actor.type.record(actor)
    model = rec and rec.model or ""
    if model == "" then
        if types.NPC.objectIsInstance(actor) then
            model = types.NPC.record(actor).model or ""
        end
    end
    return normalize(model)
end

local function getScriptName(actor)
    local rec = types.NPC.record(actor)
    return normalize(rec and rec.mwscript or "")
end

function ExternalAnimationDetector.isExternallyAnimated(actor)
    if not Utils.isObjValid(actor) then return false end
    local cfg = loadData()
    local rid = getRecordId(actor)

    if cfg.exactRecordIds and cfg.exactRecordIds[rid] then return true end
    if cfg.recordIdPrefixes then
        for prefix, _ in pairs(cfg.recordIdPrefixes) do
            if rid:find(prefix, 1, true) == 1 then return true end
        end
    end

    local model = getModelPath(actor)
    if cfg.modelPathTokens then
        for token, _ in pairs(cfg.modelPathTokens) do
            if model:find(token, 1, true) then return true end
        end
    end

    local script = getScriptName(actor)
    if cfg.scriptTokens then
        for token, _ in pairs(cfg.scriptTokens) do
            if script:find(token, 1, true) then return true end
        end
    end

    return false
end

function ExternalAnimationDetector.getExternalAnimationCategory(actor)
    if not Utils.isObjValid(actor) then return nil end
    local cfg = loadData()
    local rid = getRecordId(actor)

    local cat = cfg.exactRecordIds and cfg.exactRecordIds[rid]
    if cat then return cat end

    if cfg.recordIdPrefixes then
        for prefix, c in pairs(cfg.recordIdPrefixes) do
            if rid:find(prefix, 1, true) == 1 then return c end
        end
    end

    local model = getModelPath(actor)
    if cfg.modelPathTokens then
        for token, c in pairs(cfg.modelPathTokens) do
            if model:find(token, 1, true) then return c end
        end
    end

    local script = getScriptName(actor)
    if cfg.scriptTokens then
        for token, c in pairs(cfg.scriptTokens) do
            if script:find(token, 1, true) then return c end
        end
    end

    return nil
end

return ExternalAnimationDetector
