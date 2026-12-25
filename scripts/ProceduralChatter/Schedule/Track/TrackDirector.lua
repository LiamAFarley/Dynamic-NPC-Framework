


local core = require('openmw.core')
local util = require('openmw.util')
local world = require('openmw.world')
local types = require('openmw.types')
local Time = require('scripts.ProceduralChatter.Shared.TimeService')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Cursor = require('scripts.ProceduralChatter.Schedule.Track.TrackCursor')
local Compiler = require('scripts.ProceduralChatter.Schedule.Track.TrackCompiler')
local Registry = require('scripts.ProceduralChatter.Schedule.Track.PerformRegistry')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local BehaviorBlock = require('scripts.ProceduralChatter.State.BehaviorBlock')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Schedules = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local Identity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Log = require('scripts.ProceduralChatter.Shared.PCLog')
local FramePlayer = require('scripts.ProceduralChatter.Shared.FramePlayer')
local Director = {}
local counts = {}
local nextTick = 0


local SWEEP_SECONDS = 1
local SWEEP_SLICES = 10
local pass, passCount, passIndex = nil, 0, 1
local fullPass = true


local STALL_MINUTES = 60
local SNAP_SECONDS = 30


local lastStall = {}

local function count(reason)
    counts[reason] = (counts[reason] or 0) + 1
end
function Director.diagnostics() return { reasons = counts, cursors = Cursor.rows() } end
function Director.note(reason) count(reason) end

local function scheduling() return Config.SCHEDULE_ENABLED and Config.SCHEDULE_MOVEMENT_ENABLED end






local homeTrack, homeDetails, homeKnown = nil, {}, {}
local HOME_RECHECK_SECONDS = 10

local function compiled(segments, from, to)
    local track = assert(Compiler.compile(segments, from, to))
    track.revision = Identity.hashValue(track)
    return track
end

local function clock(minutes) return string.format('%d:%02d', math.floor(minutes / 60), minutes % 60) end


local guestTracks = {}

local function guestTrack(npcId)
    local Sleep = require('scripts.ProceduralChatter.Sleep.Config')
    local blocks = math.floor((Sleep.GUEST_TO - Sleep.GUEST_FROM) * 60 / Sleep.BEDTIME_BLOCK_MINUTES) + 1
    local block = tonumber(Identity.stableHash(tostring(npcId)), 16) % blocks
    if not guestTracks[block] then
        local from = Sleep.GUEST_FROM * 60
        local segments = { { at = clock(from + block * Sleep.BEDTIME_BLOCK_MINUTES), ['do'] = { sleep = true } } }
        if block > 0 then table.insert(segments, 1, { at = clock(from), ['do'] = { free = true } }) end
        guestTracks[block] = compiled(segments, Sleep.GUEST_FROM, Sleep.GUEST_UNTIL)
    end
    return guestTracks[block], block
end


local function nightHere(npc, cellKey)
    local Eligibility = require('scripts.ProceduralChatter.Sleep.Eligibility')
    if Eligibility.isSleepExcluded(npc) then return nil end
    if Eligibility.keepsPost(npc) then return 'home' end
    if npc.cell.isExterior then return nil end
    if not require('scripts.ProceduralChatter.Profiles.ProfileResolver').isTavernCell(cellKey) then return 'home' end
    return not require('scripts.ProceduralChatter.Managers.ServicePolicy').isServiceNpc(npc) and 'guest' or nil
end

local function homeAssignment(npc)
    if not Config.SLEEP_MANAGER_ENABLED then return nil, nil end
    local cell = npc.cell
    if not cell or not npc.enabled then return nil, nil end
    local cellKey = NPCState.currentCellNameForProfile(npc)
    local known = homeKnown[npc.id]
    local now = core.getSimulationTime()
    if not known or known.cellKey ~= cellKey or (not known.home and now >= known.recheckAt) then
        known = { cellKey = cellKey, recheckAt = now + HOME_RECHECK_SECONDS,
            home = nightHere(npc, cellKey) }
        homeKnown[npc.id] = known
    end
    if not known.home then return nil, nil end
    if known.home == 'guest' then
        if not known.details then
            local track, block = guestTrack(npc.id)
            known.details = { track = track, blockToken = 'guest|' .. block .. '|' .. cellKey, home = true, seats = true }
        end
        return cellKey, known.details
    end
    local details = homeDetails[cellKey]
    if not details then
        if not homeTrack then
            local Sleep = require('scripts.ProceduralChatter.Sleep.Config')
            local from = Sleep.BED_HOUR * 60
            homeTrack = compiled({ { at = clock(from), ['do'] = { sleep = 'auto' } } }, Sleep.BED_HOUR, Sleep.WAKE_HOUR)
        end
        details = { track = homeTrack, blockToken = 'home|' .. cellKey, home = true }
        homeDetails[cellKey] = details
    end
    return cellKey, details
end


local function assigned(npc)
    if scheduling() and Schedules.hasSchedule(npc.recordId) then
        local cell, cellType, details = Schedules.getCurrentAssignment(npc.recordId, Time.getDayIndex(), Time.getHour())
        if cell or not Schedules.fillsGaps(npc.recordId) then return cell, cellType, details end
    end
    local cellKey, details = homeAssignment(npc)
    return cellKey, cellKey and (npc.cell.isExterior and 'exterior' or 'interior') or nil, details
end

function Director.assignment(npc)
    local _, _, details = assigned(npc)
    return details
end


local NIGHT_FROM, NIGHT_TO, LOOK_STEP_HOURS = 18, 8, 0.5


local windowed = setmetatable({}, { __mode = 'k' })

local function sleepWindowed(track, npc)
    local reservation = npc and require('scripts.ProceduralChatter.Sleep.BedPreference').get(npc.id, npc.cell)
    local block = reservation and tonumber(reservation.block) or 0
    local byBlock = windowed[track]
    if not byBlock then byBlock = {}; windowed[track] = byBlock end
    if not byBlock[block] then
        local Sleep = require('scripts.ProceduralChatter.Sleep.Config')
        local range = (Sleep.BEDTIME_TO - Sleep.BEDTIME_FROM) % 24
        byBlock[block] = Compiler.withSleepWindow(track, (Sleep.BEDTIME_FROM * 60) % 1440,
            (range + Sleep.SLEEP_HOURS) * 60, block * Sleep.BEDTIME_BLOCK_MINUTES, Sleep.SLEEP_HOURS * 60)
    end
    return byBlock[block]
end



function Director.sleepsHereTonight(npc, cellKey)
    if not (scheduling() and Schedules.hasSchedule(npc.recordId)) then
        local home, details = homeAssignment(npc)
        return home ~= nil and not details.seats and Utils.sameCellIdentity(home, cellKey)
    end
    local day, hour = Time.getDayIndex(), Time.getHour()
    for step = 0, 24 / LOOK_STEP_HOURS - 1 do
        local at = hour + step * LOOK_STEP_HOURS
        local h = at % 24
        if h >= NIGHT_FROM or h < NIGHT_TO then
            local cell, _, details = Schedules.getCurrentAssignment(npc.recordId, (day + math.floor(at / 24)) % 7, h)
            local track = details and details.track
            if cell and track and not track.implicit and Utils.sameCellIdentity(cell, cellKey) then
                if track.autoSleep then track = sleepWindowed(track, npc) end
                local segment = Compiler.current(track, h)
                if segment and segment.kind == 'sleep' then
                    return not (segment.posture and segment.posture.bedPool)
                end
            end
        end
    end
    return false
