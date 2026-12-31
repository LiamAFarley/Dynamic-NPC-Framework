


local types = require('openmw.types')
local util = require('openmw.util')
local world = require('openmw.world')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local PartyRules = require('scripts.ProceduralChatter.Schedule.Journeys.PartyRules')
local Sources = require('scripts.ProceduralChatter.Schedule.Journeys.TripSources')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
local Actors = {}

Actors.ANIMAL_SCRIPT = 'scripts/ProceduralChatter/Core/pack_animal.lua'

local handles = {}

local function person(m)
    return not m.animal
end

local function resident(trip, m)
    return person(m) and trip.kind ~= 'roam'
end

function Actors.isLoaded(actor)
    return Observation.isObserved(actor)
end
local loaded = Actors.isLoaded


function Actors.dirty(actor)
    if not actor then return end
    if loaded(actor) then
        actor:sendEvent('PC_HTNIntentDirty', {key='journeyWalk'})
    elseif not Store.isSpawned(actor.id) then
        Store.owe(actor.id, {})
    end
end

function Actors.keep(actor)
    handles[actor.id] = actor
end

function Actors.forget(npcId)
    handles[npcId] = nil
end

function Actors.resolve(trip, m)
    if not m.npcId then return nil end
    if resident(trip, m) then return Registry.resolve(m.npcId) end
    local actor = handles[m.npcId]
    if not actor or not actor:isValid() then
        actor = Utils.findActorByFormId(m.npcId)
        handles[m.npcId] = actor
    end
    return actor
end

local function learnAnimal(actor)
    local recordId = string.lower(actor.recordId)
    if not Sources.animals()[recordId] or Store.isSpawned(actor.id) then return end
    handles[actor.id] = actor
    if not Store.ref(recordId) then Store.putRef(recordId, actor.id) end
end

local function bindAnimal(m)
    if not Store.ref(m.recordId) then
        for _, actor in ipairs(world.activeActors) do
            if types.Creature.objectIsInstance(actor) then learnAnimal(actor) end
        end
    end
    m.npcId = Store.ref(m.recordId)
    if not m.npcId then m.reason = 'actor_unavailable' end
end

local function bindPerson(m)

    local candidate = Store.ref(m.recordId)
    if candidate and Store.placeOf(m.recordId) then m.npcId = candidate; return end
    for id, reference in pairs(Registry.rows()) do
        if reference.recordId == m.recordId and id ~= candidate then
            if candidate then m.reason = 'ambiguous_actor'; return end
            candidate = id
        end
    end
    if not candidate then


        candidate = require('scripts.ProceduralChatter.Schedule.ColdNpcResolver').ensureKnown(m.recordId, 'journey')
    end
    if candidate then m.npcId = tostring(candidate) else m.reason = 'actor_unavailable' end
end



function Actors.bind(trip, m, def, elsewhere)
    local first = m.npcId == nil
    if first then
        if m.animal then bindAnimal(m) else bindPerson(m) end
        if not m.npcId then return nil end
    end
    local claim = Store.claim(m.npcId)
    if claim and claim.sourceId ~= trip.sourceId and not elsewhere(trip, m) then
        m.npcId, m.reason = nil, 'on_another_trip'
        return nil
    end
    local actor = Actors.resolve(trip, m)
    if not actor then
        m.reason = 'actor_unavailable'
        if first then m.npcId = nil end
        return nil
    end
    if m.animal then actor:addScript(Actors.ANIMAL_SCRIPT) end
    if not resident(trip, m) then return actor end
    if first and trip.stayPolicy ~= 'schedule' and not (Blacklist.isCompanion(actor) or types.Actor.isDead(actor)
        or actor.enabled ~= true or Block.isBlocked(m.npcId) or NPCState.isHostile(m.npcId)
        or Blacklist.isQuestLocked(actor, world.players[1]) or Blacklist.isScheduleBlacklisted(actor, world.players[1])) then

        require('scripts.ProceduralChatter.Schedule.Relocator').releaseNpc(m.npcId)
        require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(m.npcId)
        require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').abandonNpc(m.npcId)
        require('scripts.ProceduralChatter.Schedule.Scheduler').clearAssignment(m.npcId, 'quest_stay')
        Intents.clearKeys(m.npcId, {'scheduleDeparture', 'pendingTransitionWalk', 'pendingArrivalWalk', 'pendingExteriorTravel', 'scheduleWander'})
        Actors.dirty(actor)
    end

    if def.stayCell and not trip.startedAtGameSeconds
        and not Utils.sameCellIdentity(Utils.cellIdentity(actor.cell), def.stayCell) then
        m.reason = 'stay_location_mismatch'
        return nil
    end
    return actor
