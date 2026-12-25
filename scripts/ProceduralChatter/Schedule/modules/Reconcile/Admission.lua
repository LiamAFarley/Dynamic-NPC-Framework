

local world = require('openmw.world')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local GeneratedScheduleManager = require('scripts.ProceduralChatter.Schedule.GeneratedScheduleManager')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local ScheduleLifecycleHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
local ScheduleRelocationHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
local profileGapHome = Support.profileGapHome
local isObjValid = Support.isObjValid
local getNpcCellKey = Support.getNpcCellKey
local isNpcEnabled = Support.isNpcEnabled
local getRecordId = Support.getRecordId
local getScheduler = Support.getScheduler
local dbg = Support.dbg
local warn = Support.warn
local isDebugEnabled = Support.isDebugEnabled
local lookupActorFromIndex = Support.lookupActorFromIndex
local buildOperationActorIndex = Support.buildOperationActorIndex
local recoverDisabledScheduledNpc = Support.recoverDisabledScheduledNpc
local occupancyPriority = Support.occupancyPriority

local AdmissionPlacement = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.AdmissionPlacement')

local Admission = {}

function Admission.run(op)
    local ctx = op.ctx
    local playerCell = op.playerCell
    local dayIndex = op.dayIndex
    local hour = op.hour
    local forceInstant = op.forceInstant
    local cellName = op.cellName
    local cellIsExterior = op.cellIsExterior
    local cellDisplayName = op.cellDisplayName
    local loCellName = op.loCellName
    local loRawPlayerCellName = op.loRawPlayerCellName
    local snapshot = op.snapshot
    local Relocator = op.Relocator
    local player = op.player
    local endpointProjectionFor = op.endpointProjectionFor
    local doorSnapshotFor = op.doorSnapshotFor
    local inCell = op.inCell



    local admitCandidates = {}
    local missingScheduled = {}
    local debugLog = isDebugEnabled()







    local exactRosterSet = {}
    local rosterList = cellIsExterior
        and (snapshot.recordIdsByExteriorTargetCell[loCellName] or {})
        or (snapshot.recordIdsByInteriorCell[loCellName] or {})
    local only = op.only
    for _, rid in ipairs(rosterList) do
        if not only or only.records[rid] then exactRosterSet[rid] = true end
    end





    local ColdNpcResolver = require('scripts.ProceduralChatter.Schedule.ColdNpcResolver')
    for rid in pairs(exactRosterSet) do
        ColdNpcResolver.ensureKnown(rid, loCellName)
    end

    local baseExteriorRecoverySet = {}
    if cellIsExterior then
        for _, rid in ipairs(snapshot.recordIdsByBaseExteriorCell[loCellName] or {}) do
            if not only or only.records[rid] then baseExteriorRecoverySet[rid] = true end
        end
    end

    local actorIndex = buildOperationActorIndex(ctx, Relocator, exactRosterSet, only)

    local allNpcIds = {}

    for npcId, _ in pairs(inCell) do allNpcIds[npcId] = true end

    for rid, _ in pairs(exactRosterSet) do
        for _, actor in ipairs(actorIndex.byRecordId[rid] or {}) do
            if actor and actor.id then allNpcIds[actor.id] = true end
        end
    end
    Support.addRecoveryIds(allNpcIds, ctx.knownNpcRecordIds, exactRosterSet, baseExteriorRecoverySet,
        forceInstant, Relocator)
    if not cellIsExterior then
        Support.addGapHomeIds(allNpcIds, ctx.knownNpcRecordIds, ctx.knownNpcs, snapshot, cellName, only)
    end

    if debugLog then
        local allNpcIdsCount = 0
        for _ in pairs(allNpcIds) do allNpcIdsCount = allNpcIdsCount + 1 end
        local inCellCount = 0
        for _ in pairs(inCell) do inCellCount = inCellCount + 1 end
        dbg("ADMIT pass start: allNpcIds=%d inCell=%d", allNpcIdsCount, inCellCount)
    end

    local admitOrder = {}
    for npcId in pairs(allNpcIds) do admitOrder[#admitOrder + 1] = npcId end
    do
        local priorityById = {}
        for _, npcId in ipairs(admitOrder) do
            local npcRef = ctx.knownNpcs[npcId]
            local recordId = ctx.knownNpcRecordIds[npcId]
                or string.lower(tostring(npcRef and npcRef.recordId or ""))
            priorityById[npcId] = occupancyPriority(snapshot, npcRef, recordId)
        end
        table.sort(admitOrder, function(a, b)
            local pa, pb = priorityById[a] or 2, priorityById[b] or 2
            if pa ~= pb then return pa < pb end
            return tostring(a) < tostring(b)
        end)
    end
    local journeyStore = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
    for _, npcId in ipairs(admitOrder) do
        if journeyStore.owns(npcId) then goto nextAdmit end
        local npcRef = ctx.knownNpcs[npcId]
        local recordId = nil



        local liveNpcRef = isObjValid(npcRef)

        if liveNpcRef then
            recordId = getRecordId(npcRef)
            if recordId then ctx.knownNpcRecordIds[npcId] = recordId end
        else

            recordId = ctx.knownNpcRecordIds[npcId]
            if not recordId then
                ctx.knownNpcs[npcId] = nil
                ctx.knownNpcRecordIds[npcId] = nil
                dbg("ADMIT skip npc=%s (no recordId, purged)", tostring(npcId))
                goto nextAdmit
            end
            if Relocator.isQueued(npcId) then
                dbg("ADMIT queued npc=%s has stale handle; retargeting from cached recordId",
                    tostring(npcId))
                npcRef = { id = npcId, recordId = recordId }
            else

                dbg("ADMIT skip npc=%s (stale handle, NOT QUEUED — cannot dispatch)",
                    tostring(npcId))
                goto nextAdmit
            end
        end

        if not recordId then
            dbg("ADMIT skip npc=%s (no recordId)", tostring(npcId))
            goto nextAdmit
        end
        local snap = snapshot.assignmentByRecordId[recordId]
        if not snap or not snap.hasSchedule then
            dbg("ADMIT skip npc=%s (%s) (no schedule)", tostring(npcId), recordId)
            goto nextAdmit
        end
        if GeneratedScheduleManager.isGenerationPending(recordId) then
            goto nextAdmit
        end
        if NPCState.isHostile(npcId) then
            dbg("ADMIT skip hostile npc=%s (%s)", tostring(npcId), recordId)
            goto nextAdmit
        end



        if Relocator.isExternalControlSuspended(npcId) then
            dbg("ADMIT skip npc=%s (%s) (external-control-suspended)", tostring(npcId), tostring(recordId))
            goto nextAdmit
        end







        if require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').ownsMovement(
            npcRef, snap, dayIndex, hour) then goto nextAdmit end


        if Config.SITTING_GLOBAL_ENABLED == false and isObjValid(npcRef) and Blacklist.isSdpStaticSittingNpc(npcRef) then
            dbg("ADMIT skip npc=%s (%s) (SDP static sitting)", tostring(npcId), recordId)
            goto nextAdmit
        end

        local targetCell, targetType, assignDetails = snap.cellName, snap.cellType, snap.details


        local deferredHomeCell = nil
        if snap.profileOnly and not targetCell then
            local homeCell = profileGapHome(npcRef, recordId)
            if homeCell and homeCell ~= "" then
                deferredHomeCell = homeCell
                targetCell = homeCell
                targetType = ScheduleUtils.parseExteriorGridIdentity(homeCell) and "exterior"
                    or "interior"
                dbg("ADMIT defer home npc=%s (%s) home='%s'",
                    tostring(npcId), tostring(recordId), tostring(homeCell))
            end
        end
        local exteriorAnchor = assignDetails and assignDetails.exteriorAnchorId
            and ScheduleRelocationHelper.resolveExteriorAnchor(npcRef, recordId, assignDetails.exteriorAnchorId) or nil

        if cellIsExterior then
            if exteriorAnchor and exteriorAnchor.cell and exteriorAnchor.cell ~= "" then
                if not ScheduleUtils.sameCellIdentity(exteriorAnchor.cell, cellName)
                    and (loRawPlayerCellName == "" or string.lower(exteriorAnchor.cell) ~= loRawPlayerCellName) then
                    dbg("ADMIT skip npc=%s (%s) (exterior anchor '%s' not current '%s')",
                        tostring(npcId), recordId, tostring(exteriorAnchor.cell), tostring(cellDisplayName))
                    goto nextAdmit
                end
            elseif deferredHomeCell then
                if not (ScheduleUtils.sameCellIdentity(deferredHomeCell, cellName)
                    or (loRawPlayerCellName ~= "" and string.lower(deferredHomeCell) == loRawPlayerCellName)) then
                    dbg("ADMIT skip npc=%s (%s) (deferred home '%s' not current '%s')",
                        tostring(npcId), recordId, tostring(deferredHomeCell), tostring(cellDisplayName))
                    goto nextAdmit
                end
            elseif not snap.baseExteriorKey or string.lower(snap.baseExteriorKey) ~= loCellName then
                dbg("ADMIT skip npc=%s (%s) (base exterior not current '%s')",
                    tostring(npcId), recordId, tostring(cellDisplayName))
                goto nextAdmit
            end
        end

        if Relocator.isQueued(npcId) then
            local activeTarget = targetCell
            if targetType == "exterior" and exteriorAnchor then
                activeTarget = exteriorAnchor.cell
            end
            if activeTarget
                and Relocator.retainActiveOwner(npcId, activeTarget, "admit_active_owner") then
                dbg("ADMIT hold npc=%s (%s) active relocation owns current target '%s'",
                    tostring(npcId), recordId, tostring(activeTarget))
                goto nextAdmit
            end






            if Relocator.isFinishingArrival(npcId) then
                dbg("ADMIT hold npc=%s (%s) finishing/deferred arrival handoff",
                    tostring(npcId), recordId)
                goto nextAdmit
            end
            local retargetScanner = npcRef



            if cellIsExterior and targetType ~= "interior" then
                retargetScanner = player
            elseif not isObjValid(npcRef) then
                retargetScanner = world.players[1]
            end
            ScheduleRelocationHelper.retargetQueuedNpcForCurrentSchedule(
                npcId, npcRef, recordId, playerCell, dayIndex, hour,
                targetCell, targetType, Relocator, assignDetails, doorSnapshotFor(retargetScanner),
                endpointProjectionFor(recordId))
            goto nextAdmit
        end








        if forceInstant and cellIsExterior and targetCell and targetType == "interior"
            and not inCell[npcId] then
            local liveNpc = lookupActorFromIndex(actorIndex, npcId, npcRef)
            if not isObjValid(liveNpc) then
                warn("WAIT REDIRECT FAIL npc=%s (%s) target='%s' (no valid handle)",
                    tostring(npcId), recordId, tostring(targetCell))
                goto nextAdmit
            end

            if Relocator.isInTransit(npcId) then
                Relocator.releaseNpc(npcId)
                require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(npcId)
            end

            local dest = ScheduleRelocationHelper.buildInteriorDest(
                liveNpc, targetCell, "JSON Wait Redirect", player, doorSnapshotFor(player))
            local endpointProjection = endpointProjectionFor(recordId)
            local endpointLate = endpointProjection
                and endpointProjection.endpointIsInteriorLate
            local allowInstant = not assignDetails or assignDetails.allowInstant ~= false
            local destIdentity = ScheduleUtils.canonicalIdentityString(targetCell)
            if not endpointLate or not allowInstant then
                RelocatorState.ensureScheduleGrace(npcId, destIdentity,
                    ScheduleRelocationHelper.buildGraceOptions(assignDetails, hour, dayIndex))
            end
            dbg("WAIT REDIRECT npc=%s (%s) off-screen -> interior '%s'",
                tostring(npcId), recordId, tostring(targetCell))
            ScheduleLifecycleHelper.preemptNpcForSchedule(liveNpc, "wait_redirect", {
                preserveSchedule = true,
            })
            ScheduleRelocationHelper.executeInteriorEvictDispatch(liveNpc, npcId, dest,
                not (endpointLate and allowInstant), {
                    endpointProjection = endpointLate == true,
                    allowInstant = allowInstant,
                })
            goto nextAdmit
        end


        if cellIsExterior then



            if targetType == "interior" then
                dbg("ADMIT skip npc=%s (%s) (exterior reconcile, target is interior '%s')",
                    tostring(npcId), recordId, tostring(targetCell))
                goto nextAdmit
            end
        else

            if not targetCell or targetType ~= "interior" then
                dbg("ADMIT skip npc=%s (%s) (interior reconcile, target not interior: '%s'/%s)",
                    tostring(npcId), recordId, tostring(targetCell), tostring(targetType))
                goto nextAdmit
            end
            if string.lower(targetCell) ~= loCellName then
                dbg("ADMIT skip npc=%s (%s) (interior reconcile, target '%s' != '%s')",
                    tostring(npcId), recordId, tostring(targetCell), loCellName)
                goto nextAdmit
            end
        end




        if Relocator.isAdmissionPending(npcId) and Relocator.isInTransitToCell(npcId, cellName) then
            dbg("ADMIT hold npc=%s (%s) accepted paced arrival to '%s'", tostring(npcId), recordId, cellName)
            goto nextAdmit
        end





        local correlatedInbound = Relocator.hasCorrelatedInboundOperation(npcId, cellName)
        if not correlatedInbound then
            if Relocator.isAdmissionPending(npcId) then
                Relocator.cancelAdmission(npcId, "late_destination_reconcile")
            end
            if Relocator.isDistanceArrivalGated(npcId) then
                Relocator.clearDistanceArrivalGate(npcId, "late_destination_reconcile")
            end
        end


        if inCell[npcId] then
            local presentNpc = inCell[npcId] or npcRef
            local finishingArrival = Relocator.isFinishingArrival(npcId)
            local presentState = NPCState.get(npcId)




            local walkingToAnchor = false
            if cellIsExterior and assignDetails and assignDetails.exteriorAnchorId then
                if Relocator.isArrivalWalkTo(npcId, exteriorAnchor and exteriorAnchor.position) then
                    walkingToAnchor = true
                    dbg("ADMIT hold npc=%s (%s) finishing arrival walk to anchor=%s; preserve transit",
                        tostring(npcId), recordId, tostring(assignDetails.exteriorAnchorId))
                end
                if not walkingToAnchor and Relocator.isInExteriorTravel(npcId) then
                    local currentTarget = Relocator.getExteriorTravelTarget(npcId)
                    if currentTarget and ScheduleUtils.sameCellIdentity(
                        currentTarget, exteriorAnchor and exteriorAnchor.cell) then
                        walkingToAnchor = true
                        dbg("ADMIT hold npc=%s (%s) walking to anchor=%s; preserve transit",
                            tostring(npcId), recordId, tostring(assignDetails.exteriorAnchorId))
                    end
                end
            end
            local staleScheduleState = presentState == "departing"
                or presentState == "transitioning"
                or presentState == "arriving"
                or presentState == "returning"
                or presentState == "traveling_to_destination"
                or presentState == "traveling_home"
            if Relocator.isInTransit(npcId) and not Relocator.isQueued(npcId)
                and not finishingArrival and not walkingToAnchor then
                dbg("ADMIT repair npc=%s (%s) present in target cell; clearing stale transit reason=%s",
                    tostring(npcId), recordId,
                    tostring(Relocator.getTransitReason(npcId) or "transit"))
                Relocator.releaseNpc(npcId)
                NPCState.clear(npcId)
                ScheduleLifecycleHelper.clearMovementIntents(npcId)
                presentNpc:sendEvent("PC_ClearMovementState", {
                    resetHTN = true,
                    reason = "admit_present_target_cell",
                })
                presentNpc:sendEvent("PC_HTNIntentDirty", {})
            elseif staleScheduleState and not Relocator.isQueued(npcId) and not walkingToAnchor
                and not finishingArrival then
                dbg("ADMIT repair npc=%s (%s) present in target cell; clearing stale state=%s",
                    tostring(npcId), recordId, tostring(presentState))
                NPCState.clear(npcId)
                ScheduleLifecycleHelper.clearMovementIntents(npcId)
                presentNpc:sendEvent("PC_ClearMovementState", {
                    resetHTN = true,
                    reason = "admit_present_target_cell_state",
                })
                presentNpc:sendEvent("PC_HTNIntentDirty", {})
            end
            if not walkingToAnchor and not finishingArrival then
                require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').finalize(presentNpc, assignDetails)
            end
            dbg("ADMIT skip npc=%s (%s) (already in cell, enabled)", tostring(npcId), recordId)
            goto nextAdmit
        end

        local npcCellName = getNpcCellKey(npcRef)
        if npcCellName and string.lower(npcCellName) == loCellName
            and not isNpcEnabled(npcRef)
            and not Relocator.isQueued(npcId)
            and not Relocator.isInTransit(npcId) then
            if recoverDisabledScheduledNpc(ctx, npcRef, recordId, targetCell or cellName,
                "admit_present_disabled", playerCell) then
                inCell[npcId] = npcRef
            end
            goto nextAdmit
        end

        local state = NPCState.get(npcId)
        local isSleepingOrWaking = NPCState.isSleeping(npcId) or state == "waking"








        if Relocator.isInTransit(npcId) and not Relocator.isQueued(npcId) then
            local npcIsInCurrentCell = inCell[npcId] ~= nil
            if not npcIsInCurrentCell and isObjValid(npcRef) then
                local npcCell = getNpcCellKey(npcRef)
                npcIsInCurrentCell = npcCell and string.lower(npcCell) == loCellName
            end

            if not npcIsInCurrentCell then
                if Relocator.isFinishingArrival(npcId) then
                    dbg("ADMIT hold finishing return npc=%s (%s) reason=%s",
                        tostring(npcId), recordId,
                        tostring(Relocator.getTransitReason(npcId) or "finishing_arrival"))
                    goto nextAdmit
                end
                if Relocator.isInTransitToCell(npcId, cellName)
                    and not (Relocator.isAdmissionPending(npcId)) then
                    Relocator.ensureDistanceArrivalGate(npcId, cellName)
                    dbg("ADMIT hold en-route npc=%s (%s) -> current cell '%s'",
                        tostring(npcId), recordId, tostring(cellName))
                    goto nextAdmit
                elseif Relocator.isAdmissionPending(npcId) then



                    local currentBlockToken = assignDetails and assignDetails.timeBlock
                        and (tostring(dayIndex or "?") .. ":" .. tostring(assignDetails.timeBlock))
                    if Relocator.isAdmissionForBlock(npcId, currentBlockToken)
                        and not (Relocator.isAdmissionForceInstant(npcId)) then
                        dbg("ADMIT hold pending admission npc=%s (%s) current block=%s",
                            tostring(npcId), recordId, tostring(currentBlockToken))
                        goto nextAdmit
                    end
                    Relocator.cancelAdmission(npcId, "reconcile_block_revalidation")
                end
                dbg("ADMIT override transit npc=%s (%s) not in current cell, clearing transit",
                    tostring(npcId), recordId)
                Relocator.releaseNpc(npcId)
                require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(npcId)
                NPCState.clear(npcId)
            else
                local canOverrideArrival = Relocator.isFinishingArrival(npcId)
                    and isNpcEnabled(npcRef)
                    and targetCell
                    and targetType == "interior"
                if canOverrideArrival then
                    dbg("ADMIT override arrival-return npc=%s (%s) -> '%s'",
                        tostring(npcId), recordId, tostring(targetCell))
                else
                    dbg("ADMIT skip npc=%s (%s) (in transit, same cell)",
                        tostring(npcId), recordId)
                    goto nextAdmit
                end
            end
        end



        local staleTransit = not Relocator.isInTransit(npcId)
            and (NPCState.isScheduled(npcId) or NPCState.isInTransit(npcId))
        if not Relocator.isQueued(npcId) and staleTransit then
            dbg("ADMIT clearing stale state '%s' for npc=%s (%s)",
                tostring(state), tostring(npcId), recordId)
            NPCState.clear(npcId)
        end





        local Scheduler = getScheduler()
        local assignment = Scheduler.getAssignment(npcId)
        if assignment and assignment.dest
            and string.lower(assignment.dest.destCellName or "") == loCellName
            and not Relocator.isQueued(npcId) then
            local finishingArrival = Relocator.isFinishingArrival(npcId)
            if finishingArrival then
                dbg("ADMIT hold npc=%s (%s) (assigned to this cell; finishing arrival)",
                    tostring(npcId), recordId)
                goto nextAdmit
            end
            dbg("ADMIT clearing stale assignment npc=%s (%s) dest='%s' (not present)",
                tostring(npcId), recordId, tostring(assignment.dest.destCellName or ""))
            Scheduler.clearAssignment(npcId, "admit_stale_assignment_not_present")
        end

        AdmissionPlacement.run(setmetatable({
            npcId = npcId, npcRef = npcRef, recordId = recordId,
            targetCell = targetCell, targetType = targetType,
            assignDetails = assignDetails, state = state,
            isSleepingOrWaking = isSleepingOrWaking, actorIndex = actorIndex,
            debugLog = debugLog, admitCandidates = admitCandidates,
            missingScheduled = missingScheduled, Scheduler = Scheduler,
        }, { __index = op }))

        ::nextAdmit::
    end


    if debugLog then
        if #missingScheduled > 0 then
            dbg("Reconcile Summary for '%s':", cellName)
            for _, m in ipairs(missingScheduled) do
                dbg("  - MISSING: %s (%s) | Reason: %s", tostring(m.id), m.record, m.reason)
            end
        else
            dbg("ADMIT pass: no missing scheduled NPCs for '%s'", cellName)
        end
    end

end

return Admission
