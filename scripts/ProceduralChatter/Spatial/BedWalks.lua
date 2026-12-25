












local core = require('openmw.core')
local self = require('openmw.self')
local util = require('openmw.util')
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureRouteScorer = require("scripts.ProceduralChatter.Shared.FurnitureRouteScorer")
local SleepSeat = require("scripts.ProceduralChatter.Shared.SleepSeat")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local BedWalks = {}

local function vec(p) return util.vector3(p.x, p.y, p.z) end



local function bakedPoints(result, sleepSeat)
    local payload = result and result.status == "valid" and result.payload
    if not payload then return nil end
    if payload.interaction == "sleep" then
        local points = {}
        for i, exit in ipairs(payload.exits) do points[i] = exit.position end
        return points
    end
    if sleepSeat and not SleepSeat.canSleepIn(payload) then return nil end
    local winner = payload.winner and payload.winner.position or payload.exit
    return winner and { winner } or nil
end

local function bakedById(results)
    local byId = {}
    for _, result in ipairs(results or {}) do
        if result.identity then byId[tostring(result.identity)] = result end
    end
    return byId
end


local function walkTo(npc, points, entitled)
    local from = npc.position
    local order = {}
    for i, p in ipairs(points) do
        local dx, dy, dz = p.x - from.x, p.y - from.y, p.z - from.z
        order[i] = { pos = vec(p), d = dx * dx + dy * dy + dz * dz, index = i }
    end
    table.sort(order, function(a, b)
        if a.d ~= b.d then return a.d < b.d end
        return a.index < b.index
    end)
    for _, point in ipairs(order) do
        local ids, lengths = FurnitureRouteScorer.rankPoints(npc, { { id = point.index, pos = point.pos } }, entitled)
        if ids[1] then return lengths[ids[1]] end
    end
    return nil
end




function BedWalks.answer(question, results)
    local t = FrameTiming.mark()
    local baked = bakedById(results)
    local function points(entry, sleepSeat)
        if entry.points then return entry.points end
        if entry.point then return { entry.point } end
        return bakedPoints(baked[tostring(entry.id)], sleepSeat)
    end
    local bedPoints, seatPoints = {}, {}
    for i, bed in ipairs(question.beds or {}) do bedPoints[i] = points(bed, false) end
    for i, seat in ipairs(question.seats or {}) do seatPoints[i] = points(seat, true) end
    local cellKey = SpatialIdentity.normalizeCellKey(self.cell)
    local seekers = 0
    for _, sleeper in ipairs(question.sleepers or {}) do if sleeper.seats then seekers = seekers + 1 end end
    local sleepers = {}
    for _, sleeper in ipairs(question.sleepers or {}) do
        local npc = sleeper.npc
        if npc:isValid() and SpatialIdentity.normalizeCellKey(npc.cell) == cellKey then
            local beds, seats = {}, {}
            for _, index in ipairs(sleeper.beds or {}) do
                local length = bedPoints[index] and #bedPoints[index] > 0
                    and walkTo(npc, bedPoints[index], sleeper.entitled)
                if length then beds[#beds + 1] = { id = question.beds[index].id, length = length } end
            end
            local asked = 0
            for _, index in ipairs(sleeper.seats or {}) do
                if asked >= ScheduleConfig.SIT_SHORTLIST_SIZE and #seats >= seekers then break end
                local length = seatPoints[index] and walkTo(npc, seatPoints[index], sleeper.entitled)
                if seatPoints[index] then asked = asked + 1 end
                if length then seats[#seats + 1] = { id = question.seats[index].id, length = length } end
            end
            table.sort(seats, function(a, b) return a.length < b.length end)
            sleepers[#sleepers + 1] = { id = sleeper.id, beds = beds, seats = seats }
        end
    end
    FrameTiming.part("bed.walks", t)
    return { askId = question.askId, cellKey = question.cellKey, sleepers = sleepers }
end


local pending = nil


function BedWalks.ask(question, now)
    pending = { question = question, askedAt = now }
end


function BedWalks.update(ready, now, wait)
    if not pending then return end
    if not ready() and now - pending.askedAt < wait then return end
    local question = pending.question
    pending = nil
    core.sendGlobalEvent("PC_BedWalks", BedWalks.answer(question, nil))
end

function BedWalks.reset()
    pending = nil
end

return BedWalks
