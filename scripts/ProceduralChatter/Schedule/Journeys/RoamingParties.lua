



local async = require('openmw.async')
local core = require('openmw.core')
local types = require('openmw.types')
local util = require('openmw.util')
local world = require('openmw.world')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Actors = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyActors')
local Loader = require('scripts.ProceduralChatter.Schedule.Journeys.PartyLoader')
local PartyRules = require('scripts.ProceduralChatter.Schedule.Journeys.PartyRules')
local Routes = require('scripts.ProceduralChatter.Schedule.Journeys.RouteLoader')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Roaming = {}

local MAX_GROUPS, MAX_PEOPLE = 4, 7

local NEAR, FAR, GONE = 3500, 6500, 9000
local CANDIDATES = 8
local PROBE_SECONDS = 2

local MEET = 1200

local definitions
local points
local groups = {}
local copies = {}
local missing = {}
local probe
local serial, epoch, drawnQuarter = 0, 0, nil

local function director()
    return require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector')
end

local function after(seconds, fn)
    local armedIn = epoch
    async:newUnsavableSimulationTimer(seconds, function()
        if armedIn == epoch then fn() end
    end)
end

local function refuse(def, reason)
    PCLog.warn('[Journey] roaming group %s ignored: %s', tostring(def.id), reason)
end

