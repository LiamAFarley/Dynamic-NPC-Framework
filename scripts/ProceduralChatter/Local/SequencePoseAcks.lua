






local core = require('openmw.core')

local SequencePoseAcks = {}
SequencePoseAcks.pending = {}

local TTL = 5.0

local function keyOf(ev)
    return tostring(ev.runId) .. ":" .. tostring(ev.actionId) .. ":" .. tostring(ev.dispatchGeneration)
end

function SequencePoseAcks.onApplied(ev)
    if not (ev and ev.runId and ev.actionId) then return end
    local now = core.getSimulationTime()
    SequencePoseAcks.pending[keyOf(ev)] = { at = now, ok = ev.ok == true }
    for key, entry in pairs(SequencePoseAcks.pending) do
        if now - entry.at > TTL then
            SequencePoseAcks.pending[key] = nil
        end
    end
end

function SequencePoseAcks.consume(key)
    local entry = SequencePoseAcks.pending[key]
    if not entry then return nil end
    SequencePoseAcks.pending[key] = nil
    return entry.ok
end

return SequencePoseAcks