end


local describeAt
describeAt = function(details, hour, gameTime, npc, depth)
    local track = details and details.track
    if not track or track.implicit then return nil end
    if track.autoSleep then track = sleepWindowed(track, npc) end
    local segment, index, age = Compiler.current(track, hour)
    if not segment then return nil end
    local absolute = gameTime / 60
    local start = absolute - ((hour * 60 - track.startMinute) % 1440)
    local row = { blockToken = tostring(details.blockToken) .. ':' .. tostring(math.floor(start + 0.001)),
        segmentIndex = index, segment = segment, kind = segment.kind,
        stepState = 'pending', firstAttemptMinute = absolute, quantum = 15, bake = track,
        revision = track.revision or Identity.hashValue(track), allowInstant = details.allowInstant ~= false,
        graceDuration = tonumber(details.graceDuration), startMinute = start + segment.offset,
        endMinute = start + segment.finish, blockEnd = start + track.duration,
        warm = age < segment.warmupMinutes, age = age }


    if npc and segment.kind == 'sleep' and segment.offset == 0 and (depth or 0) < 4
        and Schedules.hasSchedule(npc.recordId) then
        local today = math.floor(core.getGameTime() / 86400)
        local function dayOf(minute) return (Time.getDayIndex() - (today - math.floor(minute / 1440))) % 7 end
        local before = start - 1
        local cellNow = Schedules.getCurrentAssignment(npc.recordId, dayOf(absolute), hour)
        local cellBefore, _, previous = Schedules.getCurrentAssignment(npc.recordId, dayOf(before),
            (before % 1440) / 60)
        local prior = previous and cellBefore and Utils.sameCellIdentity(cellBefore, cellNow)
            and describeAt(previous, (before % 1440) / 60, before * 60, npc, (depth or 0) + 1)
        if prior and prior.kind == 'sleep' then
            row.sleepFromMinute = prior.sleepFromMinute or prior.startMinute
            row.warm = absolute < row.sleepFromMinute + segment.warmupMinutes
        end
    end
    return row
end

function Director.describe(details, npc)
    return describeAt(details, Time.getHour(), core.getGameTime(), npc)
end



function Director.inArrivalWindow(npc)
    local row = Director.describe(Director.assignment(npc), npc)
    if not row then return nil end
    local blockStart = row.startMinute - row.segment.offset
    return core.getGameTime() / 60 < blockStart + Cursor.smoothWindowHours(row) * 60
end

function Director.debugDescribeAt(details, hour, gameTime)
    return describeAt(details, tonumber(hour), tonumber(gameTime))
end

function Director.debugDescriptionEquivalence()
    local function details(token, startMinute, duration, segments)
        return {
            blockToken = token,
            allowInstant = true,
            track = {
                startMinute = startMinute,
                duration = duration,
                revision = 7,
                segments = segments,
            },
        }
    end
    local function check(token, startMinute, duration, segments, hour, gameTime, expectedIndex, expectedToken)
        local input = details(token, startMinute, duration, segments)
        local first = Director.debugDescribeAt(input, hour, gameTime * 60)
        local second = Director.debugDescribeAt(input, hour, gameTime * 60)
        local stable = first ~= nil and second ~= nil
            and first.blockToken == second.blockToken
            and first.segmentIndex == second.segmentIndex
            and first.revision == second.revision
        local matches = stable and first.segmentIndex == expectedIndex
            and first.blockToken == expectedToken and first.revision == 7
        return {
            pass = matches,
            stable = stable,
            segmentIndex = first and first.segmentIndex or nil,
            expectedSegmentIndex = expectedIndex,
            blockToken = first and first.blockToken or nil,
            expectedBlockToken = expectedToken,
            revision = first and first.revision or nil,
        }
    end
    return {
        normal = check("normal", 480, 60, {
            { offset = 0, finish = 30, kind = "free", warmupMinutes = 0 },
            { offset = 30, finish = 60, kind = "free", warmupMinutes = 0 },
        }, 8.0, 480, 1, "normal:480"),
        boundary = check("boundary", 480, 60, {
            { offset = 0, finish = 30, kind = "free", warmupMinutes = 0 },
            { offset = 30, finish = 60, kind = "free", warmupMinutes = 0 },
        }, 8.5, 510, 2, "boundary:480"),
        overnight = check("overnight", 1380, 120, {
            { offset = 0, finish = 90, kind = "free", warmupMinutes = 0 },
            { offset = 90, finish = 120, kind = "free", warmupMinutes = 0 },
        }, 0.5, 1470, 2, "overnight:1380"),
    }
end

local function same(a, b)
    return a and b and a.blockToken == b.blockToken and a.segmentIndex == b.segmentIndex
        and a.revision == b.revision
end


function Director.isCurrentTrack(target, details, npc)
    if not (target and target.track) then return false end
    return same(target.track, Director.describe(details, npc))
end

function Director.cancelPendingPlacement(npc, target)
    if not (npc and target) then return end
    if target.attendance then
        require('scripts.ProceduralChatter.Managers.SermonAudience')
            .cancelPendingPlacement(npc.id, target.attendance)
    end
    if target.bedBinding then
        require('scripts.ProceduralChatter.Sleep.BedAssignment')
            .cancelPendingTrackBinding(npc.id, target.bedBinding)
    end
    if target.seatBinding then
        require('scripts.ProceduralChatter.Managers.SittingTrackBindings')
            .cancelPendingTrackBinding(npc.id, target.seatBinding)
    end
end

function Director.servesGoal(system, id)
    return require('scripts.ProceduralChatter.Shared.TrackPolicy').serves(system, id)
end

local function runActive(row)
    if not row or not row.runId then return false end
    local run = require('scripts.ProceduralChatter.Sequences.SequenceRunStore').get(row.runId)
    return run and run.status == 'active'
end

local function clearTrackArrival(id, row)
    local walk = Intents.getKey(id, 'pendingArrivalWalk')
    if walk and row and walk.trackToken == row.token then
        Intents.clearKey(id, 'pendingArrivalWalk')
        return true
    end
    return false
end



local HANDED_BACK_BY_CHILD = {
    run_completed = true, activity_completed = true, wake_completed = true, attendance_ended = true,
    step_stalled = true,
}

local function finish(npc, row, reason)
    if clearTrackArrival(npc.id, row) then npc:sendEvent('PC_HTNIntentDirty', {}) end
    row.stepState, row.reason = 'complete', reason
    Cursor.put(npc.id, row)
    count(reason)


    if not HANDED_BACK_BY_CHILD[reason] then
        require('scripts.ProceduralChatter.Chooser.Endings').ended(npc.id, 'schedule_row')
    end
end

function Director.onSegmentComplete(id, token, reason)
    local row = Cursor.get(id)
    if not row or (token and row.token ~= token) then return end
    if row.segment and row.segment.routinePolicy and row.segment.routinePolicy.cycle then return end
    clearTrackArrival(id, row)
    row.stepState, row.reason = 'complete', reason or 'completed'
    Cursor.put(id, row)
end


local FLOOR_SLEEP_AFTER_MINUTES = 15

