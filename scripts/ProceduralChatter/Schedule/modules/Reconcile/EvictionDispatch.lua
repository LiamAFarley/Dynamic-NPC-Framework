

local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local DestinationResolver = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleLifecycleHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
local ScheduleRelocationHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local ScheduleConversationRelocate = require('scripts.ProceduralChatter.Schedule.modules.ScheduleConversationRelocate')
local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
local world = require('openmw.world')
local hasConversationOwnership = Support.hasConversationOwnership
local getScheduler = Support.getScheduler
local dbg = Support.dbg
local warn = Support.warn

local EvictionDispatch = {}
local wakeHolds = {}

function EvictionDispatch.resetRuntimeState() wakeHolds = {} end



function EvictionDispatch.holdForWake(npc, npcId)
    local state = NPCState.get(npcId)
    if not (state == "sleeping" or state == "waking") or not PCIntentStore.hasKey(npcId, "assignedBed") then
        if state == "sleeping" or state == "waking" then
            dbg("EVICT wake hold declined npc=%s state=%s bed=false", tostring(npcId), tostring(state))
        end
        return false
    end
    local WakeStagger = require('scripts.ProceduralChatter.Sleep.WakeStagger')
    if state == "sleeping" and not WakeStagger.isPending(npcId)
        and not PCIntentStore.hasKey(npcId, "wakeRequest") then
        require('scripts.ProceduralChatter.Sleep.WakeController').forceWake(npcId, false, false, { npc = npc })
        if not (WakeStagger.isPending(npcId) or PCIntentStore.hasKey(npcId, "wakeRequest")) then
            dbg("EVICT wake hold declined npc=%s state=%s bed=%s owns=%s", tostring(npcId), tostring(NPCState.get(npcId)),
                tostring(PCIntentStore.hasKey(npcId, "assignedBed")),
                tostring(require('scripts.ProceduralChatter.Sleep.SleepPoseGuard').movementOwns(npcId)))
            return false
        end
    end
    wakeHolds[npcId] = true
    return true
end

function EvictionDispatch.onWakeFinished(ev)
    local npcId = ev and (ev.npcId or (ev.npc and ev.npc.id))
    if not (npcId and wakeHolds[npcId]) then return end
    wakeHolds[npcId] = nil
    if ev.aborted then return end
    local actor = Utils.resolveActorHandle(ev.npc, npcId)
    local player = world.players[1]
    if not (actor and player and player.cell) then return end
    require('scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule').reconcileNpcs(
        player.cell, TimeService.getDayIndex(), TimeService.getHour(), { actor })
end

