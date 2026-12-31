



local core = require('openmw.core')
local types = require('openmw.types')
local util = require('openmw.util')
local world = require('openmw.world')
local Loader = require('scripts.ProceduralChatter.Schedule.Journeys.PartyLoader')
local MadeActors = require('scripts.ProceduralChatter.Shared.MadeActors')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Profiles = require('scripts.ProceduralChatter.Profiles.ProfileDataLoader')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local MadePeople = {}


local function actors()
    return require('scripts.ProceduralChatter.Schedule.Journeys.JourneyActors')
end

local DAY = 86400

local BLANK = 'dialog placeholder'
local CARRIED = 0.75

local PACE_SECONDS = 600


local places

local rows = {}
local adopted

local fresh = {}
local revision = 0

local function rowOf(place)
    if rows[place] == nil then rows[place] = Store.made(place) or false end
    return rows[place] or nil
end

local function putRow(place, row)
    rows[place] = row
    Store.putMade(place, row)
end

local function installed(party)
    for _, file in ipairs(party.requires or {}) do
        if not core.contentFiles.has(file) then return false end
    end
    return true
end

local function read()
    places = {}
    for _, party in ipairs(Loader.parties()) do
        local design, file = nil, nil
        if party.made and installed(party) then design, file = Loader.design(party.made) end
        if party.made and installed(party) and not design then
            PCLog.warn('[Journey] party %s: no design %s', tostring(party.id), tostring(party.made))
        end
        for i, place in ipairs(design and party.members or {}) do
            local person = design.people[i]
            places[place:lower()] = { party = party, design = design, person = person, role = file.roles[person.role], people = file.peoples[person.people] }
        end
        for i, animal in ipairs(design and party.animals or {}) do
            places[animal.record:lower()] = { party = party, animal = design.animals[i], role = file.roles.animal, spots = animal.spots }
        end
    end
    return places
end

