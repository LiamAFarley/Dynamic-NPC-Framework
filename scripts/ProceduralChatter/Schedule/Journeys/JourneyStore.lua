
local storage = require('openmw.storage')
local async = require('openmw.async')
local section = storage.globalSection('PC_ScheduleJourneys')

local claims
section:subscribe(async:callback(function() claims = nil end))
local readRows = require('scripts.ProceduralChatter.Shared.FrameMemo').once(function() return section:asTable() end)
local Store = {}

function Store.get(recordId)
    local row = section:getCopy(string.lower(recordId or ''))
    if row then assert(row.schemaVersion == 1, 'unsupported schedule journey row version') end
    return row
end

local function same(a, b)
    if a == b then return true end
    if type(a) ~= 'table' or type(b) ~= 'table' then return false end
    for k, v in pairs(a) do
        if not same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end


function Store.put(row)

    if same(row, section:getCopy(row.recordId)) then return end
    local writer = storage.globalSection('PC_ScheduleJourneys')

    writer:set(row.recordId, row)
end


function Store.rows()
    return section:asTable()
end

function Store.forActor(id)
    local npcId = tostring(id)
    for _, row in pairs(readRows()) do
        assert(row.schemaVersion == 1, 'unsupported schedule journey row version')
        if row.npcId == npcId then return row end
    end
end

local function claimFor(id)
    if not claims then
        claims = {}
        for _, row in pairs(section:asTable()) do
            assert(row.schemaVersion == 1, 'unsupported schedule journey row version')
            if row.npcId and not claims[row.npcId] then
                local live = not row.completed and not row.cancelled
                claims[row.npcId] = {
                    recordId = row.recordId,
                    live = live,
                    owns = live and (row.stayPolicy ~= 'schedule' or row.movementClaimed == true
                        or row.startedAtGameSeconds ~= nil),
                    travelling = live and row.startedAtGameSeconds ~= nil,
                    owed = row.localPending ~= nil,
                }
            end
        end
    end
    return claims[tostring(id)]
end

function Store.owns(id)
    local claim = claimFor(id)
    return claim ~= nil and claim.owns
end

function Store.travelling(id)
    local claim = claimFor(id)
    return claim ~= nil and claim.travelling
end


function Store.owesLocal(id)
    local claim = claimFor(id)
    return claim ~= nil and claim.owed
end


function Store.liveRecordFor(id)
    local claim = claimFor(id)
    return claim ~= nil and claim.live and claim.recordId or nil
end

return Store