function EvictionDispatch.run(op)
    local ctx = op.ctx
    local dayIndex = op.dayIndex
    local hour = op.hour
    local cellName = op.cellName
    local Relocator = op.Relocator
    local doorSnapshotFor = op.doorSnapshotFor
    local npc = op.npc
    local npcId = op.npcId
    local recordId = op.recordId
    local targetCell = op.targetCell
    local targetType = op.targetType
    local assignDetails = op.assignDetails
    local exteriorAnchor = op.exteriorAnchor
    local endpointProjection = op.endpointProjection



    local Scheduler = getScheduler()
    local assignment = Scheduler.getAssignment(npcId)
    local assignmentMatchesTarget = false
    if assignment and assignment.dest and targetCell and targetType == "interior" then
        assignmentMatchesTarget = string.lower(assignment.dest.destCellName or "") == string.lower(targetCell)
    end
    if assignmentMatchesTarget
        and Relocator.isInTransit(npcId) then
        dbg("EVICT HOLD npc=%s (already traveling to current target)", tostring(npcId))
        return
    end

    dbg("EVICT npc=%s (%s) from '%s' -> should be '%s'",
        tostring(npcId), recordId, cellName, tostring(targetCell))

    local Scheduler = getScheduler()
    local existingAssignment = Scheduler.getAssignment(npcId)
    if existingAssignment and not (targetCell and targetType == "interior") then

        dbg("EVICT releaseAssignment npc=%s", tostring(npcId))
        Scheduler.releaseAssignment(npcId, "reconcile_evict")
    else
        if existingAssignment then
            dbg("EVICT replacing stale assignment npc=%s old='%s' new='%s'",
                tostring(npcId),
                tostring(existingAssignment.dest and existingAssignment.dest.destCellName or "nil"),
                tostring(targetCell))
            if existingAssignment.dest and existingAssignment.dest.destCellName then
                OccupancyTracker.release(existingAssignment.dest.destCellName, npcId)
            end
            Scheduler.clearAssignment(npcId, "reconcile_replace_assignment")
        end

        dbg("EVICT manual route npc=%s targetCell='%s' targetType='%s'",
            tostring(npcId), tostring(targetCell), tostring(targetType))








        local departureBoundaryHour, ended = ScheduleRelocationHelper.departureWindowStartHour(
            recordId, dayIndex, hour, cellName)
        local policy = assignDetails or ended or {}
        local departureWindowOpen = RelocatorState.isScheduleWindowOpen(
            departureBoundaryHour, hour, policy.graceDuration)
        local graceOpts = ScheduleRelocationHelper.buildGraceOptions(assignDetails, hour, dayIndex)
        if not departureWindowOpen then
            dbg("EVICT smooth window CLOSED npc=%s (%s) boundary=%s (instant reconcile)",
                tostring(npcId), recordId, tostring(departureBoundaryHour))



            if Relocator.isDeparting(npcId) then
                dbg("EVICT hold in-flight departure npc=%s (%s) (window closed during stagger/walk)",
                    tostring(npcId), recordId)
                return
            end
        end

        if targetCell and targetType == "interior" then


            OccupancyTracker.reserve(targetCell, npcId)
            local dest = { destCellName = targetCell, label = "JSON Reconcile" }
            DestinationResolver.primeDoorCacheFromNpcCell(npc, doorSnapshotFor)
            local d = DestinationResolver.findDoorByDestCell(npc, targetCell, doorSnapshotFor)
            if d then
                dest = d; dest.label = "JSON Reconcile"
            end
            dbg("EVICT dispatch npc=%s dest='%s' doorInsidePos=%s",
                tostring(npcId), tostring(dest.destCellName), tostring(dest.doorInsidePos))
            local destIdentity = ScheduleUtils.canonicalIdentityString(targetCell)




            local endpointLate = endpointProjection
                and endpointProjection.endpointIsInteriorLate
                and not ScheduleRelocationHelper.arrivalSmoothWindowOpen(
                    assignDetails, hour, assignDetails and assignDetails.graceDuration)
            local allowInstant = not assignDetails or assignDetails.allowInstant ~= false
            local allowSmooth = true
            local forceReason = departureWindowOpen and "endpoint_projection" or "smooth_window_closed"
            if not departureWindowOpen then
                allowSmooth = false
            elseif not endpointLate or not allowInstant then
                RelocatorState.ensureScheduleGrace(npcId, destIdentity, graceOpts)
                local mayForce
                mayForce, forceReason = RelocatorState.mayForceInstant(npcId, destIdentity)
                allowSmooth = not mayForce
            else
                allowSmooth = false
            end
            dbg("EVICT route npc=%s dest='%s' allowSmooth=%s policy=%s",
                tostring(npcId), tostring(targetCell), tostring(allowSmooth), tostring(forceReason))
            if hasConversationOwnership(npcId) then
                ScheduleConversationRelocate.deferRelocationForConversation(ctx, npc, npcId, {
                    kind = "interior_evict",
                    recordId = recordId,
                    dest = dest,
                    allowSmooth = allowSmooth,
                })
            elseif allowSmooth and EvictionDispatch.holdForWake(npc, npcId) then
                dbg("EVICT HOLD npc=%s (%s) (waking before departure)", tostring(npcId), recordId)
            else


                local state = NPCState.get(npcId)
                local leftBed = state == "sleeping" or state == "pending_sleep" or state == "waking"
                    or PCIntentStore.hasKey(npcId, "assignedBed")
                ScheduleLifecycleHelper.preemptNpcForSchedule(npc, "reconcile_evict", {
                    preserveSchedule = true,
                })
                ScheduleRelocationHelper.executeInteriorEvictDispatch(npc, npcId, dest, allowSmooth, {
                    endpointProjection = endpointLate == true,
                    allowInstant = allowInstant,
                    noStagger = leftBed,
                })
            end
        else

            local originCell, originPos, originRot, anchorOrNative =
                ScheduleRelocationHelper.getExteriorNativeTarget(npc, recordId,
                    assignDetails and assignDetails.exteriorAnchorId)
            dbg("EVICT return home npc=%s originCell='%s' originPos=%s anchor=%s",
                tostring(npcId), tostring(originCell), tostring(originPos),
                tostring(assignDetails and assignDetails.exteriorAnchorId or "nil"))

            if originPos and targetType == "exterior" then
                local opts = ScheduleRelocationHelper.buildExteriorReturnOptions(anchorOrNative)
                opts.allowInstant, opts.graceDuration = policy.allowInstant ~= false, policy.graceDuration
                local targetExteriorCell = exteriorAnchor and exteriorAnchor.cell or originCell or ""
                local destIdentity = ScheduleRelocationHelper.graceDestinationForExteriorTarget(
                    recordId, anchorOrNative, originCell)
                if not departureWindowOpen then


                    Relocator.dispatchInstantExterior(npc, targetExteriorCell,
                        originPos, originRot, opts, "JSONSchedule")
                else
                    RelocatorState.ensureScheduleGrace(npcId, destIdentity, graceOpts)
                    local mayForce, forceReason = RelocatorState.mayForceInstant(npcId, destIdentity)
                    if mayForce then


                        Relocator.dispatchInstantExterior(npc, targetExteriorCell,
                            originPos, originRot, opts, "JSONSchedule")
                    else
                        local smoothStarted = Relocator.exteriorTravelSmooth(npc, targetExteriorCell,
                            originPos, originRot, opts, "JSONSchedule") == true
                        if not smoothStarted then


                            dbg("EVICT HOLD npc=%s (%s) (grace protects exterior return; policy=%s)",
                                tostring(npcId), recordId, tostring(forceReason))
                        end
                    end
                end
            elseif originPos then





                if RelocatorState.activeDepartures[npcId]
                    or RelocatorState.activeTransitions[npcId] then
                    dbg("EVICT skip gap return npc=%s (%s) (already in relocation)",
                        tostring(npcId), recordId)
                else
                    local opts = ScheduleRelocationHelper.buildExteriorReturnOptions(anchorOrNative)
                    opts.allowInstant, opts.graceDuration = policy.allowInstant ~= false, policy.graceDuration
                    Relocator.queueReturnSmooth(npc, originCell or "", originPos, originRot, opts)
                end
            else

                warn("EVICT no origin data npc=%s; disabling", tostring(npcId))
                local Scheduler = getScheduler()
                if Scheduler.getAssignment(npcId) then
                    Scheduler.releaseAssignment(npcId, "reconcile_evict_no_origin")
                else
                    ScheduleUtils.safeSetEnabled(npc, false)
                    NPCState.clear(npcId)
                end
            end
        end
    end

end

return EvictionDispatch