local function floorSleep(npc, row, cellKey, instant)

    if not require('scripts.ProceduralChatter.State.NPCState').canFloorSleep(npc.id) then return end
    local p = npc.position
    Intents.set(npc.id, 'floorSleep', { cellKey = cellKey, pos = { x = p.x, y = p.y, z = p.z }, trackToken = row.token,
        asleep = instant or nil, at = core.getSimulationTime() })

    npc:sendEvent('PC_HTNIntentDirty', {})
    Log.info('[TrackDirector] floor sleep npc=%s row=%s: %s', tostring(npc.recordId), tostring(row.token),
        row.keepsPost and 'keeps its post' or instant and 'no seat' or string.format('no seat after %d minutes', FLOOR_SLEEP_AFTER_MINUTES))
    count('floor_sleep')
end


local function onSeatRefused(npcId, token, note)
    return function(reason)
        local row = Cursor.get(npcId)
        if not (row and row.token == token) then return end
        row.reason = 'seat:' .. tostring(reason)
        count(row.reason)
        note(row)
        Cursor.put(npcId, row)
    end
end


local function noSeat(npcId, row, minute)
    row.seatMinute = minute
    if row.kind == 'free' then require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, 'no_seat') end
end



local function seatForRow(npc, row, minute, pool, instant)
    if Intents.hasKey(npc.id, 'assignedSeat') then return end
    if row.seatMinute and minute < row.seatMinute + row.quantum then return end
    local served, why, passes = require('scripts.ProceduralChatter.Managers.SittingGlobal').serveTrackSeat(npc, row, {
        pool = pool, instant = instant,
        onRefused = onSeatRefused(npc.id, row.token, function(current) noSeat(npc.id, current, minute) end) })
    if served then return end
    count('seat:' .. tostring(why))
    if not passes then noSeat(npc.id, row, minute) end
    if not passes or row.reason ~= 'seat:' .. tostring(why) then
        row.reason = 'seat:' .. tostring(why)
        Cursor.put(npc.id, row)
    end
end


local function dispatchesAct(row)
    local segment = row.segment
    return row.kind ~= 'free' or segment.seat ~= nil
        or require('scripts.ProceduralChatter.Shared.TrackPolicy').seatsFirst(segment)
        or (segment.where ~= nil and (segment.where.position ~= nil or segment.where.native == true))
end


local function seatThroughFreeRow(npc, row, minute, instant)
    local seated, pool = require('scripts.ProceduralChatter.Shared.TrackPolicy').seatsFirst(row.segment)
    if seated and not NPCState.isSitting(npc.id) then
        seatForRow(npc, row, minute, pool, instant)
    end
end




local function seatSleeper(npc, row, cellKey, minute, instant)
    local npcId = npc.id
    if Intents.hasKey(npcId, 'floorSleep') then return end
    if row.keepsPost then return floorSleep(npc, row, cellKey, instant) end
    local Sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    local seat = Intents.getKey(npcId, 'assignedSeat')
    if seat then
        if seat.sleep then
            if row.seatlessSince then
                row.seatlessSince, row.seatTries = nil, nil
                Cursor.put(npcId, row)
            end
        elseif not (seat.setup or seat.authoredTrackToken or seat.attendanceWindowId or Sitting.isStandingUp(npcId)
            or require('scripts.ProceduralChatter.Sequences.SequenceRunQuery').playsIn(npcId)) then
            Sitting.sleepInOwnSeat(npc, seat, row)
        end
        return
    end
    if not row.seatlessSince then row.seatlessSince = minute; Cursor.put(npcId, row) end
    local late = minute >= row.seatlessSince + FLOOR_SLEEP_AFTER_MINUTES
    local tries, blocked = row.seatTries or 0, false
    if tries == 0 or (tries == 1 and late) then

        local verdict = tries == 0 and require('scripts.ProceduralChatter.Sleep.BedQuestion').verdict(npcId, row.token)
        local handed = verdict and verdict.seatsAsked and { verdict.seat } or nil
        local served, why, passes = Sitting.serveTrackSeat(npc, row, { sleep = true, instant = instant, ranked = handed,
            onRefused = onSeatRefused(npcId, row.token, function(current) current.seatTries = tries + 1 end) })
        if served or why == 'not_baked' then return end
        blocked = passes
        if not passes then
            tries = tries + 1
            row.seatTries, row.reason = tries, 'seat:' .. tostring(why)
            Cursor.put(npcId, row)
            count(row.reason)
        end
    end
    if late and (tries >= 2 or blocked) or instant and tries >= 1 then floorSleep(npc, row, cellKey, instant) end
end

local BUSY_KEYS = { 'convPartner', 'convReturn', 'sequenceAction', 'seatedSequence', 'sequenceReturn' }
local RUN_KEYS = { sequenceAction = true, seatedSequence = true }

local function busyHeld(id)
    for _, key in ipairs(BUSY_KEYS) do
        if Intents.hasKey(id, key) then return true end
    end
    return false
end



local function stillPackage()
    return { type = 'Wander', distance = 0, duration = 5 * 3600, isRepeat = true }
end

local function staticPost(segment)
    return segment ~= nil and segment.where ~= nil and segment.where.static == true
end

local function holdsStill(id)
    local held = Intents.getKey(id, 'scheduleWander')
    return held ~= nil and tonumber(held.distance) == 0
end

local function holdStill(npc)
    if holdsStill(npc.id) then return end
    Intents.set(npc.id, 'scheduleWander', stillPackage())
    if not busyHeld(npc.id) then npc:sendEvent('PC_StartWander', {}) end
end

local function releaseStill(npc)
    if not holdsStill(npc.id) then return end
    Intents.clearKey(npc.id, 'scheduleWander')
    if not busyHeld(npc.id) then npc:sendEvent('PC_StartWander', {}) end
end

local function teardown(npc, row, reason, successor)
    if not row then return end
    clearTrackArrival(npc.id, row)
    if staticPost(row.segment) then releaseStill(npc) end


    local delegated = false
    local onFloor = Intents.getKey(npc.id, 'floorSleep')
    if onFloor and not onFloor.release then
        local released = { release = true }
        for k, v in pairs(onFloor) do released[k] = v end
        released.release = true
        Intents.set(npc.id, 'floorSleep', released)
        delegated = true
    end
    if row.segment and row.segment.seat then
        delegated = require('scripts.ProceduralChatter.Managers.SittingGlobal').releaseAuthoredSeat(npc, row.token)
            or delegated
    end
    if row.segment and row.segment.routinePolicy then
        require('scripts.ProceduralChatter.Managers.SequenceManager').cancelScheduleRuns(npc.id, reason)
    elseif row.runId then
        require('scripts.ProceduralChatter.Managers.SequenceManager').cancelRun(row.runId, reason)
    end



    local pool = row.segment and row.segment.posture and row.segment.posture.seatPool
    local nextPool = successor and successor.segment and successor.segment.posture
        and successor.segment.posture.seatPool

    local seat = (row.sleepsSeated or row.kind == 'sleep' or pool and pool ~= nextPool)
        and Intents.getKey(npc.id, 'assignedSeat')
    if seat and not seat.sequenceRunId and not seat.authoredTrackToken then
        require('scripts.ProceduralChatter.Managers.SittingGlobal').onCancelSittingForNpc({
            npc = npc, reason = 'track_posture_end', force = true })
        delegated = true
    end
    if row.attending then

        delegated = Intents.hasKey(npc.id, 'attend') or delegated
        require('scripts.ProceduralChatter.Managers.SermonAudience').releaseListener(npc.id, reason)
    end
    if row.kind == 'sleep' and Intents.hasKey(npc.id, 'assignedBed') then


        local routine = successor and successor.kind == 'perform'
        require('scripts.ProceduralChatter.Sleep.WakeController').forceWake(npc.id, false, false,
            { npc = npc, keepOutfit = routine, toRoutine = routine })
        delegated = true
    end


    if not delegated and row.stepState ~= 'complete' and reason ~= 'schedule_departure'
        and not (successor and successor.kind ~= 'free') then
        require('scripts.ProceduralChatter.Chooser.Endings').ended(npc.id, 'schedule_row')
    end
    npc:sendEvent('PC_HTNIntentDirty', {})
