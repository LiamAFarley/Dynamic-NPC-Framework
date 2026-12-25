





local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local ExternalAnimationDetector = require("scripts.ProceduralChatter.Shared.ExternalAnimationDetector")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")

local ExternalAnimationReservation = {}


local SEAT_TYPE_RADII = {
    stool = 35,
    barstool = 35,
    bench = 55,
    backed_chair = 45,
    single_seat_bench = 45,
    table_task_chair = 45,
}
local DEFAULT_RADIUS = 40


local externalReservations = {}

local function objId(obj)
    if not obj then return nil end
    return tostring(obj.id)
end

local function radiusForSeatType(seatType)
    return SEAT_TYPE_RADII[seatType] or DEFAULT_RADIUS
end

local function isActorValid(actor)
    if not actor then return false end
    return actor.enabled == true
end

local function releaseReservation(actorId)
    local reg = FurnitureRegistry.findByNpc(actorId)
    if reg and reg.ownerKind == "external" then FurnitureRegistry.releaseByNpc(actorId) end
    externalReservations[actorId] = nil
end

local function findNearestSeatForActor(actor, snap)
    local bestSeat, bestDistSq = nil, nil
    local actorPos = actor.position
    local actorId = tostring(actor.id)

    for _, obj in ipairs(snap.seats) do
        if SittingSeatUtils.isSeatObject(obj) then
            local seatType = SittingSeatUtils.inferSeatType(obj, {})
            local radius = radiusForSeatType(seatType)
            local dp = actorPos - obj.position
            local horizSq = dp.x * dp.x + dp.y * dp.y
            local vert = math.abs(dp.z)
            if horizSq <= radius * radius and vert <= radius * 0.85 then
                if not SittingSeatUtils.ensureSeatRegistered(obj) then

                else

                    local distSq = horizSq + vert * vert
                    local current = externalReservations[actorId]
                    local alreadyHere = current and current.objId and current.objId == objId(obj)
                    if alreadyHere or not bestSeat or distSq < bestDistSq then
                        bestSeat = obj
                        bestDistSq = distSq
                    end
                end
            end
        end
    end
    return bestSeat
end





function ExternalAnimationReservation.update(cell, snap)
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return end
    if ScheduleConfig.EXTERNAL_ANIMATION_RESERVATION_ENABLED == false then return end
    if not cell then return end

    local actors = {}

    for _, npc in ipairs(snap.npcs) do
        if isActorValid(npc) then
            table.insert(actors, npc)
        end
    end


    local seatedActorIds = {}
    for _, actor in ipairs(actors) do
        if ExternalAnimationDetector.isExternallyAnimated(actor) then
            local category = ExternalAnimationDetector.getExternalAnimationCategory(actor)
            if category == "seated" then
                seatedActorIds[tostring(actor.id)] = actor
            end
        end
    end


    for actorId, _ in pairs(externalReservations) do
        if not seatedActorIds[actorId] then
            releaseReservation(actorId)
        end
    end


    for actorId, actor in pairs(seatedActorIds) do
        local current = externalReservations[actorId]
        local seat = findNearestSeatForActor(actor, snap)
        if seat then
            local seatId = objId(seat)
            if not current or not current.objId or current.objId ~= seatId then

                releaseReservation(actorId)
                local claimed = FurnitureRegistry.claimExternalSlot(seat, actorId, "external_animation")
                if claimed then
                    externalReservations[actorId] = { objId = seatId, slotIndex = claimed.index }
                end
            end
        else
            releaseReservation(actorId)
        end
    end
end

function ExternalAnimationReservation.onDisabled()
    for actorId, _ in pairs(externalReservations) do
        releaseReservation(actorId)
    end
end

function ExternalAnimationReservation.resetRuntimeState()
    externalReservations = {}
end

return ExternalAnimationReservation
