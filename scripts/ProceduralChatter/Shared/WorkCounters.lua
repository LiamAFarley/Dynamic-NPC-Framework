








local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")

local WorkCounters = { on = false }


local BOUNDARY_SECONDS = 5
local KEEP_DECISIONS = 60
local KEEP_BOUNDARIES = 30
local KEEP_MINUTES = 60

local LOG_FIELDS = {
    "profile.resolve", "pool.merge", "pool.materialize", "gate.entries", "entries.eligible", "entries.deduped",
    "ways.offered", "start.preflight", "start.commit", "cast.pool", "cast.candidates", "actors.scan",
    "roster.visit", "reach.seats", "work.find", "lean.spotsFor", "lookup.id", "walk.calls",
}

local totals, decision, suspended, boundary, minute
local decisions, boundaries, minutes, rooms
local seq

local function newScope()
    return { n = {}, u = {}, walks = {}, decisions = 0, maxN = {}, maxU = {} }
end

local function clear()
    totals = newScope()
    decision, suspended, boundary, minute = nil, nil, nil, nil
    decisions, boundaries, minutes, rooms = {}, {}, {}, {}
    seq = { decision = 0, boundary = 0 }
end
clear()

local function now()
    return require("openmw.core").getSimulationTime()
end

local function cellName(cell)
    return CellIdentity.key(cell) or "?"
end

local function bump(scope, name, units)
    scope.n[name] = (scope.n[name] or 0) + 1
    scope.u[name] = (scope.u[name] or 0) + units
end

local function bumpWalk(scope, key, objects, calls)
    local w = scope.walks[key]
    if not w then
        w = { calls = 0, objects = 0 }
        scope.walks[key] = w
    end
    w.calls = w.calls + (calls or 1)
    w.objects = w.objects + objects
end

