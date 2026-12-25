
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")




local util = require('openmw.util')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local DestinationResolver = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local PCIntentStore = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')

local ScheduleRelocationHelper = {}

local function dbg(fmt, ...)
    PCLog.debug("[ScheduleRelocationHelper] " .. fmt, ...)
end

local function warn(fmt, ...)
    PCLog.warn("[ScheduleRelocationHelper] " .. fmt, ...)
end


local function isObjValid(npc)
    return Utils.isObjValid(npc)
end


local function getScheduler()
    return require("scripts.ProceduralChatter.Schedule.Scheduler")
end


local function positionFromProfile(pos)
    if type(pos) ~= "table" then return nil end
    if pos.x then return util.vector3(pos.x or 0, pos.y or 0, pos.z or 0) end
    return util.vector3(pos[1] or 0, pos[2] or 0, pos[3] or 0)
end

local function rotationFromYaw(yaw)
    if tonumber(yaw) == nil then return nil end
    return util.transform.rotateZ(tonumber(yaw))
end

local function scheduleProfileContext(npc, recordId)
    return {
        actor = npc,
        actorRecordId = string.lower(tostring(recordId or (npc and npc.recordId) or "")),
        cell = npc and npc.cell,
        subsystem = "schedule",
    }
end

function ScheduleRelocationHelper.resolveExteriorAnchor(npc, recordId, anchorId)
    if not anchorId then return nil end
    local anchor = ProfileResolver.getExteriorAnchor(scheduleProfileContext(npc, recordId), anchorId)
    if type(anchor) ~= "table" or not anchor.position then return nil end
    local pos = positionFromProfile(anchor.position)
    if not pos then return nil end
    return {
        id = anchorId,
        cell = anchor.cell,
        position = pos,
        rotation = rotationFromYaw(anchor.yaw),
        wanderPackage = anchor.wanderPackage,
    }
end



function ScheduleRelocationHelper.exteriorAnchorKey(details)
    return tostring(details.exteriorAnchorId) .. "@" .. tostring(details.blockToken or details.timeBlock)
end




function ScheduleRelocationHelper.exteriorAnchorSettleDistance(anchor)
    local wp = anchor.wanderPackage
    local radius = 0
    if type(wp) == "table" and string.lower(tostring(wp.type or "wander")) ~= "static" then
        radius = tonumber(wp.radius or wp.distance) or 0
    end
    return math.max(96, radius + 160)
end



function ScheduleRelocationHelper.exteriorAnchorMovePending(npc, recordId, details)
    if not (details and details.exteriorAnchorId) then return false end
    local wander = PCIntentStore.getKey(npc.id, "scheduleWander")
    if type(wander) == "table" and wander.anchorKey == ScheduleRelocationHelper.exteriorAnchorKey(details) then
        return false
    end
    local anchor = ScheduleRelocationHelper.resolveExteriorAnchor(npc, recordId, details.exteriorAnchorId)
    if not anchor then return false end
    return (npc.position - anchor.position):length() > ScheduleRelocationHelper.exteriorAnchorSettleDistance(anchor)
end

function ScheduleRelocationHelper.getExteriorNativeTarget(npc, recordId, anchorId)
    local anchor = ScheduleRelocationHelper.resolveExteriorAnchor(npc, recordId, anchorId)
    if anchor then
        return anchor.cell, anchor.position, anchor.rotation, anchor
    end
    local override = ProfileResolver.getNativePositionOverride(scheduleProfileContext(npc, recordId))
    if type(override) == "table" and override.position then
        local pos = positionFromProfile(override.position)
        local rot = rotationFromYaw(override.yaw)
        return override.cell, pos, rot, override
    end
    local originCell, originPos, originRot = NPCState.loadNativeOrigin(npc)
    local targetPos = originPos or JSONScheduleManager.getBaseExteriorPos(recordId)
    return originCell, targetPos, originRot, nil
end

