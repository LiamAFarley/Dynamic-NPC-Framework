

local core = require('openmw.core')
local calendar = require('openmw_aux.calendar')

local TimeService = {}




local PERIODS = {
    { name = "dawn",      from =  5, to =  8 },
    { name = "morning",   from =  8, to = 12 },
    { name = "afternoon", from = 12, to = 18 },
    { name = "evening",   from = 18, to = 23 },
    { name = "night",     from = 23, to =  5 },
}

local DAY_NAMES = {
    [0] = "Sundas",
    [1] = "Morndas",
    [2] = "Tirdas",
    [3] = "Middas",
    [4] = "Turdas",
    [5] = "Fredas",
    [6] = "Loredas"
}






local cachedGameDay, cachedDayIndex = nil, nil

function TimeService.getDayIndex()
    local gameDay = math.floor(core.getGameTime() / 86400)
    if gameDay ~= cachedGameDay then
        local t = calendar.formatGameTime('*t')

        cachedGameDay, cachedDayIndex = gameDay, (t.wday - 1) % 7
    end
    return cachedDayIndex
end


function TimeService.getDayName()
    return DAY_NAMES[TimeService.getDayIndex()]
end


function TimeService.dayNameOf(index)
    return DAY_NAMES[index % 7]
end


function TimeService.getHour()
    return (core.getGameTime() / 3600) % 24
end


function TimeService.periodBoundaries()
    local out = {}
    for _, p in ipairs(PERIODS) do out[#out + 1] = p.from end
    table.sort(out)
    return out
end




function TimeService.getPeriod(hour)
    hour = hour or TimeService.getHour()
    for _, p in ipairs(PERIODS) do
        if p.from < p.to then

            if hour >= p.from and hour < p.to then return p.name end
        else

            if hour >= p.from or hour < p.to then return p.name end
        end
    end
    return "night"
end



function TimeService.isInWindow(min, max, hour)
    hour = hour or TimeService.getHour()
    if min <= max then
        return hour >= min and hour < max
    else
        return hour >= min or hour < max
    end
end






function TimeService.justCrossed(prevHour, nowHour, boundary)

    if nowHour < prevHour then

        return boundary > prevHour or boundary <= nowHour
    end
    return prevHour < boundary and nowHour >= boundary
end



function TimeService.getPeriodTransition(prevHour, nowHour)
    local prevPeriod = TimeService.getPeriod(prevHour)
    local nowPeriod  = TimeService.getPeriod(nowHour)
    if prevPeriod ~= nowPeriod then
        return nowPeriod
    end
    return nil
end




function TimeService.isDeepNight()
    return TimeService.isInWindow(0, 5)
end

return TimeService
