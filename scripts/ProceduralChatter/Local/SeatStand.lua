




local core = require('openmw.core')
local selfActor = require('openmw.self')

local SeatStand = {}

local lastId = 0
local tickets = {}


function SeatStand.request(options)
    lastId = lastId + 1
    local ticket = { done = false }
    tickets[lastId] = ticket
    local ev = { npc = selfActor.object, npcId = selfActor.object.id, requestId = lastId }
    for key, value in pairs(options) do ev[key] = value end
    core.sendGlobalEvent("PC_SeatStandRequest", ev)
    return ticket
end

function SeatStand.onResult(ev)
    if ev.npcId ~= selfActor.object.id then return end
    local ticket = tickets[ev.requestId]
    if not ticket then return end
    tickets[ev.requestId] = nil
    ticket.done, ticket.ok, ticket.reason = true, ev.ok == true, ev.reason
end

function SeatStand.resetRuntimeState()
    tickets = {}
end

return SeatStand