function ScheduleRelocationHelper.buildExteriorReturnOptions(anchorOrNative)
    local opts = { exterior = true }
    local wp = type(anchorOrNative) == "table" and anchorOrNative.wanderPackage or nil
    if type(wp) == "table" then
        local kind = string.lower(tostring(wp.type or "wander"))
        if kind == "static" then
            opts.static = true
            opts.wanderPackage = {
                type = "Wander",
                distance = 0,
                duration = tonumber(wp.duration) or 0,
                idle = WanderPackage.copyIdle(wp.idle),
                isRepeat = wp.isRepeat ~= false,
            }
        elseif kind == "wander" or kind == "idle" then
            opts.wanderPackage = {
                type = "Wander",
                distance = tonumber(wp.radius or wp.distance) or (kind == "idle" and 0 or 0),
                duration = tonumber(wp.duration) or 0,
                idle = WanderPackage.copyIdle(wp.idle),
                isRepeat = wp.isRepeat ~= false,
            }
        end
    end
    return opts
end







function ScheduleRelocationHelper.buildGraceOptions(assignDetails, hourOfDay, dayIndex)
    local details = type(assignDetails) == "table" and assignDetails or {}
    local blockToken = nil
    if details.timeBlock then
        blockToken = tostring(dayIndex or "?") .. ":" .. tostring(details.timeBlock)
    end
    return {
        allowInstant = details.allowInstant ~= false,
        exitHold = tonumber(details.exitHold),
        travelDuration = tonumber(details.travelDuration),
        blockEndHour = details.endHour,
        hourOfDay = hourOfDay,
        blockToken = blockToken,
    }
end






function ScheduleRelocationHelper.departureWindowStartHour(recordId, dayIndex, hour, cellName)
    if not recordId or recordId == "" then return nil end
    local d, h = dayIndex or TimeService.getDayIndex(), hour or TimeService.getHour()
    local lastEnded
    if cellName and cellName ~= "" then
        lastEnded = JSONScheduleManager.getLastEndedInteriorAssignmentForCell(recordId, cellName, d, h)
    else
        lastEnded = JSONScheduleManager.getLastEndedInteriorAssignment(recordId, d, h)
    end
    if lastEnded and lastEnded.endHour ~= nil then return lastEnded.endHour, lastEnded end

    if cellName and ScheduleUtils.parseExteriorGridIdentity(cellName) then
        return JSONScheduleManager.getGapStartHour(recordId, d, h)
    end
    return nil
end




function ScheduleRelocationHelper.departureSmoothWindowOpen(recordId, dayIndex, hour, graceDuration, cellName)
    local boundaryHour, ended = ScheduleRelocationHelper.departureWindowStartHour(recordId, dayIndex, hour, cellName)
    return RelocatorState.isScheduleWindowOpen(boundaryHour, hour or TimeService.getHour(),
        graceDuration or ended and ended.graceDuration)
end



function ScheduleRelocationHelper.arrivalSmoothWindowOpen(assignDetails, hour, graceDuration)
    local startHour = type(assignDetails) == "table" and assignDetails.startHour or nil
    return RelocatorState.isScheduleWindowOpen(startHour, hour or TimeService.getHour(), graceDuration)
end





function ScheduleRelocationHelper.graceDestinationForExteriorTarget(recordId, anchorOrNative, originCell)
    if type(anchorOrNative) == "table" then
        local identity = ScheduleUtils.canonicalIdentityString(anchorOrNative.cell)
        if identity then return identity end
    end
    local identity = ScheduleUtils.canonicalIdentityString(originCell)
    if identity then return identity end
    return ScheduleUtils.canonicalIdentityString(JSONScheduleManager.getBaseExterior(recordId))
end

function ScheduleRelocationHelper.buildInteriorDest(npc, targetCell, label, doorScanner, doorSnapshot)
    local dest = { destCellName = targetCell, label = label or "JSON Reconcile" }
    local scanner = doorScanner or npc
    DestinationResolver.primeDoorCacheFromNpcCell(scanner, doorSnapshot)
    local d = DestinationResolver.findDoorByDestCell(scanner, targetCell, doorSnapshot)
    if d then
        dest = d
        dest.label = label or "JSON Reconcile"
    end
    return dest
end




function ScheduleRelocationHelper.returnWindowOpen(source, details, hour, projection)
    if not source then return false end
    if details and details.startHour and not details.isContinuation
        and details.startHour % 24 ~= source.endHour % 24 then return false end
    local duration = tonumber((details or source).graceDuration) or RelocatorState.DEFAULT_GRACE_DURATION
    if projection and projection.endAbsHours and source.endAbs then
        return projection.endAbsHours - source.endAbs < duration
    end
    return RelocatorState.isScheduleWindowOpen(source.endHour, hour, duration)
