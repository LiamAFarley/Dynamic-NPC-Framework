

local Profiles = require('scripts.ProceduralChatter.Profiles.ProfileDataLoader')
local Compiler = require('scripts.ProceduralChatter.Schedule.Track.TrackCompiler')
local SleepConfig = require('scripts.ProceduralChatter.Sleep.Config')
local GenerationConfig = require('scripts.ProceduralChatter.Data.Config.ScheduleGenerationConfig')
local Generator = require('scripts.ProceduralChatter.Schedule.ScheduleGenerator')
local Tracks = {}
local DAY_NAMES = { 'Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday' }
local services, generation

local function serviceIndex()
    local current = Profiles.getGeneration()
    if services and generation == current then return services end
    services, generation = {}, current
    local ids = {}
    for id in pairs(Profiles.getNpcs()) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local profile = Profiles.getNpcs()[id]
        local schedule = profile.schedule
        for day, blocks in pairs(schedule and (schedule.patch or schedule.days) or {}) do
            for block, value in pairs(blocks) do
                if type(value) == 'table' and value.cell and value.routine
                    and value.routinePolicy and value.routinePolicy.audience then
                    local first, last = block:match('^([%d:]+)%-([%d:]+)$')
                    local start, finish = first and Compiler.minute(first), last and Compiler.minute(last)
                    if start and finish then
                        local key = string.lower(value.cell) .. '|' .. day
                        services[key] = services[key] or {}
                        services[key][#services[key] + 1] = { ref = value.routine, start = start, finish = finish,
                            role = value.routinePolicy.audience.attendeeRole or 'attendee' }
                    end
                end
            end
        end
    end
    for _, rows in pairs(services) do
        table.sort(rows, function(a, b) if a.start ~= b.start then return a.start < b.start end return a.ref < b.ref end)
    end
    return services
end

local function clock(minute) return string.format('%d:%02d', math.floor(minute / 60), minute % 60) end


local function stayOn(entry)
    local meta = entry.meta or {}
    if not (meta.eveningTavern and meta.homeOrShelter)
        or string.lower(meta.eveningTavern) ~= string.lower(meta.homeOrShelter) then
        return
    end
    local visit, between = Generator.eveningBlockFor(entry.recordId), Generator.stayOnBlockFor(entry.recordId)
    for _, blocks in pairs(entry.schedule.Schedule or {}) do
        if blocks[visit] then blocks[between] = blocks[between] or meta.eveningTavern end
    end
end

