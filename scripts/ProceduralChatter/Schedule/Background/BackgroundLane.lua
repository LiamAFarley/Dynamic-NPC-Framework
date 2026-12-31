


local core = require('openmw.core')
local world = require('openmw.world')
local util = require('openmw.util')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Time = require('scripts.ProceduralChatter.Shared.TimeService')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Schedules = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Placement = require('scripts.ProceduralChatter.Schedule.Background.Placement')
local Policy = require('scripts.ProceduralChatter.Schedule.Background.Policy')
local Store = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local FrameTiming = require('scripts.ProceduralChatter.Shared.FrameTiming')
local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
local Wait = require('scripts.ProceduralChatter.Shared.WaitRuntime')
local DoorSpread = require('scripts.ProceduralChatter.Schedule.Background.DoorSpread')
local Lane = {}

local function outsideLoadedArea(npc, destination)
    local observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
    return not observation.isObserved(npc)
        and not observation.isCellLoaded(ScheduleUtils.cellIdentity(npc.cell))
        and not observation.isCellLoaded(destination)
end
local queue, cursor, doorClaims = {}, 1, {}
local confirmations = nil
local requests = {}
local settled = {}

local tokens = {}
local queueDay, queueHour
local liveFallback = {}
local needsLiveReconcile = false
local pass = nil

local doorWindows = nil
local landing = {}
local landed = {}
local waitingByCell = nil

local function waitingKey(cellKey)
    return type(cellKey) == 'string' and cellKey ~= '' and string.lower(cellKey) or nil
end

local function noteWaiting(id, cellKey)
    local key = waitingKey(cellKey)
    if not waitingByCell or not key then return end
    waitingByCell[key] = waitingByCell[key] or {}
    waitingByCell[key][id] = true
end

local function waitingIndex()
    if not waitingByCell then
        waitingByCell = {}
        for id, row in pairs(Registry.rows()) do
            local pending = row and row.pendingArrival
            if pending and pending.waiting then noteWaiting(id, pending.cellKey) end
        end
    end
    return waitingByCell
end

local function gameHour() return core.getGameTime() / 3600 end

local function openDoorWindows()
    if not doorWindows then
        doorWindows = {}
        for id, row in pairs(Registry.rows()) do
            local pending = row and row.pendingArrival
            if pending and pending.untilHour then doorWindows[id] = pending.untilHour end
        end
    end
    return doorWindows
end

local function openConfirmations()
    if not confirmations then
        confirmations = {}
        for id, row in pairs(Registry.rows()) do
            if row and row.pendingArrival and row.pendingArrival.applying then confirmations[#confirmations + 1] = id end
        end
    end
    return confirmations
end

local function token(snap, describedTrack)
    local d = snap.details or {}
    local track = describedTrack or Track.describe(d)
    return tostring(snap.cellName or snap.exteriorTargetKey or snap.baseExteriorKey or '')
        .. '|' .. tostring(d.timeBlock or '') .. '|' .. tostring(d.exteriorAnchorId or '')
        .. '|' .. tostring(track and (track.blockToken .. ':' .. track.segmentIndex .. ':' .. track.revision) or '')
end

local function knownToken(id, snap)
    local minute, known = core.getGameTime() / 60, tokens[id]
    return known and known.snap == snap and minute >= known.from and minute < known.till and known.token or nil
end

local function currentToken(id, snap)
    local standing = knownToken(id, snap)
    if standing then return standing end
    local minute = core.getGameTime() / 60
    local track = Track.describe(snap.details)
    local authored = snap.details and snap.details.track
    local stands = track ~= nil or not authored or authored.implicit
    local known = { snap = snap, token = token(snap, track), from = track and track.startMinute or -math.huge,
        till = not stands and minute or track and track.endMinute or math.huge }
    tokens[id] = known
    return known.token
end



local function currentFor(move, npc, day, hour)
    if move.requested then
        local details = Track.assignment(npc)
        return details, details and ScheduleUtils.cellIdentity(npc.cell), Track.describe(details, npc), npc
    end


    local current = Schedules.buildReconcileSnapshot(day, hour).assignmentByRecordId[string.lower(npc.recordId)]
    local details = current and current.details
    return details, current and Placement.destination(npc, current), Track.describe(details)
end

local function queuedTrackMatches(moveTrack, currentDetails, currentTrack, owner)
    local authored = currentDetails and currentDetails.track
    local trackRequired = authored ~= nil and authored.implicit ~= true
    return (not trackRequired and moveTrack == nil)
        or (moveTrack ~= nil and currentTrack ~= nil
            and Track.isCurrentTrack({ track = moveTrack }, currentDetails, owner))
end

local function trackOwnedTarget(target)
    return target and (target.attendance ~= nil
        or target.bedBinding ~= nil
        or target.source == 'track_authored'
        or target.source == 'track_bed'
        or target.source == 'track_attend')
end

local function recoverTargetReservation(npc, target)
    if target.bedBinding then
        return require('scripts.ProceduralChatter.Sleep.BedAssignment')
            .reserveTrackBinding(npc, target.bedBinding)
    end
    if target.attendance then
        local ok, reason = require('scripts.ProceduralChatter.Managers.SermonAudience')
            .reservePendingPlacement(npc, target)
        if not ok then return ok, reason end
    end
    if target.seatBinding then
        return require('scripts.ProceduralChatter.Managers.SittingTrackBindings')
            .reserveTrackBinding(npc, target.seatBinding)
    end
    return true
end



local HANDOFF = 'background'
local function moveOver(npcId) NPCState.endScheduleHandoff(npcId, HANDOFF) end

local function abandonPendingArrival(npc, row, reason)
    moveOver(npc.id)
    row.pendingArrival = nil
    row.walkDestination = nil
    Registry.put(npc.id, row)
    settled[npc.id] = nil
    needsLiveReconcile = true
    Track.note(reason)
end

local function rememberWalk(npc, cellKey)
    local row = Registry.get(npc.id)
    if row and row.walkDestination ~= cellKey then
        row.walkDestination = cellKey
        Registry.put(npc.id, row)
    end
end



function Lane.ownsMovement(npc, snap, day, hour)
    if npc and require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').owns(npc.id) then return true end
    if not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED
        or not npc or not npc:isValid() then return false end
    if not Registry.get(npc.id) then




        PCLog.debug('[BackgroundSchedule] ownsMovement npc=%s -> true (registry miss; yields to nobody, before keepSmooth)',
            tostring(npc.id))
        return true
    end
    local cellKey = Placement.destination(npc, snap)
    if not cellKey then return false end
    local blocked = Policy.blocked(npc, cellKey, day, hour)


    if blocked == 'local_busy_guard' and require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper').exteriorAnchorMovePending(
            npc, npc.recordId, snap and snap.details) then
        blocked = nil
    end
    if blocked then
        PCLog.debug('[BackgroundSchedule] ownsMovement npc=%s dest=%s -> true (policy blocked: %s; both lanes skip)',
            tostring(npc.id), tostring(cellKey), tostring(blocked))
        return true
    end
    if liveFallback[npc.id] == token(snap) then return false end
    local any, same = Policy.flight(npc, cellKey)
    if same then rememberWalk(npc, cellKey); return false end
    if npc.enabled and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), cellKey)
        and not any then return false end
    if snap.details and snap.details.allowInstant == false then return false end


    local wake = not any and Track.resolveSegmentPlacement(npc, snap.details, cellKey)
    if wake and wake.wakeFrom and (Wait.isHolding() or not Policy.isObserved(npc)) then
        PCLog.debug('[BackgroundSchedule] ownsMovement npc=%s dest=%s -> true (wake window)',
            tostring(npc.id), tostring(cellKey))
        return true
    end
    if Policy.keepSmooth(npc, snap, cellKey) then rememberWalk(npc, cellKey); return false end


    local hasAnchor = Placement.anchor(npc, snap, cellKey) ~= nil
    local hasIdle = not hasAnchor and Placement.idleSet(cellKey) ~= nil
    local hasDoor = not hasAnchor and not hasIdle and Placement.door(npc, cellKey) ~= nil
    if hasAnchor or hasIdle or hasDoor then
        PCLog.debug('[BackgroundSchedule] ownsMovement npc=%s dest=%s -> true (smooth declined; anchor=%s idle=%s door=%s)',
            tostring(npc.id), tostring(cellKey), tostring(hasAnchor), tostring(hasIdle), tostring(hasDoor))
        return true
    end
    return false