end



local function segmentPosition(npc, segment)
    local where = segment and segment.where
    if not where then return nil end
    if where.position then return where.position, where.yaw end
    if not where.native then return nil end
    local cellName, pos, rot = NPCState.loadNativeOrigin(npc)
    if not (pos and Utils.sameCellIdentity(cellName, NPCState.currentCellNameForProfile(npc))) then return nil end
    local forward = rot and rot * util.vector3(0, 1, 0)
    return { x = pos.x, y = pos.y, z = pos.z }, forward and math.atan2(forward.x, forward.y)
end




local function rowOwnsRun(row, runId)
    if runId == row.runId then return true end
    if not (runId and row.segment and row.segment.routinePolicy and row.segment.routinePolicy.cycle) then return false end
    local run = require('scripts.ProceduralChatter.Sequences.SequenceRunStore').get(runId)
    return run ~= nil and run.source == 'schedule' and tostring(run.sourceToken) == tostring(row.token)
end



local function busyOwnedBy(intents, row)
    if not (row and row.runId) then return false end
    for _, key in ipairs(BUSY_KEYS) do
        local intent = intents[key]
        if intent and not (RUN_KEYS[key] and rowOwnsRun(row, intent.runId)) then return false end
    end
    return true
end

local function policyBlocked(npc, cellKey, row)
    local Policy = require('scripts.ProceduralChatter.Schedule.Background.Policy')
    local reason = Policy.blocked(npc, cellKey, Time.getDayIndex(), Time.getHour())
    if reason == 'local_busy_guard' and busyOwnedBy(Intents.get(npc.id), row) then return nil end
    return reason
end

local function movementBlocked(intents)
    return intents.scheduleDeparture or intents.pendingArrivalWalk or intents.pendingTransitionWalk
        or intents.pendingExteriorTravel or intents.waitWrapUp or intents.wakeRequest
end




local function teardownBlocked(npc, cellKey, row)
    return policyBlocked(npc, cellKey, row) or (movementBlocked(Intents.get(npc.id)) and 'movement')
end



local function teardownDeadline(old, desired)
    local hours = desired and tonumber(desired.graceDuration)
    if not hours or hours < 0 then hours = Cursor.smoothWindowHours(old) end
    return old.blockEnd + hours * 60
end






local function holdForTeardown(npc, old, desired, cellKey, minute)
    if not (old and desired and not same(old, desired) and old.cellKey == cellKey
        and old.segment and old.segment.teardown == 'delayed' and old.blockEnd
        and minute >= old.blockEnd and runActive(old)) then
        return false
    end
    local manager = require('scripts.ProceduralChatter.Managers.SequenceManager')
    if not manager.hasTeardownPhase(old.runId) then return false end
    if not old.teardownHeld then
        old.teardownHeld = true
        old.teardownDeadline = teardownDeadline(old, desired)
        Cursor.put(npc.id, old)
        Log.info('[TrackDirector] teardown hold npc=%s run=%s until=%.1f', tostring(npc.recordId),
            tostring(old.runId), old.teardownDeadline)
    end
    if minute < old.teardownDeadline then
        if not old.teardownBegun then
            old.teardownBegun = true
            Cursor.put(npc.id, old)
            manager.beginTeardown(old.runId, 'schedule_block_end')
        end
        return true
    end
    manager.wrapTeardown(old.runId)
    count('teardown_wrapped')
    return false
end



function Director.teardownDeadlineFor(npc)
    local row = Cursor.get(npc.id)
    if not (row and row.blockEnd) then return nil, row end
    return row.teardownHeld and row.teardownDeadline
        or teardownDeadline(row, Director.describe(Director.assignment(npc), npc)), row
end

function Director.pastTeardownWindow(npc)
    local deadline = Director.teardownDeadlineFor(npc)
    return deadline ~= nil and core.getGameTime() / 60 >= deadline
end


local lastDecline = {}




function Director.releaseEndedForWait(npc)
    local row = Cursor.get(npc.id)
    if not (row and row.kind == 'perform' and (row.attending or row.runId)) then return false end
    local declined
    if row.segment and row.segment.seat then declined = 'authored_seat'
    elseif row.stepState == 'complete' or row.stepState == 'fallback' then declined = row.stepState
    elseif not Cursor.pastSmoothWindow(npc.id) then return false
    else declined = teardownBlocked(npc, NPCState.currentCellNameForProfile(npc), row)
    end
    if declined then
        if lastDecline[npc.id] == declined then return false end
        lastDecline[npc.id] = declined
        Log.info('[TrackDirector] Wait release declined npc=%s reason=%s', tostring(npc.recordId), tostring(declined))
        return false
    end
    Log.info('[TrackDirector] Wait release npc=%s row=%s', tostring(npc.recordId), tostring(row.token))
    teardown(npc, row, 'schedule_segment_end')
    Cursor.clear(npc.id)
    count('wait_release')
    return true
end




function Director.disableNpcSchedule(npcId, reason)
    local row = Cursor.get(npcId)
    if not row then return false end
    local npc = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').resolve(npcId)
    if npc and npc:isValid() and not BehaviorBlock.isBlocked(npcId) then
        teardown(npc, row, reason or 'schedule_disabled')
    else
        clearTrackArrival(npcId, row)
        if row.segment and row.segment.routinePolicy then
            require('scripts.ProceduralChatter.Managers.SequenceManager')
                .cancelScheduleRuns(npcId, reason or 'schedule_disabled')
        elseif row.runId then
            require('scripts.ProceduralChatter.Managers.SequenceManager')
                .cancelRun(row.runId, reason or 'schedule_disabled')
        end
        if row.attending then
            require('scripts.ProceduralChatter.Managers.SermonAudience')
                .releaseListener(npcId, reason or 'schedule_disabled')
        end
    end
    Cursor.clear(npcId)
    return true
end







local function sleepBefore(npc, row, cellKey)
    if not (row and row.kind == 'perform' and row.segmentIndex == 1
        and cellKey and Utils.playerIsInCell(cellKey)) then return nil end
    local minute = core.getGameTime() / 60
    if minute >= row.startMinute + Cursor.smoothWindowHours(row) * 60 then return nil end
    local before = row.startMinute - 1
    local midnight = minute - Time.getHour() * 60
    local day = (Time.getDayIndex() - (before < midnight and 1 or 0)) % 7
    local hour = (Time.getHour() - (minute - before) / 60) % 24
    local cell, cellType, prev = Schedules.getCurrentAssignment(npc.recordId, day, hour)
    if not prev then return nil end
    local prevKey = require('scripts.ProceduralChatter.Schedule.Background.Placement').destination(npc,
        { cellName = cell, cellType = cellType, details = prev })
    if not (prevKey and Utils.sameCellIdentity(prevKey, cellKey)) then return nil end
    local sleep = describeAt(prev, hour, before * 60, npc)
    if not (sleep and sleep.kind == 'sleep' and math.abs(sleep.blockEnd - row.startMinute) < 1) then return nil end
    local cursor = Cursor.get(npc.id)
    if same(cursor, row) or (same(cursor, sleep) and cursor.cellKey == cellKey) then return nil end
    return sleep
