








local storage = require('openmw.storage')

local Reservations = {}

local section = storage.globalSection("PC_SequenceReservations")

local KEY = "claims"

local function read()
    local claims = section:getCopy(KEY)
    if type(claims) ~= "table" then claims = {} end
    return claims
end

local function write(claims)
    section:set(KEY, claims)
end

local function capacityOf(entry)
    return tonumber(entry.capacity) or 1
end




function Reservations.canClaimIn(claims, objectId, runId, capacity, relinquishing)
    if not objectId then return false end
    local entry = claims[tostring(objectId)]
    if not entry then return true end
    if runId and entry.runs and entry.runs[runId] then return true end
    local cap = capacityOf(entry)
    if cap <= 0 then return true end
    local count = tonumber(entry.count) or 0
    if relinquishing then
        for owner in pairs(entry.runs or {}) do
            if relinquishing[tostring(owner)] then count = count - 1 end
        end
    end
    return count < cap
end


function Reservations.readSnapshot()
    return read()
end

function Reservations.claim(objectId, runId, capacity)
    if not objectId or not runId then return false end
    local key = tostring(objectId)
    local claims = read()
    local entry = claims[key]
    if not entry then
        entry = { count = 0, capacity = tonumber(capacity) or 1, runs = {} }
        claims[key] = entry
    end
    if capacity ~= nil then entry.capacity = tonumber(capacity) or entry.capacity end
    if entry.runs[runId] then return true end
    local cap = capacityOf(entry)
    if cap > 0 and (tonumber(entry.count) or 0) >= cap then return false end
    entry.runs[runId] = true
    entry.count = (tonumber(entry.count) or 0) + 1
    write(claims)
    return true
end

function Reservations.release(objectId, runId)
    local key = tostring(objectId)
    local claims = read()
    local entry = claims[key]
    if not entry or not entry.runs or not entry.runs[runId] then return end
    entry.runs[runId] = nil
    entry.count = (tonumber(entry.count) or 0) - 1
    if entry.count <= 0 then claims[key] = nil end
    write(claims)
end

function Reservations.releaseRun(runId)
    if not runId then return end
    local claims = read()
    local changed = false
    for key, entry in pairs(claims) do
        if entry.runs and entry.runs[runId] then
            entry.runs[runId] = nil
            entry.count = (tonumber(entry.count) or 0) - 1
            if entry.count <= 0 then claims[key] = nil end
            changed = true
        end
    end
    if changed then write(claims) end
end



function Reservations.restore(claims)
    write(claims)
end

function Reservations.snapshot()
    local out = {}
    for key, entry in pairs(read()) do
        out[key] = { count = entry.count, capacity = entry.capacity }
    end
    return out
end



function Reservations.pruneRuns(activeRunIds)
    activeRunIds = activeRunIds or {}
    local claims = read()
    local changed = false
    for key, entry in pairs(claims) do
        for runId in pairs(entry.runs or {}) do
            if not activeRunIds[tostring(runId)] then
                entry.runs[runId] = nil
                entry.count = (tonumber(entry.count) or 0) - 1
                changed = true
            end
        end
        if (tonumber(entry.count) or 0) <= 0 then
            claims[key] = nil
            changed = true
        end
    end
    if changed then write(claims) end
end

function Reservations.clear()
    write({})
end

return Reservations
