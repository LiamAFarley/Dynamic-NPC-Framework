

















local core = require('openmw.core')
local storage = require('openmw.storage')

local SECTION_NAME = "PC_ListenerActivity"
local ROWS_KEY = "rows"

local section = storage.globalSection(SECTION_NAME)



local ListenerActivity = {}

local function now()
    return core.getSimulationTime()
end

local function readRows()
    local rows = section:getCopy(ROWS_KEY)
    if type(rows) ~= "table" then rows = {} end
    return rows
end






local DEFAULT_ROW_SECONDS = 300

function ListenerActivity.set(key, spec)
    if key == nil or type(spec) ~= "table" then return nil end
    local k = tostring(key)
    local row = {
        animation = spec.animation,
        mask = tonumber(spec.mask),
        duration = tonumber(spec.duration),
        loops = tonumber(spec.loops),
        overrideKey = spec.overrideKey,
        runId = spec.runId and tostring(spec.runId) or nil,
        setAt = now(),
    }
    local expiresAt = tonumber(spec.expiresAt)
    if not expiresAt and tonumber(spec.seconds) then
        expiresAt = now() + tonumber(spec.seconds)
    end
    if not expiresAt then
        expiresAt = now() + DEFAULT_ROW_SECONDS
    end
    row.expiresAt = expiresAt
    local rows = readRows()
    rows[k] = row
    section:set(ROWS_KEY, rows)
    return row
end

function ListenerActivity.clear(key)
    if key == nil then return end
    local k = tostring(key)
    local rows = readRows()
    if rows[k] ~= nil then
        rows[k] = nil
        section:set(ROWS_KEY, rows)
    end
end

function ListenerActivity.clearAll()
    section:set(ROWS_KEY, {})
end


function ListenerActivity.clearRun(runId)
    if runId == nil then return end
    local wanted = tostring(runId)
    local rows = readRows()
    local changed = false
    for key, row in pairs(rows) do
        if type(row) == "table" and tostring(row.runId or "") == wanted then
            rows[key] = nil
            changed = true
        end
    end
    if changed then section:set(ROWS_KEY, rows) end
end

local function liveRow(rows, key)
    local row = rows[key]
    if type(row) ~= "table" then return nil end
    local expiresAt = tonumber(row.expiresAt)
    if expiresAt and now() > expiresAt then
        rows[key] = nil
        section:set(ROWS_KEY, rows)
        return nil
    end
    return row
end



function ListenerActivity.resolve(npcId, authored)
    local rows = readRows()
    local row = liveRow(rows, tostring(npcId or ""))
    if not row and type(authored) == "table" and authored.overrideKey ~= nil then
        row = liveRow(rows, tostring(authored.overrideKey))
    end
    if row then return row end
    if type(authored) == "table" then return authored end
    return nil
end

return ListenerActivity
