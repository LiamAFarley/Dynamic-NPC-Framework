











local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local SpatialCounters = {}

local counters = {}

local function entryFor(name)
    local e = counters[name]
    if not e then
        e = { count = 0, units = 0, maxUnits = 0, ms = 0, maxMs = 0 }
        counters[name] = e
    end
    return e
end


function SpatialCounters.isEnabled()
    return ScheduleConfig.DEBUG_MODE == true
end



function SpatialCounters.add(name, units)
    local e = entryFor(name)
    e.count = e.count + 1
    local u = tonumber(units) or 0
    e.units = e.units + u
    if u > e.maxUnits then e.maxUnits = u end
end


function SpatialCounters.observe(name, ms)
    local e = entryFor(name)
    ms = tonumber(ms) or 0
    e.count = e.count + 1
    e.ms = e.ms + ms
    if ms > e.maxMs then e.maxMs = ms end
end


function SpatialCounters.snapshot()
    local names = {}
    for name in pairs(counters) do names[#names + 1] = name end
    table.sort(names)
    local out = {}
    for i = 1, #names do
        local name = names[i]
        local e = counters[name]
        out[i] = {
            name = name,
            count = e.count,
            units = e.units,
            maxUnits = e.maxUnits,
            ms = e.ms,
            maxMs = e.maxMs,
            avgMs = e.count > 0 and (e.ms / e.count) or 0,
        }
    end
    return out
end

function SpatialCounters.reset()
    counters = {}
end

return SpatialCounters
