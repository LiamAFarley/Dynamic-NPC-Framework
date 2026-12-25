




local core = require('openmw.core')

local SeatRoutes = {}


local ANSWER_SECONDS = 3
local asked = {}
local nextId = 0



local BLOCKED_SECONDS = 3600
local blocked = {}




function SeatRoutes.ask(npc, seats, onRanked, runId)
    nextId = nextId + 1
    asked[npc.id] = { askId = nextId, onRanked = onRanked, runId = runId, expiresAt = core.getSimulationTime() + ANSWER_SECONDS }
    local list = {}
    for i, seat in ipairs(seats) do list[i] = { id = seat.candidateId, approach = seat.approach } end

    npc:sendEvent("PC_RankSeatRoutes", { askId = nextId, seats = list,
        entitled = require("scripts.ProceduralChatter.Schedule.DoorKeys").isEntitled(npc) })
end

function SeatRoutes.isPending(npcId)
    return asked[npcId] ~= nil
end



function SeatRoutes.cancel(npcId, runId)
    local question = asked[npcId]
    if question and (runId == nil or tostring(question.runId) == tostring(runId)) then asked[npcId] = nil end
end


function SeatRoutes.block(npcId, candidateId)
    blocked[npcId] = blocked[npcId] or {}
    blocked[npcId][candidateId] = core.getGameTime() + BLOCKED_SECONDS
end

function SeatRoutes.isBlocked(npcId, candidateId)
    local seats = blocked[npcId]
    local expires = seats and seats[candidateId]
    return expires ~= nil and core.getGameTime() < expires
end

function SeatRoutes.onRanked(ev)
    local question = asked[ev.npcId]
    if not question or question.askId ~= ev.askId then return end
    asked[ev.npcId] = nil
    for _, candidateId in ipairs(ev.blocked) do SeatRoutes.block(ev.npcId, candidateId) end
    question.onRanked(ev.ranked)
end

function SeatRoutes.expire()
    if next(asked) == nil then return end
    local now = core.getSimulationTime()
    local late = {}
    for npcId, question in pairs(asked) do
        if now >= question.expiresAt then late[npcId] = question end
    end
    for npcId, question in pairs(late) do
        asked[npcId] = nil
        question.onRanked(nil)
    end
end

function SeatRoutes.reset()
    asked, blocked = {}, {}
end

return SeatRoutes