local function load()
    definitions, points = {}, {}
    for _, def in ipairs(Loader.roaming()) do
        local reason = PartyRules.roamingFault(def, types.NPC.records, types.Creature.records)
        local roads = {}
        for _, routeId in ipairs(reason and {} or def.routes) do
            local route, fault = Routes.get(routeId)
            reason = reason or not route and routeId .. ': ' .. tostring(fault) or nil
            reason = reason or route and PartyRules.unfit(route)
            roads[routeId] = route
        end
        if reason then
            refuse(def, reason)
        else
            definitions[def.id] = def
            for routeId, route in pairs(roads) do
                for index, leg in ipairs(route.legs) do
                    local cell = points[leg.cellKey] or {}
                    points[leg.cellKey] = cell
                    cell[#cell + 1] = { def = def, routeId = routeId, index = index, position = leg.position, last = #route.legs }
                end
            end
        end
    end
end

local function distance(p, q)
    return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
end

local function members()
    local count, people = 0, 0
    for sourceId in pairs(groups) do
        count = count + 1
        for _, m in ipairs(Store.trip(sourceId).members) do
            if not m.outcome and not m.animal then people = people + 1 end
        end
    end
    return count, people
end

local function pick(list)
    return list[math.random(#list)]
end


local function cast(def, room)
    local size = math.min(math.random(def.count[1], def.count[2]), room)
    if size < def.count[1] then return nil end
    local out = {}
    for i = 1, size do out[i] = { recordId = string.lower(pick(def.records)) } end
    for _, recordId in ipairs(def.animals or {}) do out[#out + 1] = { recordId = string.lower(recordId), animal = true } end
    return out
end

local function ask(candidates, count, onSpot)
    serial = serial + 1
    local token = serial
    local player = world.players[1]
    local offered = {}
    for i, c in ipairs(candidates) do offered[i] = { x = c.position.x, y = c.position.y, z = c.position.z } end
    probe = { token = token, candidates = candidates, onSpot = onSpot, from = player.position, cell = player.cell }
    player:sendEvent('PC_JourneySpawnProbe', { token = token, points = offered, count = count })
    after(PROBE_SECONDS, function()
        if probe and probe.token == token then probe = nil end
    end)
end

local function forget(npcId)
    Intents.clear(npcId)
    NPCState.forgetCopy(npcId)
end


local function taken(npcId, actor)
    return Blacklist.isCompanion(actor) or Block.isBlocked(npcId)
end


local function takeOut(npcId, actor)
    director().cancel(npcId, 'retired')
    copies[npcId], missing[npcId] = nil, nil
    forget(npcId)
    Actors.forget(npcId)
    if actor:isValid() and actor.count > 0 and not types.Actor.isDead(actor) then actor:remove() end
    Store.setSpawned(npcId, false)
end


local function closest(a, b)
    local best
    for _, m in ipairs(a.members) do
        local actor = not m.outcome and Actors.resolve(a, m)
        for _, n in ipairs(actor and b.members or {}) do
            local other = not n.outcome and Actors.resolve(b, n)
            if other then best = math.min(best or math.huge, distance(actor.position, other.position)) end
        end
    end
    return best
end

local function peopleOf(trip)
    local out = {}
    for _, m in ipairs(trip.members) do
        if not m.outcome and not m.animal then out[#out + 1] = m.npcId end
    end
    return out
end


local function lookOut(sourceId, otherId, gap)

    after(math.max(1, ((gap or MEET) - MEET) / 300), function()
        if not groups[sourceId] or not groups[otherId] then return end
        local a, b = Store.trip(sourceId), Store.trip(otherId)
        local now = closest(a, b)
        if not now or now > MEET then return lookOut(sourceId, otherId, now) end
        PCLog.info('[Journey] %s meets %s', sourceId, otherId)
        director().meet(a, peopleOf(b))
        director().meet(b, peopleOf(a))
    end)
end


local function make(def, people, candidate, step, spots)
    serial = serial + 1
    local sourceId = string.format('roam:%s:%d', def.id, serial)
    local trip = {
        sourceId = sourceId, kind = 'roam', tripId = Store.nextTripId(), transitionId = def.id, stayPolicy = 'hold',
        definitionRevision = def.revision, departureNotBeforeGameSeconds = core.getGameTime(),
        startedAtGameSeconds = core.getGameTime(), routeId = Routes.sliceId(candidate.routeId, candidate.index, step), members = {},
    }
    trip.routeRevision = Routes.get(trip.routeId).revision
    local placed = false
    for slot, person in ipairs(people) do
        local spot = spots[slot]
        local actor = world.createObject(person.recordId)
        Store.setSpawned(actor.id, true)
        if person.animal then actor:addScript(Actors.ANIMAL_SCRIPT) end
        Actors.keep(actor)
        copies[actor.id] = actor
        trip.members[slot] = { slot = slot, recordId = person.recordId, animal = person.animal, npcId = actor.id,
            progressGameSeconds = 0, legIndex = 2, generation = 0 }
        local ok, err = Utils.tryTeleport(actor, '', util.vector3(spot.x, spot.y, spot.z), { onGround = true })
        if not ok then
            PCLog.warn('[Journey] %s: %s not placed: %s', sourceId, person.recordId, tostring(err))
            trip.members[slot].outcome = 'not_placed'
            takeOut(actor.id, actor)
        else
            placed = true
        end
    end
    if not placed then return end
    for otherId, other in pairs(groups) do
        if def.opponent == other.id or other.opponent == def.id then lookOut(sourceId, otherId) end
    end
    groups[sourceId] = def
    Store.put(trip)
    PCLog.info('[Journey] %s: %d on %s at (%.0f, %.0f)', sourceId, #people, trip.routeId, spots[1].x, spots[1].y)
    director().recheck(sourceId)
end


local function sample(list, p)
    local out = {}
    for _, c in ipairs(list) do
        local d = distance(c.position, p)
        if d >= NEAR and d <= FAR then out[#out + 1] = c end
    end
    for i = #out, 2, -1 do
        local j = math.random(i)
        out[i], out[j] = out[j], out[i]
    end
    for i = #out, CANDIDATES + 1, -1 do out[i] = nil end
    return out
end


local function towards(c, p)
    if c.index == 1 then return 1 elseif c.index == c.last then return -1 end
    local legs = Routes.get(c.routeId).legs
    local ahead, back = legs[math.min(c.last, c.index + 3)].position, legs[math.max(1, c.index - 3)].position
    return distance(ahead, p) <= distance(back, p) and 1 or -1
end


local function makeOpponent(def, candidate, step)
    local count, people = members()
    local crew = def and count < MAX_GROUPS and cast(def, MAX_PEOPLE - people)
    if not crew then return end
    local legs, p, list = Routes.get(candidate.routeId).legs, world.players[1].position, {}
    local index = candidate.index + 2 * step
    while legs[index] do
        list[#list + 1] = { def = def, routeId = candidate.routeId, index = index, position = legs[index].position, last = #legs }
        index = index + step
    end
    list = sample(list, p)
    if not list[1] then return end
    ask(list, #crew, function(c, spots) make(def, crew, c, -step, spots) end)
end


function Roaming.draw(menus)
    local quarter = math.floor(core.getGameTime() / 900)
    if quarter == drawnQuarter or probe then return end
    if not (Config.SCHEDULE_ENABLED and Config.SCHEDULE_MOVEMENT_ENABLED)
        or menus.waitMenuActive or menus.dialogueMenuActive then return end
    local player = world.players[1]
    if not player.cell.isExterior then return end
    drawnQuarter = quarter
    if not definitions then load() end
    if next(definitions) == nil then return end
    local count, people = members()
    if count >= MAX_GROUPS or people >= MAX_PEOPLE then return end
    local near = {}
    for dx = -1, 1 do
        for dy = -1, 1 do
            for _, c in ipairs(points[string.format('Exterior: %d, %d', player.cell.gridX + dx, player.cell.gridY + dy)] or {}) do
                near[#near + 1] = c
            end
        end
    end
    local list = sample(near, player.position)
    if not list[1] then return end

    local def = list[1].def
    if math.random() > (def.chance or 0.45) then return end
    local crew = cast(def, MAX_PEOPLE - people)
    if not crew then return end
    local own = {}
    for _, c in ipairs(list) do if c.def == def then own[#own + 1] = c end end
    ask(own, #crew, function(c, spots)
        local step = towards(c, world.players[1].position)
        make(def, crew, c, step, spots)
        if def.opponent then makeOpponent(definitions[def.opponent], c, step) end
    end)
end


function Roaming.onSpot(ev)
    local asked = probe
    if not asked or ev.token ~= asked.token then return end
    probe = nil
    local player = world.players[1]
    if not ev.index or not player.cell.isExterior or (player.position - asked.from):length() > 128 then return end
    asked.onSpot(asked.candidates[ev.index], ev.spots)
end


function Roaming.onTripOver(trip)
    groups[trip.sourceId] = nil
end


function Roaming.recruited(npcId)
    copies[npcId], missing[npcId] = nil, nil
    Store.setSpawned(npcId, false)
end


function Roaming.unloaded(npcId)
    local actor = copies[npcId]
    if actor and not taken(npcId, actor) then takeOut(npcId, actor) end
end


function Roaming.sweep()
    local p = world.players[1].position
    for npcId, actor in pairs(copies) do
        if not actor:isValid() then
            takeOut(npcId, actor)
        elseif actor.count == 0 then

            if missing[npcId] then takeOut(npcId, actor) else missing[npcId] = true end
        else
            missing[npcId] = nil
            if not taken(npcId, actor) and (not Actors.isLoaded(actor) or distance(actor.position, p) > GONE) then
                takeOut(npcId, actor)
            end
        end
    end
end


function Roaming.removeAll()
    probe = nil
    for npcId, actor in pairs(copies) do
        if actor:isValid() and actor.count > 0 and not taken(npcId, actor) then takeOut(npcId, actor) end
    end
end


function Roaming.saved()
    local out = {}
    for _, actor in pairs(copies) do
        if actor:isValid() and actor.count > 0 and not types.Actor.isDead(actor) and not Blacklist.isCompanion(actor) then
            out[#out + 1] = actor
        end
    end
    return out[1] and out or nil
end

function Roaming.purge(actors)
    for _, actor in ipairs(actors or {}) do
        if actor:isValid() and actor.count > 0 and not types.Actor.isDead(actor) then
            forget(actor.id)
            actor:remove()
        end
    end
end

function Roaming.resetRuntimeState()
    definitions, points, groups, probe, drawnQuarter = nil, nil, {}, nil, nil
    copies, missing = {}, {}
    epoch = epoch + 1
end

return Roaming