end

local function wipe(npc)
    local id = npc.id
    local R = require('scripts.ProceduralChatter.Schedule.Relocator')







    require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
        .clearNpcMovementForSchedule(npc, 'background_overwrite')









    local SleepState = require('scripts.ProceduralChatter.Sleep.State')
    SleepState.bedNpcs[id] = nil
    SleepState.wakingNpcs[id] = nil
    SleepState.dialogueQueue[id] = nil
    require('scripts.ProceduralChatter.Managers.SequenceManager').cancelForNpc(id, 'schedule_departure')
    require('scripts.ProceduralChatter.Sequences.SequenceRoutineHold').clear(id)
    require('scripts.ProceduralChatter.Managers.SermonAudience').releaseListener(id, 'schedule_departure')
    require('scripts.ProceduralChatter.Schedule.modules.ScheduleConversationRelocate').cancelForNpc(id)

    R.cancelAdmission(id, 'background_overwrite')
    R.releaseNpc(id)
    R.clearDistanceArrivalGate(id, 'background_overwrite')
    require('scripts.ProceduralChatter.Schedule.Scheduler').clearAssignment(id, 'background_overwrite')
    require('scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule').activeAssignments[id] = nil
    local sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    sitting.forceRelease(id, true)
    sitting.releaseSeatHold(id, 'background_overwrite')
    require('scripts.ProceduralChatter.Shared.FurnitureRegistry').releaseByNpc(id)
    require('scripts.ProceduralChatter.Managers.ActivityLifecycle').clearActivityTracking(id)
    require('scripts.ProceduralChatter.Chooser.Chooser').clearNpc(id, true)
    Intents.clear(id)
    NPCState.clear(id)
end




local function holdForInterior(npc, move, details)
    settled[move.id] = move.signature
    wipe(npc)
    if npc.enabled and not ScheduleUtils.safeSetEnabled(npc, false) then return false end
    require('scripts.ProceduralChatter.Schedule.OccupancyTracker').reserve(move.cellKey, move.id)
    local row = Registry.get(move.id)
    row.pendingArrival = { cellKey = move.cellKey, timeBlock = details and details.timeBlock, waiting = true }
    Registry.put(move.id, row)
    noteWaiting(move.id, move.cellKey)
    PCLog.debug('[BackgroundSchedule] waiting npc=%s dest=%s (no door or anchor)', move.id, move.cellKey)
    return true
end