end

function ScheduleRelocationHelper.buildExteriorReturnDest(npc, recordId, playerCell, dayIndex, hour, doorScanner,
                                                          assignDetails, doorSnapshot, waitProjection)
    if not isObjValid(npc) then return nil end
    local scanner = doorScanner or npc
    local details = assignDetails
    if details == nil then
        local _, _, queried = JSONScheduleManager.getCurrentAssignment(recordId, dayIndex, hour)
        details = queried
    end
    local anchorId = details and details.exteriorAnchorId or nil

    local originCell, targetPos, originRot, anchor = ScheduleRelocationHelper.getExteriorNativeTarget(npc, recordId,
        anchorId)
    if not targetPos then return nil end

    local targetCellName = originCell or ""
    if targetCellName == "" then
        targetCellName = playerCell and (playerCell.name or "") or ""
    end
    local returnOpts = ScheduleRelocationHelper.buildExteriorReturnOptions(anchor)

    local dest = {
        destCellName = targetCellName,
        isReturn = true,
        exterior = true,
        exteriorAnchorId = anchorId,
        wanderPackage = returnOpts.wanderPackage,
        static = returnOpts.static,
        doorInsidePos = targetPos,
        doorInsideRot = originRot,
        originCellName = originCell,
    }

    local source = nil
    if waitProjection and waitProjection.lastEndedInterior then




        source = waitProjection.lastEndedInterior
    else
        source = JSONScheduleManager.getLastEndedInteriorAssignment(recordId, dayIndex, hour)
    end
    if source then
        dest.sourceCellName = source.cellName
        dest.sourceTimeBlock = source.timeBlock
    end

    local sourceFresh = ScheduleRelocationHelper.returnWindowOpen(source, details, hour, waitProjection)
    if source and sourceFresh and source.cellName then
        local sourceDest = nil
        DestinationResolver.primeDoorCacheFromNpcCell(scanner, doorSnapshot)
        sourceDest = DestinationResolver.findDoorByDestCell(scanner, source.cellName, doorSnapshot)
        if sourceDest then
            dest.doorExteriorPos = DestinationResolver.findStreetLanding(sourceDest, source.cellName)
            dest.exteriorCellName = sourceDest.exteriorCellName
        end
    end

    dbg(
        "exterior return dest npc=%s (%s) targetCell='%s' source='%s' block=%s fresh=%s doorExteriorPos=%s targetPos=%s",
        tostring(npc.id), tostring(recordId), tostring(targetCellName),
        tostring(source and source.cellName or "nil"),
        tostring(source and source.timeBlock or "nil"),
        tostring(source and source.isFreshEndHour or false),
        tostring(dest.doorExteriorPos), tostring(targetPos))

    return dest
end

local function latestAssignment(recordId, dayIndex, hour)
    if not recordId then return nil, nil, nil end
    return JSONScheduleManager.getCurrentAssignment(recordId,
        dayIndex or TimeService.getDayIndex(), hour or TimeService.getHour())
end

