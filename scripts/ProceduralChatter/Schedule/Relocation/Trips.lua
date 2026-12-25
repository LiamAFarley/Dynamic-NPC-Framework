



return function(Relocator, C)
    local NPCState = C.NPCState
    local OccupancyTracker = C.OccupancyTracker
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local dbg = C.dbg
    local warn = C.warn
    local core = require('openmw.core')
    local world, util = C.world, C.util
    local DoorChain = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain')



    local STILL_RADIUS, WAKE_SECONDS, STILL_SECONDS = 64, 8, 40

    local PACE, LONGEST, LONGEST_EXTRA = 130, 3, 60

    local WATCH_GAP = 2
    local UNLOADED_SECONDS = 1

    local TRIP_LABELS = { departing = true, transitioning = true, arriving = true, returning = true,
        traveling_to_destination = true, traveling_home = true, at_destination = true }

    local function lane() return require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane') end


    local function forget(npcId, reason)
        Relocator.releaseNpc(npcId)
        ScheduleUtils.getScheduler().clearAssignment(npcId, reason)
        if TRIP_LABELS[NPCState.get(npcId)] then NPCState.clear(npcId) end
    end



    function Relocator.finishOutOfSight(npcId, reason)
        dbg("trip over out of sight npc=%s reason=%s", tostring(npcId), tostring(reason))
        local actor = ScheduleUtils.findNpcById(npcId)
        forget(npcId, reason)
        if ScheduleUtils.isValidNpc(actor) then
            require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').learn(actor)
        end
        lane().crossover('trip_end', { [npcId] = true })
    end




    function Relocator.enterDestination(npcId, npc, dest, chain, hold)
        local inside
        if chain then
            inside = DoorChain.placeAtFinalLanding(npc, chain)
        else
            inside = dest.doorInsidePos ~= nil and ScheduleUtils.safeTeleport(npc, dest.destCellName,
                dest.doorInsidePos, { rotation = dest.doorInsideRot })
        end
        if not inside then return false end
        local cellKey = ScheduleUtils.canonicalIdentityString(dest.destCellName)
        local untilHour = RelocatorState.gameHoursNow() + (hold or RelocatorState.exitHoldFor(npcId, cellKey))
        forget(npcId, "entered")
        OccupancyTracker.reserve(cellKey, npcId)
        lane().arrivedAtDoor(npc, cellKey, untilHour)
        dbg("trip over npc=%s inside '%s'", tostring(npcId), tostring(cellKey))
        return true
    end


    function Relocator.noWayIn(npcId, npc, dest)
        warn("no way into '%s' npc=%s", tostring(dest.destCellName), tostring(npcId))
        forget(npcId, "no_way_in")
        npc:sendEvent("PC_HTNIntentDirty", {})
        Relocator.tripLost(npcId, "no_way_in")
    end


    function Relocator.watchWalk(row, actor, target, now)
        local p = actor.position
        local w = row.watch
        if not w or w.leg ~= row.legIndex or now - w.seen > WATCH_GAP then
            local straight = target and (util.vector3(target.x, target.y, target.z) - p):length() or 0
            w = { leg = row.legIndex, position = p, movedAt = now, since = now, straight = straight }
            row.watch = w
        end
        w.seen = now
        if (p - w.position):length() > STILL_RADIUS then
            w.position, w.movedAt, w.woken = p, now, nil
        elseif now - w.movedAt >= STILL_SECONDS then
            return "walk_stuck"
        elseif now - w.movedAt >= WAKE_SECONDS and not w.woken then
            w.woken = true
            actor:sendEvent("PC_HTNIntentDirty", {})
        end
        local route = row.walkDistance or 2 * w.straight
        if now - w.since >= LONGEST * route / PACE + LONGEST_EXTRA then return "walk_overdue" end
        return nil
    end



    local RETRY_SECONDS, RETRIES = 3, 3

    local function quarterNow() return math.floor(core.getGameTime() / 900) end



    function Relocator.outOfSight(row, now)
        row.unloadedSince = row.unloadedSince or now
        return now - row.unloadedSince >= UNLOADED_SECONDS
    end

    function Relocator.seen(row)
        row.unloadedSince, row.outAt = nil, nil
    end



    function Relocator.departedUnseen(npcId, dep, now)
        local actor = ScheduleUtils.findNpcById(npcId)
        if not ScheduleUtils.isValidNpc(actor) or actor.cell.isExterior then return Relocator.outOfSight(dep, now) end
        if not dep.outAt then
            dep.outAt = now + math.max(0, dep.createdAt + (dep.staggerOffset or 0) - now)
                + (dep.doorPos - actor.position):length() / PACE
        end
        return now >= dep.outAt
    end


    function Relocator.tripLost(npcId, reason)
        local row = RelocatorState.lostTrips[npcId]
        if not row or row.quarter ~= quarterNow() then
            row = { quarter = quarterNow(), tries = 0 }
            RelocatorState.lostTrips[npcId] = row
        end
        row.tries = row.tries + 1
        row.at = row.tries <= RETRIES and ScheduleUtils.nowSeconds() + RETRY_SECONDS or nil
        dbg("trip lost npc=%s reason=%s try=%d", tostring(npcId), tostring(reason), row.tries)
        if row.tries == RETRIES then
            warn("trip lost %d times this quarter npc=%s reason=%s", RETRIES, tostring(npcId), tostring(reason))
        end
    end

    function Relocator.retryLostTrips(now)
        local due = {}
        for npcId, row in pairs(RelocatorState.lostTrips) do
            if row.at and now >= row.at and not C.Block.isBlocked(npcId) then
                row.at = nil
                due[#due + 1] = npcId
            elseif not row.at and row.quarter ~= quarterNow() then
                RelocatorState.lostTrips[npcId] = nil
            end
        end
        for _, npcId in ipairs(due) do
            if not Relocator.isInTransit(npcId) then
                local actor = ScheduleUtils.findActiveNpcById(npcId)
                local player = world.players[1]
                if actor and player.cell then
                    require("scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule").reconcileNpcs(
                        player.cell, C.TimeService.getDayIndex(), C.TimeService.getHour(), { actor })
                else
                    lane().crossover('trip_lost', { [npcId] = true })
                end
            end
        end
    end
end