local function pick(list)
    return list[math.random(#list)]
end

local function nameFrom(people)
    local first = pick(people.first)
    return people.second and first .. people.between .. pick(people.second) or first
end

local function isAnimal(info)
    return info.animal ~= nil
end

local function record(info)
    if isAnimal(info) then
        return world.createRecord(types.Creature.createRecordDraft({ template = types.Creature.records[info.animal.template],
            name = info.animal.name, isRespawning = false, isEssential = false }))
    end
    local people, sex = info.person.people:match('^(.-)|(%a)$')
    local face, services = pick(info.people.faces), {}
    for _, service in ipairs(info.role.services) do services[service] = true end
    return world.createRecord(types.NPC.createRecordDraft({ template = types.NPC.records[info.person.template or BLANK],
        name = info.role.name or nameFrom(info.people),
        race = people:lower(), isMale = sex == 'm', head = face[1], hair = face[2], class = info.role.class,
        primaryFaction = info.design.faction, primaryFactionRank = info.design.rank, servicesOffered = services, baseGold = info.role.gold, isRespawning = false, isEssential = false }))
end


local function spotOf(place, info, stop)
    local own = Store.stand(place, stop)
    if own then return own end
    if isAnimal(info) then return info.spots[stop] end
    return Profiles.getNpcs()[place].exteriorAnchors[stop]
end


local function stopOf(party)
    local last
    for _, place in ipairs(party.members) do
        local row = rowOf(place:lower())
        local variant = row and Store.variant(row.recordId)
        if variant and not row.deadAt then return variant end
        last = last or variant
    end
    return last or party.initialVariant
end

local function make(place, info, stop, count)
    local spot = spotOf(place, info, stop)
    local made = record(info)
    local actor = world.createObject(made.id)
    if isAnimal(info) then actor:addScript(actors().ANIMAL_SCRIPT, { speed = info.role.speed }) end
    local ok, err = Utils.tryTeleport(actor, '', util.vector3(spot.position[1], spot.position[2], spot.position[3]),
        { onGround = true, rotation = util.transform.rotateZ(spot.yaw or 0) })
    if not ok then
        PCLog.warn('[Journey] %s not placed at %s: %s', place, stop, tostring(err))
        return
    end
    local recordId = made.id:lower()
    putRow(place, { recordId = recordId, npcId = actor.id, count = count })
    Store.putVariant(recordId, stop)
    Store.putRef(recordId, actor.id)
    MadeActors.hold(actor)
    if not isAnimal(info) then
        Registry.put(actor.id, { recordId = recordId, learnedCell = spot.cell, initiallyDisabled = false })
    end
    revision, fresh[recordId] = revision + 1, not isAnimal(info) and place or nil
    PCLog.info('[Journey] made %s for %s at %s', isAnimal(info) and info.animal.name or made.name, place, stop)
end


local function adopt()
    if adopted ~= Profiles.getGeneration() then
        adopted, fresh = Profiles.getGeneration(), {}
        for place, info in pairs(places or read()) do
            local row = not isAnimal(info) and rowOf(place)
            if row then fresh[row.recordId] = place end
        end
    end
    local ids = {}
    for recordId, place in pairs(fresh) do
        Profiles.adopt(recordId, place)
        ids[#ids + 1] = recordId
    end
    fresh = {}
    if ids[1] then require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').adoptProfiles(ids) end
end

local function resolve(row, info)
    return actors().resolve({ kind = 'party' }, { npcId = row.npcId, animal = isAnimal(info) or nil })
end


local function due(place, info, row, now)
    if not row.deadAt or row.count > info.role.replacements or now < row.deadAt + info.role.replaceAfterDays * DAY then return false end
    if Store.trip('party:' .. info.party.id) then return false end
    local actor = resolve(row, info)
    return not Observation.isCellLoaded(spotOf(place, info, stopOf(info.party)).cell) and not (actor and actors().isLoaded(actor))
end



function MadePeople.update(now)
    local before = revision
    for place, info in pairs(places or read()) do
        local row = rowOf(place)
        if not row then
            make(place, info, info.party.initialVariant, 1)
        elseif due(place, info, row, now) then
            make(place, info, stopOf(info.party), row.count + 1)
        end
    end
    adopt()
    return revision ~= before
end


function MadePeople.castOf(party)
    if not (places or read())[party.members[1]:lower()] then return nil end
    return {
        recordOf = function(place)
            local row = rowOf(place)
            return row and not row.deadAt and row.recordId or nil
        end,
        standOf = Store.stand,
    }
end


function MadePeople.revision()
    return revision
end


function MadePeople.moved(place)
    local row = rowOf(place)
    revision = revision + 1
    if row and not isAnimal((places or read())[place]) then fresh[row.recordId] = place end
end

function MadePeople.onDeath(npcId)
    for place, info in pairs(places or read()) do
        local row = rowOf(place)
        if row and row.npcId == npcId then
            if row.deadAt then return end
            row.deadAt = core.getGameTime()
            putRow(place, row)
            revision = revision + 1
            local left = row.count <= info.role.replacements and info.role.replaceAfterDays .. ' days' or 'never'
            PCLog.info('[Journey] %s is dead; somebody new: %s', place, left)
            return
        end
    end
end

local function stock(npc, goods)
    local inventory = types.Actor.inventory(npc)
    for _, item in ipairs(goods or {}) do
        if inventory:countOf(item[1]) == 0 and math.random() < CARRIED then
            world.createObject(item[1], math.random(item[2])):moveInto(inventory)
        end
    end
end


function MadePeople.outfit(npc)
    local place = Store.placeOf(npc.recordId)
    local info = place and (places or read())[place]
    if not info or isAnimal(info) then return place ~= nil end
    local row, now = rowOf(place), core.getGameTime()
    if row.npcId ~= npc.id or types.Actor.isDead(npc) then return true end
    if not row.stockedAt then
        local inventory = types.Actor.inventory(npc)
        local wear, role = {}, info.role
        for i, item in ipairs(info.person.wear) do
            local recordId, count = item, 1
            if type(item) == 'table' then recordId, count = item[1], item[2] end
            wear[i] = recordId
            world.createObject(recordId, count):moveInto(inventory)
        end
        npc:sendEvent('PC_MadePerson', { wear = wear, level = role.level, health = role.health, attributes = role.attributes,
            skills = role.skills, spells = role.spells, alarm = role.alarm, fight = role.fight })
        stock(npc, info.person.goods)
        row.stockedAt = now
        putRow(place, row)
    elseif now < row.stockedAt + PACE_SECONDS then

        npc:sendEvent('PC_MadePerson', { pace = true })
    end
    return true
end



function MadePeople.pitches()
    local out = {}
    for _, party in ipairs(Loader.parties()) do
        if party.made and (places or read())[party.members[1]:lower()] then
            local stops = {}
            for _, departure in ipairs(party.departures) do stops[departure.variant] = true end
            for stop in pairs(stops) do
                local spots = {}
                local function add(place)
                    place = place:lower()
                    spots[#spots + 1] = { place = place, spot = spotOf(place, places[place], stop) }
                end
                for _, place in ipairs(party.members) do add(place) end
                for _, animal in ipairs(party.animals or {}) do add(animal.record) end
                out[#out + 1] = { party = party, stop = stop, spots = spots }
            end
        end
    end
    return out
end


function MadePeople.standingAt(place, stop)
    local row, info = rowOf(place), (places or read())[place]
    if not row or row.deadAt or Store.variant(row.recordId) ~= stop or Store.travelling(row.npcId) then return nil end
    local actor = resolve(row, info)
    return actor and actor.cell and actor.cell.isExterior and actor or nil
end


function MadePeople.removeAll()
    for place, info in pairs(places or read()) do
        local row = rowOf(place)
        local actor = row and resolve(row, info)
        if actor and actor.count > 0 then actor:remove() end
    end
    require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').forgetProfiles(Profiles.disown())
end


function MadePeople.saved()
    local out = {}
    for place, info in pairs(places or read()) do
        local row = rowOf(place)
        local actor = row and not row.deadAt and resolve(row, info)
        if actor then out[#out + 1] = actor end
    end
    return out[1] and out or nil
end

function MadePeople.restore(saved)
    for _, actor in ipairs(saved or {}) do MadeActors.hold(actor) end
end

function MadePeople.resetRuntimeState()
    places, rows, adopted, fresh, revision = nil, {}, nil, {}, 0
    MadeActors.resetRuntimeState()
end

return MadePeople
