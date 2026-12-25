

















local storage = require("openmw.storage")

local SequenceRunStore = {}

local SECTION_NAME = "PC_SequenceRuns"
local PREFIX = "run:"

local section = storage.globalSection(SECTION_NAME)


local runIndex = nil
local npcIndex = nil
local npcIndexByRun = nil
local runQuery = nil





local QUERY_KEY = "query"
local QUERY_VERSION_KEY = "qv"

local function entryKey(runId)
    return PREFIX .. tostring(runId)
end

local cachedVersion = nil

local function readRun(runId)
    local run = section:getCopy(entryKey(runId))
    if type(run) == "table" then return run end
    return nil
end

local function summarize(run)
    local releasedRoles = run.releasedRoles or {}
    local allows = run.allowConversation == true
    local npcIds, released = {}, {}
    local parts = { allows and "c" or "-" }
    local participantCount = 0
    for roleId, participant in pairs(run.participants or {}) do
        participantCount = participantCount + 1
        if participant and participant.npcId ~= nil then
            local npcId = tostring(participant.npcId)
            local isReleased = releasedRoles[roleId] and true or false
            npcIds[#npcIds + 1] = npcId
            released[#released + 1] = isReleased
            parts[#parts + 1] = tostring(roleId) .. "=" .. npcId .. (isReleased and "+" or "")
        end
    end
    table.sort(parts)

    return { sig = table.concat(parts, ";"), allows = allows, npcIds = npcIds, released = released,
        source = run.source, protectSolo = run.protectSolo, participantCount = participantCount, status = run.status,
        hasStartNote = run.startNote and true or false }
end


local function summaryPlays(summary, id)
    for i, npcId in ipairs(summary.npcIds) do
        if npcId == id and not summary.released[i] then return true end
    end
    return false
end

local function publishQuery()
    local q = { runIds = {}, npcRunIds = {}, owner = {}, converse = {}, released = {}, blocked = {}, sources = {} }
    for runId, summary in pairs(runQuery) do
        q.runIds[runId] = true
        q.sources[runId] = summary.source
        for i, npcId in ipairs(summary.npcIds) do

            if not summary.released[i] or q.npcRunIds[npcId] == nil then q.npcRunIds[npcId] = runId end

            if summary.allows and not summary.released[i] then q.converse[npcId] = true end
            if summary.released[i] then q.released[npcId] = true else q.blocked[npcId] = true; q.owner[npcId] = runId end
        end
    end
    section:set(QUERY_KEY, q)
    section:set(QUERY_VERSION_KEY, (tonumber(section:get(QUERY_VERSION_KEY)) or 0) + 1)
end

local function addRunToNpcIndex(run)
    local runId = tostring(run.runId)
    runQuery[runId] = summarize(run)
    local byRun = {}
    for _, participant in pairs(run.participants or {}) do
        if participant and participant.npcId ~= nil then
            local npcId = tostring(participant.npcId)
            local set = npcIndex[npcId]
            if not set then
                set = {}
                npcIndex[npcId] = set
            end
            set[runId] = true
            byRun[npcId] = true
        end
    end
    npcIndexByRun[runId] = byRun
end

local function removeRunFromNpcIndex(runId)
    runQuery[runId] = nil
    local byRun = npcIndexByRun[runId]
    if not byRun then return end
    for npcId in pairs(byRun) do
        local set = npcIndex[npcId]
        if set then
            set[runId] = nil
            if next(set) == nil then npcIndex[npcId] = nil end
        end
    end
    npcIndexByRun[runId] = nil
end





local VERSION_KEY = "v"

local function bumpVersion()
    local v = tonumber(section:get(VERSION_KEY)) or 0
    v = v + 1
    section:set(VERSION_KEY, v)
    return v
end

local function ensureIndex()
    local version = tonumber(section:get(VERSION_KEY)) or 0
    if runIndex and cachedVersion == version then return end
    local entries = section:asTable()
    cachedVersion = version
    runIndex = {}
    npcIndex = {}
    npcIndexByRun = {}
    runQuery = {}
    for key, run in pairs(entries) do
        local keyStr = tostring(key)
        if type(run) == "table" and keyStr:sub(1, #PREFIX) == PREFIX then
            local runId = keyStr:sub(#PREFIX + 1)
            runIndex[runId] = true
            addRunToNpcIndex(run)
        end
    end

    if section:get(QUERY_VERSION_KEY) == nil and next(runQuery) ~= nil then publishQuery() end
end


local function indexRun(run)
    local runId = tostring(run.runId)
    local before = runQuery[runId]
    runIndex[runId] = true
    removeRunFromNpcIndex(runId)
    addRunToNpcIndex(run)
    return before == nil or before.sig ~= runQuery[runId].sig
end

local watchers = {}


function SequenceRunStore.observe(fn)
    watchers[#watchers + 1] = fn
end

local function announce(runId, removed)
    for i = 1, #watchers do watchers[i](tostring(runId), removed) end
end


function SequenceRunStore.eachId(fn)
    ensureIndex()
    for runId in pairs(runIndex) do fn(runId) end
end

function SequenceRunStore.eachIdOf(npcId, fn)
    ensureIndex()
    for runId in pairs(npcIndex[tostring(npcId)] or {}) do fn(runId) end
end

function SequenceRunStore.get(runId)
    return readRun(runId)
end

function SequenceRunStore.create(run)
    ensureIndex()
    section:set(entryKey(run.runId), run)
    if indexRun(run) then publishQuery() end
    cachedVersion = bumpVersion()
    announce(run.runId, false)
    return run
end


local indexed = {
    runId = true, participants = true, releasedRoles = true, allowConversation = true,
    source = true, protectSolo = true, status = true, startNote = true,
}

function SequenceRunStore.update(runId, patch, clears)
    ensureIndex()
    local run = readRun(runId)
    if not run then return nil end
    local reindex = not runIndex[tostring(runId)]
    for k, v in pairs(patch or {}) do
        if indexed[k] then reindex = true end
        run[k] = v
    end
    if clears then
        for _, k in ipairs(clears) do
            if indexed[k] then reindex = true end
            run[k] = nil
        end
    end
    section:set(entryKey(runId), run)
    if reindex and indexRun(run) then publishQuery() end
    cachedVersion = bumpVersion()
    announce(runId, false)
    return run
end

function SequenceRunStore.remove(runId)
    ensureIndex()
    if not runIndex[tostring(runId)] then return false end
    section:set(entryKey(runId), nil)
    local id = tostring(runId)
    runIndex[id] = nil
    removeRunFromNpcIndex(id)
    publishQuery()
    cachedVersion = bumpVersion()
    announce(runId, true)
    return true
end

function SequenceRunStore.list()
    ensureIndex()
    local out = {}
    local dropped = false
    for runId in pairs(runIndex) do
        local run = readRun(runId)
        if run then
            out[#out + 1] = run
        else

            runIndex[runId] = nil
            removeRunFromNpcIndex(runId)
            dropped = true
        end
    end
    if dropped then publishQuery() end
    return out
end

function SequenceRunStore.listByNpc(npcId, excludeRunId)
    ensureIndex()
    local wanted = tostring(npcId)
    local set = npcIndex[wanted]
    if not set then return {} end

    local excluded = excludeRunId ~= nil and tostring(excludeRunId) or nil
    local out = {}
    local dropped = false
    for runId in pairs(set) do
        if runId ~= excluded then
            local run = readRun(runId)
            if run then
                out[#out + 1] = run
            else
                runIndex[runId] = nil
                removeRunFromNpcIndex(runId)
                dropped = true
            end
        end
    end
    if dropped then publishQuery() end
    return out
end



function SequenceRunStore.playsIn(run, npcId)
    local id = tostring(npcId)
    local released = run.releasedRoles or {}
    for roleId, participant in pairs(run.participants or {}) do
        if tostring(participant.npcId) == id and not released[roleId] then return true end
    end
    return false
end



function SequenceRunStore.playingFacts(npcId)
    ensureIndex()
    local id = tostring(npcId)
    local set = npcIndex[id]
    if not set then return 0, false end
    local count, allSolo = 0, true
    for runId in pairs(set) do
        local summary = runQuery[runId]
        if summary and summaryPlays(summary, id) then
            count = count + 1
            if summary.protectSolo or not (summary.source == "activity" and summary.participantCount == 1) then allSolo = false end
        end
    end
    return count, count > 0 and allSolo
end

function SequenceRunStore.playingCount(npcId)
    return (SequenceRunStore.playingFacts(npcId))
end


function SequenceRunStore.playsInId(runId, npcId)
    ensureIndex()
    local summary = runQuery[tostring(runId)]
    return summary ~= nil and summaryPlays(summary, tostring(npcId))
end


function SequenceRunStore.contains(runId)
    ensureIndex()
    return runQuery[tostring(runId)] ~= nil
end


function SequenceRunStore.hasStartNote(runId)
    ensureIndex()
    local summary = runQuery[tostring(runId)]
    return summary ~= nil and summary.hasStartNote == true
end


function SequenceRunStore.acceptsAction(runId)
    ensureIndex()
    local summary = runQuery[tostring(runId)]
    return summary ~= nil and (summary.status == "active" or summary.status == "suspended")
end


function SequenceRunStore.listPlaying(npcId)
    local out = {}
    for _, run in ipairs(SequenceRunStore.listByNpc(npcId)) do
        if SequenceRunStore.playsIn(run, npcId) then out[#out + 1] = run end
    end
    return out
end




function SequenceRunStore.listOwning(npcId)
    local id = tostring(npcId)
    local out = {}
    for _, run in ipairs(SequenceRunStore.listByNpc(npcId)) do
        if tostring(run.sourceNpcId) == id or SequenceRunStore.playsIn(run, npcId) then out[#out + 1] = run end
    end
    return out
end

function SequenceRunStore.count()
    ensureIndex()
    local n = 0
    for _ in pairs(runIndex) do n = n + 1 end
    return n
end

function SequenceRunStore.clearAll()
    for key, _ in pairs(section:asTable()) do
        local keyStr = tostring(key)
        if keyStr:sub(1, #PREFIX) == PREFIX then
            section:set(keyStr, nil)
        end
    end
    runIndex = {}
    npcIndex = {}
    npcIndexByRun = {}
    runQuery = {}
    publishQuery()
    cachedVersion = bumpVersion()
end



function SequenceRunStore.rebuildAfterLoad()
    SequenceRunStore.resetRuntimeCache()
    ensureIndex()
    publishQuery()
end




function SequenceRunStore.resetRuntimeCache()
    runIndex = nil
    npcIndex = nil
    npcIndexByRun = nil
    runQuery = nil
    cachedVersion = nil
end

return SequenceRunStore
