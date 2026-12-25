

local core = require('openmw.core')
local world = require('openmw.world')
local Schedules = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local Time = require('scripts.ProceduralChatter.Shared.TimeService')
local Profiles = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Server = {}
local index, cities, counts, buildMs
local dayNames = { 'Sundas', 'Morndas', 'Tirdas', 'Middas', 'Turdas', 'Fredas', 'Loredas' }

function Server.invalidateRoster() index = nil end

local function ensureIndex()
    if index then return end
    local started = core.getRealTime()
    index, cities, counts = {}, {}, { baked = 0, profile = 0, generated = 0, total = 0 }
    local citySet = {}
    Schedules.forEachEffectiveEntry(function(id, meta)
        meta.recordId = id
        meta.city = meta.city or (meta.displayDefaultCell or meta.homeCell or ''):match('^([^,]+),') or ''
        index[id] = meta
        counts[meta.source] = counts[meta.source] + 1
        counts.total = counts.total + 1
        if meta.city ~= '' then citySet[meta.city] = true end
    end)
    for city in pairs(citySet) do cities[#cities + 1] = city end
    table.sort(cities)
    buildMs = (core.getRealTime() - started) * 1000
end

local function activeActors()
    local result = {}
    for _, actor in ipairs(world.activeActors) do
        local key = string.lower(actor.recordId)
        if not result[key] then result[key] = actor end
    end
    return result
end

local function locationLabel(cellName, city)
    local x, y = tostring(cellName or ''):match('^Exterior:%s*(-?%d+)%s*,%s*(-?%d+)$')
    if not x then return cellName end
    local cell = world.getExteriorCell(tonumber(x), tonumber(y))
    local name = cell.name
    if not name or name == '' then name = city and city ~= '' and city or 'Exterior' end
    return string.format('%s (%d, %d)', name, tonumber(x), tonumber(y))
end



local function nativeCells(actors)
    local cells = {}
    local function collect(id, recordId)
        local origin = NPCState.loadStoredNativeOriginData(id)
        local cell = origin and origin.cellName
        if not cell or cell == '' then return end
        local previous = cells[recordId]
        if previous == nil then cells[recordId] = cell
        elseif previous ~= cell then cells[recordId] = false end
    end
    for id, row in pairs(Registry.rows()) do collect(id, row.recordId) end
    for recordId, actor in pairs(actors) do collect(actor.id, recordId) end
    return cells
end

local function fallbackRecord(id, origins)
    local meta = index[id]
    local cell
    if meta.source == 'profile' then



        cell = meta.displayDefaultCell or meta.baseExterior or origins[id] or meta.homeCell
    else
        cell = meta.baseExterior or meta.nativeCell or origins[id] or meta.homeCell or meta.displayDefaultCell
    end
    return { cellName = cell, label = locationLabel(cell, meta.city)
        or (meta.city ~= '' and meta.city or 'Default location unknown'),
        destType = cell and (cell:match('^Exterior:') and 'exterior' or 'interior') or 'native',
        isGap = true, isFallback = true }
end

local function blockRecord(id, interval, origins)
    if not interval then return fallbackRecord(id, origins) end
    local label, destType = interval.cellName, interval.cellType
    if interval.exteriorAnchorId then
        local anchor = Profiles.getExteriorAnchor({ actorRecordId = id }, interval.exteriorAnchorId)
        label = anchor and anchor.cell or interval.exteriorAnchorId
        destType = 'anchor'


    elseif (interval.cellName or ''):find('Market:Exterior', 1, true) then
        label = index[id].baseExterior or label
        destType = 'market'
    end
    label = locationLabel(label, index[id].city)
    if interval.tag then label = label .. " (" .. interval.tag .. ")" end
    return { startHour = interval.startHour, endHour = interval.endHour,
        label = label, cellName = interval.cellName, destType = destType,
        tag = interval.tag, routine = interval.routine, allowInstant = interval.allowInstant,
        graceDuration = interval.graceDuration, isDefault = interval.isDefault == true }
end

local function at(compiled, day, hour)
    local d = compiled and compiled.days[day % 7]
    return d and d.quarterHours[math.floor(hour * 4) % 96] or nil
end

local function nextBlock(id, compiled, day, hour, origins)
    local current = at(compiled, day, hour)
    local quarter = math.floor(hour * 4)
    for offset = 1, 672 do
        local q = quarter + offset
        local d, h = (day + math.floor(q / 96)) % 7, (q % 96) / 4
        local candidate = at(compiled, d, h)
        if candidate ~= current then
            return { dayIndex = d, dayName = dayNames[d + 1], hour = h },
                blockRecord(id, candidate, origins).label
        end
    end
end

local function liveFor(actors, id)
    local actor = actors[id]
    return { loaded = actor ~= nil, state = actor and NPCState.get(actor.id) or nil }
end



local function dayBlocks(id, compiled, day, origins)
    local rows, previous, row = {}, nil, nil
    for q = 0, 95 do
        local interval = at(compiled, day, q / 4)
        if q == 0 or interval ~= previous then
            row = blockRecord(id, interval, origins)
            row.blockStartHour, row.blockEndHour = row.startHour, row.endHour
            row.startHour, row.endHour = q / 4, (q + 1) / 4
            rows[#rows + 1] = row
        else
            row.endHour = (q + 1) / 4
        end
        previous = interval
    end
    return rows
end

function Server.query(kind, args)
    args = args or {}
    if type(args) ~= 'table' then return nil, 'Invalid query arguments' end
    if kind ~= 'meta' and kind ~= 'roster' and kind ~= 'npcWeek' then
        return nil, 'Unknown schedule query'
    end

    if kind == 'meta' then Server.invalidateRoster() end
    ensureIndex()
    local day, hour = Time.getDayIndex(), Time.getHour()
    if args.dayIndex ~= nil then
        if type(args.dayIndex) ~= 'number' or args.dayIndex % 1 ~= 0 or args.dayIndex < 0 or args.dayIndex > 6 then
            return nil, 'Day must be between 0 and 6'
        end
        day = args.dayIndex
    end
    if args.hour ~= nil then
        if type(args.hour) ~= 'number' or not (args.hour >= 0 and args.hour < 24) then
            return nil, 'Hour must be between 0 and 24'
        end
        hour = args.hour
    end
    if kind == 'meta' then
        return { version = 1, dayIndex = day, hour = hour, dayName = dayNames[day + 1],
            dayNames = dayNames, cities = cities, counts = counts, buildMs = buildMs }
    end
    local actors = activeActors()
    local origins = nativeCells(actors)
    if kind == 'npcWeek' then
        local id = tostring(args.recordId or ''):lower()
        local meta = index[id]
        if not meta then return nil, 'No schedule found for this NPC' end
        local compiled = Schedules.getCompiledEntry(id)
        local days = {}
        for d = 0, 6 do days[d + 1] = { dayIndex = d, dayName = dayNames[d + 1], blocks = dayBlocks(id, compiled, d, origins) } end
        local placed, matches = {}, 0
        for _, row in pairs(Registry.rows()) do
            if row.recordId == id then
                matches = matches + 1
                local cell = row.lastPlacement and row.lastPlacement.cellKey
                if cell then placed[cell] = true end
            end
        end
        local cells = {}
        for cell in pairs(placed) do cells[#cells + 1] = cell end
        table.sort(cells)
        return { recordId = id, name = meta.name, city = meta.city, source = meta.source,
            homeCell = meta.homeCell or origins[id] or meta.displayDefaultCell, baseExterior = locationLabel(meta.baseExterior, meta.city),
            now = blockRecord(id, at(compiled, day, hour), origins), days = days,
            dayIndex = day, hour = hour,
            live = args.includeLive ~= false and liveFor(actors, id) or nil,
            lastPlaced = #cells > 0 and { cell = table.concat(cells, '; '), ambiguous = matches > 1 } or nil }
    end
    local search, matches = tostring(args.search or ''):lower(), {}
    for id, meta in pairs(index) do
        if (not args.city or args.city == '' or args.city == meta.city)
            and (not args.source or args.source == '' or args.source == meta.source
                or (args.source == 'authored' and meta.source ~= 'generated'))
            and (search == '' or (meta.name .. '\n' .. id .. '\n' .. meta.city):lower():find(search, 1, true)) then
            matches[#matches + 1] = meta
        end
    end
    table.sort(matches, function(a, b)
        local an, bn = a.name:lower(), b.name:lower()
        return an == bn and a.recordId < b.recordId or an < bn
    end)
    local total, rows = #matches, {}
    local limit = math.max(1, math.min(5000, math.floor(tonumber(args.limit) or 200)))


    for n = 1, math.min(total, limit) do
        local meta = matches[n]
        local id = meta.recordId
        local compiled = Schedules.getCompiledEntry(id)
        local now = blockRecord(id, at(compiled, day, hour), origins)
        local nextAt, nextLabel = nextBlock(id, compiled, day, hour, origins)
        local live = liveFor(actors, id)
        rows[#rows + 1] = { recordId = id, name = meta.name, city = meta.city, source = meta.source,
            nowBlock = now, nowLabel = now and now.label or 'No scheduled destination',
            destType = now and now.destType, nextAt = nextAt, nextLabel = nextLabel,
            loaded = live.loaded, state = live.state }
    end
    return { rows = rows, total = total, truncated = total > limit, dayIndex = day, hour = hour }
end

return Server
