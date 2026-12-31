

local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local Weekly = require('scripts.ProceduralChatter.Schedule.Journeys.WeeklyJourneys')
local PartyRules = {}


PartyRules.GAP = 600
PartyRules.CLOSED = 300

PartyRules.START_RANGE = 5000
local SPOT_RANGE = 2048

local function name(value, label)
    assert(type(value) == 'string' and value ~= '', label .. ' required')
end

local function spot(value, label)
    assert(type(value) == 'table' and type(value.cell) == 'string'
        and value.cell:match('^Exterior: %-?%d+, %-?%d+$'), label .. ' needs an exterior cell')
    local p = value.position
    assert(type(p) == 'table' and Rules.finite(p[1]) and Rules.finite(p[2]) and Rules.finite(p[3]), label .. ' needs a position')
    assert(value.cell == string.format('Exterior: %d, %d', math.floor(p[1] / 8192), math.floor(p[2] / 8192)),
        label .. ' lies outside its cell')
    assert(value.yaw == nil or Rules.finite(value.yaw), label .. ' has an invalid yaw')
end


local function standsAt(profile)
    local out
    for stop, anchor in pairs(profile.exteriorAnchors or {}) do
        out = out or {}
        out[stop] = { cell = anchor.cell, position = anchor.position, yaw = anchor.yaw }
    end
    return out
end





