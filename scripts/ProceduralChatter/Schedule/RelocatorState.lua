





local core                             = require('openmw.core')

local OccupancyTracker                 = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local NPCState                         = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore                    = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Config                           = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')

local RelocatorState                   = {}

















RelocatorState.graceTable              = {}


RelocatorState.pendingNavmeshRequests  = {}
RelocatorState.navmeshRequestSeq       = 0









RelocatorState.activeDepartures        = {}










RelocatorState.activeTransitions       = {}


RelocatorState.lostTrips               = {}


RelocatorState.arrivingNpcs            = {}









RelocatorState.activeExteriorTravels   = {}

RelocatorState.pendingExteriorReturns  = {}
RelocatorState.pendingInstantArrivals  = {}




RelocatorState.pendingAdmissions       = {}




RelocatorState.distanceArrivalGates    = {}


RelocatorState.playerCells             = {}
















RelocatorState.scheduleGraceTimers     = {}





RelocatorState.DEPARTURE_TIMEOUT       = 45
RelocatorState.ARRIVAL_TIMEOUT         = 60
RelocatorState.ESTIMATED_WALK_SPEED    = 230
RelocatorState.TEARDOWN_BUFFER         = 5.0
RelocatorState.PENDING_HANDOFF_TIMEOUT = 10.0
RelocatorState.NATIVE_PLACEMENT_DIST   = 192


RelocatorState.OPERATION_WATCHDOG_BUFFER = 10.0


RelocatorState.DEFAULT_GRACE_DURATION  = Config.SCHEDULE_GRACE_DURATION
RelocatorState.DEFAULT_EXIT_HOLD       = Config.SCHEDULE_EXIT_HOLD
RelocatorState.DEFAULT_TRAVEL_DURATION = Config.SCHEDULE_TRAVEL_DURATION





function RelocatorState.nextNavmeshRequestId(npcId)
    RelocatorState.navmeshRequestSeq = RelocatorState.navmeshRequestSeq + 1
    return string.format("%s:%d", tostring(npcId), RelocatorState.navmeshRequestSeq)
end





local operationSeq = 0




function RelocatorState.nextOperationId(kind, npcId, createdAt)
    operationSeq = operationSeq + 1
    return string.format("%s:%s:%s:%d",
        tostring(kind or "op"), tostring(npcId), tostring(createdAt or 0), operationSeq)
end



function RelocatorState.operationWindow(timeoutSeconds, now)
    local createdAt = now or 0
    local deadlineAt = createdAt + math.max(1.0, tonumber(timeoutSeconds) or 1.0)
    return createdAt, deadlineAt, deadlineAt + RelocatorState.OPERATION_WATCHDOG_BUFFER
end








function RelocatorState.gameHoursNow()
    local t = core.getGameTime()
    if t then return t / 3600 end
    return 0
end




function RelocatorState.blockEndAbsolute(endHour, hourOfDay, nowGameHours)
    local e = tonumber(endHour)
    local h = tonumber(hourOfDay)
    if not e or not h then return nil end
    local untilEnd
    if e >= 24 then
        untilEnd = 24 - h
        if untilEnd < 0 then untilEnd = untilEnd + 24 end
    else
        untilEnd = (e - h) % 24
    end
    return (nowGameHours or RelocatorState.gameHoursNow()) + untilEnd
end





function RelocatorState.mostRecentHourAbsolute(boundaryHour, hourOfDay, nowGameHours)
    local b = tonumber(boundaryHour)
    local h = tonumber(hourOfDay)
    if b == nil or h == nil then return nil end
    local diff = (h - (b % 24)) % 24
    return (nowGameHours or RelocatorState.gameHoursNow()) - diff
end















