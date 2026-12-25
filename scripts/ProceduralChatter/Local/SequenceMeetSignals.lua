





local core = require('openmw.core')

local SequenceMeetSignals = {}
local latest = {}

local TTL = 10.0

function SequenceMeetSignals.onMeetStart(ev)
    if not (ev and ev.walkerId and ev.point) then return end
    latest[tostring(ev.walkerId)] = { at = core.getSimulationTime(), point = ev.point, seconds = tonumber(ev.seconds) or 0 }
end


function SequenceMeetSignals.take(walkerId)
    local key = tostring(walkerId)
    local entry = latest[key]
    if not entry then return nil end
    if core.getSimulationTime() - entry.at > TTL then return nil end
    latest[key] = nil
    return entry
end

function SequenceMeetSignals.reset()
    latest = {}
end

return SequenceMeetSignals
