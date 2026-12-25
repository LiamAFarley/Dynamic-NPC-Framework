

local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local DestinationResolver = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleLifecycleHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
local ScheduleRelocationHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
local isObjValid = Support.isObjValid
local dbg = Support.dbg
local warn = Support.warn
local lookupActorFromIndex = Support.lookupActorFromIndex

local AdmissionPlacement = {}

function AdmissionPlacement.run(op)
    local ctx = op.ctx
    local playerCell = op.playerCell
    local dayIndex = op.dayIndex
    local hour = op.hour
    local forceInstant = op.forceInstant
    local waitContext = op.waitContext
    local cellName = op.cellName
    local cellIsExterior = op.cellIsExterior
    local cellDisplayName = op.cellDisplayName
    local loRawPlayerCellName = op.loRawPlayerCellName
    local Relocator = op.Relocator
    local player = op.player
    local endpointProjectionFor = op.endpointProjectionFor
    local doorSnapshotFor = op.doorSnapshotFor
    local npcId = op.npcId
    local npcRef = op.npcRef
    local recordId = op.recordId
    local targetCell = op.targetCell
    local targetType = op.targetType
    local assignDetails = op.assignDetails
    local state = op.state
    local isSleepingOrWaking = op.isSleepingOrWaking
    local actorIndex = op.actorIndex
    local debugLog = op.debugLog
    local admitCandidates = op.admitCandidates
    local missingScheduled = op.missingScheduled
    local Scheduler = op.Scheduler







    local endpointProjection = endpointProjectionFor(recordId)

    local source = endpointProjection and endpointProjection.lastEndedInterior
        or cellIsExterior and JSONScheduleManager.getLastEndedInteriorAssignment(recordId, dayIndex, hour) or nil
    local projectedEndpointPlacement = endpointProjection
        and (endpointProjection.endpointIsInteriorLate
            or endpointProjection.endpointIsInteriorEnd
            or endpointProjection.endpointMode == "exterior_gap")
    local inArrivalWindow = assignDetails ~= nil and assignDetails.startHour ~= nil
        and ScheduleRelocationHelper.arrivalSmoothWindowOpen(assignDetails, hour, assignDetails.graceDuration)
    local correctiveLate = (waitContext and projectedEndpointPlacement)
        or (not waitContext and assignDetails ~= nil and not inArrivalWindow)
    correctiveLate = correctiveLate == true
        and not Relocator.isInTransit(npcId)
        and not (Relocator.isFinishingArrival(npcId))
    local admissionMode = correctiveLate and "corrective_late" or "natural_boundary"


    local missingReason = "Not In Cell"
    if ctx.knownNpcs[npcId] and not ctx.knownNpcs[npcId].enabled then
        missingReason = "Disabled/Invisible"
    end
    if Relocator.isQueued(npcId) then
        missingReason = "Queued in GraceTable"
        if Relocator.isArrivalDelayed(npcId) then
            missingReason = "Waiting for Arrival Timer"
        end
    elseif Relocator.isDeparting(npcId) then
        missingReason = "Departing/Transitioning"
    end

    dbg("ADMIT CANDIDATE npc=%s (%s) into '%s' startHour=%s block=%s missingReason=%s",
        tostring(npcId), recordId, cellName,
        tostring(assignDetails and assignDetails.isStartHour or false),
        tostring(assignDetails and assignDetails.timeBlock or "nil"), missingReason)
    dbg("ADMIT mode npc=%s (%s) mode=%s", tostring(npcId), recordId, admissionMode)

    if debugLog then
        admitCandidates[#admitCandidates + 1] = string.format("%s (%s)", tostring(npcId), recordId)
        missingScheduled[#missingScheduled + 1] = {
            id     = npcId,
            record = recordId,
            reason = missingReason,
            npc    = npcRef
        }
    end




    if isSleepingOrWaking then
        local SleepManager = require("scripts.ProceduralChatter.Managers.SleepManager")
        SleepManager.clearForScheduleRelocation(npcId, npcRef)
        local resolved = lookupActorFromIndex(actorIndex, npcId, npcRef)
        if not isObjValid(resolved) then
            warn("ADMIT FAIL npc=%s (%s) unable to resolve actor after sleep clear",
                tostring(npcId), recordId)
            return
        end
        npcRef = resolved
        ctx.knownNpcs[npcId] = npcRef
        state = NPCState.get(npcId)
        dbg("ADMIT cleared sleep for schedule takeover npc=%s (%s)",
            tostring(npcId), recordId)
    end

    if state == "conversation" then
        if not NPCState.isInTransit(npcId) and not NPCState.isScheduled(npcId) then
            ScheduleLifecycleHelper.preemptNpcForSchedule(npcRef, "reconcileAdmit")
        end
    end
    if not (isObjValid(npcRef)
            and ScheduleUtils.sameCellIdentity(NPCState.currentCellNameForProfile(npcRef), cellName)) then
        ScheduleLifecycleHelper.dropConversationReturn(npcId)
    end

    if cellIsExterior then



        local originCellA, fallbackPos, originRot, anchorOrNative = ScheduleRelocationHelper.getExteriorNativeTarget(
            npcRef, recordId, assignDetails and assignDetails.exteriorAnchorId)
        dbg("ADMIT dispatch npc=%s originCell='%s' originPos=%s fallbackPos=%s targetCell='%s'",
            tostring(npcId), tostring(originCellA), tostring(fallbackPos), tostring(fallbackPos), tostring(cellName))
        if originCellA and originCellA ~= ""
            and not ScheduleUtils.sameCellIdentity(originCellA, cellName)
            and (loRawPlayerCellName == "" or string.lower(originCellA) ~= loRawPlayerCellName) then
            dbg("ADMIT skip npc=%s (%s) native exterior '%s' != current '%s'",
                tostring(npcId), recordId, tostring(originCellA), tostring(cellDisplayName))
            return
        end
        if fallbackPos then
            local liveNpc = lookupActorFromIndex(actorIndex, npcId, npcRef)
            if isObjValid(liveNpc) then



                if Relocator.isArrivalWalkTo(npcId, fallbackPos) then
                    dbg("ADMIT hold arrival walk npc=%s (%s) -> %s",
                        tostring(npcId), recordId, tostring(fallbackPos))
                    return
                end



                local atPos = liveNpc.cell.isExterior and liveNpc.position
                if atPos then
                    local ddx = tonumber(atPos.x) - tonumber(fallbackPos.x)
                    local ddy = tonumber(atPos.y) - tonumber(fallbackPos.y)
                    local ddz = tonumber(atPos.z) - tonumber(fallbackPos.z)
                    if ddx and ddy and ddz and (ddx * ddx + ddy * ddy + ddz * ddz) <= 192 * 192 then
                        dbg("ADMIT hold already at exterior destination npc=%s (%s) -> %s",
                            tostring(npcId), recordId, tostring(fallbackPos))
                        return
                    end
                end
                local destIdentity = ScheduleRelocationHelper.graceDestinationForExteriorTarget(
                    recordId, anchorOrNative, originCellA)
                local graceOptions = ScheduleRelocationHelper.buildGraceOptions(assignDetails, hour, dayIndex)
                local endpointReturnDest = nil
                local policy = assignDetails or source or {}
                local endpointAllowsInstant = policy.allowInstant ~= false

                if ScheduleRelocationHelper.returnWindowOpen(source, assignDetails, hour, endpointProjection) then
                    endpointReturnDest = ScheduleRelocationHelper.buildExteriorReturnDest(
                        liveNpc, recordId, playerCell, dayIndex, hour, player,
                        assignDetails, doorSnapshotFor(player), endpointProjection)
                    if endpointReturnDest then
                        endpointReturnDest.destCellName = cellName
                        endpointReturnDest.exterior = true
                        endpointReturnDest.isReturn = true
                        endpointReturnDest.allowInstant = endpointAllowsInstant
                    end
                end


                local throughDoor = endpointReturnDest ~= nil and endpointReturnDest.doorExteriorPos ~= nil
                local projectedDirect = (projectedEndpointPlacement == true or throughDoor)
                    and endpointAllowsInstant == true
                if not projectedDirect then
                    graceOptions.allowInstant = endpointAllowsInstant ~= false
                    RelocatorState.ensureScheduleGrace(npcId, destIdentity, graceOptions)
                end
                local returnOptions = ScheduleRelocationHelper.buildExteriorReturnOptions(anchorOrNative)



                Relocator.requestAdmission(liveNpc, {
                    destCellName = cellName,
                    exterior = true,
                    label = "JSON Reconcile Exterior Admit",
                }, "JSONSchedule", {
                    recordId = recordId,
                    dayIndex = dayIndex,
                    timeBlock = assignDetails and assignDetails.timeBlock,
                    blockToken = graceOptions.blockToken,
                    forceInstant = correctiveLate
                        or (forceInstant and not inArrivalWindow),
                    admissionMode = admissionMode,
                    admissionKind = "exterior_return",
                    channelKey = "exterior:" .. tostring(destIdentity or cellName) .. ":"
                        .. tostring(assignDetails and assignDetails.exteriorAnchorId or originCellA or "fallback"),
                    targetCell = cellName,
                    targetPos = fallbackPos,
                    targetRot = originRot,
                    originCell = originCellA or "",
                    returnOptions = returnOptions,
                    graceDestinationIdentity = destIdentity,
                    endpointProjection = projectedDirect,
                    allowInstant = endpointAllowsInstant,
                    endpointReturnDest = endpointReturnDest,
                })
            else
                warn("ADMIT FAIL npc=%s (%s) exterior admit: no valid handle",
                    tostring(npcId), recordId)
            end
        else
            warn("ADMIT FAIL npc=%s (%s) exterior admit: no fallbackPos",
                tostring(npcId), recordId)
        end
    else
        OccupancyTracker.reserve(targetCell, npcId)
        local dest = { destCellName = targetCell, label = "JSON Reconcile Admit" }
        DestinationResolver.primeDoorCacheFromNpcCell(npcRef, doorSnapshotFor)
        local d = DestinationResolver.findDoorByDestCell(npcRef, targetCell, doorSnapshotFor)
        if d then
            dest = d; dest.label = "JSON Reconcile Admit"
        end
        dbg("ADMIT dispatch npc=%s (%s) dest='%s' doorInsidePos=%s doorExteriorPos=%s",
            tostring(npcId), recordId, tostring(dest.destCellName), tostring(dest.doorInsidePos),
            tostring(dest.doorExteriorPos))


        dbg("ADMIT registerAssignment npc=%s (%s)", tostring(npcId), recordId)
        Scheduler.registerAssignment(npcId, "JSONSchedule", dest, npcRef)


        local destIdentity = ScheduleUtils.canonicalIdentityString(targetCell)
        local graceOptions = ScheduleRelocationHelper.buildGraceOptions(assignDetails, hour, dayIndex)
        local endpointLate = endpointProjection
            and endpointProjection.endpointIsInteriorLate
        local allowInstant = not assignDetails or assignDetails.allowInstant ~= false
        if not endpointLate or not allowInstant then
            RelocatorState.ensureScheduleGrace(npcId, destIdentity, graceOptions)
        end


        Relocator.requestAdmission(npcRef, dest, "JSONSchedule", {
            recordId = recordId,
            dayIndex = dayIndex,
            timeBlock = assignDetails and assignDetails.timeBlock,
            blockToken = graceOptions.blockToken,
            forceInstant = correctiveLate
                or (forceInstant and not inArrivalWindow),
            admissionMode = admissionMode,
            admissionKind = "interior",
            channelKey = "interior:" .. tostring(destIdentity),
            targetCell = targetCell,
            targetType = targetType,
            endpointProjection = endpointLate == true,
            allowInstant = allowInstant,
        })
    end


end

return AdmissionPlacement