function ScheduleRelocationHelper.retargetQueuedNpcForCurrentSchedule(npcId, npcRef, recordId, playerCell, dayIndex, hour,
                                                                       targetCell, targetType, Relocator,
                                                                       assignDetails, doorSnapshot, waitProjection)
    if not Relocator.isQueued(npcId) then return false end




    local latestCell, latestType, latestDetails = latestAssignment(recordId, dayIndex, hour)
    targetCell = latestCell
    targetType = latestType
    assignDetails = latestDetails
    local hasLiveNpc = isObjValid(npcRef)
    local doorScanner = npcRef
    if not hasLiveNpc then
        local world = require('openmw.world')
        doorScanner = world.players[1]
    end
    if not hasLiveNpc then
        npcRef = { id = npcId, recordId = recordId }
    end

    local details = assignDetails
    if details == nil then
        local _, _, queried = JSONScheduleManager.getCurrentAssignment(recordId, dayIndex, hour)
        details = queried
    end

    local Scheduler = getScheduler()
    if targetCell and targetType == "interior" then
        OccupancyTracker.reserve(targetCell, npcId)



        local queued = RelocatorState.graceTable[npcId]
        local queuedDest = queued and queued.dest
        local dest
        if queuedDest and not queuedDest.isReturn and queuedDest.doorInsidePos
            and ScheduleUtils.sameCellIdentity(queuedDest.destCellName, targetCell) then
            dest = {}
            for k, v in pairs(queuedDest) do dest[k] = v end
            dest.label = "JSON Reconcile Queued Retarget"
        else
            dest = ScheduleRelocationHelper.buildInteriorDest(npcRef, targetCell, "JSON Reconcile Queued Retarget",
                doorScanner, doorSnapshot)
        end
        Scheduler.registerAssignment(npcId, "JSONSchedule", dest, hasLiveNpc and npcRef or nil)
        dbg("queued retarget npc=%s (%s) -> interior '%s'",
            tostring(npcId), tostring(recordId), tostring(targetCell))


        local projectedInstant = waitProjection and waitProjection.endpointIsInteriorLate
            and (details == nil or details.allowInstant ~= false)
        if not projectedInstant then
            RelocatorState.ensureScheduleGrace(npcId, ScheduleUtils.canonicalIdentityString(targetCell),
                ScheduleRelocationHelper.buildGraceOptions(details, hour, dayIndex))
        end
        Relocator.redirectToCell(npcId, dest)
        return true
    end

    local exteriorDest = ScheduleRelocationHelper.buildExteriorReturnDest(npcRef, recordId, playerCell, dayIndex, hour,
        doorScanner, details, doorSnapshot, waitProjection)
    if not exteriorDest then
        warn("queued retarget FAIL npc=%s (%s) exterior return has no native target",
            tostring(npcId), tostring(recordId))
        return true
    end

    if Scheduler.getAssignment(npcId) then
        Scheduler.clearAssignment(npcId, "queued_exterior_return")
    end







    local playerIdentity = nil
    if playerCell and playerCell.isExterior then
        playerIdentity = ScheduleUtils.cellIdentity(playerCell)
    end
    if playerIdentity then




        exteriorDest.destCellName = playerIdentity
    end

    dbg("queued retarget npc=%s (%s) -> exterior door return '%s' door=%s",
        tostring(npcId), tostring(recordId), tostring(exteriorDest.destCellName),
        tostring(exteriorDest.doorExteriorPos))
    local destIdentity = ScheduleUtils.canonicalIdentityString(exteriorDest.destCellName)
        or ScheduleRelocationHelper.graceDestinationForExteriorTarget(recordId, nil,
            exteriorDest.originCellName)
    local sourceAllowsInstant = not waitProjection or not waitProjection.lastEndedInterior
        or waitProjection.lastEndedInterior.allowInstant ~= false
    local projectedReturn = waitProjection
        and ((waitProjection.endpointIsInteriorEnd and sourceAllowsInstant)
            or waitProjection.endpointMode == "exterior_gap")
    if not projectedReturn then
        local graceOptions = ScheduleRelocationHelper.buildGraceOptions(details, hour, dayIndex)
        if waitProjection and waitProjection.lastEndedInterior
            and waitProjection.lastEndedInterior.allowInstant == false then
            graceOptions.allowInstant = false
        end
        RelocatorState.ensureScheduleGrace(npcId, destIdentity, graceOptions)
    end
    Relocator.redirectToCell(npcId, exteriorDest)
    return true
end

function ScheduleRelocationHelper.executeInteriorEvictDispatch(npc, npcId, dest, allowSmooth, dispatchOpts)
    local Scheduler = getScheduler()
    Scheduler.registerAssignment(npcId, "JSONSchedule", dest, npc)
    local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")
    if allowSmooth then
        Relocator.dispatchSmooth(npc, dest, "JSONSchedule", dispatchOpts)
    else
        local placed = Relocator.dispatch(npc, dest, "JSONSchedule", dispatchOpts)
        if placed == false and dispatchOpts and dispatchOpts.endpointProjection then



            Relocator.dispatchSmooth(npc, dest, "JSONSchedule", dispatchOpts)
        end
    end
end

return ScheduleRelocationHelper
