

local Registry = require('scripts.ProceduralChatter.Schedule.Track.PerformRegistry')
local Compiler = {}




Compiler.DEFAULT_WARMUP_MINUTES = 60
local function finite(n) return type(n) == 'number' and n == n and math.abs(n) < math.huge end
local function validateModifiers(raw)
    if raw.where ~= nil then
        if type(raw.where) ~= 'table' then return 'invalid_where' end
        local p = raw.where.position
        if p and (type(p) ~= 'table' or not finite(p.x) or not finite(p.y) or not finite(p.z)) then return 'invalid_position' end
        if raw.where.yaw ~= nil and not finite(raw.where.yaw) then return 'invalid_yaw' end
        if raw.where.native ~= nil and (raw.where.native ~= true or p) then return 'invalid_native' end
        if raw.where.static ~= nil and (raw.where.static ~= true or not (p or raw.where.native)) then return 'invalid_static' end
    end
    if raw.posture ~= nil then
        local p = raw.posture
        if type(p) ~= 'table' or (p.seatPool == nil and p.bedPool == nil)
            or (p.seatPool ~= nil and type(p.seatPool) ~= 'string')
            or (p.bedPool ~= nil and type(p.bedPool) ~= 'string') then
            return 'invalid_posture'
        end
    end
    if raw.seat ~= nil then
        local seat = raw.seat
        local p, exit = seat and seat.position, seat and seat.exitPosition
        if type(seat) ~= 'table' or type(p) ~= 'table' or type(exit) ~= 'table'
            or not finite(p.x) or not finite(p.y) or not finite(p.z)
            or not finite(exit.x) or not finite(exit.y) or not finite(exit.z)
            or not finite(seat.yaw) or (seat.exitYaw ~= nil and not finite(seat.exitYaw))
            or (seat.animation ~= nil and type(seat.animation) ~= 'string') then
            return 'invalid_seat'
        end
    end
    local w = raw.warmup
    if w ~= nil then
        if type(w) ~= 'table' then return 'invalid_warmup' end
        for k, v in pairs(w) do
            if (k ~= 'minutes' and k ~= 'percent' and k ~= 'min' and k ~= 'max') or not finite(v) or v < 0 then
                return 'invalid_warmup'
            end
        end
        if w.minutes and w.percent then return 'ambiguous_warmup' end
        if w.min and w.max and w.min > w.max then return 'invalid_warmup_bounds' end
    end
    local l = raw.layers
    if l ~= nil then
        if type(l) ~= 'table' then return 'invalid_layers' end
        if l.startAfter ~= nil and l.startAfter ~= 'seated' and l.startAfter ~= 'standing' then return 'invalid_startAfter' end
        if l['while'] ~= nil and l['while'] ~= 'seated' and l['while'] ~= 'standing' and l['while'] ~= 'moving' then return 'invalid_while' end
    end
end
Compiler.validateModifiers = validateModifiers

function Compiler.minute(value)
    local h, m = tostring(value):match('^(%d+):(%d%d)$')
    if not h then h, m = tostring(value):match('^(%d+)$'), '0' end
    h, m = tonumber(h), tonumber(m)
    if not h or not m or h > 24 or m >= 60 or m % 15 ~= 0
        or (h == 24 and m ~= 0) then return nil end
    return h * 60 + m
end


