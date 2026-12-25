

local TimeMatcher = {}

local DAY_ALIASES = {
    sunday = 0, sundas = 0,
    monday = 1, morndas = 1,
    tuesday = 2, tirdas = 2,
    wednesday = 3, middas = 3,
    thursday = 4, turdas = 4,
    friday = 5, fredas = 5,
    saturday = 6, loredas = 6,
}

local VALID_PERIODS = {
    dawn = true,
    morning = true,
    afternoon = true,
    evening = true,
    night = true,
}


local MATCH_ALL = {
    matchAll = true,
    hasDays = false,
    hasHours = false,
    hasPeriods = false,
}

local function cloneTable(t)
    if type(t) ~= "table" then return nil end
    local out = {}
    for k, v in pairs(t) do
        if type(v) == "table" then
            local nested = {}
            for nk, nv in pairs(v) do nested[nk] = nv end
            out[k] = nested
        else
            out[k] = v
        end
    end
    return out
end

local function asArray(value)
    if value == nil then return nil end
    if type(value) ~= "table" then return { value } end
    return value
end

local function mergeArray(dst, src)
    if not src then return dst end
    dst = dst or {}
    for _, v in ipairs(asArray(src) or {}) do
        dst[#dst + 1] = v
    end
    return dst
end

function TimeMatcher.expand(whenBlock, presets)
    if type(whenBlock) ~= "table" then return whenBlock end
    local expanded = {}
    local presetKeys = asArray(whenBlock.preset)
    if presetKeys and presets then
        for _, key in ipairs(presetKeys) do
            local preset = presets[string.lower(tostring(key))]
            if type(preset) == "table" then
                local p = cloneTable(preset)
                expanded.days = mergeArray(expanded.days, p.days)
                expanded.hours = mergeArray(expanded.hours, p.hours)
                expanded.periods = mergeArray(expanded.periods, p.periods)
            end
        end
    end
    for k, v in pairs(whenBlock) do
        if k ~= "preset" then expanded[k] = v end
    end
    return expanded
end

local function parseBound(text)
    local h, m = text:match("^(%d+):([0-5]%d)$")
    if h then return tonumber(h) + tonumber(m) / 60 end
    return tonumber(text:match("^(%d+)$"))
end


local function parseHourRange(range)
    local a, b = tostring(range or ""):match("^([%d:]+)%s*%-%s*([%d:]+)$")
    local s, e = a and parseBound(a), b and parseBound(b)
    if s == nil or e == nil then return nil, nil end
    s = s % 24
    if e == 24 then return s, 24 end
    return s, e % 24
end

local function hourInRange(hour, startHour, endHour)
    if not startHour or not endHour or startHour == endHour then return false end
    hour = tonumber(hour) or 0
    if endHour == 24 then
        return hour >= startHour and hour < 24
    end
    if startHour < endHour then
        return hour >= startHour and hour < endHour
    end
    return hour >= startHour or hour < endHour
end

local function compileDays(days)
    local set = {}
    local any = false
    for _, day in ipairs(asArray(days) or {}) do
        local key = string.lower(tostring(day))
        if key == "weekdays" then
            for i = 1, 5 do set[i] = true end
            any = true
        elseif key == "weekends" then
            set[0] = true
            set[6] = true
            any = true
        elseif DAY_ALIASES[key] ~= nil then
            set[DAY_ALIASES[key]] = true
            any = true
        end
    end
    return set, any
end

local function compileHours(hours)
    local intervals = {}
    local anyValid = false
    for _, range in ipairs(asArray(hours) or {}) do
        local startHour, endHour = parseHourRange(range)
        if startHour ~= nil and endHour ~= nil then
            intervals[#intervals + 1] = { startHour = startHour, endHour = endHour }
            if startHour ~= endHour then
                anyValid = true
            end
        end
    end
    return intervals, anyValid
end

local function compilePeriods(periods)
    local set = {}
    local any = false
    for _, p in ipairs(asArray(periods) or {}) do
        local key = string.lower(tostring(p))
        if VALID_PERIODS[key] then
            set[key] = true
            any = true
        end
    end
    return set, any
end





function TimeMatcher.compile(whenBlock, presets)
    if whenBlock == nil or type(whenBlock) ~= "table" then
        return MATCH_ALL
    end
    local expanded = TimeMatcher.expand(whenBlock, presets)
    if type(expanded) ~= "table" then
        return MATCH_ALL
    end

    local hasDays = expanded.days ~= nil
    local hasHours = expanded.hours ~= nil
    local hasPeriods = expanded.periods ~= nil

    if not hasDays and not hasHours and not hasPeriods then
        return MATCH_ALL
    end

    local days, daysAny = nil, false
    local hours, hoursAny = nil, false
    local periods, periodsAny = nil, false
    if hasDays then
        days, daysAny = compileDays(expanded.days)
    end
    if hasHours then
        hours, hoursAny = compileHours(expanded.hours)
    end
    if hasPeriods then
        periods, periodsAny = compilePeriods(expanded.periods)
    end

    return {
        matchAll = false,
        hasDays = hasDays,
        hasHours = hasHours,
        hasPeriods = hasPeriods,
        days = days,
        daysAny = daysAny,
        hours = hours,
        hoursAny = hoursAny,
        periods = periods,
        periodsAny = periodsAny,
    }
end

function TimeMatcher.matchesCompiled(compiled, opts)
    if compiled == nil or compiled.matchAll then return true end
    opts = opts or {}

    if compiled.hasDays then
        if not compiled.daysAny then return false end
        local dayIndex = tonumber(opts.dayIndex) or 0
        if not compiled.days[dayIndex] then return false end
    end

    if compiled.hasHours then
        if not compiled.hoursAny then return false end
        local hour = tonumber(opts.hour) or 0
        local matched = false
        for _, interval in ipairs(compiled.hours or {}) do
            if hourInRange(hour, interval.startHour, interval.endHour) then
                matched = true
                break
            end
        end
        if not matched then return false end
    end

    if compiled.hasPeriods then
        if not compiled.periodsAny then return false end
        local period = string.lower(tostring(opts.period or ""))
        if not compiled.periods[period] then return false end
    end

    return true
end




function TimeMatcher.changePoints(compiled, periodBounds)
    local points = {}
    if compiled == nil or compiled.matchAll then return points end
    if compiled.hasDays then points[#points + 1] = 0 end
    if compiled.hasHours then
        for _, interval in ipairs(compiled.hours or {}) do
            points[#points + 1] = interval.startHour % 24
            points[#points + 1] = interval.endHour % 24
        end
    end
    if compiled.hasPeriods then
        for _, bound in ipairs(periodBounds or {}) do points[#points + 1] = bound % 24 end
    end
    return points
end

function TimeMatcher.matches(whenBlock, opts)
    return TimeMatcher.matchesCompiled(TimeMatcher.compile(whenBlock, nil), opts)
end

return TimeMatcher
