
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local world = require('openmw.world')
local types = require('openmw.types')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local Profiles = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Time = require('scripts.ProceduralChatter.Shared.TimeService')
local Schedules = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local ScheduleRelocationHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Policy = {}

function Policy.isObserved(npc)
    return require('scripts.ProceduralChatter.Shared.ScheduleObservation').isObserved(npc)
end

function Policy.blocked(npc, cellKey, day, hour)
    if npc and require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').owns(npc.id) then return 'journey_owned' end
    if Block.isBlocked(npc.id) then return "foreign_control" end
    local Relocator = require('scripts.ProceduralChatter.Schedule.Relocator')
    local player = world.players[1]
    if types.Actor.isDead(npc) or NPCState.isHostile(npc.id) then return 'hostile_or_dead' end
    if Relocator.isExternalControlSuspended(npc.id) then return 'external_ai' end
    if not Registry.canEnable(npc) then return 'external_disable' end
    if Blacklist.isCompanion(npc) or Blacklist.isScheduleBlacklisted(npc, player)
        or (player and Blacklist.isQuestLocked(npc, player)) then return 'policy' end
    if Blacklist.isCellBlacklisted(cellKey, 'schedule') then return 'destination_policy' end
    if not Profiles.isSubsystemEnabled({ actor = npc, actorRecordId = npc.recordId,
        cellName = cellKey, dayIndex = day, hour = hour, subsystem = 'schedule' }) then
        return 'profile'
    end





    if ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell),cellKey) then
        local intents=Intents.get(npc.id)
        if intents.convPartner or intents.convReturn or intents.sequenceAction or intents.seatedSequence
            or intents.sequenceReturn then return 'local_busy_guard' end
    end
    return nil
end

function Policy.flight(npc, cellKey)
    local R = require('scripts.ProceduralChatter.Schedule.Relocator')
    local id = npc.id

    if R.isWaiting(id) then return false, false end
    local any = R.isQueued(id) or R.isAdmissionPending(id) or R.isDeparting(id)
        or R.isDistanceArrivalGated(id) or R.isFinishingArrival(id) or R.isInExteriorTravel(id)
    local same = R.isInTransitToCell(id, cellKey) or R.hasCorrelatedInboundOperation(id, cellKey)
    local intents = Intents.get(id)
    local walk = intents.pendingArrivalWalk
    local durableDestination = intents.scheduleDeparture and intents.scheduleDeparture.destCellName
        or intents.pendingExteriorTravel and intents.pendingExteriorTravel.targetCell

    local carried = R.isDeparting(id) or R.isInExteriorTravel(id) or Policy.isObserved(npc)
    if durableDestination and carried then
        any = true
        if ScheduleUtils.sameCellIdentity(durableDestination, cellKey) then same = true end
    end
    if intents.pendingTransitionWalk and carried then any = true end
    if walk and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), cellKey) then same = true end
    local row = Registry.get(id)
    local activeDestination = R.getActiveOperationDestination(id)
        or R.getDirectTeleportDestination(id) or durableDestination
    if any and not same and not activeDestination and row and row.walkDestination then
        same = ScheduleUtils.sameCellIdentity(row.walkDestination, cellKey)
    end
    return any or same, same
end

function Policy.keepSmooth(npc, snap, cellKey)
    local any, same = Policy.flight(npc, cellKey)


    if any or same then
        PCLog.debug('[BackgroundSchedule] keepSmooth npc=%s flight=%s/%s -> true (in-flight)',
            tostring(npc.recordId), tostring(any), tostring(same))
        return true
    end
    local details = snap.details
    local day, hour = Time.getDayIndex(), Time.getHour()





    local departureOpen = ScheduleRelocationHelper.departureSmoothWindowOpen(
        npc.recordId, day, hour, nil, ScheduleUtils.cellIdentity(npc.cell))
    local arrivalOpen = details ~= nil
        and ScheduleRelocationHelper.arrivalSmoothWindowOpen(details, hour, details.graceDuration)
        or false
    local isStartHour = details ~= nil and details.isStartHour == true
    local ended = Schedules.getLastEndedInteriorAssignment(npc.recordId, day, hour)
    local isFreshEndHour = ended ~= nil and ended.isFreshEndHour == true















    local windowOpen
    if details then
        windowOpen = arrivalOpen
    else
        windowOpen = departureOpen
    end
    local observed = Policy.isObserved(npc)
    local playerInDest = ScheduleUtils.playerIsInCell(cellKey)
    local keep = windowOpen and (observed or playerInDest)
    PCLog.debug('[BackgroundSchedule] keepSmooth npc=%s startHour=%s freshEndHour=%s departureWindow=%s arrivalWindow=%s observed=%s playerInDest=%s flight=%s/%s -> %s',
        tostring(npc.recordId), tostring(isStartHour), tostring(isFreshEndHour),
        tostring(departureOpen), tostring(arrivalOpen), tostring(observed),
        tostring(playerInDest), tostring(any), tostring(same), tostring(keep))
    return keep
end

return Policy