function PartyRules.source(party, profiles, cast)
    assert(party.schemaVersion == 1, 'unsupported party version')
    assert(type(party.id) == 'string' and party.id:match('^[%w_-]+$'), 'invalid party id')
    name(party.revision, 'party revision')
    assert(type(party.members) == 'table' and #party.members > 0, 'a party needs people')
    local minimum = party.minimumMembers or #party.members
    assert(Rules.finite(minimum) and minimum >= 1 and minimum <= #party.members, 'invalid minimumMembers')
    local wait = party.waitMinutes or 30
    assert(Rules.finite(wait) and wait >= 0 and wait <= 24 * 60, 'invalid waitMinutes')
    assert(type(party.departures) == 'table' and #party.departures > 0, 'a party needs departures')

    local quests, weekly, variants, ids = {}, {}, {}, {}
    for _, departure in ipairs(party.departures) do
        local def = {}
        for k, v in pairs(departure) do def[k] = v end
        def.revision = party.revision
        assert(not ids[def.id], 'duplicate departure id')
        ids[def.id or ''] = true
        assert(def.attachment == nil and (def.departure or {}).exitRoutes == nil, 'a party sets out from the road itself')
        name(def.variant, 'departure variant')
        variants[def.variant] = true
        if def.day then
            name(def.fromVariant, 'departure fromVariant')
            variants[def.fromVariant] = true
            weekly[#weekly + 1] = def
        else
            def.departure = def.departure or {}
            assert(def.departure.stayPolicy == nil or def.departure.stayPolicy == 'schedule', 'a party keeps its schedules until it leaves')
            def.departure.stayPolicy = 'schedule'
            quests[#quests + 1] = def
        end
    end
    if weekly[1] or party.animals then
        name(party.initialVariant, 'initialVariant')
        variants[party.initialVariant] = true
    end
    local plan
    if weekly[1] then
        plan = { initialVariant = party.initialVariant, departures = weekly }
    end

    assert((party.made ~= nil) == (cast ~= nil), 'a party of made people needs its cast')
    local members, seen = {}, {}
    local function add(place, fields)
        name(place, 'member record')
        place = place:lower()
        assert(not seen[place], 'duplicate member ' .. place)
        seen[place] = true
        fields.recordId = place
        if cast then
            fields.place, fields.recordId = place, cast.recordOf(place)
            for stop, value in pairs(fields.spots or {}) do fields.spots[stop] = cast.standOf(place, stop) or value end
        end
        if fields.recordId then members[#members + 1] = fields end
    end
    for _, recordId in ipairs(party.members) do
        local profile = assert(profiles[recordId:lower()], 'no profile for member ' .. recordId)
        add(recordId, { spots = standsAt(profile) })
        for _, def in ipairs(quests) do Rules.validateTransition(def, profile.scheduleVariants) end
        Weekly.validate({ scheduleVariants = profile.scheduleVariants, schedule = { journeys = plan }, journeyTransitions = quests })
    end
    for _, animal in ipairs(party.animals or {}) do
        assert(type(animal.spots) == 'table', 'an animal needs a spot at every stop')
        local spots = {}
        for variant in pairs(variants) do
            spot(animal.spots[variant], tostring(animal.record) .. ' at ' .. variant)
            spots[variant] = animal.spots[variant]
        end
        add(animal.record, { animal = true, spots = spots })
    end
    local leader = party.leader and party.leader:lower()
    assert(not leader or seen[leader], 'the leader is not a member')
    if leader and cast then leader = cast.recordOf(leader) end
    return { kind = 'party', members = members, quests = quests, weekly = plan, initialVariant = party.initialVariant,
        minimumMembers = minimum, waitMinutes = wait, leader = leader,
        leaderless = party.leader ~= nil and leader == nil or nil, made = cast ~= nil }
end


function PartyRules.roamingFault(def, npcs, creatures)
    if def.schemaVersion ~= 1 then return 'unsupported version' end
    if type(def.id) ~= 'string' or not def.id:match('^[%w_-]+$') then return 'invalid id' end
    if type(def.revision) ~= 'string' then return 'revision required' end
    if type(def.routes) ~= 'table' or not def.routes[1] then return 'routes required' end
    for _, route in ipairs(def.routes) do
        if type(route) ~= 'string' or not route:match('^[%w_-]+$') then return 'invalid route id' end
    end
    if type(def.records) ~= 'table' or not def.records[1] then return 'records required' end
    local count = def.count
    if type(count) ~= 'table' or not Rules.finite(count[1]) or not Rules.finite(count[2])
        or count[1] < 1 or count[2] < count[1] or count[1] % 1 ~= 0 or count[2] % 1 ~= 0 then return 'count needs [least, most]' end
    if def.chance ~= nil and not (Rules.finite(def.chance) and def.chance >= 0 and def.chance <= 1) then return 'invalid chance' end
    if def.opponent ~= nil and type(def.opponent) ~= 'string' then return 'invalid opponent' end
    for _, recordId in ipairs(def.records) do
        local record = npcs[recordId]
        if not record then return 'no such person: ' .. tostring(recordId) end

        if record.isEssential or (record.mwscript or '') ~= '' then return 'essential or scripted: ' .. recordId end
    end
    for _, recordId in ipairs(def.animals or {}) do
        local record = creatures[recordId]
        if not record then return 'no such animal: ' .. tostring(recordId) end
        if record.isEssential or (record.mwscript or '') ~= '' or not record.canWalk or record.canFly then
            return 'not a walking animal: ' .. recordId
        end
    end
    return nil
end



function PartyRules.unfit(route, ships)
    if route.mode ~= 'timed' then return 'route_not_timed' end
    for _, leg in ipairs(route.legs) do
        local sails = ships and leg.kind == 'service'
        if not (leg.kind == 'walk' or sails) or not leg.cellKey:match('^Exterior: ') then return 'route_not_a_road' end
    end
    if route.points[1].legIndex ~= 1 then return 'route_start_not_placeable' end
    return nil
end


function PartyRules.spotNear(value, position)
    local dx, dy = value.position[1] - position.x, value.position[2] - position.y
    return dx * dx + dy * dy <= SPOT_RANGE * SPOT_RANGE
end


local lengths = setmetatable({}, { __mode = 'k' })

local function lengthsOf(route)
    local out = lengths[route]
    if not out then
        out = { 0 }
        for i = 2, #route.legs do
            local a, b = route.legs[i - 1].position, route.legs[i].position
            out[i] = out[i - 1] + (route.legs[i].kind == 'service' and 0 or math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2))
        end
        lengths[route] = out
    end
    return out
end
PartyRules.lengthsOf = lengthsOf



function PartyRules.along(route, index, p)
    local total = lengthsOf(route)
    if index > #route.legs then return total[#total] end
    local b = route.legs[index].position
    if index == 1 then return -math.sqrt((b.x - p.x) ^ 2 + (b.y - p.y) ^ 2) end
    if route.legs[index].kind == 'service' then return total[index] end
    local a = route.legs[index - 1].position
    local dx, dy = b.x - a.x, b.y - a.y
    local squared = dx * dx + dy * dy
    local t = squared > 0 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / squared)) or 1
    return total[index - 1] + t * (total[index] - total[index - 1])
end



function PartyRules.pace(walkers, giveUp)
    local last
    for _, w in ipairs(walkers) do
        w.hold = false
        if not w.detached and (not last or w.along < last) then last = w.along end
    end
    if not last then return nil end
    for _, w in ipairs(walkers) do
        if w.detached and not giveUp and w.along >= last - PartyRules.CLOSED then
            w.detached = false
            last = math.min(last, w.along)
        end
    end
    local widest
    for _, w in ipairs(walkers) do
        local ahead = w.along - last
        if not w.detached and ahead > (w.holding and PartyRules.CLOSED or PartyRules.GAP) then
            w.hold = true
            widest = math.max(widest or 0, ahead)
        end
    end
    return widest
end


function PartyRules.detachLast(walkers)
    for _, w in ipairs(walkers) do w.holding = false end
    while PartyRules.pace(walkers, true) do
        local last
        for _, w in ipairs(walkers) do
            if not w.detached and (not last or w.along < last.along) then last = w end
        end
        last.detached = true
    end
end

return PartyRules