end





local function spinUpBefore(npc, row, details, cellKey)
    if not (row and row.kind == 'sleep' and row.segmentIndex > 1 and row.bake
        and cellKey and Utils.playerIsInCell(cellKey)) then return nil end
    local opener = row.bake.segments[row.segmentIndex - 1]
    if not (opener and opener.kind == 'perform') then return nil end
    local minute = core.getGameTime() / 60

    local at = row.startMinute - row.segment.offset + opener.offset + 0.5
    local prev = describeAt(details, (Time.getHour() - (minute - at) / 60) % 24, at * 60, npc)
    if not (prev and prev.segmentIndex == row.segmentIndex - 1) then return nil end
    if minute >= prev.startMinute + Cursor.smoothWindowHours(prev) * 60 then return nil end
    local cursor = Cursor.get(npc.id)
    if same(cursor, prev) or same(cursor, row) then return nil end
    return prev
end




local function skipWindUp(npc, row, old)
    if not (row and row.kind == 'sleep' and row.segmentIndex > 1 and row.bake) then return end
    local opener = row.bake.segments[row.segmentIndex - 1]
    if not (opener and opener.kind == 'perform') then return end
    if old and old.blockToken == row.blockToken and old.segmentIndex == row.segmentIndex - 1
        and old.revision == row.revision then return end
    local entry = Registry.resolve(opener.ref)
    for _, step in ipairs(entry and entry.definition.steps or {}) do
        if step.action == 'prop.unequip' and step.recordId == '@outfit' and step.keepAfterRun then
            npc:sendEvent('PC_SequenceStripOutfit', { keepId = 'track:' .. row.blockToken })
            Log.info('[TrackDirector] wind-up skipped npc=%s ref=%s: undressed for %s', tostring(npc.recordId),
                tostring(opener.ref), tostring(row.blockToken))
            count('wind_up_skipped')
            return
        end
    end
end





local function queuesNext(row)
    if not (Config.SLEEP_MANAGER_ENABLED and row and row.bake and row.segmentIndex) then return false end
    local nextSegment = row.bake.segments[row.segmentIndex + 1]
    return nextSegment ~= nil and nextSegment.kind == 'sleep'
end



local function earlySuccessor(row, details, npc)
    if not queuesNext(row) then return nil end
    local minute = core.getGameTime() / 60
    local nextSegment = row.bake.segments[row.segmentIndex + 1]

    local at = row.startMinute - row.segment.offset + nextSegment.offset + 0.5
    local nextRow = describeAt(details, (Time.getHour() + (at - minute) / 60) % 24, at * 60, npc)
    if not (nextRow and nextRow.blockToken == row.blockToken and nextRow.revision == row.revision
        and nextRow.segmentIndex == row.segmentIndex + 1) then return nil end

    nextRow.startMinute, nextRow.firstAttemptMinute, nextRow.earlyStart = minute, minute, true
    nextRow.warm, nextRow.age = true, 0
    return nextRow
end


local function scheduledCell(npc)
    local cell, cellType, details = assigned(npc)
    if not details then return nil, nil end
    if details.home then return cell, details end
    return require('scripts.ProceduralChatter.Schedule.Background.Placement').destination(npc,
        { cellName = cell, cellType = cellType, details = details }), details
end





local function currentRow(npc, details, cellKey, old)
    local desired = Director.describe(details, npc)
    desired = spinUpBefore(npc, desired, details, cellKey) or desired
    if old and old.earlyStart and desired and old.blockToken == desired.blockToken
        and old.revision == desired.revision and old.segmentIndex == desired.segmentIndex + 1 then
        return old
    end
    return desired
end




local function snapClaims(npc, row)
    local walk = Intents.getKey(npc.id, 'pendingArrivalWalk')
    if walk and walk.source == 'track_segment' then Intents.clearKey(npc.id, 'pendingArrivalWalk') end
    local key
    if row.kind == 'sleep' then
        key = not Intents.hasKey(npc.id, 'wakeRequest')
            and not require('scripts.ProceduralChatter.Sleep.SleepPoseGuard').movementOwns(npc.id)
            and 'assignedBed'
    elseif row.kind ~= 'free' and require('scripts.ProceduralChatter.Shared.TrackPolicy').rowServes('sitting', row)
        and not NPCState.isSitting(npc.id) then
        key = 'assignedSeat'
    end
    local claim = key and Intents.getKey(npc.id, key)
    if claim and claim.teleport ~= true then
        claim.teleport, claim.skipWalk = true, true
        Intents.set(npc.id, key, claim)
    end
    npc:sendEvent('PC_HTNIntentDirty', {})
end



function Director.handsOffAtRunEnd(npcId, token)
    local row = Cursor.get(npcId)
    return row ~= nil and token ~= nil and row.token == tostring(token) and queuesNext(row)
end

function Director.resolveSegmentPlacement(npc, details, cellKey, background, describedRow)
    local row = describedRow or Director.describe(details, npc)

    if spinUpBefore(npc, row, details, cellKey) then return nil end
    local sleep = Config.SLEEP_MANAGER_ENABLED and sleepBefore(npc, row, cellKey)
    if sleep then
        local target, reason = require('scripts.ProceduralChatter.Sleep.BedAssignment').resolveTrackBinding(npc, cellKey,
            sleep.segment.posture and sleep.segment.posture.bedPool)
        if target then target.track, target.wakeFrom = row, sleep; return target end
        count('wake_bed:' .. tostring(reason))
    end
    if not row or (row.warm and not background) then return nil end
    local segment = row.segment
    local wherePos, whereYaw = segmentPosition(npc, segment)
    if wherePos then
        return { position = wherePos, yaw = whereYaw, source = 'track_authored', track = row,
            static = staticPost(segment) or nil }
    end
    if row.kind == 'perform' and segment.role then


        local audience = require('scripts.ProceduralChatter.Managers.SermonAudience')
        local window = audience.venueFor(cellKey, segment.ref, segment.role)
        if window then
            local target = audience.previewPlacement(window, npc, segment.slot)
            if target then target.track = row; return target end
        end
    end
    if row.kind == 'sleep' and Config.SLEEP_MANAGER_ENABLED then
        local target, reason = require('scripts.ProceduralChatter.Sleep.BedAssignment').resolveTrackBinding(npc, cellKey,
            segment.posture and segment.posture.bedPool)
        if target then target.track = row; return target end
        count('bed:' .. tostring(reason))
    end
    return nil
end