local function confirm(npc, row)
    local pending = row.pendingArrival
    if not pending
        or not ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), pending.cellKey) then
        return false
    end
    if pending.applying then
        local target = pending.target
        local p = type(target) == 'table' and target.position or nil
        if type(target) ~= 'table' or not p then
            pending.confirmAttempts = (pending.confirmAttempts or 0) + 1
            Track.note('confirm_missing_target')
            if pending.confirmAttempts < 8 then
                Registry.put(npc.id, row)
                return false
            end
            abandonPendingArrival(npc, row, 'confirm_missing_target_fallback')
            PCLog.debug('[BackgroundSchedule] confirm missing target npc=%s cell=%s; live fallback',
                tostring(npc.id), pending.cellKey)
            return false
        end


        local aside = math.sqrt((npc.position.x - p.x)^2 + (npc.position.y - p.y)^2)
        local height = math.abs(npc.position.z - p.z)
        if aside > (target.bedBinding and 128 or 32) or height > 128 then
            pending.lastMiss = string.format('aside=%.0f height=%.0f', aside, height)
            return false
        end



        if not npc.enabled then
            if not Registry.canEnable(npc) or not ScheduleUtils.safeSetEnabled(npc, true) then
                return false
            end
        end
        moveOver(npc.id)
        local reserved, reservationReason = recoverTargetReservation(npc, target)
        if not reserved then
            pending.confirmAttempts = (pending.confirmAttempts or 0) + 1
            Track.note('confirm_reservation_retry:' .. tostring(reservationReason))
            pending.lastMiss = 'reservation=' .. tostring(reservationReason)
            if pending.confirmAttempts < 120 then
                Registry.put(npc.id, row)
                return false
            end
            Track.cancelPendingPlacement(npc, target)
            abandonPendingArrival(npc, row, 'confirm_reservation_fallback')
            return false
        end
        pending.confirmAttempts = nil
        local confirmed = Track.confirmPlacement(npc, target)
        if not confirmed then
            Track.cancelPendingPlacement(npc, target)
            abandonPendingArrival(npc, row, 'confirm_terminal_failure')
            return false
        end
        Registry.markEnabled(npc, true)
        if target.binding then
            Store.putBinding('npc', npc.id, pending.cellKey, 'idle', target.binding)
        end
        row.lastPlacement = { cellKey = pending.cellKey, position = target.position, source = target.source }
        pending.applying = nil
        pending.target = nil
        row.walkDestination = nil
        Registry.put(npc.id, row)
        PCLog.debug('[BackgroundSchedule] placed npc=%s cell=%s source=%s',
            tostring(npc.id), pending.cellKey, pending.source)
    elseif not npc.enabled then
        return false
    end
    return true
end

function Lane.finalize(npc, details)
    if Wait.isHolding() or DoorSpread.isPending(npc.id) then return false end
    if not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED then return false end
    local row = Registry.get(npc.id)
    local pending = row and row.pendingArrival
    if not pending or not ScheduleUtils.playerIsInCell(pending.cellKey) then return false end
    if pending.waiting then

        if npc.enabled and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), pending.cellKey) then
            row.pendingArrival, row.disabledBySchedule = nil, nil
            Registry.put(npc.id, row)
        end
        return false
    end
    local day, hour = Time.getDayIndex(), Time.getHour()
    if Policy.blocked(npc, pending.cellKey, day, hour) then return false end
    local current = Schedules.buildReconcileSnapshot(day, hour).assignmentByRecordId[row.recordId]
    if not current or not ScheduleUtils.sameCellIdentity(Placement.destination(npc, current), pending.cellKey) then
        return false
    end
    if pending.target and pending.target.track
        and not Track.isCurrentTrack(pending.target, current.details) then
        Track.cancelPendingPlacement(npc, pending.target)
        moveOver(npc.id)
        row.pendingArrival = nil
        Registry.put(npc.id, row)
        Track.note('stale_pending_arrival')
        return false
    end
    if tostring(pending.timeBlock or '') ~= tostring(details and details.timeBlock or '') then

        return false
    end
    if not confirm(npc, row) then return false end
    local _, same = Policy.flight(npc, pending.cellKey)
    if same then return false end
    row.pendingArrival = nil
    Registry.put(npc.id, row)
    require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper').clearMovementIntents(npc.id)
    npc:sendEvent('PC_ClearMovementState', { resetHTN = true, reason = 'background_arrival' })
    require('scripts.ProceduralChatter.Schedule.Relocator').finishScheduleArrival(npc.id, npc,
        { startWander = false })


    if pending.wanderPackage then Intents.set(npc.id, 'scheduleWander', pending.wanderPackage)
    elseif pending.static then


        Intents.set(npc.id, 'scheduleWander', { type = 'Wander', distance = 0, duration = 5 * 3600, isRepeat = true })
    end
    npc:sendEvent('PC_SuppressHello', { seconds = 30 })
    require('scripts.ProceduralChatter.Schedule.PostArrivalCoordinator').evaluate(npc, 'materialized',
        { skipProfileArrival = npc.cell.isExterior == true })
    require('scripts.ProceduralChatter.Chooser.Endings').ended(npc.id, "arrived")
    PCLog.debug('[BackgroundSchedule] finalized npc=%s cell=%s', tostring(npc.id), pending.cellKey)
    return true
end




local function unbudgeted(reason)
    return reason == 'wait' or reason == 'wait_progress' or reason == 'cell' or Wait.isHolding()
end