local function push(ring, item, keep)
    ring[#ring + 1] = item
    if #ring > keep then table.remove(ring, 1) end
end

local function room(name)
    local r = rooms[name]
    if not r then
        r = { decisions = newScope(), boundaries = 0, maxBoundaryN = {}, maxBoundaryU = {} }
        rooms[name] = r
    end
    return r
end

local function summary(scope)
    local parts = {}
    for _, name in ipairs(LOG_FIELDS) do
        local n = scope.n[name]
        if n then parts[#parts + 1] = string.format("%s=%d/%d", name, n, scope.u[name]) end
    end
    return table.concat(parts, " ")
end

local function log(fmt, ...)
    require("scripts.ProceduralChatter.Shared.PCLog").info(fmt, ...)
end

local function closeBoundary()
    local b = boundary
    boundary = nil
    b.open, b.closedAt = false, now()
    local r = room(b.cell or "?")
    r.boundaries = r.boundaries + 1
    for name, n in pairs(b.n) do
        if n > (r.maxBoundaryN[name] or 0) then r.maxBoundaryN[name] = n end
        if b.u[name] > (r.maxBoundaryU[name] or 0) then r.maxBoundaryU[name] = b.u[name] end
    end
    log("[WorkCounters] boundary id=%d reasons=%s cell=%s actors=%s decisions=%d %s", b.id,
        table.concat(b.reasons, ","), tostring(b.cell), tostring(b.actors), b.decisions, summary(b))
end

local function closeMinute()
    local m = minute
    minute = nil
    log("[WorkCounters] minute index=%d decisions=%d %s", m.minute, m.decisions, summary(m))
end


local function scopeAt(t)
    if boundary and t >= boundary.closesAt then closeBoundary() end
    if boundary then return boundary end
    local index = math.floor(t / 60)
    if minute and minute.minute ~= index then closeMinute() end
    if not minute then
        minute = newScope()
        minute.minute, minute.startedAt = index, t
        push(minutes, minute, KEEP_MINUTES)
    end
    return minute
end

local function current()
    return decision or scopeAt(now())
end


function WorkCounters.add(name, units)
    units = units or 1
    bump(totals, name, units)
    bump(current(), name, units)
end


function WorkCounters.walk(caller, cell, typeName, objects)
    local key = tostring(caller) .. "|" .. (typeName or "all") .. "|" .. cellName(cell)
    local scope = current()
    bumpWalk(totals, key, objects)
    bumpWalk(scope, key, objects)
    bump(totals, "walk.calls", objects)
    bump(scope, "walk.calls", objects)
    local byType = "walk." .. (typeName or "all")
    bump(totals, byType, objects)
    bump(scope, byType, objects)
end


function WorkCounters.scan(caller, actors)
    WorkCounters.add("actors.scan", actors)
    WorkCounters.add("actors.scan:" .. tostring(caller), actors)
end

local function fold(scope, rec)
    scope.decisions = scope.decisions + 1
    for name, n in pairs(rec.n) do
        local u = rec.u[name]
        scope.n[name] = (scope.n[name] or 0) + n
        scope.u[name] = (scope.u[name] or 0) + u
        if n > (scope.maxN[name] or 0) then scope.maxN[name] = n end
        if u > (scope.maxU[name] or 0) then scope.maxU[name] = u end
    end
    for key, w in pairs(rec.walks) do bumpWalk(scope, key, w.objects, w.calls) end
end

local function finishDecision(rec, outcome)
    if decision == rec then decision = nil end
    if suspended == rec then suspended = nil end
    rec.outcome = outcome
    rec.endedAt = now()
    push(decisions, rec, KEEP_DECISIONS)
    fold(scopeAt(rec.endedAt), rec)
    fold(room(rec.cell).decisions, rec)
    log("[WorkCounters] decision id=%d npc=%s cell=%s boundary=%s outcome=%s %s", rec.id, tostring(rec.npc),
        rec.cell, tostring(rec.boundary), tostring(outcome), summary(rec))
end


function WorkCounters.beginDecision(npc, whole)
    if suspended then finishDecision(suspended, "abandoned") end
    local t = now()
    scopeAt(t)
    seq.decision = seq.decision + 1
    local rec = newScope()
    rec.id, rec.npc, rec.cell, rec.whole, rec.at = seq.decision, npc.recordId, cellName(npc.cell), whole == true, t
    rec.boundary = boundary and boundary.id or nil
    decision = rec
    return rec
end


function WorkCounters.suspend(rec)
    if decision == rec then decision = nil end
    suspended = rec
end

function WorkCounters.resume(rec)
    suspended = nil
    decision = rec
end

function WorkCounters.endDecision(rec, outcome)
    finishDecision(rec, outcome)
end



function WorkCounters.boundary(reason)
    local t = now()
    scopeAt(t)
    if boundary then
        boundary.reasons[#boundary.reasons + 1] = reason
        return
    end
    if minute then closeMinute() end
    seq.boundary = seq.boundary + 1
    boundary = newScope()
    boundary.id, boundary.reasons, boundary.openedAt, boundary.closesAt = seq.boundary, { reason }, t,
        t + BOUNDARY_SECONDS
    boundary.open = true
    push(boundaries, boundary, KEEP_BOUNDARIES)
end


function WorkCounters.boundaryScope(reason, cellKey, actors)
    if not (boundary and now() < boundary.closesAt) then WorkCounters.boundary("rebuild:" .. tostring(reason)) end
    boundary.cell, boundary.actors = cellKey, actors
end

local function counts(scope)
    local out = {}
    for name, n in pairs(scope.n) do out[name] = { n = n, u = scope.u[name] } end
    return out
end

local function maxima(scope)
    local out = {}
    for name, n in pairs(scope.maxN) do out[name] = { n = n, u = scope.maxU[name] } end
    return out
end

local function walkRows(scope)
    local out = {}
    for key, w in pairs(scope.walks) do
        local caller, typeName, cell = key:match("^(.-)|(.-)|(.*)$")
        out[#out + 1] = { caller = caller, type = typeName, cell = cell, calls = w.calls, objects = w.objects }
    end
    table.sort(out, function(a, b)
        if a.calls ~= b.calls then return a.calls > b.calls end
        if a.caller ~= b.caller then return a.caller < b.caller end
        if a.type ~= b.type then return a.type < b.type end
        return a.cell < b.cell
    end)
    return out
end

local function scopeView(scope)
    return { decisions = scope.decisions, counts = counts(scope), maxDecision = maxima(scope),
        walks = walkRows(scope) }
end


function WorkCounters.snapshot(opts)
    opts = opts or {}
    local t = now()
    if boundary and t >= boundary.closesAt then closeBoundary() end
    local out = { enabled = WorkCounters.on, now = t, boundarySeconds = BOUNDARY_SECONDS,
        totals = { counts = counts(totals), walks = walkRows(totals) }, rooms = {}, boundaries = {}, minutes = {} }
    for name, r in pairs(rooms) do
        local maxBoundary = {}
        for field, n in pairs(r.maxBoundaryN) do maxBoundary[field] = { n = n, u = r.maxBoundaryU[field] } end
        local view = scopeView(r.decisions)
        out.rooms[name] = { decisions = view.decisions, counts = view.counts, maxDecision = view.maxDecision,
            boundaries = r.boundaries, maxBoundary = maxBoundary }
    end
    for _, b in ipairs(boundaries) do
        local view = scopeView(b)
        view.id, view.reasons, view.cell, view.actors = b.id, b.reasons, b.cell, b.actors
        view.openedAt, view.closedAt, view.open = b.openedAt, b.closedAt, b.open
        out.boundaries[#out.boundaries + 1] = view
    end
    for _, m in ipairs(minutes) do
        local view = scopeView(m)
        view.minute, view.startedAt = m.minute, m.startedAt
        out.minutes[#out.minutes + 1] = view
    end
    if opts.decisions then
        out.decisions = {}
        for _, rec in ipairs(decisions) do
            out.decisions[#out.decisions + 1] = { id = rec.id, npc = rec.npc, cell = rec.cell,
                boundary = rec.boundary, whole = rec.whole, at = rec.at, endedAt = rec.endedAt,
                outcome = rec.outcome, counts = counts(rec), walks = walkRows(rec) }
        end
    end
    return out
end


function WorkCounters.resetRuntimeState()
    clear()
end

return WorkCounters
