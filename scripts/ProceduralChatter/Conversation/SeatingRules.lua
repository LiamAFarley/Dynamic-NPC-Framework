

local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")

local SeatingRules = {}

local SIDE_BY_SIDE_DISTANCE = 200

function SeatingRules.actorLooksSitting(actor)
    if not actor then return false end
    if actor.id and NPCState.isSitting(actor.id) then return true end
    if actor.id and PCIntentStore.hasKey(actor.id, "assignedSeat") then return true end
    local Config = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
    if Config.SITTING_GLOBAL_ENABLED == false then
        return require("scripts.ProceduralChatter.Managers.Blacklist").isSdpStaticSittingNpc(actor)
    end
    return false
end

function SeatingRules.actorHasSeatIntent(actor)
    if not actor or not actor.id then return false end
    return PCIntentStore.hasKey(actor.id, "assignedSeat")
end


function SeatingRules.actorIsSeatedForConversation(actor)
    return SeatingRules.actorLooksSitting(actor) or SeatingRules.actorHasSeatIntent(actor)
end

function SeatingRules.inferSeatTypeFromIntent(seat)
    if not seat then return nil end
    if seat.seatType then return seat.seatType end
    return require("scripts.ProceduralChatter.Shared.FurnitureProfileFallbacks").seatTypeFromName(seat.stoolRecordId)
end

function SeatingRules.getActorSeatType(actor)
    if not actor or not actor.id then return nil end
    local seat = PCIntentStore.getKey(actor.id, "assignedSeat")
    return SeatingRules.inferSeatTypeFromIntent(seat)
end

function SeatingRules.isStoolSeatType(seatType)
    return seatType == "stool" or seatType == "barstool"
end

function SeatingRules.isChairBenchSeatType(seatType)
    return seatType == "backed_chair" or seatType == "bench" or seatType == "single_seat_bench"
end

function SeatingRules.areSeatsFacingSameDirection(actor1, actor2)
    if not actor1 or not actor2 then return false end
    local seat1 = PCIntentStore.getKey(actor1.id, "assignedSeat")
    local seat2 = PCIntentStore.getKey(actor2.id, "assignedSeat")
    local yaw1 = seat1 and seat1.facingYaw
    local yaw2 = seat2 and seat2.facingYaw
    if not yaw1 or not yaw2 then return false end
    local diff = yaw1 - yaw2
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return math.abs(diff) < (math.pi / 2)
end

function SeatingRules.areSeatsSideBySide(actor1, actor2)
    if not actor1 or not actor2 then return false end
    if (actor1.position - actor2.position):length() >= SIDE_BY_SIDE_DISTANCE then
        return false
    end
    return SeatingRules.areSeatsFacingSameDirection(actor1, actor2)
end

function SeatingRules.computeSeatedRotationMode(selfActorObj, partnerActorObj)
    local selfSeatType = SeatingRules.getActorSeatType(selfActorObj)

    if SeatingRules.isStoolSeatType(selfSeatType) then


        if not SeatingRules.actorIsSeatedForConversation(partnerActorObj) then return "free" end
        return SeatingRules.areSeatsSideBySide(selfActorObj, partnerActorObj) and "cap35" or "free"
    end

    if SeatingRules.isChairBenchSeatType(selfSeatType) then
        return "cap10"
    end


    return "cap10"
end

return SeatingRules