local function considerCandidate(p, c)
    local id, row, snap = c.id, c.row, c.snap
    local signature = currentToken(id, snap)


    if settled[id] ~= signature then settled[id] = nil elseif not c.wanted then return end
    local track = Track.describe(snap.details)
    local npc = Registry.resolve(id)
    if not npc then return end
    p.considered = p.considered + 1
    local day, hour, reason = p.day, p.hour, p.reason
    local cellKey = Placement.destination(npc, snap)
    if not cellKey or (p.eligible and not p.eligible(npc, cellKey))
        or Policy.blocked(npc, cellKey, day, hour) then return end
    local any, same = Policy.flight(npc, cellKey)
    local offscreen = not Policy.isObserved(npc) and not ScheduleUtils.playerIsInCell(cellKey)
    local background = offscreen and track and track.bake.resolveSubCell == 'background'
    local segmentTarget = Track.resolveSegmentPlacement(npc, snap.details, cellKey, background, track)
    if background and settled[id] ~= signature then
        segmentTarget = segmentTarget or Placement.anchor(npc, snap, cellKey)
        if segmentTarget then segmentTarget.track = track end
    end

    local wake = segmentTarget and segmentTarget.wakeFrom ~= nil
        and (reason == 'wait' or Wait.isHolding() or not Policy.isObserved(npc))
    local subcellMove = segmentTarget and not any and snap.details.allowInstant ~= false
        and ((not Policy.isObserved(npc) and track.bake.resolveSubCell == 'background')
            or (reason == 'cell' and not track.warm) or wake)
    local waiting = false

    local untilHour = row.pendingArrival and row.pendingArrival.untilHour
    local inPlace = false
    if untilHour and ScheduleUtils.sameCellIdentity(row.pendingArrival.cellKey, cellKey)
        and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), cellKey) then
        local waited = reason == 'wait' or Wait.isHolding()
        if not waited and gameHour() < untilHour then
            if not ScheduleUtils.playerIsInCell(cellKey) then return end
        elseif not ScheduleUtils.playerIsInCell(cellKey) then
            inPlace = not any
        elseif waited or reason == 'cell' then
            inPlace = not any and (segmentTarget or Placement.anchor(npc, snap, cellKey)) ~= nil
        end
        subcellMove = subcellMove or inPlace
    end
    if row.pendingArrival and not inPlace then
        if not ScheduleUtils.sameCellIdentity(row.pendingArrival.cellKey, cellKey) then
            Track.cancelPendingPlacement(npc, row.pendingArrival.target)
            moveOver(id)
            row.pendingArrival = nil
            Registry.put(id, row)
        elseif row.pendingArrival.waiting and not ScheduleUtils.playerIsInCell(cellKey) then
            waiting = true
        else

            if tostring(row.pendingArrival.timeBlock or '') ~= tostring(snap.details and snap.details.timeBlock or '') then
                row.pendingArrival.timeBlock = snap.details and snap.details.timeBlock
                Registry.put(id, row)
            end
            confirm(npc, row)
            Lane.finalize(npc, snap.details)
        end
    end
    if waiting then
        settled[id] = signature
    elseif same then
        rememberWalk(npc, cellKey)
    elseif npc.enabled and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), cellKey)
        and not any and not subcellMove then
        settled[id] = signature
    elseif snap.details and snap.details.allowInstant == false then

    elseif not subcellMove and Policy.keepSmooth(npc, snap, cellKey) then
        rememberWalk(npc, cellKey)
    else
        local target = segmentTarget or Placement.anchor(npc, snap, cellKey)
        if target and track then target.track = track end
        local move = { id = id, cellKey = cellKey, target = target,
            signature = signature, details = snap.details, snap = snap,
            track = track, subcellMove = subcellMove, allowObserved = reason == 'wait' or wake or inPlace }
        p.moves[#p.moves + 1] = move
        if not target then
            p.idleGroups[cellKey] = p.idleGroups[cellKey] or {}
            p.idleGroups[cellKey][#p.idleGroups[cellKey] + 1] = move
        end
    end
end



local function finishPass(p)
    for cellKey, movers in pairs(p.idleGroups) do
        local allocated = Placement.allocate(cellKey, movers)
        for _, move in ipairs(movers) do move.target = allocated[move.id] end
    end
    local priority = require('scripts.ProceduralChatter.Schedule.modules.ScheduleCellReconciler').occupancyPriority
    for _, move in ipairs(p.moves) do
        local row = Registry.get(move.id)
        move.priority = priority(p.snapshot, nil, row and row.recordId)
    end
    table.sort(p.moves, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        return a.id < b.id
    end)
    for _, move in ipairs(p.moves) do queue[#queue + 1] = move end
    PCLog.debug('[BackgroundSchedule] crossover reason=%s checked=%d queued=%d day=%s hour=%s',
        tostring(p.reason), p.considered, #p.moves, tostring(p.day), tostring(p.hour))
end


local function advancePass(deadline)
    local p = pass
    while p and p.at <= #p.candidates do
        considerCandidate(p, p.candidates[p.at])
        p.at = p.at + 1
        if deadline and core.getRealTime() >= deadline then return end
    end
    if p then
        pass = nil
        finishPass(p)
    end
end





local function discoverCold(snapshot)
    local ColdNpcResolver = require('scripts.ProceduralChatter.Schedule.ColdNpcResolver')
    local near, learned = nil, nil
    for recordId in pairs(Store.npcRefRecords()) do
        local assignment = snapshot.assignmentByRecordId[recordId]
        if assignment and assignment.profileOnly and not ColdNpcResolver.knownRef(recordId) then
            local destKey = ColdNpcResolver.destinationKey(assignment)
            near = near or ColdNpcResolver.nearPlayer()
            local id = destKey and near(destKey) and ColdNpcResolver.ensureKnown(recordId, destKey)
            if id then
                learned = learned or {}
                learned[id] = true
            end
        end
    end
    return learned
end

local seenNpcRefGeneration = nil




function Lane.onPreloadProgress()
    local generation = Store.npcRefGeneration()
    if generation == seenNpcRefGeneration then return end
    seenNpcRefGeneration = generation
    if not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED then return end
    local learned = discoverCold(Schedules.buildReconcileSnapshot(Time.getDayIndex(), Time.getHour()))
    if learned then
        PCLog.debug('[BackgroundSchedule] preload discovery generation=%d', generation)
        Lane.crossover('discovery', learned)
    end
end



function Lane.crossover(reason, onlyIds)
    local restricted = reason == 'wait_progress'
    if not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED then return end
    Registry.seedNativeOrigins()
    local day, hour = Time.getDayIndex(), Time.getHour()
    local snapshot = Schedules.buildReconcileSnapshot(day, hour)
    local player = world.players[1]
    local playerCell = player and ScheduleUtils.cellIdentity(player.cell)
    if not onlyIds then
        local t = FrameTiming.mark()
        discoverCold(snapshot)
        t = FrameTiming.part("crossover.discover", t)



        local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
        local released = not restricted and OccupancyTracker.pruneAgainstSchedules(function(id)
            local row = Registry.get(id)
            local snap = row and snapshot.assignmentByRecordId[row.recordId]
            return row and (snap and snap.cellName or false)
        end, ScheduleUtils.sameCellIdentity) or 0
        FrameTiming.part("crossover.prune", t)
        if released > 0 then
            PCLog.debug('[BackgroundSchedule] occupancy prune released=%d (block-ended reservations)', released)
        end
        queue, cursor, doorClaims = {}, 1, {}
        liveFallback, needsLiveReconcile = {}, false
        queueDay, queueHour = day, math.floor(hour * 4)
        pass = nil
    elseif cursor > #queue and not pass then
        queueDay, queueHour = day, math.floor(hour * 4)
    end
    local p = pass
    if not p then
        p = { reason = reason, day = day, hour = hour, snapshot = snapshot,
            eligible = restricted and outsideLoadedArea or nil,
            candidates = {}, at = 1, moves = {}, idleGroups = {}, considered = 0 }
        pass = p
    end
    local JourneyStore = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
    local function select(id, row)
        local snap = row and snapshot.assignmentByRecordId[row.recordId]
        if not snap or JourneyStore.owns(id) then return end



        local wanted = onlyIds ~= nil or (row.pendingArrival
                and (row.pendingArrival.applying
                    or ScheduleUtils.sameCellIdentity(row.pendingArrival.cellKey, playerCell)))
            or (reason == 'cell' and row.lastPlacement
                and ScheduleUtils.sameCellIdentity(row.lastPlacement.cellKey, playerCell))

        local standing = not wanted and knownToken(id, snap)
        if wanted or not standing or settled[id] ~= standing then
            p.candidates[#p.candidates + 1] = { id = id, row = row, snap = snap, wanted = wanted }
        end
    end
    local t = FrameTiming.mark()
    if onlyIds then
        for id in pairs(onlyIds) do select(id, Registry.get(id)) end
    else
        for id, row in pairs(Registry.rows()) do select(id, row) end
    end
    FrameTiming.part("crossover.select", t)
    if unbudgeted(reason) then advancePass(nil) end
end




function Lane.requestSegmentPlacement(npc, details, target, observed)
    if not observed and Policy.isObserved(npc) then return false end
    local cellKey = ScheduleUtils.cellIdentity(npc.cell)
    local day, hour = Time.getDayIndex(), Time.getHour()
    if Policy.blocked(npc, cellKey, day, hour) or Policy.flight(npc, cellKey)
        or details.allowInstant == false then return false end
    local snap = { cellName = cellKey, cellType = npc.cell.isExterior and 'exterior' or 'interior', details = details }
    requests[npc.id] = { id = npc.id, cellKey = cellKey, target = target,
        details = details, snap = snap, signature = token(snap), track = Track.describe(details, npc),
        requested = true, subcellMove = true, allowObserved = observed or nil }
    return true
end


function Lane.hasPendingArrival(npcId)
    local row = Registry.get(npcId)
    return row ~= nil and row.pendingArrival ~= nil
end



function Lane.arrivedAtDoor(npc, cellKey, untilHour)
    local id, row = npc.id, Registry.learn(npc)
    local current = Schedules.buildReconcileSnapshot(Time.getDayIndex(), Time.getHour()).assignmentByRecordId[row.recordId]
    if row.pendingArrival then Track.cancelPendingPlacement(npc, row.pendingArrival.target) end
    row.pendingArrival = { cellKey = cellKey, source = 'door', untilHour = untilHour,
        timeBlock = current and current.details and current.details.timeBlock }
    row.walkDestination = nil
    Registry.put(id, row)
    Registry.forgetHandle(id)
    settled[id] = nil
    openDoorWindows()[id] = untilHour

    NPCState.beginScheduleHandoff(id, HANDOFF)
    landing[id] = 0
end

local LANDING_DRAINS = 120

local function endLandings()
    for id, drains in pairs(landing) do
        local npc, row = Registry.resolve(id), Registry.get(id)
        local pending = row and row.pendingArrival
        if not pending or drains >= LANDING_DRAINS
            or npc and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), pending.cellKey) then
            landing[id] = nil
            moveOver(id)
        else
            landing[id] = drains + 1
        end
    end
end

local function takeUpArrival(npc)
    local row = Registry.get(npc.id)
    if not row or not row.pendingArrival
        or Policy.blocked(npc, row.pendingArrival.cellKey, Time.getDayIndex(), Time.getHour()) then return end
    if confirm(npc, row) then
        local snap = Schedules.buildReconcileSnapshot(Time.getDayIndex(), Time.getHour()).assignmentByRecordId[row.recordId]
        if snap then Lane.finalize(npc, snap.details) end
    end
end

local function cameByDoor(pending)
    return pending.source == 'door' or pending.source == 'cached_door' or pending.source == 'cached_spread'
end

function Lane.onActorActive(npc)
    local row = Registry.get(npc.id)
    if not row or not row.pendingArrival or not Config.SCHEDULE_ENABLED
        or not Config.SCHEDULE_MOVEMENT_ENABLED then return end
    if cameByDoor(row.pendingArrival) and not row.pendingArrival.applying then
        landed[#landed + 1] = npc
    else
        takeUpArrival(npc)
    end
end



function Lane.takeUpLanded()
    if not landed[1] then return end
    local batch = {}
    for _, npc in ipairs(landed) do
        local row = npc:isValid() and Registry.get(npc.id)
        local pending = row and row.pendingArrival
        if pending and not (pending.untilHour and gameHour() >= pending.untilHour) then
            batch[#batch + 1] = npc
        end
    end
    landed = {}
    DoorSpread.run(batch, takeUpArrival)
end


function Lane.drain(restricted, spent)
    restricted = restricted == true or Wait.isHolding()
    local eligible = restricted and outsideLoadedArea or nil
    if not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED then
        pass = nil
        if next(queue) ~= nil then queue = {} end
        if next(settled) ~= nil then settled = {} end
        if next(requests) ~= nil then requests = {} end
        cursor = 1
        return
    end
    local day, hour = Time.getDayIndex(), Time.getHour()
    endLandings()
    local over
    for id, untilHour in pairs(openDoorWindows()) do
        if gameHour() >= untilHour then
            doorWindows[id] = nil
            over = over or {}
            over[id] = true
        end
    end
    if over and not restricted then Lane.crossover('door_window', over) end


    if openConfirmations()[1] ~= nil then
        local completed = confirmations
        confirmations = {}
        for _, id in ipairs(completed) do
            local npc, row = Registry.resolve(id), Registry.get(id)
            if npc and row and row.pendingArrival and eligible and not eligible(npc, row.pendingArrival.cellKey) then
                confirmations[#confirmations + 1] = id
            elseif npc and row and row.pendingArrival
                and not Policy.blocked(npc, row.pendingArrival.cellKey, day, hour) and confirm(npc, row) then
                local snap = Schedules.buildReconcileSnapshot(day, hour).assignmentByRecordId[row.recordId]
                if snap then Lane.finalize(npc, snap.details) end
            elseif row and row.pendingArrival and row.pendingArrival.applying then
                local pending = row.pendingArrival
                pending.confirmAttempts = (pending.confirmAttempts or 0) + 1
                if pending.confirmAttempts < 120 then
                    confirmations[#confirmations + 1] = id
                else
                    Track.cancelPendingPlacement(npc or { id = id }, pending.target)
                    moveOver(id)
                    pending.applying, pending.target, pending.confirmAttempts = nil, nil, nil
                    row.walkDestination = nil
                    Registry.put(id, row)
                    settled[id] = nil
                    Track.note('confirm_timeout_fallback')
                    PCLog.debug('[BackgroundSchedule] confirm timeout npc=%s miss=%s; decided again',
                        tostring(id), tostring(pending.lastMiss))
                    require('scripts.ProceduralChatter.Schedule.Relocator').tripLost(id, 'confirm_timeout')
                end
            end
        end
    end
    if queueDay ~= day or queueHour ~= math.floor(hour * 4) then
        queue, cursor = {}, 1
        pass = nil
        queueDay, queueHour = day, math.floor(hour * 4)
    end
    local budget = tonumber(Config.BACKGROUND_FRAME_BUDGET_MS)
    local deadline = not restricted and budget and budget > 0
        and core.getRealTime() + math.max(0, budget - (spent or 0)) / 1000 or nil
    if pass then
        advancePass(deadline)
        if pass then return end
    end
    for id, move in pairs(requests) do
        local current = Track.describe(move.details, Registry.resolve(id))
        if current and move.target and move.target.track
            and current.blockToken == move.target.track.blockToken
            and current.segmentIndex == move.target.track.segmentIndex
            and current.revision == move.target.track.revision then
            local duplicate = false
            for i = cursor, #queue do if queue[i].id == id then duplicate = true end end
            if not duplicate then queue[#queue + 1] = move end
        elseif move.target then
            Track.cancelPendingPlacement(Registry.resolve(id), move.target)
            Track.note('stale_request')
        end
        requests[id] = nil
    end
    local cap = Config.BACKGROUND_TELEPORT_MAX_PER_FRAME or 50
    local stop = math.min(#queue, cursor + cap - 1)

    local first = cursor
    while cursor <= stop do
        if deadline and cursor > first and core.getRealTime() >= deadline then break end
        local move = queue[cursor]
        cursor = cursor + 1
        local npc = Registry.resolve(move.id)
        if npc and (not eligible or eligible(npc, move.cellKey))
            and not Policy.blocked(npc, move.cellKey, day, hour)
            and (not move.subcellMove or move.allowObserved or not Policy.isObserved(npc))
            and (move.subcellMove or not Policy.keepSmooth(npc, move.snap, move.cellKey)) then
            local any, same = Policy.flight(npc, move.cellKey)
            local existing = Registry.get(move.id)
            local pending = existing and existing.pendingArrival
            local pendingSame = pending and pending.applying
                and ScheduleUtils.sameCellIdentity(pending.cellKey, move.cellKey)
            if any or same or pendingSame then



                PCLog.debug('[BackgroundSchedule] skip in-flight npc=%s dest=%s flight=%s/%s',
                    tostring(move.id), tostring(move.cellKey), tostring(any), tostring(same))
            elseif not (npc.enabled and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), move.cellKey)
                and not move.subcellMove) then
                local target = move.target or Placement.doorAtApply(npc, move.cellKey, doorClaims)
                local noRoute = target == nil
                local currentDetails, currentCellKey, currentTrack, owner = currentFor(move, npc, day, hour)
                if not currentCellKey
                    or not ScheduleUtils.sameCellIdentity(currentCellKey, move.cellKey) then
                    noRoute = false
                    Track.cancelPendingPlacement(npc, target)
                    Track.note('stale_apply_assignment')
                    target = nil
                else
                    local queuedTrackValid = queuedTrackMatches(move.track, currentDetails, currentTrack, owner)
                    if not queuedTrackValid then
                        Track.cancelPendingPlacement(npc, target)
                        Track.note('stale_apply_signature')
                        target = nil
                    else
                        local trackOwned = trackOwnedTarget(target)
                        if trackOwned then
                            Track.cancelPendingPlacement(npc, target)
                            target = Track.resolveSegmentPlacement(npc, currentDetails, move.cellKey,
                                not Policy.isObserved(npc), currentTrack)
                        end
                        if target and target.track and not Track.isCurrentTrack(target, currentDetails, owner) then
                            Track.cancelPendingPlacement(npc, target)
                            Track.note('stale_apply')
                            target = nil
                        end
                    end
                end
                if target and target.bedBinding then
                    local BedAssignment = require('scripts.ProceduralChatter.Sleep.BedAssignment')
                    local reserved, reservationReason = BedAssignment.reserveTrackBinding(npc, target.bedBinding)
                    if not reserved then
                        Track.cancelPendingPlacement(npc, target)
                        Track.note('bed_reservation:' .. tostring(reservationReason))
                        target = nil
                    end
                end
                if target and target.attendance then
                    local owner = require('scripts.ProceduralChatter.Managers.SermonAudience')
                    local reserved, reservationReason = owner.reservePendingPlacement(npc, target)
                    if not reserved then
                        Track.cancelPendingPlacement(npc, target)
                        Track.note('attend_reservation:' .. tostring(reservationReason))
                        target = nil
                    end
                end
                if target and target.seatBinding then
                    local reserved, reservationReason = require('scripts.ProceduralChatter.Managers.SittingTrackBindings')
                        .reserveTrackBinding(npc, target.seatBinding)
                    if not reserved then
                        Track.cancelPendingPlacement(npc, target)
                        Track.note('seat_reservation:' .. tostring(reservationReason))
                        target = nil
                    end
                end
                local Occupancy = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
                local interior = not require('scripts.ProceduralChatter.Spatial.SpatialIdentity').cellKeyIsExterior(move.cellKey)
                if target then
                    target.track = target.track or Track.describe(currentDetails)
                    wipe(npc)
                    if interior then Occupancy.reserve(move.cellKey, move.id) end
                    if target.placementKey and target.slotIndex then


                        require('scripts.ProceduralChatter.Schedule.OccupancyTracker').reserveCachedSlot(
                            move.cellKey, target.placementKey, target.slotIndex, move.id)
                    end
                    local pos = target.position
                    local opts = { onGround = false }
                    if target.yaw then opts.rotation = util.transform.rotateZ(target.yaw) end
                    if ScheduleUtils.safeTeleport(npc, move.cellKey, util.vector3(pos.x, pos.y, pos.z), opts) then
                        local row = Registry.get(move.id)
                        row.pendingArrival = { cellKey = move.cellKey,
                            timeBlock = currentDetails and currentDetails.timeBlock,
                            source = target.source, static = target.static,
                            wanderPackage = target.wanderPackage, applying = true, target = target }
                        Registry.put(move.id, row)
                        Registry.forgetHandle(move.id)
                        NPCState.beginScheduleHandoff(move.id, HANDOFF)
                        confirmations[#confirmations + 1] = move.id
                        settled[move.id] = move.signature
                        PCLog.debug('[BackgroundSchedule] background_overwrite npc=%s dest=%s source=%s',
                            move.id, move.cellKey, target.source)



                    else
                        Track.cancelPendingPlacement(npc, target)
                        Occupancy.release(move.cellKey, move.id)
                        PCLog.warn('[BackgroundSchedule] teleport failed npc=%s dest=%s; retry next trigger', move.id, move.cellKey)
                    end
                elseif noRoute and not ScheduleUtils.playerIsInCell(move.cellKey) and not Policy.isObserved(npc) then
                    if ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), move.cellKey) then


                        settled[move.id] = move.signature
                        if not npc.enabled and Registry.canEnable(npc) and ScheduleUtils.safeSetEnabled(npc, true) then
                            local row = Registry.get(move.id)
                            row.pendingArrival = { cellKey = move.cellKey,
                                timeBlock = currentDetails and currentDetails.timeBlock }
                            Registry.put(move.id, row)
                        end
                    elseif interior then
                        holdForInterior(npc, move, currentDetails)
                    else
                        settled[move.id] = move.signature
                    end
                else
                    if interior then Occupancy.release(move.cellKey, move.id) end
                    PCLog.debug('[BackgroundSchedule] unresolved npc=%s dest=%s; live-door fallback', move.id, move.cellKey)
                    if ScheduleUtils.playerIsInCell(move.cellKey) or Policy.isObserved(npc) then
                        liveFallback[move.id] = move.signature
                        needsLiveReconcile = true
                    end
                end
            end
        end
    end
    if cursor > #queue then
        if cursor > 1 then queue, cursor = {}, 1 end
        if needsLiveReconcile and not restricted then
            needsLiveReconcile = false
            local player = world.players[1]
            local actors = {}
            for id in pairs(liveFallback) do
                local npc = Registry.resolve(id)
                if npc then actors[#actors + 1] = npc end
            end
            if player and player.cell then
                require('scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule').reconcileNpcs(
                    player.cell, day, hour, actors)
            end
        end
    end
end

function Lane.debugRecoverPendingTargetReservation(npcId, target)
    local npc = Registry.resolve(npcId)
    if not npc then return { reserved = false, reason = "unresolved_actor" } end
    local reserved, reason = recoverTargetReservation(npc, target)
    if reserved then Track.cancelPendingPlacement(npc, target) end
    return { reserved = reserved, reason = reason }
end

function Lane.debugAbandonPendingArrival(npcId, row)
    local npc = Registry.resolve(npcId)
    if not npc then return { resolved = false } end
    local before = {
        hasPending = row.pendingArrival ~= nil,
        applying = row.pendingArrival and row.pendingArrival.applying or false,
        hasTarget = row.pendingArrival and row.pendingArrival.target ~= nil or false,
    }
    abandonPendingArrival(npc, row, 'debug_abandon_pending')
    return {
        resolved = true,
        before = before,
        after = {
            hasPending = row.pendingArrival ~= nil,
            hasTarget = row.pendingArrival and row.pendingArrival.target ~= nil or false,
        },
        settledCleared = settled[npc.id] == nil,
        reconcileRequested = needsLiveReconcile,
    }
end

function Lane.debugQueuedSignatureGate(moveTrack, currentDetails)
    local currentTrack = Track.describe(currentDetails)
    return {
        valid = queuedTrackMatches(moveTrack, currentDetails, currentTrack),
        queued = moveTrack and {
            blockToken = moveTrack.blockToken,
            segmentIndex = moveTrack.segmentIndex,
            revision = moveTrack.revision,
        } or nil,
        current = currentTrack and {
            blockToken = currentTrack.blockToken,
            segmentIndex = currentTrack.segmentIndex,
            revision = currentTrack.revision,
        } or nil,
    }
end

function Lane.debugTargetRequiresTrackResolution(target)
    return trackOwnedTarget(target) == true
end

function Lane.debugCurrentApplyCheck(npcId, cellKey)
    local npc = Registry.resolve(npcId)
    if not npc then return { accepted = false, reason = "unresolved_actor" } end
    local current = Schedules.buildReconcileSnapshot(Time.getDayIndex(), Time.getHour())
        .assignmentByRecordId[string.lower(npc.recordId)]
    local currentCellKey = current and Placement.destination(npc, current)
    local currentTrack = current and Track.describe(current.details) or nil
    return {
        accepted = currentCellKey ~= nil
            and ScheduleUtils.sameCellIdentity(currentCellKey, cellKey),
        currentCellKey = currentCellKey,
        requestedCellKey = cellKey,
        track = currentTrack and {
            blockToken = currentTrack.blockToken,
            segmentIndex = currentTrack.segmentIndex,
            revision = currentTrack.revision,
        } or nil,
    }
end






function Lane.releaseNpc(npcId)
    local npc = Registry.resolve(npcId)
    local function cancel(move)
        if move then Track.cancelPendingPlacement(npc or { id = npcId }, move.target) end
    end
    cancel(requests[npcId])
    requests[npcId] = nil
    local remaining = {}
    for i = cursor, #queue do
        local move = queue[i]
        if move.id == npcId then cancel(move) else remaining[#remaining + 1] = move end
    end
    queue, cursor = remaining, 1
    local pendingConfirmations = {}
    for _, id in ipairs(openConfirmations()) do
        if id ~= npcId then pendingConfirmations[#pendingConfirmations + 1] = id end
    end
    confirmations = pendingConfirmations
    local row = Registry.get(npcId)
    if row and row.pendingArrival then
        cancel(row.pendingArrival)
        moveOver(npcId)
        row.pendingArrival, row.walkDestination = nil, nil
        Registry.put(npcId, row)
    end
    settled[npcId], liveFallback[npcId] = nil, nil
    if doorWindows then doorWindows[npcId] = nil end
end





function Lane.releaseScheduleDisable(npcId)
    local row = Registry.get(npcId)
    if not row or row.disabledBySchedule ~= true then return false end
    local npc = Registry.resolve(npcId)
    if not npc or not npc:isValid() then return false end
    if npc.enabled then
        Registry.markEnabled(npc, true)
        return true
    end
    if not Registry.canEnable(npc) or not ScheduleUtils.safeSetEnabled(npc, true) then return false end
    return true
end



function Lane.onDoorRow(cellKey)
    local key = waitingKey(cellKey)
    local ids = key and waitingIndex()[key]
    if not ids or ScheduleUtils.playerIsInCell(cellKey) then return 0 end
    waitingByCell[key] = nil
    local released = 0
    for id in pairs(ids) do
        local row = Registry.get(id)
        local pending = row and row.pendingArrival
        if pending and pending.waiting and ScheduleUtils.sameCellIdentity(pending.cellKey, cellKey) then
            row.pendingArrival = nil
            Registry.put(id, row)
            settled[id] = nil
            released = released + 1
        end
    end
    if released > 0 then
        PCLog.debug('[BackgroundSchedule] door row for %s released %d waiting actor(s)', tostring(cellKey), released)
    end
    return released
end

function Lane.resetRuntimeState()
    waitingByCell, doorWindows = nil, nil
    landing, landed = {}, {}
    DoorSpread.resetRuntimeState()
    queue, cursor, doorClaims, confirmations = {}, 1, {}, nil
    requests = {}
    settled, tokens = {}, {}
    queueDay, queueHour = nil, nil
    liveFallback = {}
    needsLiveReconcile = false
    pass = nil
    seenNpcRefGeneration = nil
end

return Lane
