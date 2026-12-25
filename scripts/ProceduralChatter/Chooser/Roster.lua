





local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local Roster = {}

local rows = {}
local walkRests = {}

function Roster.row(npc)
    local row = rows[npc.id]
    if not row then
        row = { recordId = npc.recordId }
        rows[npc.id] = row
    end
    row.npc = npc
    return row
end

function Roster.get(npcId)
    return rows[npcId]
end

function Roster.drop(npcId)
    rows[npcId] = nil
end

function Roster.all()
    return rows
end


function Roster.count()
    local n = 0
    for _ in pairs(rows) do n = n + 1 end
    return n
end

function Roster.reset()
    rows = {}
end


function Roster.oweWalkRest(npcId, seconds)
    walkRests[npcId] = seconds
end

function Roster.hasWalkRest(npcId)
    return walkRests[npcId] ~= nil
end


function Roster.takeWalkRest(npcId)
    local seconds = walkRests[npcId]
    walkRests[npcId] = nil
    return seconds
end


function Roster.forgetOwed()
    walkRests = {}
end


function Roster.started(npc, what)
    local row = Roster.row(npc)
    row.task, row.owner, row.restEnd, row.standDown, row.wants = what, what, nil, nil, nil
    walkRests[npc.id] = nil
end



function Roster.standDown(npc, hour, why)
    local row = Roster.row(npc)
    row.standDown, row.standDownWhy, row.restEnd, row.owner, row.wants = hour, why, nil, nil, nil
end



function Roster.othersAtRest(npcId, now, isFree)
    if WorkCounters.on then WorkCounters.add("roster.visit", Roster.count()) end
    local count = 0
    for id, row in pairs(rows) do
        if id ~= npcId and row.restEnd and row.restEnd > now and isFree(row.npc) then
            count = count + 1
        end
    end
    return count
end


function Roster.anotherAtRest(npcId, now)
    for id, row in pairs(rows) do
        if id ~= npcId and row.restEnd and row.restEnd > now then return true end
    end
    return false
end


function Roster.lines(now)
    local out = {}
    for _, row in pairs(rows) do
        local state
        if row.restEnd and row.restEnd > now then
            state = string.format("resting %.0f s more", row.restEnd - now)
        elseif row.standDown then
            state = "stood down (" .. tostring(row.standDownWhy) .. ")"
        elseif row.owner then
            state = "owned by " .. row.owner
        else
            state = "deciding"
        end
        out[#out + 1] = string.format("%s: %s", tostring(row.recordId), state)
    end
    table.sort(out)
    return out
end

return Roster