function Tracks.decorate(entry, venues)
    local schedule = entry and entry.schedule
    if not schedule or schedule.trackVersion == 2 then return schedule end
    stayOn(entry)
    local index = serviceIndex()
    for day, blocks in pairs(schedule.Schedule or {}) do
        for block, value in pairs(blocks) do




            local cellValue, autoAssign, resolveSubCell
            if type(value) == 'string' then
                cellValue, autoAssign = value, true
            elseif type(value) == 'table' and type(value.cell) == 'string'
                and value.segments == nil and value.seat == nil and value.routine == nil then
                cellValue, autoAssign = value.cell, value.autoAssign ~= false
                resolveSubCell = value.resolveSubCell
            end
            if cellValue then
                local first, last = block:match('^([%d:]+)%-([%d:]+)$')
                local start, finish = first and Compiler.minute(first), last and Compiler.minute(last)
                if start and finish then
                    local action, sleepAt = { free = true }, nil
                    local homeCell = entry.homeCell or (entry.meta and entry.meta.homeOrShelter)
                    if autoAssign then

                        if homeCell and string.lower(homeCell) == string.lower(cellValue)
                            and (start == 0 or start >= 22 * 60)
                            and not require('scripts.ProceduralChatter.Profiles.ProfileResolver').isTavernCell(cellValue) then

                            local night = (SleepConfig.BED_HOUR * 60) % 1440
                            local length = (finish - start) % 1440
                            if length == 0 then length = 1440 end
                            local untilNight = (night - start) % 1440
                            if untilNight > 0 and untilNight < length then
                                sleepAt = night
                            else
                                action = { sleep = 'auto' }
                            end
                        end
                    end
                    local segments = {{ at = clock(start), ['do'] = action }}
                    if sleepAt then segments[2] = { at = clock(sleepAt), ['do'] = { sleep = 'auto' } } end
                    if autoAssign and (day == 'Sunday' or day == 'Saturday') then
                        for _, service in ipairs(index[string.lower(cellValue) .. '|' .. day] or {}) do
                            local from, to = math.max(start, service.start), math.min(finish, service.finish)
                            if from < to then
                                if from == start then segments = {} end
                                segments[#segments + 1] = { at = clock(from),
                                    ['do'] = { perform = service.ref, role = service.role } }
                                if to < finish then segments[#segments + 1] = { at = clock(to), ['do'] = { free = true } } end
                                break
                            end
                        end
                    end
                    blocks[block] = { cell = cellValue, resolveSubCell = resolveSubCell or 'background', segments = segments,
                        tag = type(value) == 'table' and value.tag or nil }
                end
            end
        end
    end

    local base = entry.baseExterior
    if base and base ~= '' and not base:find('^Exterior:') then
        for _, day in ipairs(DAY_NAMES) do
            schedule.Schedule[day] = schedule.Schedule[day] or {}
            schedule.Schedule[day]['0-24'] = { cell = base, isDefault = true }
        end
    end
    schedule.trackVersion = 2
    return schedule
end

local DAY_ORDER = {}
for i, name in ipairs(DAY_NAMES) do DAY_ORDER[name] = i end


local function visitKind(entry, block, value, nightBlocks)
    local cell = string.lower(value.cell)
    local meta = entry.meta or {}
    if entry.homeCell and string.lower(entry.homeCell) == cell then return nil end
    if value.tag == 'temple_service' then return 'service' end
    if meta.eveningTavern and string.lower(meta.eveningTavern) == cell
        and (block == Generator.eveningBlockFor(entry.recordId or '')
            or block == Generator.stayOnBlockFor(entry.recordId or '')) then
        return 'evening'
    end
    if not entry.homeCell and meta.homeOrShelter and string.lower(meta.homeOrShelter) == cell
        and nightBlocks[block] then
        return 'shelter'
    end
    if value.tag == 'shopping' then return 'shop' end
    return nil
end

local WEEK = 7 * 1440


local function blockSpan(day, block)
    local first, last = block:match('^([%d:]+)%-([%d:]+)$')
    local from, to = first and Compiler.minute(first), last and Compiler.minute(last)
    local dayIndex = DAY_ORDER[day]
    if not (from and to and dayIndex) then return nil end
    local base = (dayIndex - 1) * 1440
    if to <= from then to = to + 1440 end
    return base + from, base + to
end


local function addSpan(list, entries, absFrom, absTo)
    local at = absFrom
    while at < absTo do
        local dayStart = math.floor(at / 1440) * 1440
        local stop = math.min(absTo, dayStart + 1440)
        local day = DAY_NAMES[(math.floor(at / 1440) % 7) + 1]
        for _, authored in ipairs(entries) do
            local stamped = {}
            for k, v in pairs(authored) do stamped[k] = v end
            stamped.when = { days = { day }, hours = { clock(at - dayStart) .. '-' .. clock(stop - dayStart) } }
            list[#list + 1] = stamped
        end
        at = stop
    end
end



local function bufferedEnd(spans, cell, absFrom, absTo)
    local limit = absTo + (tonumber(GenerationConfig.VISIT_SYSTEMS_BUFFER_MINUTES) or 0)
    for _, other in ipairs(spans) do
        if other.cell == cell then
            for _, shift in ipairs({ 0, WEEK }) do
                local start = other.from + shift
                if start > absFrom and start < limit then
                    limit = math.max(absTo, start)
                end
            end
        end
    end
    return limit
end

local function addVisit(cellEntries, cell, entries, spans, absFrom, absTo)
    local list = cellEntries[cell] or {}
    cellEntries[cell] = list
    local timed, switches = {}, {}
    for _, authored in ipairs(entries) do
        local rest, hasRest = {}, false
        for k, v in pairs(authored) do
            if k ~= 'systems' then rest[k] = v; hasRest = true end
        end
        if hasRest then timed[#timed + 1] = rest end
        if authored.systems then switches[#switches + 1] = { systems = authored.systems } end
    end
    addSpan(list, timed, absFrom, absTo)
    addSpan(list, switches, absFrom, bufferedEnd(spans, cell, absFrom, absTo))
end






function Tracks.profile(entry, venues)
    local schedule = Tracks.decorate(entry, venues)
    if not schedule then return nil end
    local nightBlocks = {}
    for _, block in ipairs(GenerationConfig.NIGHT_BLOCKS) do nightBlocks[block] = true end
    local spans = {}
    for day, blocks in pairs(schedule.Schedule or {}) do
        for block, value in pairs(blocks) do
            local cell = type(value) == 'table' and value.cell or value
            local from = type(cell) == 'string' and blockSpan(day, block)
            if from then spans[#spans + 1] = { cell = string.lower(cell), from = from } end
        end
    end
    local cellEntries, any = {}, false
    for day, blocks in pairs(schedule.Schedule or {}) do
        for block, value in pairs(blocks) do
            local kind = type(value) == 'table' and type(value.cell) == 'string'
                and visitKind(entry, block, value, nightBlocks)
            local cell = kind and string.lower(value.cell)
            local entries = kind and require('scripts.ProceduralChatter.Profiles.ProfileResolver').visitorEntries(cell, kind)
            local absFrom, absTo = blockSpan(day, block)
            if entries and absFrom then
                any = true
                addVisit(cellEntries, cell, entries, spans, absFrom, absTo)
            end
        end
    end
    return any and { cellEntries = cellEntries } or nil
end

return Tracks
