










local types = require('openmw.types')
local self = require('openmw.self')

local SLEEP = 75
local UNAWARE = 300

local SleepBlind = {}
local held = {}
local unawareRuns = 0
local applied = 0

local function apply()
    local want = 0
    for _, magnitude in pairs(held) do
        if magnitude > want then want = magnitude end
    end
    if want == applied then return end
    types.Actor.activeEffects(self):modify(want - applied, "blind")
    applied = want
end

function SleepBlind.set(asleep)
    held.sleep = asleep and SLEEP or nil
    apply()
end


function SleepBlind.onSequenceUnaware(data)
    unawareRuns = math.max(0, unawareRuns + ((data and data.on) and 1 or -1))
    held.sequence = unawareRuns > 0 and UNAWARE or nil
    apply()
end

function SleepBlind.saveState()
    return applied
end

function SleepBlind.loadState(saved)
    applied = tonumber(saved) or 0
    held = {}
    unawareRuns = 0
end

return SleepBlind
