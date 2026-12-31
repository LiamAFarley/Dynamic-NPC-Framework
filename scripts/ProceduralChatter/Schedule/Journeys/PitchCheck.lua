



local async = require('openmw.async')
local util = require('openmw.util')
local world = require('openmw.world')
local MadePeople = require('scripts.ProceduralChatter.Schedule.Journeys.MadePeople')
local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Routes = require('scripts.ProceduralChatter.Schedule.Journeys.RouteLoader')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local PitchCheck = {}


local LOOK_SECONDS, LOOKS = 5, 3
local WAY_UNITS = 2500


local byCell

local open = {}
local epoch = 0

local function read()
    byCell = {}
    for _, pitch in ipairs(MadePeople.pitches()) do
        local cell = pitch.spots[1].spot.cell
        byCell[cell] = byCell[cell] or {}
        table.insert(byCell[cell], pitch)
    end
    return byCell
end


local function wayTo(pitch)
    for _, departure in ipairs(pitch.party.departures) do
        local route = departure.variant == pitch.stop and Routes.get(departure.route)
        if route then
            local way, length = {}, 0
            for i = #route.legs, 1, -1 do
                local p, last = route.legs[i].position, way[1]
                if route.legs[i].kind ~= 'walk' or length > WAY_UNITS then break end
                if last then length = length + math.sqrt((p.x - last.x) ^ 2 + (p.y - last.y) ^ 2) end
                table.insert(way, 1, p)
            end
            return way
        end
    end
    return nil
end

local ask

local function askAfter(token)
    local armedIn = epoch
    async:newUnsavableSimulationTimer(LOOK_SECONDS, function()
        if armedIn == epoch and open[token] then ask(token) end
    end)
end

ask = function(token)
    local look = open[token]

    if not Observation.isCellLoaded(look.pitch.spots[1].spot.cell) then
        open[token] = nil
        return
    end
    look.looks = look.looks + 1
    local spots = {}
    for i, s in ipairs(look.pitch.spots) do
        spots[i] = { x = s.spot.position[1], y = s.spot.position[2], z = s.spot.position[3] }
    end
    world.players[1]:sendEvent('PC_PitchProbe', { token = token, spots = spots, way = look.way, search = look.looks == LOOKS })
end


function PitchCheck.look()
    for cell, pitches in pairs(byCell or read()) do
        for _, pitch in ipairs(pitches) do
            local token = pitch.party.id .. '|' .. pitch.stop
            if not open[token] and not Store.pitchSeen(pitch.party.id, pitch.stop) and Observation.isCellLoaded(cell) then
                local way = wayTo(pitch)
                if way then
                    open[token] = { pitch = pitch, way = way, looks = 0 }
                    askAfter(token)
                end
            end
        end
    end
end

local function move(pitch, spots, turn)
    for i, p in ipairs(spots) do
        local place, old = pitch.spots[i].place, pitch.spots[i].spot
        local spot = { cell = string.format('Exterior: %d, %d', math.floor(p.x / 8192), math.floor(p.y / 8192)),
            position = { p.x, p.y, p.z }, yaw = (old.yaw or 0) - turn }
        Store.putStand(place, pitch.stop, spot)
        MadePeople.moved(place)

        local row = Store.made(place)
        local trip, m = Store.memberFor(row and row.npcId)
        if trip and trip.desiredVariant == pitch.stop and m.spot then
            m.spot = spot
            Store.put(trip)
        end
        local actor = MadePeople.standingAt(place, pitch.stop)
        if actor then
            Utils.safeTeleport(actor, spot.cell, util.vector3(p.x, p.y, p.z),
                { rotation = util.transform.rotateZ(spot.yaw), onGround = true })
        end
    end
end


function PitchCheck.onProbed(ev)
    local look = open[ev.token]
    if not look then return end
    if not ev.good and look.looks < LOOKS then return askAfter(ev.token) end
    open[ev.token] = nil
    if ev.good or ev.good == false then Store.markPitch(look.pitch.party.id, look.pitch.stop) end
    if ev.spots then
        move(look.pitch, ev.spots, ev.turn)
        PCLog.info('[Journey] %s: no room at its place in this game, it stands elsewhere now', ev.token)
    elseif not ev.good then
        PCLog.info('[Journey] %s: no room at its place in this game, and none found nearby', ev.token)
    end
end

function PitchCheck.resetRuntimeState()
    byCell, open = nil, {}
    epoch = epoch + 1
end

return PitchCheck
