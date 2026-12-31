

local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local Weekly = {}
local days = {Sunday=0, Monday=1, Tuesday=2, Wednesday=3, Thursday=4, Friday=5, Saturday=6}


function Weekly.validate(profile)
    local plan = profile.schedule and profile.schedule.journeys
    if not plan then return end
    assert(type(plan) == 'table' and type(plan.departures) == 'table' and #plan.departures > 0,
        'schedule.journeys requires departures')
    assert(type(plan.initialVariant)=='string' and type(profile.scheduleVariants) == 'table'
        and type(profile.scheduleVariants[plan.initialVariant])=='table',
        'schedule.journeys requires a valid initialVariant')
    local ids, slots = {}, {}
    for _, def in ipairs(plan.departures) do
        Rules.validateTransition(def, profile.scheduleVariants, true)
        assert(type(def.fromVariant)=='string' and type(profile.scheduleVariants[def.fromVariant])=='table',
            'weekly journey requires a valid fromVariant')
        assert(days[def.day] ~= nil, 'journey day must be an English weekday')
        assert(Rules.finite(def.hour) and def.hour >= 0 and def.hour < 24, 'invalid weekly journey hour')
        assert(not ids[def.id], 'duplicate weekly journey id')
        for _, questDef in ipairs(profile.journeyTransitions or {}) do
            assert(questDef.id ~= def.id, 'weekly and quest journey ids must be distinct')
        end
        ids[def.id] = true
        local slot = days[def.day] * 24 + def.hour
        assert(not slots[slot], 'duplicate weekly departure time')
        slots[slot] = true
        local dep = def.departure or {}
        assert(dep.delayGameHours == nil and dep.nextDayAtHour == nil and dep.hours == nil,
            'weekly departure uses day/hour instead of relative delay/windows')
        local window = def.departureWindowGameHours or 1
        assert(Rules.finite(window) and window > 0 and window <= 24, 'invalid weekly departure window')
    end
end


function Weekly.pick(plan, now, dayIndex, quests, from, to)
    if not plan then return nil end
    local selected, occurrence
    for _, def in ipairs(plan.departures) do
        local quest = def.quest and quests[def.quest]
        if (not from or def.fromVariant == from) and (not to or def.variant == to)
            and (not def.quest or Rules.matches(def, quest and quest.stage or 0)) then
            local due = math.floor(now / 86400) * 86400
                - ((dayIndex - days[def.day]) % 7) * 86400 + def.hour * 3600
            if due > now then due = due - 7 * 86400 end
            if not occurrence or due > occurrence then selected, occurrence = def, due end
        end
    end
    return selected, occurrence
end


function Weekly.nextDue(plan, now, dayIndex)
    local soonest, following
    for _, def in ipairs(plan.departures) do
        if def.quest then return nil end
        local due = math.floor(now / 86400) * 86400 + ((days[def.day] - dayIndex) % 7) * 86400 + def.hour * 3600
        if due <= now then due = due + 7 * 86400 end
        if not soonest or due < soonest then soonest, following = due, def end
    end
    return soonest, following
end

function Weekly.select(profile, now, dayIndex, quests)
    Weekly.validate(profile)
    return Weekly.pick(profile.schedule and profile.schedule.journeys, now, dayIndex, quests)
end


function Weekly.newTrip(source, def, due, now, variant)
    local trip = Rules.newTrip(source, def, now)
    trip.triggerKind = 'weekly'
    trip.occurrenceGameSeconds = due
    trip.departureNotBeforeGameSeconds = due
    trip.stayPolicy = source.kind == 'party' and 'schedule' or 'hold'
    trip.catchUp = now - due >= (def.departureWindowGameHours or 1) * 3600 or variant ~= def.fromVariant or nil
    return trip
end

return Weekly