end


function Actors.lost(m, actor)
    if person(m) and Blacklist.isCompanion(actor) then return 'follower_takeover' end
    if types.Actor.isDead(actor) then return 'dead' end
    return nil
end



function Actors.held(trip, m, actor)
    return NPCState.isHostile(m.npcId) or Block.isBlocked(m.npcId)
        or resident(trip, m) and (Blacklist.isQuestLocked(actor, world.players[1])
            or Blacklist.isScheduleBlacklisted(actor, world.players[1]))
end


local function rising(m, actor, unseen, again)
    local intents = Intents.get(m.npcId)
    if loaded(actor) and intents.assignedSeat then
        require('scripts.ProceduralChatter.Managers.SittingGlobal').requestStand(actor, {departure=true,
            onResult=function(ok) if ok then again() end end})
        return 'standing_up'
    end
    if loaded(actor) and intents.assignedBed then
        Intents.set(m.npcId, 'wakeRequest', {reason='journey_departure'})
        Actors.dirty(actor)
        return 'waking'
    end

    if intents.leanHold then
        local lean = require('scripts.ProceduralChatter.Managers.LeanGlobal')
        if unseen then
            lean.drop(m.npcId, 'journey_departure')
        else
            lean.requestLeave(m.npcId, {reason='journey_departure'})

            again()
            return 'leaving_lean'
        end
    end
    local label = NPCState.get(m.npcId)
    if loaded(actor) and (label == 'sitting' or label == 'waking') then
        return label == 'sitting' and 'standing_up' or 'waking'
    end
    return nil
end



function Actors.prepare(trip, m, def, route, actor, wait, again)
    local group = trip.kind == 'party'
    local unseen = (group or trip.triggerKind == 'weekly') and (wait or not loaded(actor)) and true or false
    local bootstrap = unseen and route.points[1].legIndex == 1
    if bootstrap and not wait and Observation.isObserved(actor, route.legs[1].cellKey) then return 'departure_start_observed' end
    local elsewhere = group and trip.triggerKind == 'weekly' and Store.variant(m.recordId) ~= def.fromVariant

    if not unseen and (elsewhere or trip.catchUp and not group) then return 'catch_up_observed' end
    if unseen and (elsewhere or trip.catchUp) and not bootstrap then return 'departure_start_checkpoint_missing' end
    if group and not unseen then
        local start = route.legs[1].position
        if not Utils.exteriorGridIdentity(Utils.cellIdentity(actor.cell))
            or -PartyRules.along(route, 1, actor.position) > PartyRules.START_RANGE
            or math.abs(actor.position.z - start.z) > PartyRules.START_RANGE then
            return 'not_at_start'
        end
    end
    local attachment, reason
    if not bootstrap and (def.attachment == 'current_position' or (def.departure or {}).exitRoutes) then
        attachment, reason = Rules.buildAttachment(route, def, Utils.cellIdentity(actor.cell), actor.position)
        if not attachment then return reason end
    end
    m.movementClaimed = true
    if person(m) then
        reason = rising(m, actor, wait or unseen or not loaded(actor), again)
        if reason then return reason end
    end
    return nil, { unseen = unseen, bootstrap = bootstrap, attachment = attachment }
end


function Actors.release(trip, m, actor)
    if m.animal then return end
    local seen = loaded(actor)

    require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(m.npcId, seen and actor or nil, 'journey_departure')
    if not seen then
        Store.owe(m.npcId, {clear={reason='journey_departure', resetHTN=true, preserveAiPackages=true, preserveSchedule=true},
            hello=true})
    end

    if trip.triggerKind ~= 'weekly' then
        require('scripts.ProceduralChatter.Sleep.BedPreference').releaseAll(m.npcId)
    end
end