function Director.confirmPlacement(npc, target)
    local row = target.track

    if not row then return true end
    local current = Director.describe(Director.assignment(npc), npc)
    if not same(row, current) then
        Director.cancelPendingPlacement(npc, target)
        count('stale_confirmation')
        return false
    end
    local terminalOk = true
    if target.bedBinding then
        local b = target.bedBinding
        local ok, reason = require('scripts.ProceduralChatter.Sleep.BedAssignment').claimBakedBedForBackground(
            npc.id, b.placementKey, { guaranteed = true, purpose = 'bed', trackBinding = true,
                candidateId = b.candidateId, cellKey = b.cellKey, actor = npc })
        if not ok then
            terminalOk = false
            row.reason = 'bed_claim:' .. tostring(reason)
            count(row.reason)
        end
    end
    if target.attendance then
        local owner = require('scripts.ProceduralChatter.Managers.SermonAudience')
        local cellKey = NPCState.currentCellNameForProfile(npc)
        local window = owner.venueFor(cellKey, row.segment.ref, row.segment.role)
        if window and owner.venueKeyMatches(window, target.attendance.audienceKey) then
            local ok, reason
            if target.seatBinding then



                ok, reason = owner.assignBakedSeat(window, npc, target.attendance.slot, target.seatBinding)
                require('scripts.ProceduralChatter.Managers.SittingTrackBindings')
                    .cancelPendingTrackBinding(npc.id, target.seatBinding)
                if not ok then count('seat_claim:' .. tostring(reason)) end
            end


            if not ok then ok, reason = owner.assignSlot(window, npc, target.attendance.slot, { place = true }) end
            if ok then
                owner.cancelPendingPlacement(npc.id, target.attendance)
                row.attending, row.stepState = true, 'running'
            else
                terminalOk = false
                owner.cancelPendingPlacement(npc.id, target.attendance)
                row.reason = reason
                count('attend_confirm:' .. tostring(reason))
            end
        else
            terminalOk = false
            owner.cancelPendingPlacement(npc.id, target.attendance)
            row.reason = 'attend_window_missing'
            count(row.reason)
        end
    end
    if not terminalOk then
        Director.cancelPendingPlacement(npc, target)
        Cursor.put(npc.id, row)
        return false
    end
    row.cellKey = NPCState.currentCellNameForProfile(npc)



    row.placed = target.attendance ~= nil or target.bedBinding ~= nil
        or target.source == 'track_authored' or nil
    row.token = row.blockToken .. ':' .. row.segmentIndex .. ':' .. row.revision
    if target.wakeFrom then


        local sleep = target.wakeFrom
        sleep.cellKey, sleep.placed, sleep.stepState = row.cellKey, true, 'running'
        sleep.token = sleep.blockToken .. ':' .. sleep.segmentIndex .. ':' .. sleep.revision
        skipWindUp(npc, sleep, Cursor.get(npc.id))
        Cursor.put(npc.id, sleep)
        Log.info('[TrackDirector] wake window npc=%s in bed for %s', tostring(npc.recordId), tostring(row.token))
        return true
    end
    skipWindUp(npc, row, Cursor.get(npc.id))
    Cursor.put(npc.id, row)
    return true
end


local function stall(npc, row, reason)
    local key = tostring(row and row.token) .. '|' .. tostring(reason)
    if lastStall[npc.id] ~= key then
        lastStall[npc.id] = key
        Log.info('[TrackDirector] parked npc=%s row=%s reason=%s', tostring(npc.recordId),
            tostring(row and row.token), tostring(reason))
    end
    return true
end



local SCHEDULE_VETOES = { policy = true, destination_policy = true, profile = true, external_disable = true }