function RelocatorState.ensureScheduleGrace(npcId, destination, opts)
    if not npcId or not destination or destination == "" then return nil, false end
    local now = RelocatorState.gameHoursNow()
    opts = opts or {}
    local existing = RelocatorState.scheduleGraceTimers[npcId]
    if existing
        and string.lower(tostring(existing.destination)) == string.lower(tostring(destination))
        and (opts.blockToken == nil or existing.blockToken == nil
            or tostring(existing.blockToken) == tostring(opts.blockToken)) then
        return existing, false
    end
    local travelDuration = tonumber(opts.travelDuration) or RelocatorState.DEFAULT_TRAVEL_DURATION
    local blockEnd = RelocatorState.blockEndAbsolute(opts.blockEndHour, opts.hourOfDay, now)
    local graceEnd = now + travelDuration
    if blockEnd then
        graceEnd = math.min(graceEnd, blockEnd)
    end
    local record = {
        destination   = destination,
        blockToken    = opts.blockToken,
        dispatchTime  = now,
        travelDuration = travelDuration,
        exitHold      = tonumber(opts.exitHold) or RelocatorState.DEFAULT_EXIT_HOLD,
        blockEnd      = blockEnd,
        graceEnd      = graceEnd,
        allowInstant  = opts.allowInstant ~= false,
    }
    RelocatorState.scheduleGraceTimers[npcId] = record
    if Config.DEBUG_MODE then
        print(string.format(
            "[Relocator] grace timer %s npc=%s dest='%s' dispatch=%.2fh graceEnd=%.2fh allowInstant=%s",
            existing and "RESTARTED" or "started", tostring(npcId), tostring(destination),
            now, graceEnd, tostring(record.allowInstant)))
    end
    return record, true
end



function RelocatorState.exitHoldFor(npcId, destination)
    local record = RelocatorState.scheduleGraceTimers[npcId]
    if record and record.exitHold and (not destination or destination == ""
        or string.lower(tostring(record.destination)) == string.lower(tostring(destination))) then
        return record.exitHold
    end
    return RelocatorState.DEFAULT_EXIT_HOLD
end






function RelocatorState.isScheduleWindowOpen(boundaryHour, hourOfDay, graceDuration)
    if boundaryHour == nil then return true end
    local now = RelocatorState.gameHoursNow()
    local startAbs = RelocatorState.mostRecentHourAbsolute(boundaryHour, hourOfDay, now)
    if not startAbs then return true end
    return now < startAbs + (tonumber(graceDuration) or RelocatorState.DEFAULT_GRACE_DURATION)
end






function RelocatorState.mayForceInstant(npcId, normalizedDestination)
    if not npcId then return false, "no_npc" end
    if NPCState.isHostile(npcId) then
        return false, "hostile"
    end
    local record = RelocatorState.scheduleGraceTimers[npcId]
    if not record then
        return true, "no_grace_record"
    end
    if normalizedDestination and normalizedDestination ~= ""
        and string.lower(tostring(record.destination)) ~= string.lower(tostring(normalizedDestination)) then


        return true, "no_grace_record"
    end
    if record.allowInstant == false then
        return false, "allow_instant_false"
    end
    local now = RelocatorState.gameHoursNow()
    if record.graceEnd and now < record.graceEnd then
        return false, "grace_active"
    end
    return true, "grace_expired"
end






function RelocatorState.mayForceAfterSmoothAttempt(npcId, normalizedDestination)
    if not npcId then return false, "no_npc" end
    if NPCState.isHostile(npcId) then
        return false, "hostile"
    end
    local record = RelocatorState.scheduleGraceTimers[npcId]
    if not record then
        return true, "no_grace_record"
    end
    if normalizedDestination and normalizedDestination ~= ""
        and string.lower(tostring(record.destination)) ~= string.lower(tostring(normalizedDestination)) then
        return true, "no_grace_record"
    end
    if record.allowInstant == false then
        return false, "allow_instant_false"
    end
    return true, "smooth_attempt_exhausted"
end


function RelocatorState.getScheduleGrace(npcId)
    return RelocatorState.scheduleGraceTimers[npcId]
end










