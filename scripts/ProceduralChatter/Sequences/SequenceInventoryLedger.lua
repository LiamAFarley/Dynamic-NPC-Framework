











local storage = require("openmw.storage")
local core = require('openmw.core')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local Ledger = {}

local section = storage.globalSection("PC_SequenceLedger")

local PREFIX = "tok:"




local RETENTION_SECONDS = 3 * 24 * 60 * 60

local function entryKey(key)
    return PREFIX .. tostring(key)
end

local function readToken(key)
    local entry = section:getCopy(entryKey(key))
    if type(entry) == "table" then return entry end
    return nil
end

function Ledger.tokenKey(runId, actionId, suffix)
    return tostring(runId) .. ":" .. tostring(actionId) .. ":" .. tostring(suffix or "any")
end

function Ledger.get(key)
    return readToken(key)
end


function Ledger.setState(key, state, meta)
    local entry = readToken(key) or {}
    entry.state = state
    entry.updatedAt = core.getSimulationTime()
    if meta then
        for k, v in pairs(meta) do entry[k] = v end
    end
    section:set(entryKey(key), entry)
    return entry
end

local function eachToken()
    local out = {}
    for key, entry in pairs(section:asTable()) do
        local keyStr = tostring(key)
        if type(entry) == "table" and keyStr:sub(1, #PREFIX) == PREFIX then
            out[keyStr:sub(#PREFIX + 1)] = entry
        end
    end
    return out
end

function Ledger.count()
    local n = 0
    for _ in pairs(eachToken()) do n = n + 1 end
    return n
end


function Ledger.prune(activeRunIds)
    local now = core.getSimulationTime()
    for key, entry in pairs(eachToken()) do
        local runId = tostring(entry and entry.runId or key:match("^(.-):"))
        local active = activeRunIds and activeRunIds[runId]
        if not active and entry and entry.updatedAt and (now - entry.updatedAt) > RETENTION_SECONDS then
            section:set(entryKey(key), nil)
        end
    end
end

function Ledger.list()
    local out = {}
    for key, entry in pairs(eachToken()) do
        out[#out + 1] = { key = key, state = entry.state, runId = entry.runId,
            actionId = entry.actionId, state_at = entry.updatedAt }
    end
    table.sort(out, function(a, b) return a.key < b.key end)
    return out
end


function Ledger.resolve(key, resolution)
    local entry = readToken(key)
    if not entry then return false end
    if resolution == "clear" then
        section:set(entryKey(key), nil)
    else
        entry.state = "committed"
        entry.updatedAt = core.getSimulationTime()
        entry.resolvedManually = true
        section:set(entryKey(key), entry)
    end
    PCLog.info("[SequenceInventoryLedger] token %s resolved=%s", tostring(key), tostring(resolution))
    return true
end

return Ledger
