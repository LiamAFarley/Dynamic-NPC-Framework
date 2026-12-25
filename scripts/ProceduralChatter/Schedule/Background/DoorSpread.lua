



local async = require('openmw.async')
local util = require('openmw.util')
local world = require('openmw.world')
local Spread = require('scripts.ProceduralChatter.Schedule.Journeys.JourneySpread')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local DoorSpread = {}

local HEIGHT_BAND = 100
local ANSWER_SECONDS = 2

local PLACES = { { 70, 0 }, { 70, 60 }, { 70, -60 }, { 130, 25 }, { 130, -25 }, { 130, 60 }, { 130, -60 },
    { 190, 0 }, { 190, 20 }, { 190, -20 }, { 190, 45 }, { 190, -45 }, { 100, 90 }, { 100, -90 } }

local APART = 60

local asked = {}
local serial = 0

function DoorSpread.isPending(npcId)
    return asked[npcId] ~= nil
end

local function free(position, taken)
    for _, other in ipairs(taken) do
        local dx, dy = position.x - other.x, position.y - other.y
        if dx * dx + dy * dy < APART * APART then return false end
    end
    return true
end

local function answer(npcId, requestId, positions)
    local request = asked[npcId]
    if not request or request.requestId ~= requestId then return end
    asked[npcId] = nil
    local actor = request.actor
    if not actor:isValid() then return end
    for _, position in ipairs(positions) do
        if free(position, request.taken) then
            request.taken[#request.taken + 1] = position
            ScheduleUtils.safeTeleport(actor, ScheduleUtils.cellIdentity(actor.cell),
                util.vector3(position.x, position.y, position.z), { onGround = true, rotation = actor.rotation })
            break
        end
    end
    PCLog.debug('[DoorSpread] npc=%s places=%d given=%d', tostring(actor.recordId), #positions, #request.taken)
    request.goOn(actor)
end

local function placesBefore(actor)
    local out = {}
    for i, place in ipairs(PLACES) do
        local at = actor.position + actor.rotation * util.transform.rotateZ(math.rad(place[2]))
            * util.vector3(0, place[1], 0)
        out[i] = { x = at.x, y = at.y, z = at.z }
    end
    return out
end


function DoorSpread.run(actors, goOn)
    local items, standing, taken = {}, {}, {}
    for i, actor in ipairs(actors) do items[i] = { id = actor.id, position = actor.position, actor = actor } end
    for i, other in ipairs(world.activeActors) do standing[i] = { id = other.id, position = other.position } end
    local moving = {}
    for _, mover in ipairs(Spread.movers(items, standing, HEIGHT_BAND)) do
        local actor = mover.item.actor
        serial = serial + 1
        local requestId = 'door' .. serial
        moving[actor.id] = true
        asked[actor.id] = { requestId = requestId, actor = actor, goOn = goOn, taken = taken }
        actor:sendEvent('PC_JourneySpread', { requestId = requestId, points = placesBefore(actor), all = true })
        async:newUnsavableSimulationTimer(ANSWER_SECONDS, function() answer(actor.id, requestId, {}) end)
    end
    for _, item in ipairs(items) do
        if not moving[item.id] then goOn(item.actor) end
    end
end


function DoorSpread.onResolved(ev)
    for npcId, request in pairs(asked) do
        if request.requestId == ev.requestId then
            answer(npcId, ev.requestId, ev.positions)
            return true
        end
    end
    return false
end

function DoorSpread.resetRuntimeState()
    asked = {}
end

return DoorSpread