local function post(actor)
    local Relocation = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
    local recordId = string.lower(actor.recordId)
    local _, _, details = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').getCurrentAssignment(recordId,
        TimeService.getDayIndex(), TimeService.getHour())
    local anchor = details and Relocation.resolveExteriorAnchor(actor, recordId, details.exteriorAnchorId)
    if not anchor or (actor.position - anchor.position):length() > Relocation.exteriorAnchorSettleDistance(anchor) then return {} end
    return Relocation.buildExteriorReturnOptions(anchor)
end

local function returnToSchedule(actor, arrived)
    if types.NPC.objectIsInstance(actor) then
        actor:sendEvent('PC_SetScheduleControlled', {value=false})
        actor:sendEvent('PC_RestoreHello', {})
        if arrived then
            local stand = post(actor)
            require('scripts.ProceduralChatter.Schedule.PostArrivalCoordinator').evaluate(actor, 'arrival_finalized',
                {skipProfileArrival=true, startWander=true, static=stand.static, wanderPackage=stand.wanderPackage})
        end
    else
        actor:sendEvent('PC_AnimalRest', {})
    end
    actor:sendEvent('PC_HTNIntentDirty', {key='journeyWalk'})
end



function Actors.handBack(actor, arrived)
    NPCState.set(actor.id, 'idle')
    if loaded(actor) then
        returnToSchedule(actor, arrived)
    else
        Store.owe(actor.id, {ended={cellKey=Utils.cellIdentity(actor.cell), position=Utils.positionToTable(actor.position),
            arrived=arrived}})
    end
end


function Actors.letGo(trip, m)
    local actor = trip.kind ~= 'roam' and Actors.resolve(trip, m)
    if actor and not types.Actor.isDead(actor) and not NPCState.isHostile(m.npcId) and not Block.isBlocked(m.npcId) then
        Actors.handBack(actor, false)
    end
end



function Actors.deliver(actor)
    local owed = Store.takeOwed(actor.id)
    if not owed then return false end
    if owed.clear then actor:sendEvent('PC_ClearMovementState', owed.clear) end
    if owed.hello then actor:sendEvent('PC_RestoreHello', {}) end
    if owed.ended and Utils.sameCellIdentity(Utils.cellIdentity(actor.cell), owed.ended.cellKey) then
        return true, owed.ended.arrived
    end
    actor:sendEvent('PC_HTNIntentDirty', {key='journeyWalk'})
    return false
end
Actors.settle = returnToSchedule


Actors.onCreatureActive = learnAnimal


function Actors.findAnimals(markers, loadCell)
    for recordId, cellKey in pairs(Sources.animals()) do
        if not Store.ref(recordId) and not markers:get(recordId) and types.Creature.records[recordId] then
            markers:set(recordId, true)
            local cell = loadCell(cellKey)
            for _, creature in ipairs(cell and cell:getAll(types.Creature) or {}) do
                if string.lower(creature.recordId) == recordId then learnAnimal(creature) end
            end
        end
    end
end



function Actors.returnAnimals(source, home)
    local inPlace = true
    for _, member in ipairs(source.members) do
        local npcId = member.animal and Store.ref(member.recordId)
        local actor = npcId and Actors.resolve(source, {animal=true, npcId=npcId})
        local variant = not home and Store.variant(member.recordId) or source.initialVariant
        local spot = actor and member.spots[variant]
        if member.animal and not spot then inPlace = false end
        if spot and not types.Actor.isDead(actor) then
            local dx, dy = actor.position.x - spot.position[1], actor.position.y - spot.position[2]
            local astray = not Utils.sameCellIdentity(Utils.cellIdentity(actor.cell), spot.cell) or dx * dx + dy * dy > 200 * 200
            if astray then inPlace = false end
            if astray and actor.enabled and (home or not loaded(actor) and not Observation.isCellLoaded(spot.cell)) then
                Utils.safeTeleport(actor, spot.cell, util.vector3(spot.position[1], spot.position[2], spot.position[3]),
                    { rotation = spot.yaw and util.transform.rotateZ(spot.yaw), onGround = true }, { keepReset = not loaded(actor) })
            end
        end
    end
    return inPlace
end

function Actors.resetRuntimeState()
    handles = {}
end

return Actors
