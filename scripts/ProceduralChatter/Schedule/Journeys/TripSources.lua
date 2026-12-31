


local world = require('openmw.world')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local Weekly = require('scripts.ProceduralChatter.Schedule.Journeys.WeeklyJourneys')
local PartyRules = require('scripts.ProceduralChatter.Schedule.Journeys.PartyRules')
local PartyLoader = require('scripts.ProceduralChatter.Schedule.Journeys.PartyLoader')
local MadePeople = require('scripts.ProceduralChatter.Schedule.Journeys.MadePeople')
local Sources = {}

local sources, invalid, loadedGeneration = {}, {}, nil

local animals = {}

local parties = {}

local function solo(recordId, profile)
    for _, def in ipairs(profile.journeyTransitions or {}) do Rules.validateTransition(def, profile.scheduleVariants) end
    Weekly.validate(profile)
    return { kind = 'solo', members = { { recordId = recordId } }, quests = profile.journeyTransitions or {},
        weekly = profile.schedule and profile.schedule.journeys,
        initialVariant = profile.schedule and profile.schedule.journeys and profile.schedule.journeys.initialVariant }
end



function Sources.refresh(profiles, generation, check)
    generation = generation .. ':' .. MadePeople.revision()
    if generation == loadedGeneration then return end
    sources, invalid, loadedGeneration = {}, {}, generation
    local function add(id, build, ...)
        local valid, source = check(build, ...)
        if valid then
            source.id = id
            sources[id] = source
        else
            invalid[id] = true
            PCLog.warn('[Journey] %s: journey definitions ignored: %s', id, tostring(source))
        end
    end
    for recordId, profile in pairs(profiles) do
        if profile.journeyTransitions ~= nil or (profile.schedule and profile.schedule.journeys ~= nil) then
            add(recordId, solo, recordId, profile)
        end
    end
    for _, party in ipairs(PartyLoader.parties()) do
        local cast = party.made and MadePeople.castOf(party)

        if cast or not party.made then add('party:' .. tostring(party.id), PartyRules.source, party, profiles, cast or nil) end
    end
    animals, parties = {}, {}
    for _, source in pairs(sources) do
        for _, member in ipairs(source.members) do
            if member.animal then animals[member.recordId] = member.spots[source.initialVariant].cell end
            if source.kind == 'party' then parties[member.recordId] = source end
        end
    end
end

function Sources.all() return sources end
function Sources.get(id) return sources[id] end
function Sources.isInvalid(id) return invalid[id] == true end

function Sources.animals() return animals end


function Sources.partyOf(recordId) return parties[recordId:lower()] end

local function stageOf(quest, ctx)
    local row = ctx.quests[quest]
    local stage = row and row.stage or 0
    ctx.stages[quest] = stage
    return stage
end


local function seenElsewhere(source, def)
    local away = {}
    for _, member in ipairs(source.members) do
        local variant = Store.variant(member.recordId) or source.initialVariant
        if not member.animal then
            if variant == def.fromVariant then return nil end
            away[member.recordId] = variant
        end
    end
    for _, actor in ipairs(world.activeActors) do
        local variant = away[string.lower(actor.recordId)]
        if variant then return variant end
    end
    return nil
end



local function missed(source, weekly, last, ctx)
    local seen = source.kind == 'party' and not ctx.wait and seenElsewhere(source, weekly)
    if not seen then return nil end
    local def, due = Weekly.pick(source.weekly, ctx.now, ctx.day, ctx.quests, seen)
    local _, came = Weekly.pick(source.weekly, ctx.now, ctx.day, ctx.quests, nil, seen)
    if not def or came and came > due or last and last.transitionId == def.id and last.occurrenceGameSeconds == due then return nil end
    return def, due
end




function Sources.choose(source, trip, last, ctx)

    if not source.members[1] then return trip and { cancel = 'nobody_left' } end

    if source.leaderless and not (trip and trip.startedAtGameSeconds) then return trip and { cancel = 'leader_lost' } end
    local quest
    for _, def in ipairs(source.quests) do
        if Rules.matches(def, stageOf(def.quest, ctx)) then quest = def end
    end
    if source.weekly then
        for _, def in ipairs(source.weekly.departures) do
            if def.quest then stageOf(def.quest, ctx) end
        end
    end
    local before = trip or last
    if quest then
        if trip and trip.triggerKind == 'weekly' then return { def = quest, start = true, cancel = 'quest_override' } end
        if trip then
            for _, def in ipairs(source.quests) do

                if def.id == trip.transitionId and Rules.matches(def, ctx.stages[def.quest]) then return { def = def } end
            end
            return { def = quest, start = true, cancel = 'quest_condition_revoked' }
        end
        if before and before.triggerKind ~= 'weekly' and before.transitionId == quest.id then return nil end
        return { def = quest, start = true }
    end
    local weekly, due = Weekly.pick(source.weekly, ctx.now, ctx.day, ctx.quests)
    local under = trip and trip.triggerKind == 'weekly' and trip
    if weekly and not (under and under.startedAtGameSeconds) then
        local def, since = missed(source, weekly, last, ctx)
        if def and under and under.transitionId == def.id then return { def = def } end
        if def then return { def = def, start = true, due = since, cancel = 'late_in_sight' } end
    end
    if under and (under.startedAtGameSeconds or not weekly or due <= under.occurrenceGameSeconds) then
        for _, def in ipairs(source.weekly and source.weekly.departures or {}) do
            if def.id == trip.transitionId and (not def.quest or Rules.matches(def, ctx.stages[def.quest])) then
                return { def = def }
            end
        end
        return { cancel = 'weekly_condition_revoked' }
    end
    if weekly and (not before or before.triggerKind ~= 'weekly' or due > before.occurrenceGameSeconds) then
        return { def = weekly, start = true, due = due, cancel = 'quest_condition_revoked' }
    end
    if trip then return { cancel = 'quest_condition_revoked' } end
    return nil
end



function Sources.nextDue(source, ctx)
    if #source.quests > 0 or not source.weekly then return nil end
    local due, def = Weekly.nextDue(source.weekly, ctx.now, ctx.day)
    return due, def and def.route
end

function Sources.resetRuntimeState()
    sources, invalid, loadedGeneration, animals, parties = {}, {}, nil, {}, {}
    PartyLoader.resetRuntimeState()
    MadePeople.resetRuntimeState()
end

return Sources
