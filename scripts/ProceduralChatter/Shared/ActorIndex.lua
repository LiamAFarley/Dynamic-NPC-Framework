





local world = require('openmw.world')
local types = require('openmw.types')

local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local ActorIndex = {}

local order = {}
local byId = {}
local activatedAt = {}
local seeded = false

function ActorIndex.resetRuntimeState()
    order, byId, activatedAt, seeded = {}, {}, {}, false
end

local function add(actor)
    local id = tostring(actor.id)
    if byId[id] then
        byId[id] = actor
        return
    end
    byId[id] = actor
    order[#order + 1] = id
end

local function isNpc(actor)
    local player = world.players[1]
    return actor and types.NPC.objectIsInstance(actor) and not (player and actor.id == player.id)
end


function ActorIndex.seed()
    order, byId, seeded = {}, {}, true
    local active = world.activeActors
    if WorkCounters.on then WorkCounters.scan("ActorIndex.seed", #active) end
    for _, actor in ipairs(active) do
        if isNpc(actor) then add(actor) end
    end
    for id in pairs(activatedAt) do
        if not byId[id] then activatedAt[id] = nil end
    end
end

function ActorIndex.isSeeded()
    return seeded
end

function ActorIndex.onActive(actor)
    if not isNpc(actor) then return end
    activatedAt[tostring(actor.id)] = require('openmw.core').getSimulationTime()
    if seeded then
        add(actor)
        if WorkCounters.on then WorkCounters.add("index.active") end
    end
end


function ActorIndex.onInactive(actor, at)
    local id = actor and tostring(actor.id)
    if not (id and byId[id]) then return end
    if activatedAt[id] and at and activatedAt[id] >= at then return end
    byId[id] = nil
    activatedAt[id] = nil
    for i = #order, 1, -1 do
        if order[i] == id then
            table.remove(order, i)
            break
        end
    end
    if WorkCounters.on then WorkCounters.add("index.inactive") end
end


function ActorIndex.all()
    if not seeded then ActorIndex.seed() end
    local out = {}
    for _, id in ipairs(order) do
        local actor = byId[id]
        if actor:isValid() then out[#out + 1] = actor end
    end
    if WorkCounters.on then WorkCounters.add("index.read", #order) end
    return out
end


function ActorIndex.inCell(cell)
    if not seeded then ActorIndex.seed() end
    local out = {}
    for _, id in ipairs(order) do
        local actor = byId[id]
        if actor:isValid() and actor.cell and CellIdentity.same(actor.cell, cell) then out[#out + 1] = actor end
    end
    if WorkCounters.on then WorkCounters.add("index.read", #order) end
    return out
end


function ActorIndex.byId(id)
    if not seeded then ActorIndex.seed() end
    local actor = byId[tostring(id)]
    if actor and actor:isValid() then return actor end
    return nil
end

return ActorIndex
