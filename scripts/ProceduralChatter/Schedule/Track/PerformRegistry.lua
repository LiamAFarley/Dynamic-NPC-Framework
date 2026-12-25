

local Sequences = require('scripts.ProceduralChatter.Data.Libraries.SequenceLibrary')
local Activities = require('scripts.ProceduralChatter.Data.Libraries.ActivityLibrary')
local SequenceTeardown = require('scripts.ProceduralChatter.Sequences.SequenceTeardown')
local Registry = {}

function Registry.resolve(id)
    Sequences.ensureLoaded()
    Activities.ensureLoaded()
    local sequence, activity = Sequences[id], Activities[id]
    if sequence and activity and activity.sequenceRef ~= id then return nil, 'ambiguous_ref' end
    local def = sequence or activity
    if not def then return nil, 'unknown_ref' end
    if not sequence and not activity.sequenceRef then return nil, 'not_a_sequence' end
    return { kind = sequence and 'sequence' or 'activity', definition = def,
        warmup = def.warmup, teardown = SequenceTeardown.mode(def), layers = def.layers,
        roles = def.roles, audience = def.audience, revision = def.revision or Activities.getRevision() }
end

function Registry.warmupFor(entry, duration)
    local w = entry and entry.warmup or {}
    local minutes = tonumber(w.minutes)
    if not minutes then
        minutes = duration * (tonumber(w.percent) or 0) / 100
        minutes = math.max(tonumber(w.min) or 0, minutes)
        minutes = math.min(tonumber(w.max) or duration, minutes)
    end
    return math.max(0, math.min(duration, minutes))
end

return Registry