local function startSegment(npc, details, targetKey, currentKey)
    if require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').owns(npc.id) then return true end


    local laneRow = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').get(npc.id)
    if laneRow and laneRow.pendingArrival and laneRow.pendingArrival.applying then return true end
    if not (scheduling() or Config.SLEEP_MANAGER_ENABLED) then return false end
    local sweep = currentKey ~= nil
    if not currentKey then
        local scheduledDetails
        targetKey, scheduledDetails = scheduledCell(npc)
        details = details or scheduledDetails
        currentKey = NPCState.currentCellNameForProfile(npc)
    end
    if targetKey and not Utils.sameCellIdentity(targetKey, currentKey) then return true end
    local peeked = Cursor.peek(npc.id)
    local desired = currentRow(npc, details, currentKey, peeked)


    if sweep and peeked and (peeked.stepState == 'complete' or peeked.stepState == 'fallback')
        and same(peeked, desired) and peeked.reason ~= 'sleep_disabled' and not queuesNext(peeked) then
        return false
    end
    local old = peeked and Cursor.get(npc.id)

    if desired == peeked then desired = old end
    if not desired then
        if old then



            local implicitNightSleep = old.kind == 'sleep' and old.cellKey == currentKey
                and targetKey and Utils.sameCellIdentity(targetKey, currentKey)
                and details and details.track and details.track.implicit
                and Time.getPeriod() == 'night' and Intents.hasKey(npc.id, 'assignedBed')
            if implicitNightSleep then
                if clearTrackArrival(npc.id, old) then npc:sendEvent('PC_HTNIntentDirty', {}) end
            else
                teardown(npc, old, 'schedule_track_end')
            end
            Cursor.clear(npc.id)
        end
        return false
    end
    local cellKey = currentKey


    if holdForTeardown(npc, old, desired, cellKey, core.getGameTime() / 60) then return true end


    if desired.kind == 'perform' and (not same(old, desired) or old.stepState == 'pending')
        and require('scripts.ProceduralChatter.Schedule.modules.ScheduleConversationRelocate')
            .interruptForTrack(npc, desired.blockToken .. ':' .. desired.segmentIndex) then
        return true
    end



    if (not same(old, desired) or old.stepState == 'pending') and dispatchesAct(desired)
        and policyBlocked(npc, cellKey, old) == 'local_busy_guard' then
        require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
            .preemptNpcForSchedule(npc, 'schedule_segment_start', {
                preserveSchedule = true,
                preserveAiPackages = true,
            })
        return true
    end
    local blocked = policyBlocked(npc, cellKey, nil)

    if blocked and details.home and SCHEDULE_VETOES[blocked] then blocked = nil end
    if blocked then return stall(npc, desired, 'policy:' .. tostring(blocked)) end
    local intents = Intents.get(npc.id)
    if not same(old, desired) and intents.pendingArrivalWalk then
        local walk = intents.pendingArrivalWalk
        if walk.source == 'track_segment' or (old and old.attending and walk.source == 'sermon_attendance') then
            Intents.clearKey(npc.id, 'pendingArrivalWalk')
            npc:sendEvent('PC_HTNIntentDirty', {})
            intents = Intents.get(npc.id)
        end
    end
    if movementBlocked(intents) then return stall(npc, desired, 'movement') end
    local minute = core.getGameTime() / 60
    if not same(old, desired) then



        if old and old.cellKey == cellKey and old.segment and old.segment.teardown == 'delayed'
            and runActive(old) and minute < desired.endMinute
            and minute < old.blockEnd and desired.segmentIndex == old.segmentIndex + 1 then
            old.teardownDeadline = old.teardownDeadline or math.min(desired.endMinute, old.blockEnd)
            if minute < old.teardownDeadline then Cursor.put(npc.id, old); return true end
        end
        if old and old.teardownDeadline and runActive(old) then count('teardown_overflow') end
        local continuingSleep = old and old.kind == 'sleep' and desired.kind == 'sleep'
            and old.cellKey == cellKey and Intents.hasKey(npc.id, 'assignedBed')
        if not continuingSleep then
            teardown(npc, old, 'schedule_segment_end', desired)
            skipWindUp(npc, desired, old)
        end
        if continuingSleep then desired.stepState = 'running' end
        desired.cellKey = cellKey
        desired.token = desired.blockToken .. ':' .. desired.segmentIndex .. ':' .. desired.revision
        Cursor.put(npc.id, desired)
        old = desired
    end
    local row = old
    local nextRow = row.stepState == 'complete' and row.cellKey == cellKey and earlySuccessor(row, details, npc)
    if nextRow then
        nextRow.cellKey = cellKey
        nextRow.token = nextRow.blockToken .. ':' .. nextRow.segmentIndex .. ':' .. nextRow.revision
        Cursor.put(npc.id, nextRow)
        Log.info('[TrackDirector] early start npc=%s %s after %s', tostring(npc.recordId),
            tostring(nextRow.token), tostring(row.token))
        count('early_start')
        row, desired = nextRow, nextRow
    end

    if row.stepState == 'complete' and row.reason == 'sleep_disabled' and Config.SLEEP_MANAGER_ENABLED then
        row.stepState, row.reason = 'pending', nil
        Cursor.put(npc.id, row)
    end
    if row.stepState == 'complete' or row.stepState == 'fallback' then return false end



    if row.stepState == 'pending' then
        local loaded = require('scripts.ProceduralChatter.Shared.ScheduleObservation').isObserved(npc)
        if loaded and not row.loadedAttemptMinute then
            row.loadedAttemptMinute = minute; Cursor.put(npc.id, row)
        elseif not loaded and row.loadedAttemptMinute then
            row.loadedAttemptMinute = nil; Cursor.put(npc.id, row)
        end
    end


    if row.stepState == 'pending' and row.loadedAttemptMinute and minute - row.loadedAttemptMinute >= STALL_MINUTES then
        if not row.snapAt and details.allowInstant ~= false then
            row.snapAt, row.warm, row.positionRequested = core.getSimulationTime(), false, nil
            row.seatMinute = nil
            Cursor.put(npc.id, row)
            snapClaims(npc, row)
            Log.info('[TrackDirector] step overdue npc=%s row=%s: placing it now', tostring(npc.recordId),
                tostring(row.token))
            count('step_snapped')
        elseif not row.snapAt or core.getSimulationTime() - row.snapAt >= SNAP_SECONDS then
            teardown(npc, row, 'step_stalled')
            finish(npc, row, 'step_stalled')
            return false
        end
    end
    local snapping = row.snapAt ~= nil
    local instant = (snapping or not desired.warm) and details.allowInstant ~= false
    local segment = row.segment
    if row.stepState == 'running' then
        if row.runId then
            local run = require('scripts.ProceduralChatter.Sequences.SequenceRunStore').get(row.runId)
            if not run or (run.status ~= 'active' and run.status ~= 'suspended') then
                if segment.routinePolicy and segment.routinePolicy.cycle then
                    for _, nextRun in ipairs(require('scripts.ProceduralChatter.Sequences.SequenceRunStore').listOwning(npc.id)) do
                        if nextRun.sourceToken == row.token then
                            row.runId = nextRun.runId; Cursor.put(npc.id, row); return true
                        end
                    end
                    if require('scripts.ProceduralChatter.Sequences.SequenceRoutineHold').isHeld(npc.id) then return true end
                    row.stepState, row.loadedAttemptMinute, row.snapAt = 'pending', nil, nil
                    Cursor.put(npc.id, row); return true
                end
                finish(npc, row, 'run_completed'); return false
            end
        elseif row.kind == 'sleep' and not row.sleepsSeated and not Intents.hasKey(npc.id, 'assignedBed') then
            finish(npc, row, 'wake_completed'); return false
        elseif row.attending and not Intents.hasKey(npc.id, 'attend') then
            finish(npc, row, 'attendance_ended'); return false
        end
        if row.kind == 'sleep' and not row.sleepsSeated
            and require('scripts.ProceduralChatter.Shared.TrackPolicy').snapAllowed(npc.id) then
            require('scripts.ProceduralChatter.Sleep.BedWalkPlacement').afterWindow(npc, STALL_MINUTES)
        end
        if row.kind == 'sleep' and row.sleepsSeated then seatSleeper(npc, row, cellKey, minute, instant) end
        if row.kind == 'free' then seatThroughFreeRow(npc, row, minute, instant) end
        if staticPost(segment) and not holdsStill(npc.id) and segmentPosition(npc, segment) then holdStill(npc) end
        return dispatchesAct(row)
    end


    if not row.placed and not row.positionRequested then
        local target = Director.resolveSegmentPlacement(npc, details, cellKey, nil, row)
        if target and instant and (snapping
            or not require('scripts.ProceduralChatter.Shared.ScheduleObservation').isObserved(npc))
            and require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane')
                .requestSegmentPlacement(npc, details, target, snapping) then
            return true
        end
        local pos, yaw = segmentPosition(npc, segment)
        if pos then
            row.positionRequested = true
            Cursor.put(npc.id, row)
            local p = npc.position
            local d = (p.x-pos.x)^2 + (p.y-pos.y)^2 + (p.z-pos.z)^2
            if d > 96^2 then
                Intents.set(npc.id, 'pendingArrivalWalk', { slotPos = pos,
                    yaw = yaw, source = 'track_segment', cellKey = cellKey,
                    createdAt = Utils.nowSeconds(), trackToken = row.token,
                    wanderPackage = staticPost(segment) and stillPackage() or nil })
                npc:sendEvent('PC_HTNIntentDirty', {})
                return true
            end
        end
    end
    if segment.seat then
        local sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
        local ok, reason = sitting.assignAuthoredSeat(npc, segment.seat, row.token)
        if not ok then row.reason = reason; count('seat:' .. tostring(reason)); return true end

        if row.kind ~= 'perform' then row.stepState = 'running'; Cursor.put(npc.id, row); return true end
        if not NPCState.isSitting(npc.id) then return true end
    end
    if row.kind == 'free' then
        local pos = segmentPosition(npc, segment)
        local placed = pos == nil or row.placed == true
        if not placed and row.positionRequested then
            local walk = Intents.getKey(npc.id, 'pendingArrivalWalk')
            local p = npc.position
            placed = not (walk and walk.trackToken == row.token)
                and (p.x-pos.x)^2 + (p.y-pos.y)^2 + (p.z-pos.z)^2 <= 96^2
        end
        if placed then
            row.stepState = 'running'; Cursor.put(npc.id, row)
            if staticPost(segment) and pos then holdStill(npc) end
            seatThroughFreeRow(npc, row, minute, instant)
        end
        return false
    end
    if segment.layers and segment.layers.startAfter == 'standing' and Intents.hasKey(npc.id, 'assignedSeat') then
        require('scripts.ProceduralChatter.Managers.SittingGlobal').onCancelSittingForNpc({
            npc = npc, reason = 'track_layer', force = true })
        return true
    end
    if segment.posture and segment.posture.seatPool then
        local sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
        if not NPCState.isSitting(npc.id) then
            seatForRow(npc, row, minute, segment.posture.seatPool, instant)
            return true
        end
        local seat = Intents.getKey(npc.id, 'assignedSeat')
        local stoolId = seat and not seat.sequenceRunId and seat.stoolId and tostring(seat.stoolId)
        local stool = stoolId and world.getObjectByFormId(
            stoolId:find('^FormId:') and stoolId or ('FormId:' .. stoolId))
        if stool and stool:isValid() and not require('scripts.ProceduralChatter.Sequences.SequenceTargetResolver')
                .matchesPool(npc, stool, segment.posture.seatPool) then
            sitting.onCancelSittingForNpc({ npc = npc, reason = 'track_posture_pool', force = true })
            return true
        end
    end
    if segment.layers and segment.layers.startAfter == 'seated' and not NPCState.isSitting(npc.id) then
        seatForRow(npc, row, minute, nil, instant)
        return true
    end
    if row.kind == 'sleep' then
        if not Config.SLEEP_MANAGER_ENABLED then finish(npc, row, 'sleep_disabled'); return false end
        local beds = require('scripts.ProceduralChatter.Sleep.BedAssignment')
        if require('scripts.ProceduralChatter.Sleep.Eligibility').keepsPost(npc) then

            row.sleepsSeated, row.keepsPost, row.stepState = true, true, 'running'
            Cursor.put(npc.id, row)
            Log.info('[TrackDirector] post sleeper npc=%s row=%s', tostring(npc.recordId), tostring(row.token))
            seatSleeper(npc, row, cellKey, minute, instant)
        elseif details.seats then
            row.sleepsSeated, row.stepState = true, 'running'
            Cursor.put(npc.id, row)
            Log.info('[TrackDirector] guest asleep in its seat npc=%s row=%s', tostring(npc.recordId), tostring(row.token))
            count('guest_sleeps')
            seatSleeper(npc, row, cellKey, minute, instant)
        elseif beds.serveTrackBinding(npc, instant, nil,
            segment.posture and segment.posture.bedPool) then
            row.stepState = 'running'; Cursor.put(npc.id, row)
        elseif Intents.hasKey(npc.id, 'assignedBed') then

            require('scripts.ProceduralChatter.Sleep.BedRecovery').recoverNpc(npc)
        elseif not npc.cell.isExterior then


            local Question = require('scripts.ProceduralChatter.Sleep.BedQuestion')
            local verdict = Question.verdict(npc.id, row.token)
            if not verdict then
                Question.want(npc, row)
            elseif not verdict.bed
                or not beds.resolveTrackBinding(npc, cellKey, segment.posture and segment.posture.bedPool) then
                row.sleepsSeated, row.stepState = true, 'running'
                Cursor.put(npc.id, row)
                Log.info('[TrackDirector] seated sleeper npc=%s row=%s: no bed in %s', tostring(npc.recordId),
                    tostring(row.token), tostring(cellKey))
                count('sleeps_seated')
                seatSleeper(npc, row, cellKey, minute, instant)
            end
        end
        return true
    end
    local entry, reason = Registry.resolve(segment.ref)
    if not entry then finish(npc, row, reason); return false end
    local audience = entry.audience
    local attendee = false
    for _, role in ipairs(audience and audience.roles or {}) do if role == segment.role then attendee = true end end
    if audience and segment.role == (audience.attendeeRole or 'attendee') then attendee = true end
    if attendee then
        row.attending = true
        Cursor.put(npc.id, row)
        local owner = require('scripts.ProceduralChatter.Managers.SermonAudience')
        local window = owner.venueFor(cellKey, segment.ref, segment.role)
        if window and not owner.getLayout(window) then
            finish(npc, row, 'attend_no_layout')
            return false
        end
        if window then


            if Intents.hasKey(npc.id, 'assignedSeat') then
                require('scripts.ProceduralChatter.Managers.SittingGlobal').onCancelSittingForNpc({
                    npc = npc, reason = 'track_attend', force = true })
                return true
            end
            local eligible, blocker = owner.isEligible(npc, window)
            if eligible then
                local ok, why



                local place = instant
                if place then ok, why = owner.seatNow(window, npc, segment.slot) end
                if not ok then ok, why = owner.assignSlot(window, npc, segment.slot, { place = place }) end
                if ok then row.stepState = 'running' else row.reason = why end
            else
                row.reason = blocker
                count('attend_ineligible:' .. tostring(blocker))
            end
        end
        Cursor.put(npc.id, row)
        return true
    end
    if Intents.hasKey(npc.id, 'sequenceReturn') or Intents.hasKey(npc.id, 'convReturn') then
        return stall(npc, row, 'return_pending')
    end
    local ref = entry.definition.sequenceRef or segment.ref
    local seatedLayer = segment.layers and (segment.layers.startAfter == 'seated' or segment.layers['while'] == 'seated')
    local manager = require('scripts.ProceduralChatter.Managers.SequenceManager')

    local intro = segment.routinePolicy and segment.routinePolicy.intro
    local first = (intro and intro ~= '') and intro or ref
    if Intents.hasKey(npc.id, 'assignedSeat') and not manager.definitionAllowsSeated(first) and not seatedLayer
        and not manager.definitionSeatHeldBy(first, npc.id) then
        require('scripts.ProceduralChatter.Managers.SittingGlobal').onCancelSittingForNpc({
            npc = npc, reason = 'schedule_track', force = true })
        return true
    end
    local spec = {
        definitionId = ref, npcId = npc.id, role = segment.role, source = 'schedule',
        sourceToken = row.token, standUp = entry.definition.standUp == true,
        trackLayers = segment.layers,
        trackTarget = segment.pool and { pool = segment.pool, slot = segment.slot } or nil,
        routinePolicy = { role = segment.role, audience = audience,
            atBlockEnd = segment.teardown == 'delayed' and 'allow_completion' or 'cancel' },
    }
    local runId, why
    if segment.routinePolicy then
        runId, why = manager.startRoutineIfNeeded(npc.id, row.token, ref, segment.routinePolicy, desired.age / 60,
            instant)
    else
        runId, why = manager.startRun(spec)
    end
    if runId then row.runId, row.stepState = runId, 'running'
    else row.reason = why; count('start:' .. tostring(why)); stall(npc, row, 'start:' .. tostring(why)) end
    Cursor.put(npc.id, row)
    return true