function Compiler.compile(segments, startHour, endHour, mode, graceHours)
    local start = startHour * 60
    local duration = (endHour * 60 - start) % 1440
    if duration == 0 then duration = 1440 end
    if mode ~= nil and mode ~= 'background' and mode ~= 'on_entry' then
        return nil, 'invalid_resolveSubCell'
    end
    if segments == nil then
        return { implicit = true, resolveSubCell = mode or 'background', duration = duration,
            startMinute = start, segments = {{ offset = 0, finish = duration, kind = 'free' }} }
    end
    if type(segments) ~= 'table' or #segments == 0 then return nil, 'empty_segments' end
    local rows = {}
    for i, raw in ipairs(segments) do
        if type(raw) ~= 'table' or type(raw['do']) ~= 'table' then return nil, 'invalid_segment' end
        local invalid = validateModifiers(raw)
        if invalid then return nil, invalid end
        local minute = Compiler.minute(raw.at)
        if not minute then return nil, 'invalid_at' end
        local offset = (minute - start) % 1440
        if offset >= duration or (i > 1 and offset <= rows[#rows].offset) then
            return nil, 'segment_order_or_bounds'
        end
        local action, kind, count = raw['do'], nil, 0
        for key in pairs(action) do
            if key == 'perform' or key == 'free' or key == 'sleep' then kind, count = key, count + 1
            elseif key ~= 'role' and key ~= 'slot' and key ~= 'pool' then return nil, 'unknown_directive:' .. key end
        end
        for _, key in ipairs({'role', 'slot', 'pool'}) do
            if action[key] ~= nil and (type(action[key]) ~= 'string' or action[key] == '') then return nil, 'invalid_' .. key end
        end
        if count ~= 1 then return nil, 'expected_one_primitive' end
        local auto = kind == 'sleep' and action.sleep == 'auto'
        if kind ~= 'perform' and action[kind] ~= true and not auto then return nil, 'invalid_primitive' end
        local entry, reason
        if kind == 'perform' then
            if type(action.perform) ~= 'string' then return nil, 'invalid_ref' end
            entry, reason = Registry.resolve(action.perform)
            if not entry then return nil, reason .. ':' .. action.perform end
            local role = action.role
            if role and entry.roles and not entry.roles[role] then
                local audience = entry.audience
                local found = false
                for _, r in ipairs(audience and audience.roles or {}) do if r == role then found = true end end
                if not found then return nil, 'unknown_role:' .. role end
            end
        end
        local inheritedError = entry and validateModifiers({ warmup = entry.warmup, layers = entry.layers })
        if inheritedError then return nil, inheritedError end
        rows[#rows + 1] = { offset = offset, kind = kind, ref = action.perform, auto = auto or nil,
            role = action.role, slot = action.slot, pool = action.pool,
            performRevision = entry and entry.revision,
            where = raw.where, posture = raw.posture, seat = raw.seat,
            layers = raw.layers or (entry and entry.layers),
            teardown = raw.teardown or (entry and entry.teardown),
            warmup = raw.warmup or (entry and entry.warmup)
                or { minutes = kind == 'sleep' and graceHours and graceHours * 60 or Compiler.DEFAULT_WARMUP_MINUTES } }
    end
    if rows[1].offset > 0 then
        table.insert(rows, 1, { offset = 0, kind = 'free', warmup = { minutes = Compiler.DEFAULT_WARMUP_MINUTES } })
    end
    for i, row in ipairs(rows) do
        row.teardown = row.teardown or (rows[i + 1] and rows[i + 1].kind == 'free' and 'delayed' or 'quick')
        if row.teardown ~= 'quick' and row.teardown ~= 'delayed' then return nil, 'invalid_teardown' end
    end


    local autoRows
    for i = #rows, 1, -1 do
        local row = rows[i]
        if row.auto then
            local finish = rows[i + 1] and rows[i + 1].offset or duration
            local free = { minutes = Compiler.DEFAULT_WARMUP_MINUTES }
            table.insert(rows, i + 1, { offset = finish, kind = 'free', teardown = 'delayed', warmup = free })
            table.insert(rows, i, { offset = row.offset, kind = 'free', teardown = 'quick', warmup = free })
            autoRows = autoRows or {}
            for k, index in ipairs(autoRows) do autoRows[k] = index + 2 end
            autoRows[#autoRows + 1] = i + 1
        end
    end
    for i, row in ipairs(rows) do
        row.finish = rows[i + 1] and rows[i + 1].offset or duration
        row.warmupMinutes = Registry.warmupFor(row, row.finish - row.offset)
    end
    return { resolveSubCell = mode or 'background', startMinute = start,
        duration = duration, segments = rows, autoSleep = autoRows }
end




function Compiler.withSleepWindow(track, nightStart, spanMinutes, bedOffset, sleepMinutes)
    local copy = {}
    for key, value in pairs(track) do copy[key] = value end
    copy.segments = {}
    for i, row in ipairs(track.segments) do
        local out = {}
        for key, value in pairs(row) do out[key] = value end
        copy.segments[i] = out
    end
    for _, index in ipairs(track.autoSleep) do
        local before, sleep, after = copy.segments[index - 1], copy.segments[index], copy.segments[index + 1]
        local from, to = before.offset, after.offset
        local sinceNight = (track.startMinute + from - nightStart) % 1440
        local night = sinceNight < spanMinutes and from - sinceNight or from + (1440 - sinceNight)
        local bed = math.min(to, math.max(from, night + bedOffset))
        local wake = math.min(to, math.max(bed, night + bedOffset + sleepMinutes))
        before.finish, sleep.offset, sleep.finish, after.offset = bed, bed, wake, wake
        for _, row in ipairs({ before, sleep, after }) do
            row.warmupMinutes = Registry.warmupFor(row, row.finish - row.offset)
        end
    end
    return copy
end

function Compiler.current(track, hour)
    if not track then return nil end
    local offset = (hour * 60 - track.startMinute) % 1440
    for i, segment in ipairs(track.segments) do
        if offset >= segment.offset and offset < segment.finish then
            return segment, i, offset - segment.offset
        end
    end
end

return Compiler
