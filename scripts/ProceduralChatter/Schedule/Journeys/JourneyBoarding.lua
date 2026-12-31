



local core = require('openmw.core')
local world = require('openmw.world')
local Actors = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyActors')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Services = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyServices')
local Sources = require('scripts.ProceduralChatter.Schedule.Journeys.TripSources')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Boarding = {}


local GATHER_SECONDS, BEGIN_SECONDS, TALK_SECONDS = 90, 8, 120


local quays = {}

local function speaker(trip)
    local source = Sources.get(trip.sourceId)
    local leader, first = source and source.leader, nil
    for _, m in ipairs(trip.members) do
        if not m.outcome and not m.animal then
            if m.recordId == leader then return m end
            first = first or m
        end
    end
    return first
end

local function gathered(trip, index)
    for _, m in ipairs(trip.members) do
        if not m.outcome and not m.detached and (m.legIndex < index or m.pendingPlacement) then return false end
    end
    return true
end


function Boarding.over(trip, m, actor)
    quays[trip.sourceId] = nil
    trip.boarded = true
    if not m.talking then return end
    m.talking = nil
    Actors.release(trip, m, actor)
    Store.put(trip)
end


function Boarding.mayGo(trip, route, index, lookAgain)
    if trip.boarded then return true end
    local now, quay = core.getSimulationTime(), quays[trip.sourceId]
    if not quay then
        quay = { gatherUntil = now + GATHER_SECONDS }
        quays[trip.sourceId] = quay
        lookAgain(GATHER_SECONDS)
    end
    if quay.talker then return false end
    if now < quay.gatherUntil and not gathered(trip, index) then return false end
    local m = speaker(trip)
    local actor = m and m.legIndex >= index and Actors.resolve(trip, m)
    local crossing = route.legs[route.legs[index].boards]
    local master, reason
    if actor and Actors.isLoaded(actor) then master, reason = Services.boardingProvider(actor, crossing) end
    if reason then return false, reason end

    if not master then
        trip.boarded = true
        return true
    end
    quay.talker, quay.beginUntil, quay.talkUntil = m.npcId, now + BEGIN_SECONDS, now + TALK_SECONDS
    m.talking = true
    Intents.clearKey(m.npcId, 'journeyWalk')
    m.generation = m.generation + 1
    NPCState.set(m.npcId, 'idle')
    Actors.dirty(actor)

    Store.put(trip)
    world.players[1]:sendEvent('PC_JourneyTalk', { initiator = actor, target = master })
    lookAgain(BEGIN_SECONDS)
    lookAgain(TALK_SECONDS)
    return false
end


function Boarding.isTalking(trip, m)
    local quay, now = quays[trip.sourceId], core.getSimulationTime()
    if not quay or quay.talker ~= m.npcId or now >= quay.talkUntil then return false end
    return now < quay.beginUntil or Intents.hasKey(m.npcId, 'convPartner')
end


function Boarding.forget(sourceId)
    quays[sourceId] = nil
end

function Boarding.resetRuntimeState()
    quays = {}
end

return Boarding