end

function Director.startSegment(npc, details) return startSegment(npc, details) end

function Director.boundToWindow(npc, window)
    local row = Director.describe(Director.assignment(npc), npc)
    return row and row.kind == 'perform' and row.segment.ref == window.gathering
        and row.segment.role == window.attendRole
end


function Director.poke() nextTick = 0; fullPass = true end


function Director.passing() return pass ~= nil end

local function sweepActor(npc, player)
    if not (npc and npc:isValid() and types.NPC.objectIsInstance(npc) and npc.enabled and npc ~= player) then return end
    local destination, details = scheduledCell(npc)
    local cellKey = NPCState.currentCellNameForProfile(npc)
    if destination and Utils.sameCellIdentity(destination, cellKey) then
        startSegment(npc, details, destination, cellKey)
    else
        local row = Cursor.get(npc.id)
        if row then teardown(npc, row, 'schedule_departure'); Cursor.clear(npc.id) end
    end
end


function Director.serveNow(npc)
    sweepActor(npc, FramePlayer.get())
end

function Director.onUpdate()
    if not (Config.SCHEDULE_ENABLED or Config.SLEEP_MANAGER_ENABLED) then pass = nil; return end
    local now = core.getSimulationTime()
    if fullPass or (not pass and now >= nextTick) then
        pass, passIndex = world.activeActors, 1
        passCount = #pass
        nextTick = now + SWEEP_SECONDS
    end
    if not pass then return end
    local last = passCount
    if not fullPass then last = math.min(passCount, passIndex + math.ceil(passCount / SWEEP_SLICES) - 1) end
    fullPass = false
    local player = FramePlayer.get()
    for i = passIndex, last do sweepActor(pass[i], player) end
    passIndex = last + 1
    if passIndex > passCount then pass = nil end
end





function Director.abandonNpc(npcId)
    local row = Cursor.get(npcId)
    if row then
        clearTrackArrival(npcId, row)
        row.stepState = 'pending'
        row.runId, row.attending = nil, nil
        row.positionRequested, row.placed = nil, nil
        Cursor.put(npcId, row)
    end
end

function Director.resetRuntimeState()
    counts = {}
    nextTick = 0
    pass, passCount, passIndex, fullPass = nil, 0, 1, true
    homeKnown = {}
    lastDecline = {}
    lastStall = {}
end

return Director
