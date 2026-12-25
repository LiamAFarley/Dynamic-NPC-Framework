






local ScheduleCapacity = {}

local overrideResolver = nil


function ScheduleCapacity.setOverrideResolver(fn)
    overrideResolver = fn
end


function ScheduleCapacity.limit(cellName, default)
    local authored = overrideResolver and overrideResolver(cellName)
    authored = tonumber(authored)
    if authored then return math.max(0, math.floor(authored)) end
    return default
end

return ScheduleCapacity
