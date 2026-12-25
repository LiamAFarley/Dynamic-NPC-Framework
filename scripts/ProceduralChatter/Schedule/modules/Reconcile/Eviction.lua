

local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local GeneratedScheduleManager = require('scripts.ProceduralChatter.Schedule.GeneratedScheduleManager')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local ScheduleLifecycleHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
local ScheduleRelocationHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
local profileGapHome = Support.profileGapHome
local isNpcEnabled = Support.isNpcEnabled
local getRecordId = Support.getRecordId
local getScheduler = Support.getScheduler
local dbg = Support.dbg
local recoverDisabledScheduledNpc = Support.recoverDisabledScheduledNpc
local occupancyPriority = Support.occupancyPriority

local EvictionDispatch = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.EvictionDispatch')

local Eviction = {}












function Eviction.run(op)
    local ctx = op.ctx
    local playerCell = op.playerCell
    local dayIndex = op.dayIndex
    local hour = op.hour
    local forceInstant = op.forceInstant
    local waitContext = op.waitContext
    local cellName = op.cellName
    local cellIsExterior = op.cellIsExterior
    local loCellName = op.loCellName
    local loRawPlayerCellName = op.loRawPlayerCellName
    local snapshot = op.snapshot
    local Relocator = op.Relocator
    local player = op.player
    local endpointProjectionFor = op.endpointProjectionFor
    local doorSnapshotFor = op.doorSnapshotFor
    local inCell = op.inCell

    local actors = op.actors




    do
        local priorityById = {}
        for _, npc in ipairs(actors) do
            local rid = string.lower(tostring(npc.recordId or ""))
            priorityById[npc.id] = occupancyPriority(snapshot, npc, rid)
        end
        table.sort(actors, function(a, b)
            local pa, pb = priorityById[a.id] or 2, priorityById[b.id] or 2
            if pa ~= pb then return pa < pb end
            return tostring(a.recordId or "") < tostring(b.recordId or "")
        end)
    end
    local jsonSeen = 0
    dbg("reconcileCell: npcCountInCell=%d", #actors)
    for _, npc in ipairs(actors) do
        local npcId = npc.id



        if npc.enabled then
            inCell[npcId] = npc
        end
        ctx.knownNpcs[npcId] = npc

        local recordId = getRecordId(npc)
        if recordId then ctx.knownNpcRecordIds[npcId] = recordId end
        if not recordId then goto nextEvict end
        if NPCState.isHostile(npcId) then
            dbg("EVICT skip hostile npc=%s (%s)", tostring(npcId), recordId)
            goto nextEvict
        end



        if Relocator.isExternalControlSuspended(npcId) then
            dbg("EVICT skip npc=%s (%s) (external-control-suspended)", tostring(npcId), tostring(recordId))
            goto nextEvict
        end
        GeneratedScheduleManager.ensureGeneratedForActor(npc, player)
        if GeneratedScheduleManager.isGenerationPending(recordId) then
            goto nextEvict
        end
        local snap = snapshot.assignmentByRecordId[recordId]
        if not snap or not snap.hasSchedule then goto nextEvict end








        if require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').ownsMovement(
            npc, snap, dayIndex, hour) then goto nextEvict end
        jsonSeen = jsonSeen + 1


        if Config.SITTING_GLOBAL_ENABLED == false and Blacklist.isSdpStaticSittingNpc(npc) then
            dbg("EVICT skip npc=%s (%s) (SDP static sitting)", tostring(npcId), recordId)
            goto nextEvict
        end

        local targetCell, targetType, assignDetails = snap.cellName, snap.cellType, snap.details


        local deferredHomeCell = nil
        if snap.profileOnly and not targetCell then
            local homeCell = profileGapHome(npc, recordId)
            if homeCell and homeCell ~= "" then
                deferredHomeCell = homeCell
                targetCell = homeCell
                targetType = ScheduleUtils.parseExteriorGridIdentity(homeCell) and "exterior"
                    or "interior"
                dbg("RECON defer home npc=%s (%s) home='%s'",
                    tostring(npcId), tostring(recordId), tostring(homeCell))
            end
        end
        local exteriorAnchor = assignDetails and assignDetails.exteriorAnchorId
            and ScheduleRelocationHelper.resolveExteriorAnchor(npc, recordId, assignDetails.exteriorAnchorId) or nil

        local shouldBeHere
        if cellIsExterior then


            shouldBeHere = not (targetCell and targetType == "interior")
            if shouldBeHere and exteriorAnchor and exteriorAnchor.cell and exteriorAnchor.cell ~= "" then



                shouldBeHere = ScheduleUtils.sameCellIdentity(exteriorAnchor.cell, cellName)
                    or (loRawPlayerCellName ~= "" and string.lower(exteriorAnchor.cell) == loRawPlayerCellName)
            end
            if shouldBeHere and deferredHomeCell then


                shouldBeHere = ScheduleUtils.sameCellIdentity(deferredHomeCell, cellName)
                    or (loRawPlayerCellName ~= "" and string.lower(deferredHomeCell) == loRawPlayerCellName)
            end
        else

            if snap.profileOnly and not targetCell then





                dbg("EVICT skip npc=%s (%s) (profile-only, no assignment)",
                    tostring(npcId), tostring(recordId))
                goto nextEvict
            end
            shouldBeHere = targetCell
                and targetType == "interior"
                and string.lower(targetCell) == loCellName
        end

        dbg("RECON npc=%s (%s) state=%s targetCell='%s' targetType=%s shouldBeHere=%s startHour=%s block=%s",
            tostring(npcId), tostring(recordId), tostring(NPCState.get(npcId)),
            tostring(targetCell), tostring(targetType), tostring(shouldBeHere),
            tostring(assignDetails and assignDetails.isStartHour or false),
            tostring(assignDetails and assignDetails.timeBlock or "nil"))

        local endpointProjection = endpointProjectionFor(recordId)






        if endpointProjection and not cellIsExterior and not shouldBeHere
            and targetType ~= "interior" then
            local source = endpointProjection.lastEndedInterior
                or JSONScheduleManager.getLastEndedInteriorAssignment(recordId, dayIndex, hour)




            local atCurrentDepartureOrigin = source and source.cellName
                and ScheduleUtils.sameCellIdentity(
                    ScheduleUtils.cellIdentity(npc.cell), source.cellName)
                and ScheduleRelocationHelper.returnWindowOpen(source, assignDetails, hour, endpointProjection)
            if not atCurrentDepartureOrigin then
                local originCell, originPos, originRot, anchorOrNative =
                    ScheduleRelocationHelper.getExteriorNativeTarget(npc, recordId,
                        assignDetails and assignDetails.exteriorAnchorId)
                if originPos then
                    local targetExteriorCell = exteriorAnchor and exteriorAnchor.cell or originCell or ""
                    local opts = ScheduleRelocationHelper.buildExteriorReturnOptions(anchorOrNative)
                    opts.endpointProjection = true
                    opts.allowInstant = (assignDetails or source or {}).allowInstant ~= false
                    local mayPlace, reason = RelocatorState.mayInstantPlace(npcId,
                        ScheduleUtils.canonicalIdentityString(targetExteriorCell),
                        Relocator.isPlayerObservingNpc(npc), opts.allowInstant, true)
                    if mayPlace then
                        local Scheduler = getScheduler()
                        local old = Scheduler.getAssignment(npcId)
                        if old then
                            if old.dest and old.dest.destCellName then
                                OccupancyTracker.release(old.dest.destCellName, npcId)
                            end

                            Scheduler.clearAssignment(npcId, "wait_obsolete_origin")
                        end
                        dbg("EVICT wait obsolete origin npc=%s (%s) actual='%s' expected='%s' -> exterior '%s'",
                            tostring(npcId), recordId, tostring(cellName),
                            tostring(source and source.cellName), tostring(targetExteriorCell))
                        ScheduleLifecycleHelper.preemptNpcForSchedule(npc, "wait_obsolete_origin", {
                            preserveSchedule = true,
                        })
                        Relocator.dispatchInstantExterior(npc, targetExteriorCell,
                            originPos, originRot, opts, "JSONSchedule")
                        goto nextEvict
                    end
                    dbg("EVICT wait obsolete origin placement denied npc=%s policy=%s",
                        tostring(npcId), tostring(reason))
                end
            end
        end










        local waitTransitMatchesEndpoint = not waitContext
        if waitContext then
            local endpointTarget = targetCell
            if targetType == "exterior" and exteriorAnchor then
                endpointTarget = exteriorAnchor.cell
            end
            waitTransitMatchesEndpoint = endpointTarget ~= nil
                and Relocator.isInTransitToCell(npcId, endpointTarget)
                and not (endpointProjection and endpointProjection.endpointIsInteriorLate)
        end
        if (Relocator.isInTransit(npcId) or Relocator.isQueued(npcId))
            and not inCell[npcId] and waitTransitMatchesEndpoint then
            local why = Relocator.getTransitReason(npcId)
            dbg("RECON skip (in transit) npc=%s reason=%s", tostring(npcId), tostring(why))
            goto nextEvict
        end



        local alreadyWalkingToAnchor = false
        if cellIsExterior and exteriorAnchor then
            if Relocator.isArrivalWalkTo(npcId, exteriorAnchor.position) then
                alreadyWalkingToAnchor = true
                dbg("EVICT HOLD npc=%s (%s) finishing arrival walk to anchor=%s",
                    tostring(npcId), recordId, tostring(assignDetails.exteriorAnchorId))
                goto nextEvict
            end
            if Relocator.isInExteriorTravel(npcId) then
                local currentTarget = Relocator.getExteriorTravelTarget(npcId)


                local travel = RelocatorState.activeExteriorTravels[npcId]
                local samePos = not (travel and travel.targetPos)
                    or (travel.targetPos - exteriorAnchor.position):length() < 64
                if currentTarget and samePos
                    and ScheduleUtils.sameCellIdentity(currentTarget, exteriorAnchor.cell) then
                    alreadyWalkingToAnchor = true
                    dbg("EVICT HOLD npc=%s (%s) already walking to anchor=%s",
                        tostring(npcId), recordId, tostring(assignDetails.exteriorAnchorId))
                    goto nextEvict
                end
            end
        end





        if shouldBeHere and cellIsExterior and exteriorAnchor and assignDetails then
            local dist = (npc.position - exteriorAnchor.position):length()
            local settleDist = ScheduleRelocationHelper.exteriorAnchorSettleDistance(exteriorAnchor)



            local anchorKey = ScheduleRelocationHelper.exteriorAnchorKey(assignDetails)
            local currentWander = PCIntentStore.getKey(npcId, "scheduleWander")
            local settled = type(currentWander) == "table" and currentWander.anchorKey == anchorKey
            if not settled and dist <= settleDist
                and type(currentWander) == "table" then
                local stamped = {}
                for k, v in pairs(currentWander) do stamped[k] = v end
                stamped.anchorKey = anchorKey
                PCIntentStore.set(npcId, "scheduleWander", stamped)
                settled = true
            end
            if settled then
                dbg("ANCHOR SETTLED npc=%s (%s) anchor=%s dist=%.1f",
                    tostring(npcId), recordId, tostring(assignDetails.exteriorAnchorId), dist)
            elseif dist > settleDist then
                local anchorIdentity = ScheduleRelocationHelper.graceDestinationForExteriorTarget(
                    recordId, exteriorAnchor, exteriorAnchor.cell)
                local mayForce, forceReason
                if not ScheduleRelocationHelper.arrivalSmoothWindowOpen(assignDetails, hour,
                        assignDetails.graceDuration) then


                    if assignDetails.allowInstant ~= false
                        and (forceInstant or waitContext or not Relocator.isPlayerObservingNpc(npc)) then
                        mayForce, forceReason = true, "smooth_window_closed"
                    else
                        mayForce, forceReason = false, "late_walk_loaded"
                    end
                else
                    RelocatorState.ensureScheduleGrace(npcId, anchorIdentity,
                        ScheduleRelocationHelper.buildGraceOptions(assignDetails, hour, dayIndex))
                    mayForce, forceReason = RelocatorState.mayForceInstant(npcId, anchorIdentity)
                end
                dbg("ANCHOR MOVE npc=%s (%s) anchor=%s dist=%.1f mayForce=%s policy=%s",
                    tostring(npcId), recordId, tostring(assignDetails.exteriorAnchorId), dist,
                    tostring(mayForce), tostring(forceReason))




                ScheduleLifecycleHelper.preemptNpcForSchedule(npc, "exterior_anchor_move", {
                    preserveSchedule = true,
                    preserveAiPackages = true,
                })
                local opts = ScheduleRelocationHelper.buildExteriorReturnOptions(exteriorAnchor)
                opts.allowInstant = assignDetails.allowInstant ~= false
                if opts.wanderPackage then opts.wanderPackage.anchorKey = anchorKey end
                if mayForce then
                    Relocator.dispatchInstantExterior(npc, exteriorAnchor.cell or "", exteriorAnchor.position,
                        exteriorAnchor.rotation, opts, "JSONSchedule")
                else
                    local smoothStarted = Relocator.exteriorTravelSmooth(npc, exteriorAnchor.cell or "",
                        exteriorAnchor.position,
                        exteriorAnchor.rotation, opts, "JSONSchedule") == true
                    if not smoothStarted then


                        dbg("ANCHOR MOVE HOLD npc=%s (%s) (no smooth route; grace protects)",
                            tostring(npcId), recordId)
                    end
                end
                goto nextEvict
            end
        end





        if not shouldBeHere and cellIsExterior and targetType == "exterior" and exteriorAnchor
            and ScheduleUtils.isAdjacentExteriorIdentity(cellName, exteriorAnchor.cell)
            and Relocator.isInTransit(npcId) and not Relocator.isQueued(npcId)
            and not Relocator.isDeparting(npcId) then



            local latestCell, latestType, latestDetails =
                JSONScheduleManager.getCurrentAssignment(recordId, dayIndex, hour)
            if latestType ~= "exterior" then
                dbg("EXTERIOR TRAVEL REDIRECT DEFER npc=%s (%s) latest schedule is %s",
                    tostring(npcId), recordId, tostring(latestType))
                goto nextEvict
            end
            if latestDetails and latestDetails.exteriorAnchorId
                ~= (assignDetails and assignDetails.exteriorAnchorId) then
                exteriorAnchor = ScheduleRelocationHelper.resolveExteriorAnchor(
                    npc, recordId, latestDetails.exteriorAnchorId)
                if not exteriorAnchor then
                    dbg("EXTERIOR TRAVEL REDIRECT DEFER npc=%s (%s) latest anchor unavailable",
                        tostring(npcId), recordId)
                    goto nextEvict
                end
            end
            local currentTarget = Relocator.getExteriorTravelTarget(npcId)
            local newTarget = exteriorAnchor.cell
            local redirect = false
            if currentTarget then
                if not ScheduleUtils.sameCellIdentity(newTarget, currentTarget) then
                    redirect = true
                end
            else
                redirect = Relocator.redirectArrivalWalkIfDifferent(npcId, exteriorAnchor.position)
            end

            if redirect then
                dbg("EXTERIOR TRAVEL REDIRECT npc=%s (%s) '%s' -> '%s'",
                    tostring(npcId), recordId, tostring(currentTarget or "arrival_walk"), tostring(newTarget))
                Relocator.releaseNpc(npcId)
                require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(npcId)
                ScheduleLifecycleHelper.preemptNpcForSchedule(npc, "exterior_travel_redirect", {
                    preserveSchedule = true,
                    preserveAiPackages = true,
                })



                local anchorIdentity = ScheduleRelocationHelper.graceDestinationForExteriorTarget(
                    recordId, exteriorAnchor, exteriorAnchor.cell)
                RelocatorState.ensureScheduleGrace(npcId, anchorIdentity,
                    ScheduleRelocationHelper.buildGraceOptions(assignDetails, hour, dayIndex))
                local mayForce = RelocatorState.mayForceInstant(npcId, anchorIdentity)
                local redirectOpts = ScheduleRelocationHelper.buildExteriorReturnOptions(exteriorAnchor)
                local snapped = false
                if mayForce then
                    Relocator.dispatchInstantExterior(npc, exteriorAnchor.cell or "", exteriorAnchor.position,
                        exteriorAnchor.rotation, redirectOpts, "JSONSchedule")
                    snapped = true
                end
                if not snapped then
                    local smoothStarted = Relocator.exteriorTravelSmooth(npc, exteriorAnchor.cell or "", exteriorAnchor.position,
                            exteriorAnchor.rotation, redirectOpts, "JSONSchedule") == true
                    if not smoothStarted then
                        dbg("EXTERIOR TRAVEL REDIRECT HOLD npc=%s (%s) (grace protects)",
                            tostring(npcId), recordId)
                    end
                end
                goto nextEvict
            else
                dbg("EVICT HOLD npc=%s (%s) (exterior travel already to target)",
                    tostring(npcId), recordId)
                goto nextEvict
            end
        end

        if not shouldBeHere then



            if Relocator.isInTransit(npcId) and not Relocator.isQueued(npcId)
                and not Relocator.isDeparting(npcId) then
                local state = NPCState.get(npcId)
                local actuallyMoving = state == "departing"
                    or state == "traveling_to_destination"
                    or state == "traveling_home"
                    or state == "arriving"
                    or state == "transitioning"
                    or state == "returning"
                if forceInstant or (not actuallyMoving and inCell[npcId]) then
                    dbg("EVICT CLEAR stale transit npc=%s (%s) state=%s forceInstant=%s",
                        tostring(npcId), recordId, tostring(state), tostring(forceInstant))
                    Relocator.clearStaleTransit(npcId, forceInstant and "force_instant" or "stale_present_idle")
                end
            end

            if Relocator.isDeparting(npcId)
                or (Relocator.isInTransit(npcId) and not Relocator.isQueued(npcId)) then

                local dep = RelocatorState.activeDepartures[npcId]
                local trans = RelocatorState.activeTransitions[npcId]
                local intent = PCIntentStore.get(npcId)
                local depIntent = intent and intent.scheduleDeparture
                local transIntent = intent and intent.pendingTransitionWalk


                local depDest = nil
                if dep then


                    local rawDest = nil
                    if dep.mode == "dispatch" and dep.dest then
                        rawDest = dep.dest.destCellName
                    else
                        rawDest = dep.cellName
                    end
                    depDest = ScheduleUtils.canonicalIdentityString(rawDest or "")
                elseif depIntent then
                    depDest = ScheduleUtils.canonicalIdentityString(depIntent.destCellName or "")
                elseif trans and trans.dest then
                    depDest = ScheduleUtils.canonicalIdentityString(trans.dest.destCellName or "")
                elseif transIntent and transIntent.destCellName then
                    depDest = ScheduleUtils.canonicalIdentityString(transIntent.destCellName)
                end
                local targetDest = ScheduleUtils.canonicalIdentityString(targetCell or "")










                local sameDest = depDest ~= nil and depDest ~= ""
                    and (ScheduleUtils.sameCellIdentity(depDest, targetDest)
                        or ((targetDest == nil or targetDest == "") and dep and dep.mode == "queueReturn"))









                local function operationAlive(op)
                    if not op then return false end
                    local deadline = tonumber(op.watchdogAt) or tonumber(op.deadlineAt)
                    if not deadline then return true end
                    return ScheduleUtils.nowSeconds() < deadline
                end
                local liveDeparture = dep
                    and depIntent
                    and dep.operationId ~= nil
                    and depIntent.operationId ~= nil
                    and depIntent.operationId == dep.operationId
                    and operationAlive(dep)
                local liveTransition = trans
                    and transIntent
                    and trans.operationId ~= nil
                    and transIntent.operationId ~= nil
                    and transIntent.operationId == trans.operationId
                    and operationAlive(trans)
                local liveIntent = liveDeparture or liveTransition




                local graceRecord = RelocatorState.getScheduleGrace(npcId)
                local graceMatches = graceRecord ~= nil
                    and (depDest == nil
                        or ScheduleUtils.sameCellIdentity(graceRecord.destination, depDest))
                local graceActive = graceMatches
                    and graceRecord.graceEnd ~= nil
                    and RelocatorState.gameHoursNow() < graceRecord.graceEnd
                local _, forceReason = RelocatorState.mayForceAfterSmoothAttempt(
                    npcId, depDest)

                local endpointLateInterior = endpointProjection
                    and endpointProjection.endpointIsInteriorLate
                    and targetType == "interior"

                if forceInstant and not endpointLateInterior then


                    if liveIntent and sameDest and graceActive then
                        dbg("EVICT HOLD npc=%s (%s) (live departure, same dest, grace active, wait force instant)",
                            tostring(npcId), recordId)
                        goto nextEvict
                    end
                elseif liveIntent and sameDest and not endpointLateInterior
                    and (graceActive or Relocator.isPlayerObservingNpc(npc)) then


                    dbg("EVICT HOLD npc=%s (%s) (schedule relocation active, same dest, grace live)",
                        tostring(npcId), recordId)
                    goto nextEvict
                end

                if liveIntent and sameDest then



                    dbg("EVICT FORCE departure handoff npc=%s (%s) op=%s policy=%s",
                        tostring(npcId), recordId,
                        tostring((dep and dep.operationId) or (trans and trans.operationId)),
                        tostring(forceReason))
                    local handedOff = (dep and Relocator.forceCompleteDeparture(npcId,
                        dep.operationId, "reconcile_grace_expired"))
                        or (trans and Relocator.forceCompleteTransition(npcId, trans.operationId,
                            "reconcile_grace_expired"))
                    if handedOff then
                        goto nextEvict
                    end




                    local stillLive = (dep and RelocatorState.activeDepartures[npcId] == dep)
                        or (trans and RelocatorState.activeTransitions[npcId] == trans)
                    if stillLive then
                        dbg("EVICT DEFER npc=%s (%s) correlated operation handle unavailable",
                            tostring(npcId), recordId)
                        goto nextEvict
                    end
                end





                if forceInstant and dep and dep.mode == "queueReturn"
                    and (targetDest == nil or targetDest == "") then
                    dbg("EVICT HOLD npc=%s (%s) (queueReturn already current for gap)",
                        tostring(npcId), recordId)
                    goto nextEvict
                end




                dbg("EVICT replace active relocation npc=%s (%s) reason=%s dep=%s liveIntent=%s state=%s depOp=%s intentOp=%s transOp=%s",
                    tostring(npcId), recordId,
                    (not sameDest and "destChanged") or "intentStale",
                    tostring(dep ~= nil), tostring(liveIntent), tostring(NPCState.get(npcId)),
                    tostring(dep and dep.operationId),
                    tostring(depIntent and depIntent.operationId),
                    tostring(trans and trans.operationId))
                Relocator.releaseNpc(npcId)
                require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(npcId)
            end

            EvictionDispatch.run(setmetatable({
                npc = npc, npcId = npcId, recordId = recordId,
                targetCell = targetCell, targetType = targetType,
                assignDetails = assignDetails, exteriorAnchor = exteriorAnchor,
                endpointProjection = endpointProjection,
            }, { __index = op }))
        else
            if not isNpcEnabled(npc) then

                if Relocator.isAdmissionPending(npcId) then goto nextEvict end
                if recoverDisabledScheduledNpc(ctx, npc, recordId, targetCell or cellName,
                    "evict_keep_disabled", playerCell) then
                    inCell[npcId] = npc
                else
                    goto nextEvict
                end
            end





            if endpointProjection and endpointProjection.endpointIsInteriorEnd
                and cellIsExterior
                and not Relocator.isQueued(npcId)
                and not Relocator.isInTransit(npcId) then
                local originCell, originPos, originRot, anchorOrNative =
                    ScheduleRelocationHelper.getExteriorNativeTarget(npc, recordId,
                        assignDetails and assignDetails.exteriorAnchorId)
                if originPos then
                    local endpointReturnDest = ScheduleRelocationHelper.buildExteriorReturnDest(
                        npc, recordId, playerCell, dayIndex, hour, player,
                        assignDetails, doorSnapshotFor(npc), endpointProjection)
                    if endpointReturnDest then
                        endpointReturnDest.destCellName = cellName
                        endpointReturnDest.exterior = true
                        endpointReturnDest.isReturn = true
                        local policy = assignDetails or endpointProjection.lastEndedInterior or {}
                        endpointReturnDest.allowInstant = policy.allowInstant ~= false
                        dbg("EVICT endpoint interior_end projection npc=%s (%s) dest='%s' allowInstant=%s",
                            tostring(npcId), recordId,
                            tostring(endpointReturnDest.destCellName),
                            tostring(endpointReturnDest.allowInstant ~= false))
                        ScheduleLifecycleHelper.preemptNpcForSchedule(npc,
                            "reconcile_endpoint_projection", {
                                preserveSchedule = true,
                            })
                        local allowInstant = endpointReturnDest.allowInstant ~= false
                        if allowInstant then
                            local placed = Relocator.requestAdmission(npc,
                                { destCellName = cellName, exterior = true }, "JSONSchedule", {
                                    recordId = recordId,
                                    dayIndex = dayIndex,
                                    blockToken = ScheduleRelocationHelper.buildGraceOptions(
                                        assignDetails, hour, dayIndex).blockToken,
                                    forceInstant = true,
                                    admissionKind = "exterior_return",
                                    targetCell = cellName,
                                    endpointProjection = true,
                                    endpointReturnDest = endpointReturnDest,
                                })
                            if placed then

                                if Relocator.isAdmissionPending(npcId) then ScheduleUtils.safeSetEnabled(npc, false) end
                                dbg("EVICT endpoint interior_end QUEUED npc=%s (%s)",
                                    tostring(npcId), recordId)
                                goto nextEvict
                            end
                        end
                        dbg("EVICT endpoint interior_end DEFER npc=%s (%s) allowInstant=%s",
                            tostring(npcId), recordId, tostring(allowInstant))
                    end
                end
            end
            dbg("EVICT KEEP npc=%s (%s) shouldBeHere=%s",
                tostring(npcId), recordId, tostring(shouldBeHere))
        end
        ::nextEvict::
    end
    dbg("EVICT pass done: jsonSeen=%d", jsonSeen)


end

return Eviction