function RelocatorState.mayInstantPlace(npcId, normalizedDestination, observed, allowInstant, endpointProjection)
    if not npcId then return false, "no_npc" end
    if NPCState.isHostile(npcId) then
        return false, "hostile"
    end
    if allowInstant == false then
        return false, "allow_instant_false"
    end
    local record = RelocatorState.scheduleGraceTimers[npcId]
    if not record then
        return true, "no_grace_record"
    end
    if normalizedDestination and normalizedDestination ~= ""
        and string.lower(tostring(record.destination)) ~= string.lower(tostring(normalizedDestination)) then
        return true, "no_grace_record"
    end
    if record.allowInstant == false then
        return false, "allow_instant_false"
    end
    if endpointProjection then
        return true, "endpoint_projection"
    end
    local now = RelocatorState.gameHoursNow()
    if record.graceEnd and now < record.graceEnd then
        if observed == false then
            return true, "unobserved_placement"
        end
        return false, "grace_active"
    end
    return true, "grace_expired"
end

function RelocatorState.clearScheduleGrace(npcId, reason)
    if not npcId then return end
    if RelocatorState.scheduleGraceTimers[npcId] and Config.DEBUG_MODE then
        print(string.format("[Relocator] grace timer cleared npc=%s reason=%s",
            tostring(npcId), tostring(reason or "unknown")))
    end
    RelocatorState.scheduleGraceTimers[npcId] = nil
end




function RelocatorState.clearScheduleGraceFor(npcId, destination, reason)
    if not npcId then return end
    local record = RelocatorState.scheduleGraceTimers[npcId]
    if not record then return end
    if destination and destination ~= ""
        and string.lower(tostring(record.destination)) ~= string.lower(tostring(destination)) then
        return
    end
    RelocatorState.clearScheduleGrace(npcId, reason)
end

function RelocatorState.cancelPendingNavmeshForNpc(npcId)
    if not npcId then return end
    for reqId, req in pairs(RelocatorState.pendingNavmeshRequests) do
        if req and req.npcId == npcId then
            RelocatorState.pendingNavmeshRequests[reqId] = nil
        end
    end
end

function RelocatorState.setPendingInstantArrival(npcId, pending)
    RelocatorState.pendingInstantArrivals[npcId] = pending
    if pending then
        NPCState.beginScheduleHandoff(npcId, "instant")
    else
        NPCState.endScheduleHandoff(npcId, "instant")
    end
end


function RelocatorState.clearNpc(npcId)
    if not npcId then return end
    OccupancyTracker.releaseNpc(npcId)

    RelocatorState.graceTable[npcId] = nil
    RelocatorState.activeDepartures[npcId] = nil
    RelocatorState.activeTransitions[npcId] = nil
    RelocatorState.arrivingNpcs[npcId] = nil
    RelocatorState.activeExteriorTravels[npcId] = nil
    RelocatorState.pendingExteriorReturns[npcId] = nil
    RelocatorState.pendingInstantArrivals[npcId] = nil
    NPCState.endScheduleHandoff(npcId)
    RelocatorState.pendingAdmissions[npcId] = nil
    RelocatorState.distanceArrivalGates[npcId] = nil
    RelocatorState.scheduleGraceTimers[npcId] = nil
    RelocatorState.cancelPendingNavmeshForNpc(npcId)




    PCIntentStore.clearScheduleMovementKeys(npcId)
    PCIntentStore.clearKey(npcId, 'scheduleWander')
end


function RelocatorState.resetRuntimeState()
    for _, rows in ipairs({ RelocatorState.graceTable, RelocatorState.pendingNavmeshRequests,
        RelocatorState.activeDepartures, RelocatorState.activeTransitions, RelocatorState.arrivingNpcs,
        RelocatorState.activeExteriorTravels, RelocatorState.pendingExteriorReturns,
        RelocatorState.pendingInstantArrivals, RelocatorState.pendingAdmissions,
        RelocatorState.distanceArrivalGates, RelocatorState.scheduleGraceTimers,
        RelocatorState.playerCells, RelocatorState.lostTrips }) do
        for id in pairs(rows) do rows[id] = nil end
    end
end

return RelocatorState
