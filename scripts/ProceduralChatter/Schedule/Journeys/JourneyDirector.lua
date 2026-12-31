
local core = require('openmw.core')
local async = require('openmw.async')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local world = require('openmw.world')
local types = require('openmw.types')
local util = require('openmw.util')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Profiles = require('scripts.ProceduralChatter.Profiles.ProfileDataLoader')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local PartyRules = require('scripts.ProceduralChatter.Schedule.Journeys.PartyRules')
local Sources = require('scripts.ProceduralChatter.Schedule.Journeys.TripSources')
local Actors = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyActors')
local Routes = require('scripts.ProceduralChatter.Schedule.Journeys.RouteLoader')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Spread = require('scripts.ProceduralChatter.Schedule.Journeys.JourneySpread')
local DoorGeometry = require('scripts.ProceduralChatter.Shared.DoorGeometry')
local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Services = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyServices')
local Weekly = require('scripts.ProceduralChatter.Schedule.Journeys.WeeklyJourneys')
local Roaming = require('scripts.ProceduralChatter.Schedule.Journeys.RoamingParties')
local MadePeople = require('scripts.ProceduralChatter.Schedule.Journeys.MadePeople')
local Boarding = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyBoarding')
local PitchCheck = require('scripts.ProceduralChatter.Schedule.Journeys.PitchCheck')
local Background = require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane')
local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local FramePlayer = require('scripts.ProceduralChatter.Shared.FramePlayer')
local Endings = require('scripts.ProceduralChatter.Chooser.Endings')
local Director = {}
local loaded = Actors.isLoaded
local lastQuarter
local questStages = {}

local scanAsked, queued, scannedSinceReset = false, {}, false



local turning, turnFrom, quarterTurned = nil, 0, false

local TURN_AFTER, QUARTER = 6, 900

local roadsAhead = {}
local limited = false

local lastGrid




local transient = setmetatable({}, { __mode = 'k' })

local waiting = {}

local fights = {}

local epoch = 0


local activated, spreadSeq = {}, 0
local SPREAD_TIMEOUT, PLACEMENT_SECONDS, RETRY_SECONDS, STRAGGLER_SECONDS, FIGHT_SECONDS = 2, 5, 5, 60, 60

local DEFEND_RANGE, MEET_SECONDS = 1500, 5

local AWAITING_RELEASE = { standing_up = true, waking = true, leaving_lean = true, admission_suspended = true }
local WALK_WINDOW_UNITS = 5000

local QUAY_RANGE = 500

local PASSED_VERTEX_RADIUS = 200

local function after(seconds, fn)
    local armedIn = epoch
    async:newUnsavableSimulationTimer(seconds, function()
        if armedIn == epoch then fn() end
    end)
end

local function state(m)
    local out = transient[m]
    if not out then
        out = {}
        transient[m] = out
    end
    return out
end


function Director.recheck(sourceId)
    queued[sourceId] = queued[sourceId] or FramePlayer.frame()
end


function Director.request()
    scanAsked = true
end


local function current(trip, m)
    return Store.trip(trip.sourceId) == trip and not m.outcome
end

local function recheckAfter(seconds, trip, m, fn)
    after(seconds, function()
        if not current(trip, m) or fn and not fn() then return end
        Director.recheck(trip.sourceId)
    end)
end

local function invalidate(recordId)
    require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').invalidateEffectiveSchedules(recordId)
    require('scripts.ProceduralChatter.Profiles.ProfileResolver').invalidateQuestCache()
    Blacklist.invalidateQuestLock(recordId)
end

local function livesIn(m, variant)
    Store.putVariant(m.recordId, variant)
    if not m.animal then invalidate(m.recordId) end
end



local function block(m, reason)
    m.reason = reason
    m.blockedReason = reason
    m.blockedSinceGameSeconds = m.blockedSinceGameSeconds or core.getGameTime()
end

local function unblock(m)
    m.blockedReason, m.blockedSinceGameSeconds = nil, nil
end

local function stopWalk(m, actor)
    if not m.npcId or not Intents.hasKey(m.npcId, 'journeyWalk') then return end
    Intents.clearKey(m.npcId, 'journeyWalk')
    m.generation = m.generation + 1
    Actors.dirty(actor)
end

local function suspend(trip, m, actor, reason)
    if trip.startedAtGameSeconds then Rules.rebase(m, core.getGameTime(), m.progressGameSeconds, false) end
    stopWalk(m, actor)
    m.reason = reason
end


local function settle(trip)
    local open, people, arrived, dead, reason = 0, 0, false, true, nil
    for _, m in ipairs(trip.members) do
        if not m.outcome then
            open = open + 1
            if not m.animal then people = people + 1 end
        else
            arrived = arrived or m.outcome == 'arrived' and not m.animal
            dead = dead and m.outcome == 'dead'
            reason = reason or m.reason
        end
    end
    if open > 0 and people == 0 and not arrived and trip.kind ~= 'roam' then
        for _, m in ipairs(trip.members) do
            if not m.outcome then
                stopWalk(m, Actors.resolve(trip, m))
                m.outcome = 'left_alone'
                Actors.letGo(trip, m)
            end
        end
        open = 0
    end
    if open > 0 then
        Store.put(trip)
        return
    end
    waiting[trip.sourceId], fights[trip.sourceId] = nil, nil
    Boarding.forget(trip.sourceId)
    local shared = false
    for _, other in pairs(Store.trips()) do shared = shared or other ~= trip and other.routeId == trip.routeId end
    if trip.routeId and not shared then Routes.forget(trip.routeId) end
    local members = {}
    for _, m in ipairs(trip.members) do members[m.recordId] = m.outcome end
    Store.close(trip, trip.kind ~= 'roam' and {
        transitionId = trip.transitionId, triggerKind = trip.triggerKind, definitionRevision = trip.definitionRevision,
        occurrenceGameSeconds = trip.occurrenceGameSeconds, endedAtGameSeconds = core.getGameTime(),
        outcome = arrived and 'completed' or dead and 'lost' or 'cancelled', reason = reason, members = members,
    } or nil)
    if trip.kind == 'roam' then
        Roaming.onTripOver(trip)
        return
    end

    Director.recheck(trip.sourceId)
end

local function drop(trip, m, reason)
    m.outcome, m.reason = reason, reason
    m.clockAtGameSeconds, m.pendingPlacement = nil, nil

    if m.talking then m.talking, trip.boarded = nil, true end
    if m.npcId and Store.claim(m.npcId) and Store.claim(m.npcId).sourceId == trip.sourceId then
        Intents.clearKey(m.npcId, 'journeyWalk')
        m.generation = m.generation + 1
        Actors.dirty(Actors.resolve(trip, m))
    end
    if trip.kind == 'roam' and reason == 'follower_takeover' then Roaming.recruited(m.npcId) end
    settle(trip)
    if trip.kind ~= 'roam' and trip.startedAtGameSeconds then Director.recheck(trip.sourceId) end
end


function Director.cancel(npcId, reason)
    local trip, m = Store.memberFor(npcId)
    if trip and not m.outcome then drop(trip, m, reason) end
end

function Director.cancelTrip(trip, reason)
    for _, m in ipairs(trip.members) do
        if not m.outcome then drop(trip, m, reason) end
    end
end


local function takeFromOther(trip, m)
    local other, held = Store.memberFor(m.npcId)
    if not other then return true end
    if trip.triggerKind ~= 'weekly' and other.triggerKind == 'weekly' then
        drop(other, held, 'quest_override')
        return true
    end
    return false
end



local function matchesPosition(actor, target, radius, atDoor)

    local cell = Utils.cellIdentity(actor.cell)
    if not Utils.sameCellIdentity(cell, target.cellKey)
        and not (Utils.exteriorGridIdentity(cell) and Utils.exteriorGridIdentity(target.cellKey)) then return false end
    local pos = util.vector3(target.position.x, target.position.y, target.position.z)
    local door = nil
    if atDoor then
        local tWalk = FrameTiming.mark()
        local doors = actor.cell:getAll(types.Door)
        FrameTiming.part("walk.JourneyDirector.matchesPosition", tWalk)
        if WorkCounters.on then WorkCounters.walk("JourneyDirector.matchesPosition", actor.cell, "Door", #doors) end
        door = DoorGeometry.find(doors, pos)
    end
    if door then
        return (DoorGeometry.reached(actor.position, pos, DoorGeometry.floorZ(door), radius or 140))
    end
    return Rules.reachedVertex(actor.position, pos, radius or 140)
end

local function arrive(trip, m, actor)
    m.outcome, m.reason = 'arrived', 'completed'
    m.clockAtGameSeconds, m.pendingPlacement = nil, nil
    Intents.clearKey(m.npcId, 'journeyWalk')
    if trip.kind ~= 'roam' then livesIn(m, trip.desiredVariant) end

    if trip.kind ~= 'roam' and not m.animal then
        require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').getCompiledEntry(m.recordId)
    end

    settle(trip)
    if trip.kind ~= 'roam' then Actors.handBack(actor, true) end
end

local function routeOf(m, route)
    if not (m.spot or m.routeAttachment) then return route end
    local s = state(m)
    if s.routeBase ~= route or s.routeAttachment ~= m.routeAttachment or s.routeSpot ~= m.spot then
        s.routeBase, s.routeAttachment, s.routeSpot = route, m.routeAttachment, m.spot
        s.route = Rules.routeForMember(route, m)
    end
    return s.route
end

local function armPlacementTimer(trip, m)
    local generation, s = m.generation, state(m)
    s.placementTimer = generation
    recheckAfter(PLACEMENT_SECONDS, trip, m, function()
        if s.placementTimer ~= generation then return false end
        s.placementTimer, s.placementExpired = nil, generation
        return true
    end)
end

local function applyPlacement(trip, m, actor, point, now, progress)
    local t = FrameTiming.mark()
    Intents.clearKey(m.npcId, 'journeyWalk')
    m.generation = m.generation + 1
    m.pendingPlacement = {
        cellKey=point.cellKey, position=point.position, legIndex=point.legIndex,
        progressGameSeconds=progress or (trip.triggerKind=='weekly'
            and math.max(Rules.elapsed(m,now),point.elapsedGameMinutes*60)
            or point.elapsedGameMinutes * 60),
    }
    Store.put(trip)
    local seen = loaded(actor)
    local opts = point.yaw ~= nil and {rotation=util.transform.rotateZ(point.yaw)} or nil

    if Utils.safeTeleport(actor, point.cellKey,
        util.vector3(point.position.x,point.position.y,point.position.z),opts,
        {keepReset=not seen, onLanded=function()
            Director.recheck(trip.sourceId)

            activated[#activated + 1] = actor
        end}) then
        if not seen then Store.owe(m.npcId, {clear=Utils.SAFE_TELEPORT_RESET}) end
        armPlacementTimer(trip, m)
    else
        m.pendingPlacement=nil
        block(m,'placement_retry')
        recheckAfter(RETRY_SECONDS, trip, m)
    end
    FrameTiming.part("journeys.place", t)
end


local function nearPlayer()
    local known = {}
    return function(cellKey)
        if known[cellKey] == nil then known[cellKey] = Observation.isCellLoaded(cellKey) end
        return known[cellKey]
    end
end



local function elapsedWith(trip, m, now, route)
    local progress = Rules.elapsed(m, now)
    if trip.kind ~= 'party' or m.detached then return progress end
    local ahead
    for _, other in ipairs(trip.members) do
        if other ~= m and not other.outcome and not other.detached then
            if other.clockAtGameSeconds then
                progress = math.max(progress, Rules.elapsed(other, now))
            elseif other.legIndex > m.legIndex then
                ahead = math.min(ahead or other.legIndex, other.legIndex)
            end
        end
    end
    local limit = ahead and route.legs[ahead - 1]
    return limit and math.max(Rules.elapsed(m, now), math.min(progress, limit.elapsedGameMinutes * 60)) or progress
end


local function straightToEnd(trip, route)
    return route.mode == 'waypoint' and trip.triggerKind ~= 'weekly'
end


local function comesBy(trip, m, route, now, near)
    if straightToEnd(trip, route) then
        local leg = route.legs[math.min(m.legIndex, #route.legs)]
        return Rules.comesBy(route, leg.elapsedGameMinutes * 60, math.huge, near)
    end
    local progress = elapsedWith(trip, m, now, route)
    return Rules.comesBy(route, progress, progress + QUARTER, near)
end




local function outOfSight(trip, now, near)
    local route = trip.triggerKind == 'weekly' and trip.startedAtGameSeconds and Routes.get(trip.routeId)
    if not route or route.revision ~= trip.routeRevision then return false end
    for _, m in ipairs(trip.members) do
        if not m.outcome then
            if not m.clockAtGameSeconds or m.pendingPlacement or m.blockedReason or m.talking or m.detached
                or m.departureCatchUpPending or NPCState.isHostile(m.npcId) or Block.isBlocked(m.npcId) then return false end
            local road = routeOf(m, route)
            local stop = Rules.discreteLeg(road, m.legIndex)
            local last = road.legs[math.min(stop and stop - 1 or #road.legs, #route.legs)]
            if m.legIndex > #road.legs or stop == m.legIndex
                or Rules.elapsed(m, now) >= last.elapsedGameMinutes * 60 or comesBy(trip, m, road, now, near) then return false end
        end
    end
    return true
end

local function confirmPlacement(trip, m, route, actor, now, wait)
    local pending, s = m.pendingPlacement, state(m)
    if matchesPosition(actor, pending) then
        m.legIndex = pending.legIndex + 1
        local running=trip.startedAtGameSeconds ~= nil and trip.triggerKind=='weekly' and not loaded(actor)
        local progress=trip.triggerKind=='weekly' and math.max(pending.progressGameSeconds,Rules.elapsed(m,now))
            or pending.progressGameSeconds
        Rules.rebase(m,now,progress,running)
        m.pendingPlacement=nil
        s.placementTimer, s.placementExpired = nil, nil
        unblock(m)


        local leg = route.legs[m.legIndex]
        if running and m.departureCatchUpPending and not wait and leg and leg.kind == 'walk'
            and leg.background ~= 'immediate' and Utils.exteriorGridIdentity(pending.cellKey)
            and not Intents.hasKey(m.npcId, 'journeyWalk') then
            local point = Rules.checkpoint(route, progress, m.legIndex)
            if point and Utils.exteriorGridIdentity(point.cellKey)
                and not Observation.isObserved(actor, point.cellKey) then
                m.departureCatchUpPending = nil
                applyPlacement(trip, m, actor, point, now, progress)
            end
        end
        if not m.pendingPlacement then Director.recheck(trip.sourceId) end
    elseif s.placementExpired == m.generation then
        s.placementExpired = nil
        m.pendingPlacement=nil
        block(m,'placement_unconfirmed')
    elseif s.placementTimer ~= m.generation then

        armPlacementTimer(trip, m)
    end
end


local function canReach(actor, leg)
    return not Utils.exteriorGridIdentity(leg.cellKey)
        or Observation.isObserved(actor, leg.cellKey) and Observation.isWalkable(leg.position)
end

local function walkTo(trip, m, route, actor)
    local leg = route.legs[m.legIndex]
    m.generation = m.generation + 1


    local last, length, waypoints = m.legIndex, 0, {leg.position}
    while leg.background ~= 'immediate' and last < #route.legs do
        local following, from = route.legs[last+1], route.legs[last].position
        if following.kind ~= 'walk' or following.background == 'immediate' or following.boards then break end
        if not canReach(actor,following) then break end
        local to = following.position
        length = length + math.sqrt((to.x-from.x)^2+(to.y-from.y)^2+(to.z-from.z)^2)
        if length > WALK_WINDOW_UNITS then break end
        last = last + 1
        waypoints[#waypoints+1] = to
    end
    local final = route.legs[last]
    local value={journeyId=trip.tripId,routeRevision=trip.routeRevision,generation=m.generation,
        legIndex=m.legIndex,lastLegIndex=last,waypoints=waypoints,position=final.position,cellKey=final.cellKey,
        approachDoor=route.legs[last+1] and route.legs[last+1].kind=='door' or false}
    if Intents.set(m.npcId,'journeyWalk',value) then Actors.dirty(actor) end
end


local function hold(trip, m, actor, target)
    local intent = Intents.getKey(m.npcId, 'journeyWalk')
    if intent and intent.hold and intent.target == target then return end
    m.generation = m.generation + 1
    if Intents.set(m.npcId, 'journeyWalk', {journeyId=trip.tripId, generation=m.generation, hold=true, target=target}) then
        Actors.dirty(actor)
    end
end



local function stopClock(trip, m, now)
    if m.clockAtGameSeconds then
        Rules.rebase(m,now,trip.triggerKind=='weekly' and Rules.elapsed(m,now) or m.progressGameSeconds,false)
    end
end

local function execute(trip, m, route, actor, ctx, holding)
    local now, wait = ctx.now, ctx.wait
    if trip.routeRevision ~= route.revision then
        suspend(trip,m,actor,'route_revision_changed'); return
    end
    if m.pendingPlacement then confirmPlacement(trip, m, route, actor, now, wait); return end
    if m.legIndex > #route.legs then

        if trip.kind == 'roam' then hold(trip,m,actor,holding and holding.target) else arrive(trip,m,actor) end
        return
    end
    local observed = loaded(actor)
    local intent = Intents.getKey(m.npcId, 'journeyWalk')
    local leg = route.legs[m.legIndex]
    if m.legIndex == 1 and matchesPosition(actor,route.legs[1]) then
        Intents.clearKey(m.npcId,'journeyWalk')
        m.legIndex=2
        m.progressGameSeconds=trip.triggerKind=='weekly'
            and math.max(m.progressGameSeconds,route.legs[1].elapsedGameMinutes*60)
            or route.legs[1].elapsedGameMinutes*60
        unblock(m)
        Actors.dirty(actor)
        Director.recheck(trip.sourceId)
        return
    end
    if leg.boards and observed and not wait then
        local go, why = Boarding.mayGo(trip,route,m.legIndex,function(seconds)
            recheckAfter(seconds+0.1,trip,m)
        end)
        if why then block(m,why) end
        if not go then
            stopClock(trip,m,now)
            if not m.talking then hold(trip,m,actor,holding and holding.target) end
            return
        end
    end


    if leg.kind == 'service' or (route.schemaVersion == 2 and leg.kind == 'door') then
        if not matchesPosition(actor,{cellKey=leg.sourceCellKey,position=leg.sourcePosition},
            leg.kind == 'door' and (Config.ARRIVAL_DIST or 200) or trip.kind == 'party' and QUAY_RANGE or 140,
            leg.kind == 'door') then
            block(m,leg.kind .. '_source_mismatch'); return
        end
        if leg.kind == 'service' then
            local provider, reason = Services.boardingProvider(actor,leg)
            if not provider then block(m,reason); return end
        end
        applyPlacement(trip,m,actor,{cellKey=leg.cellKey,position=leg.position,yaw=leg.yaw,
            legIndex=m.legIndex,elapsedGameMinutes=leg.elapsedGameMinutes},now)
        return
    end



    if leg.background == 'immediate' then
        local cell = Utils.cellIdentity(actor.cell)
        if not Utils.sameCellIdentity(cell,leg.cellKey)
            and not (Utils.exteriorGridIdentity(cell) and Utils.exteriorGridIdentity(leg.cellKey)) then
            block(m,'walk_cell_mismatch'); return
        end
        if wait or (not observed and not Observation.isObserved(actor,leg.cellKey)) then
            applyPlacement(trip,m,actor,{cellKey=leg.cellKey,position=leg.position,yaw=leg.yaw,
                legIndex=m.legIndex,elapsedGameMinutes=leg.elapsedGameMinutes},now)
            return
        end
        observed=true
    end


    if observed and m.legIndex > 1 and leg.kind == 'walk' and leg.background ~= 'immediate'
        and not canReach(actor,leg) then
        observed=false
    end
    if (not observed or wait) and trip.kind ~= 'roam' then
        if not m.clockAtGameSeconds then Rules.rebase(m,now,m.progressGameSeconds,true) end
        local progress = straightToEnd(trip,route) and route.legs[#route.legs].elapsedGameMinutes*60
            or elapsedWith(trip,m,now,route)
        if not ctx.backgroundTick and not wait and not m.departureCatchUpPending then return end
        local point = Rules.checkpoint(route,progress,m.legIndex)
        m.departureCatchUpPending=nil
        if point then applyPlacement(trip,m,actor,point,now,progress) end
        return
    end

    if m.clockAtGameSeconds and trip.triggerKind == 'weekly' and leg.kind == 'walk' then
        local progress, behind = elapsedWith(trip,m,now,route), route.legs[m.legIndex-1]
        local point = progress - (behind and behind.elapsedGameMinutes or 0)*60 >= QUARTER
            and Rules.checkpoint(route,progress,m.legIndex)
        if point then applyPlacement(trip,m,actor,point,now,progress); return end
    end
    stopClock(trip,m,now)
    if holding or not observed then hold(trip,m,actor,holding and holding.target); return end
    if intent and not intent.hold or state(m).retry or state(m).spread then return end
    if leg.kind == 'door' then
        if not matchesPosition(actor,{cellKey=leg.sourceCellKey,position=leg.sourcePosition},
            Config.ARRIVAL_DIST or 200,true) then
            block(m,'door_source_mismatch'); return
        end
        applyPlacement(trip,m,actor,{cellKey=leg.cellKey,position=leg.position,legIndex=m.legIndex,
            elapsedGameMinutes=leg.elapsedGameMinutes},now)
        return
    end
    local cell = Utils.cellIdentity(actor.cell)
    if not Utils.sameCellIdentity(cell,leg.cellKey)
        and not (Utils.exteriorGridIdentity(cell) and Utils.exteriorGridIdentity(leg.cellKey)) then
        block(m,'walk_cell_mismatch'); return
    end
    walkTo(trip, m, route, actor)
end


local function countWait(trip, m, ctx)
    local wait = ctx.wait
    if not (wait and trip.startedAtGameSeconds and type(wait)=='table'
        and Rules.finite(wait.startGameTime) and Rules.finite(wait.endGameTime)
        and wait.endGameTime > wait.startGameTime
        and m.lastWaitEndGameSeconds ~= wait.endGameTime) then return end
    local progress = m.clockAtGameSeconds and Rules.elapsed(m,ctx.now)
        or m.progressGameSeconds + math.max(0,wait.endGameTime-math.max(wait.startGameTime,trip.startedAtGameSeconds))
    Rules.rebase(m,ctx.now,progress,true)
    m.lastWaitEndGameSeconds=wait.endGameTime
end


local function gate(trip, m, actor, ctx)
    local lost = Actors.lost(m, actor)
    if lost == 'dead' then MadePeople.onDeath(m.npcId) end
    if lost then drop(trip, m, lost); return false end
    if actor.enabled ~= true then suspend(trip,m,actor,'actor_disabled'); return false end
    local menus = ctx.menus
    if Actors.held(trip, m, actor) or not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED
        or (menus and (menus.dialogueMenuActive or (menus.waitMenuActive and not ctx.wait))) then
        if trip.startedAtGameSeconds then suspend(trip,m,actor,'admission_suspended') end
        unblock(m)
        m.reason='admission_suspended'
        return false
    end
    return true
end

local function setOut(trip, m, actor, how, def, route, now, dueAt)
    Actors.release(trip, m, actor)
    if how.attachment then
        m.routeAttachment=how.attachment
        m.legIndex,m.progressGameSeconds=1,0
    end
    Rules.rebase(m,now,math.max(0,now-dueAt),how.unseen)
    m.reason='travelling'
    Store.put(trip)
    NPCState.set(m.npcId,'traveling_to_destination')
    if how.bootstrap then
        m.departureCatchUpPending=true
        applyPlacement(trip,m,actor,route.points[1],now,Rules.elapsed(m,now))
        state(m).placedNow = true
    end
end



local function alreadyThere(trip, route, now)
    if trip.triggerKind ~= 'weekly'
        or now-trip.occurrenceGameSeconds < route.legs[#route.legs].elapsedGameMinutes*60 then return false end
    for _, m in ipairs(trip.members) do
        if Store.variant(m.recordId) ~= trip.desiredVariant then return false end
    end
    return true
end

local function warnUnevenPace(trip, ready)
    local slow, fast
    for _, r in ipairs(ready) do

        local speed = loaded(r.actor) and types.Actor.getWalkSpeed(r.actor)
        if speed and (not slow or speed < slow.speed) then slow = { speed = speed, id = r.m.recordId } end
        if speed and (not fast or speed > fast.speed) then fast = { speed = speed, id = r.m.recordId } end
    end
    if fast and fast.speed > slow.speed * 1.05 then
        PCLog.warn('[Journey] %s: %s walks at %.0f and %s at %.0f; author one walking speed for a group',
            trip.sourceId, slow.id, slow.speed, fast.id, fast.speed)
    end
end


local function depart(trip, def, source, route, free, ctx)
    local now, wait = ctx.now, ctx.wait


    if trip.triggerKind=='weekly' and now-trip.occurrenceGameSeconds >= (def.departureWindowGameHours or 1)*3600 then
        trip.catchUp=true
    end
    local ready, reason = Rules.departureReady(trip,def,now)
    if ready and not route then ready, reason = false, 'route_unavailable' end
    if ready and trip.kind == 'party' then
        local animals = false
        for _, m in ipairs(trip.members) do animals = animals or m.animal == true end
        reason = PartyRules.unfit(route, not animals)
        ready = reason == nil
    end
    if not ready then
        for _, f in ipairs(free) do f.m.reason = reason end
        return
    end
    if alreadyThere(trip, route, now) then
        for _, m in ipairs(trip.members) do m.outcome, m.reason = 'arrived', 'already_at_destination' end
        settle(trip)
        for _, f in ipairs(free) do Actors.handBack(f.actor, true) end
        return
    end
    local going, people, open, allUnseen, led = {}, 0, 0, true, not source.leader
    for _, m in ipairs(trip.members) do if not m.outcome then open = open + 1 end end
    for _, f in ipairs(free) do
        local held, how = Actors.prepare(trip, f.m, def, route, f.actor, wait,
            function() Director.recheck(trip.sourceId) end)
        f.m.reason = held
        if not held then
            f.how = how
            going[#going + 1] = f
            if not f.m.animal then people = people + 1 end
            led = led or f.m.recordId == source.leader
            allUnseen = allUnseen and how.unseen
        end
    end
    local minimum, patience = source.minimumMembers or 1, (source.waitMinutes or 0) * 60
    local late = now >= trip.departureNotBeforeGameSeconds + patience


    if not led or people < minimum or (#going < open and not late) then
        if led and people > 0 and late and trip.kind == 'party' then Director.cancelTrip(trip, 'too_few_people') end
        return
    end

    local dueAt = trip.triggerKind=='weekly' and allUnseen and trip.occurrenceGameSeconds or now
    trip.startedAtGameSeconds, trip.routeRevision, trip.routeId = dueAt, route.revision, def.route
    if #going > 1 then warnUnevenPace(trip, going) end
    local leaving = {}
    for _, f in ipairs(going) do leaving[f.m] = true end
    for _, m in ipairs(trip.members) do
        if not m.outcome and not leaving[m] then m.outcome, m.reason = 'left_behind', m.reason end
    end
    for _, f in ipairs(going) do setOut(trip, f.m, f.actor, f.how, def, route, now, dueAt) end
end



local function keepTogether(trip, route, walking)
    local walkers = {}
    for _, f in ipairs(walking) do
        local intent = Intents.getKey(f.m.npcId, 'journeyWalk')

        if f.m.legIndex <= #route.legs then
            walkers[#walkers + 1] = { m = f.m, actor = f.actor, detached = f.m.detached, holding = intent ~= nil and intent.hold,
                along = PartyRules.along(route, f.m.legIndex, f.actor.position) }
        end
    end
    local gap, wait = PartyRules.pace(walkers), waiting[trip.sourceId]
    if gap and wait and wait.over then PartyRules.detachLast(walkers) end
    if not gap or wait and wait.over then
        waiting[trip.sourceId] = nil
    else
        if not wait then
            wait = {}
            waiting[trip.sourceId] = wait
            after(STRAGGLER_SECONDS, function()
                if waiting[trip.sourceId] ~= wait then return end
                wait.over = true
                Director.recheck(trip.sourceId)
            end)
        end
        if not wait.look then
            wait.look = true
            local speed = math.max(50, types.Actor.getWalkSpeed(walkers[1].actor))
            after(math.max(1, math.min(10, (gap - PartyRules.CLOSED) / speed)), function()
                wait.look = false
                if waiting[trip.sourceId] == wait then Director.recheck(trip.sourceId) end
            end)
        end
    end
    local holding = {}
    for _, w in ipairs(walkers) do
        w.m.detached = w.detached or nil
        holding[w.m] = w.hold
    end
    return holding
end

local function giveUpStalled(trip, m, actor, now)
    local since=m.blockedSinceGameSeconds
    if m.outcome or not since or now-since < (Config.JOURNEY_STALL_GAME_HOURS or 6)*3600 then return end
    drop(trip, m, 'stalled_' .. tostring(m.blockedReason))
    if not m.animal then invalidate(m.recordId) end
    Actors.letGo(trip, m)
end



local function standBy(trip, free, fighters, leader)
    local fight = fights[trip.sourceId]
    if not fighters[1] and not (fight and fight.met) then
        fights[trip.sourceId] = nil
        return nil
    end
    if not fight then
        fight = { targets = {} }
        fights[trip.sourceId] = fight
    end
    if not fight.armed then
        fight.armed = true
        after(FIGHT_SECONDS, function()
            if fights[trip.sourceId] ~= fight then return end
            fight.over = true
            Director.recheck(trip.sourceId)
        end)
    end
    if fight.over then
        for _, f in ipairs(fighters) do f.m.detached = true end
        return nil
    end
    local enemies = {}
    for _, actor in ipairs(world.activeActors) do
        local claim = fight.targets[actor.id] and Store.claim(actor.id)
        if fight.targets[actor.id] and not types.Actor.isDead(actor)
            and not (claim and claim.sourceId == trip.sourceId) then
            enemies[#enemies + 1] = actor
        end
    end
    local orders = {}
    for _, f in ipairs(free) do
        local target, nearest
        for _, enemy in ipairs((f.m.animal or f.m.recordId == leader) and {} or enemies) do
            local away = (enemy.position - f.actor.position):length()
            if away <= DEFEND_RANGE and (not nearest or away < nearest) then target, nearest = enemy.id, away end
        end
        orders[f.m] = { target = target }
    end
    return orders
end


local function nobodyFree(trip, free)
    for _, f in ipairs(free) do
        if not f.m.animal and not f.m.outcome then return false end
    end
    for _, m in ipairs(trip.members) do
        if not m.animal and not m.outcome then return true end
    end
    return false
end


function Director.meet(trip, ids)
    local fight = { targets = {}, met = true }
    for _, id in ipairs(ids) do fight.targets[id] = true end
    fights[trip.sourceId] = fight
    Director.recheck(trip.sourceId)

    after(MEET_SECONDS, function()
        fight.met = nil
        Director.recheck(trip.sourceId)
    end)
end


local function defend(actor, targets)
    local source = Sources.partyOf(actor.recordId)
    if not source then return end
    local wanted = {}
    for _, id in ipairs(targets or {}) do wanted[id] = true end
    local enemy, guards = nil, {}
    for _, other in ipairs(world.activeActors) do
        local own = Sources.partyOf(other.recordId) == source
        if wanted[other.id] and not own then enemy = other end
        if own and types.NPC.objectIsInstance(other) and other.recordId:lower() ~= source.leader
            and other.id ~= actor.id and not NPCState.isHostile(other.id)
            and (other.position - actor.position):length() <= DEFEND_RANGE then
            guards[#guards + 1] = other
        end
    end
    for _, guard in ipairs(enemy and guards or {}) do guard:sendEvent('PC_DefendAgainst', { target = enemy }) end
end


function Director.onFight(actor, targets)
    local trip, m = Store.memberFor(actor.id)
    if not (trip and trip.startedAtGameSeconds) then return defend(actor, targets) end
    if m.outcome then return end
    local fight = fights[trip.sourceId] or { targets = {} }
    fights[trip.sourceId] = fight
    for _, id in ipairs(targets or {}) do fight.targets[id] = true end
    Director.recheck(trip.sourceId)
end



local function giveUpHeld(trip, now)
    if trip.kind ~= 'party' or not trip.startedAtGameSeconds then return end
    for _, m in ipairs(trip.members) do
        if not m.outcome then
            local kept = m.reason == 'admission_suspended' or m.reason == 'actor_disabled' or m.reason == 'actor_unavailable'
            m.keptSinceGameSeconds = kept and (m.keptSinceGameSeconds or now) or nil
            if kept and now - m.keptSinceGameSeconds >= (Config.JOURNEY_STALL_GAME_HOURS or 6)*3600 then
                drop(trip, m, 'kept_' .. m.reason)
                if not m.animal then invalidate(m.recordId) end
                Actors.letGo(trip, m)
            end
        end
    end
end


local function fetch(trip, def, route, f, now)
    if f.actor.enabled == true or not route or Actors.lost(f.m, f.actor) or Actors.held(trip, f.m, f.actor) then return end
    if not trip.startedAtGameSeconds
        and (not Rules.departureReady(trip, def, now) or alreadyThere(trip, route, now)) then return end
    if Background.releaseScheduleDisable(f.m.npcId) then Director.recheck(trip.sourceId) end
end

local function runTrip(trip, def, source, ctx)
    local enabled = Config.SCHEDULE_ENABLED and Config.SCHEDULE_MOVEMENT_ENABLED
    local free, present, fighters = {}, {}, {}
    local waitingToLeave = not trip.startedAtGameSeconds

    for _, m in ipairs(trip.members) do
        if not m.outcome then
            local s = state(m)
            s.watch, s.placedNow = nil, nil
            local actor
            if enabled then
                actor = Actors.bind(trip, m, def, takeFromOther)
            else
                actor = Actors.resolve(trip, m)
                if not actor then m.reason = 'schedules_disabled' end
            end
            if actor then
                present[#present + 1] = { m = m, actor = actor }
            elseif enabled and m.reason == 'actor_unavailable' then

                s.watch = { npcId = m.npcId, unresolved = true }
            end
        end
    end
    Store.put(trip)
    local t = FrameTiming.mark()
    local route, reason = Routes.get(trip.routeId or def.route)
    FrameTiming.part("journeys.road", t)
    for _, f in ipairs(present) do
        if enabled then fetch(trip, def, route, f, ctx.now) end
        if gate(trip, f.m, f.actor, ctx) then
            countWait(trip, f.m, ctx)
            free[#free + 1] = f
        elseif not f.m.outcome and f.m.npcId and NPCState.isHostile(f.m.npcId) then
            fighters[#fighters + 1] = f
        end
    end
    if Store.trip(trip.sourceId) ~= trip then return end
    t = FrameTiming.mark()

    if waitingToLeave and enabled then
        depart(trip, def, source, route, free, ctx)
        FrameTiming.part("journeys.depart", t)
    end
    if Store.trip(trip.sourceId) ~= trip then return end
    if trip.startedAtGameSeconds then
        local walking, holding = {}, {}
        local orders = standBy(trip, free, fighters, source and source.leader)
        for _, f in ipairs(free) do
            if not f.m.outcome and not f.m.pendingPlacement and loaded(f.actor) then walking[#walking + 1] = f end
        end
        if route and #trip.members > 1 then
            holding = keepTogether(trip, route, walking)
        end
        local kept = nobodyFree(trip, free)
        for _, f in ipairs(free) do
            local m = f.m
            local alone = m.animal and kept
            if m.talking and (ctx.wait or not loaded(f.actor) or not Boarding.isTalking(trip, m)) then
                Boarding.over(trip, m, f.actor)
            end
            if not m.talking and not m.outcome and not state(m).placedNow and (not alone or loaded(f.actor)) then
                if not route then
                    suspend(trip, m, f.actor, reason)
                else
                    NPCState.set(m.npcId, 'traveling_to_destination')
                    m.reason = 'travelling'
                    execute(trip, m, routeOf(m, route), f.actor, ctx, orders and orders[m] or (holding[m] or alone) and {})
                    giveUpStalled(trip, m, f.actor, ctx.now)
                end
            end
        end
        if enabled then giveUpHeld(trip, ctx.now) end
    end
    for _, f in ipairs(present) do
        if not f.m.outcome then
            state(f.m).watch = { npcId=f.m.npcId, observed=loaded(f.actor), startObserved=f.m.reason=='departure_start_observed' }
        end
    end
    if Store.trip(trip.sourceId) == trip then Store.put(trip) end
end

local function begin(source, choice, ctx)
    local variant = Store.variant(source.members[1].recordId)
    if choice.due then
        variant = variant or source.initialVariant
        for _, member in ipairs(source.members) do
            if not Store.variant(member.recordId) then livesIn(member, source.initialVariant) end
        end
    end

    if source.kind == 'party' then variant, source.animalsHome = choice.def.fromVariant, nil end
    local trip = choice.due and Weekly.newTrip(source, choice.def, choice.due, ctx.now, variant)
        or Rules.newTrip(source, choice.def, ctx.now)
    trip.tripId = Store.nextTripId()

    for _, member in ipairs(choice.due and {} or source.members) do
        if not member.animal then invalidate(member.recordId) end
    end
    return trip
end

local function runSource(source, ctx)
    local trip = Store.trip(source.id)
    local choice = Sources.choose(source, trip, Store.last(source.id), ctx)
    if not choice then
        source.restsUntil, source.nextRoad = nil, nil
        if not trip then source.restsUntil, source.nextRoad = Sources.nextDue(source, ctx) end
        return
    end
    if trip and choice.cancel then
        Director.cancelTrip(trip, choice.cancel)
        trip = nil
    end
    if choice.start then trip = begin(source, choice, ctx) end
    if not trip then return end
    if trip.definitionRevision ~= choice.def.revision then
        for _, m in ipairs(trip.members) do
            if not m.outcome then suspend(trip, m, Actors.resolve(trip, m), 'definition_revision_changed') end
        end
        Store.put(trip)
        return
    end
    runTrip(trip, choice.def, source, ctx)
end


local function check(fn, ...)
    return pcall(fn, ...)
end




local function beginScan(menus)
    local first, now, near = not scannedSinceReset, core.getGameTime(), nearPlayer()
    lastQuarter, scannedSinceReset = math.floor(now / QUARTER), true
    questStages = {}
    if not (Config.SCHEDULE_ENABLED and Config.SCHEDULE_MOVEMENT_ENABLED) then
        Roaming.removeAll()
        first = true
    elseif MadePeople.update(now) then

        Director.request()
    end
    Sources.refresh(Profiles.getNpcs(), Profiles.getGeneration(), check)
    Roaming.draw(menus)
    local ids = {}
    for sourceId, source in pairs(Sources.all()) do
        local trip, quiet = Store.trip(sourceId), false
        if trip then quiet = outOfSight(trip, now, near) else quiet = now < (source.restsUntil or 0) end
        if first or not quiet then ids[#ids + 1] = sourceId end
    end
    for sourceId, trip in pairs(Store.trips()) do
        if trip.kind == 'roam' then ids[#ids + 1] = sourceId end
    end
    table.sort(ids)
    return ids
end


local function endScan()
    local soon = core.getGameTime() + 2 * QUARTER
    roadsAhead = {}
    for sourceId, source in pairs(Sources.all()) do
        if source.nextRoad and source.restsUntil <= soon and not source.leaderless then
            roadsAhead[#roadsAhead + 1] = source.nextRoad
        end
        if source.kind == 'party' and not source.animalsHome and not Store.trip(sourceId) then
            source.animalsHome = Actors.returnAnimals(source)
        end
    end
    local orphans = {}
    for sourceId, trip in pairs(Store.trips()) do
        if trip.kind ~= 'roam' and not Sources.get(sourceId) then orphans[#orphans + 1] = trip end
    end
    for _, trip in ipairs(orphans) do
        if Sources.isInvalid(trip.sourceId) then
            for _, m in ipairs(trip.members) do
                if not m.outcome and m.reason ~= 'definition_invalid' then
                    suspend(trip, m, Actors.resolve(trip, m), 'definition_invalid')
                end
            end
            Store.put(trip)
        else
            Director.cancelTrip(trip, 'profile_removed')
        end
    end
end


function Director.tick(menus, wait, forceBackground, pending)
    local player = world.players[1]
    if not player then return end
    local now = core.getGameTime()
    local backgroundTick = forceBackground or math.floor(now / 900) ~= lastQuarter
    local ids = {}
    if pending then
        for sourceId in pairs(pending) do ids[#ids + 1] = sourceId end
        table.sort(ids)
    else
        turning = nil
        ids = beginScan(menus)
    end
    Sources.refresh(Profiles.getNpcs(), Profiles.getGeneration(), check)
    local ctx = { now = now, menus = menus, wait = wait or nil, backgroundTick = backgroundTick,
        quests = types.Player.quests(player), day = TimeService.getDayIndex(), stages = questStages }
    for _, sourceId in ipairs(ids) do
        local source, trip = Sources.get(sourceId), Store.trip(sourceId)
        if source then runSource(source, ctx) elseif trip and trip.kind == 'roam' then runTrip(trip, nil, nil, ctx) end
    end
    if not pending then endScan() end
end

local function questChanged()
    local player = world.players[1]
    if not player or not next(questStages) then return false end
    local quests = types.Player.quests(player)
    for id, stage in pairs(questStages) do
        local quest = quests[id]
        if (quest and quest.stage or 0) ~= stage then return true end
    end
    return false
end



function Director.drain(menus)
    if not (scanAsked or quarterTurned or turning) and next(queued) == nil then
        if roadsAhead[1] and Routes.prepare(roadsAhead[#roadsAhead]) then table.remove(roadsAhead) end
        return
    end

    if menus.dialogueMenuActive then return end
    local frame, scanned, due = FramePlayer.frame(), scanAsked, {}
    if scanned then
        scanAsked = false

        for sourceId, askedIn in pairs(queued) do
            if askedIn < frame then queued[sourceId] = nil end
        end

        Director.tick(menus,false,turning ~= nil)
    end
    local deadline = limited and core.getRealTime() + Config.JOURNEY_FRAME_BUDGET_MS / 1000 or math.huge
    for sourceId, askedIn in pairs(queued) do
        if askedIn < frame then due[#due + 1] = sourceId end
    end
    table.sort(due, function(a, b)
        if queued[a] ~= queued[b] then return queued[a] < queued[b] end
        return a < b
    end)
    for _, sourceId in ipairs(due) do
        queued[sourceId] = nil
        Director.tick(menus,false,false,{ [sourceId] = true })
        if core.getRealTime() >= deadline then break end
    end
    if quarterTurned then
        quarterTurned = false
        if not scanned then
            local left, t = turning or {}, FrameTiming.mark()
            turning, turnFrom = beginScan(menus), frame + TURN_AFTER
            FrameTiming.part("journeys.scan", t)
            for _, sourceId in ipairs(left) do turning[#turning + 1] = sourceId end
        end
    end
    if not turning or frame < turnFrom then return end
    while turning[1] do
        if core.getRealTime() >= deadline then return end
        Director.tick(menus,false,true,{ [table.remove(turning)] = true })
    end
    turning = nil
    endScan()
end


function Director.onQuarter()
    if math.floor(core.getGameTime() / 900) == lastQuarter then return end
    Roaming.sweep()

    if not scannedSinceReset then return Director.request() end
    quarterTurned, limited = true, true
end


function Director.onQuestUpdated()
    if questChanged() then Director.request(); return end
    for sourceId, trip in pairs(Store.trips()) do
        for _, m in ipairs(trip.members) do
            if not m.outcome and m.reason == 'admission_suspended' then Director.recheck(sourceId) end
        end
    end
end



function Director.onEnded(npcId)
    local trip, m = Store.memberFor(npcId)
    if not trip or m.outcome or queued[trip.sourceId] then return end
    if AWAITING_RELEASE[m.reason] then Director.recheck(trip.sourceId) end
end
Endings.setListener(Director.onEnded)


function Director.onTalkEnded(npcIds)
    for _, npcId in ipairs(npcIds) do
        local trip, m = Store.memberFor(npcId)
        if trip and m.talking then Director.recheck(trip.sourceId) end
    end
end

local function concerned(trip, m, now, near)
    local s = transient[m]
    local w = s and s.watch
    if m.outcome or not w then return false end

    if trip.kind == 'roam' then return true end
    local actor = w.npcId and Actors.resolve(trip, m)

    if w.unresolved then return actor ~= nil or not w.npcId end
    if not actor then return false end
    if w.startObserved or loaded(actor) ~= w.observed then return true end
    local route = m.clockAtGameSeconds and Routes.get(trip.routeId)
    return route ~= nil and comesBy(trip, m, routeOf(m, route), now, near)
end


local function walkedOver()
    local cell, before = world.players[1].cell, lastGrid
    lastGrid = cell.isExterior and { x = cell.gridX, y = cell.gridY } or nil
    return before and lastGrid and math.abs(before.x - lastGrid.x) <= 1 and math.abs(before.y - lastGrid.y) <= 1
end



function Director.onPlayerCrossed(menus)
    Roaming.sweep()
    PitchCheck.look()
    local walked = walkedOver()


    local now, near = core.getGameTime(), nearPlayer()
    if not scannedSinceReset or math.floor(now / QUARTER) ~= lastQuarter then
        Director.request()
        return
    end
    local subset, count = {}, 0
    for sourceId, trip in pairs(Store.trips()) do
        for _, m in ipairs(trip.members) do
            if concerned(trip, m, now, near) then
                subset[sourceId], count = true, count + 1
                break
            end
        end
    end
    if count == 0 then return end
    if not walked then return Director.tick(menus, false, true, subset) end
    for _, sourceId in ipairs(turning or {}) do subset[sourceId] = true end
    turning, turnFrom = {}, 0
    for sourceId in pairs(subset) do turning[#turning + 1] = sourceId end
end



function Director.noteActive(actor)
    if not types.NPC.objectIsInstance(actor) then Actors.onCreatureActive(actor) end
    if Store.travelling(actor.id) or Store.owesLocal(actor.id) then activated[#activated + 1] = actor end
end



function Director.noteInactive(npcId, animal)
    local claim = Store.claim(npcId)
    if not (claim and claim.travelling) then
        local source = animal and Sources.partyOf(animal)
        if source then source.animalsHome = nil end
        return
    end
    local trip, m = Store.memberFor(npcId)
    local actor = Actors.resolve(trip, m)

    if actor and loaded(actor) then return end
    if claim.spawned then return Roaming.unloaded(npcId) end

    if NPCState.isHostile(npcId) then
        Intents.clearKey(npcId, 'hostile')
        NPCState.clear(npcId)
    end
    Director.recheck(claim.sourceId)
end


function Director.findAnimals(markers, loadCell)
    Sources.refresh(Profiles.getNpcs(), Profiles.getGeneration(), check)
    Actors.findAnimals(markers, loadCell)
end


function Director.putAnimalsBack()
    for _, source in pairs(Sources.all()) do
        if source.kind == 'party' and not source.made then Actors.returnAnimals(source, true) end
    end
    Roaming.removeAll()

    PitchCheck.resetRuntimeState()
    MadePeople.removeAll()
end

local function roadAhead(trip, m, from)
    local route = Routes.get(trip.routeId)
    route = route and routeOf(m, route)
    local index = m.pendingPlacement and m.pendingPlacement.legIndex + 1 or m.legIndex
    local leg = route and (route.legs[index] or route.legs[#route.legs])
    local to = leg and (leg.position or leg.sourcePosition)
    return to and { x = to.x - from.x, y = to.y - from.y } or { x = 1, y = 0 }
end


local hops = {}

local function askHop(actor, points, animal, onDone)
    spreadSeq = spreadSeq + 1
    local requestId = 'spread' .. spreadSeq
    hops[requestId] = { npcId = actor.id, done = onDone }
    actor:sendEvent('PC_JourneySpread', { requestId = requestId, points = points,
        radius = animal and Spread.ANIMAL_RADIUS or nil })
    after(SPREAD_TIMEOUT, function()
        if not hops[requestId] then return end
        hops[requestId] = nil
        onDone(nil)
    end)
    return requestId
end

local function hopTo(actor, p)
    Utils.safeTeleport(actor, Utils.cellIdentity(actor.cell), util.vector3(p.x, p.y, p.z),
        { onGround = true, rotation = actor.rotation })
end

local function askTraveller(trip, m, actor, slot)
    local s, generation = state(m), m.generation
    local requestId
    requestId = askHop(actor, Spread.points(actor.position, roadAhead(trip, m, actor.position), slot, m.animal), m.animal, function(p)
        if s.spread ~= requestId then return end
        s.spread = nil
        if not current(trip, m) then return end
        Director.recheck(trip.sourceId)
        if p and m.generation == generation and not Intents.hasKey(m.npcId, 'journeyWalk') then
            local now = Actors.resolve(trip, m)
            if now then hopTo(now, p) end
        end
    end)
    s.spread = requestId
end


function Director.spreadActivated()
    if not activated[1] then return end
    local batch = activated
    activated = {}
    local items, seen = {}, {}
    for _, actor in ipairs(batch) do
        if actor:isValid() and not seen[actor.id] and loaded(actor) then
            seen[actor.id] = true
            local ended, arrived = Actors.deliver(actor)
            local trip, m = Store.memberFor(actor.id)
            if trip and not m.outcome and trip.startedAtGameSeconds then
                Director.recheck(trip.sourceId)
                local route = m.pendingPlacement and Routes.get(trip.routeId)
                if route and matchesPosition(actor, m.pendingPlacement) then
                    confirmPlacement(trip, m, routeOf(m, route), actor, core.getGameTime())
                end
                if m.pendingPlacement then

                    activated[#activated + 1] = actor
                elseif not state(m).spread then
                    items[#items + 1] = { id = actor.id, position = actor.position, actor = actor, trip = trip, m = m,
                        animal = m.animal, order = trip.sourceId .. string.char(m.slot) }
                end
            elseif ended then
                local animal = not types.NPC.objectIsInstance(actor)
                items[#items + 1] = { id = actor.id, position = actor.position, actor = actor, ended = true,
                    animal = animal, arrived = arrived, order = (animal and 'b' or 'a') .. actor.recordId }
            end
        end
    end
    if not items[1] then return end
    table.sort(items, function(a, b) return a.order < b.order end)
    local actors = {}
    for _, other in ipairs(world.activeActors) do
        actors[#actors + 1] = { id = other.id, position = other.position, animal = types.Creature.objectIsInstance(other) }
    end
    for _, mover in ipairs(Spread.movers(items, actors, Rules.VERTEX_HEIGHT_BAND)) do
        local item = mover.item
        item.moving = true
        if item.trip then
            askTraveller(item.trip, item.m, item.actor, mover.slot)
        else
            local actor, arrived = item.actor, item.arrived
            askHop(actor, Spread.points(actor.position, { x = 1, y = 0 }, mover.slot, item.animal), item.animal, function(p)
                if not actor:isValid() or not loaded(actor) then return end
                if p then hopTo(actor, p) end
                Actors.settle(actor, arrived)
            end)
        end
    end
    for _, item in ipairs(items) do
        if item.ended and not item.moving then Actors.settle(item.actor, item.arrived) end
    end
end


function Director.onSpreadResolved(ev)
    local hop = hops[ev.requestId]
    if not hop then return end
    hops[ev.requestId] = nil
    PCLog.debug('[JourneyDirector] spread npc=%s to %s', hop.npcId,
        ev.position and string.format('(%.0f, %.0f, %.0f)', ev.position.x, ev.position.y, ev.position.z) or 'none')
    hop.done(ev.position)
end

function Director.onResult(ev, success)
    local trip, m = Store.memberFor(ev.npcId)
    if not trip or m.outcome or ev.journeyId ~= trip.tripId
        or ev.routeRevision ~= trip.routeRevision or ev.generation ~= m.generation then return end
    local intent=Intents.getKey(m.npcId,'journeyWalk')
    if not intent or intent.hold or intent.generation ~= ev.generation or intent.legIndex ~= ev.legIndex then return end
    local route=Routes.get(trip.routeId)
    if not route or route.revision ~= trip.routeRevision then return end
    route=routeOf(m,route)
    local actor=Actors.resolve(trip,m)
    local last=intent.lastLegIndex or intent.legIndex

    local partial=success and ev.partial==true
    if success then
        local reached=partial and ev.reachedLegIndex or last
        if type(reached)~='number' or reached < m.legIndex or reached > last
            or (partial and reached == last) then return end
        local atDoor=not partial and route.legs[reached+1] and route.legs[reached+1].kind=='door' or false
        local radius=partial and PASSED_VERTEX_RADIUS or (atDoor and (Config.ARRIVAL_DIST or 200) or 140)
        if not actor or not matchesPosition(actor,route.legs[reached],radius,atDoor) then
            if partial then return end

            success=false
        end
    end
    if success then
        local reached=partial and ev.reachedLegIndex or last
        m.progressGameSeconds=route.legs[reached].elapsedGameMinutes*60
        m.legIndex=reached+1
        unblock(m)
        if partial then
            Store.put(trip)

            if #trip.members > 1 then Director.recheck(trip.sourceId) end
            return
        end
        m.reason='leg_complete'
    end
    Intents.clearKey(m.npcId,'journeyWalk')
    if success then

        Director.recheck(trip.sourceId)
    else
        block(m,ev.reason ~= 'arrived' and ev.reason or 'walk_failed')
        local s, retry = state(m), {}
        s.retry = retry
        recheckAfter(RETRY_SECONDS, trip, m, function()
            if s.retry ~= retry then return false end
            s.retry = nil
            return true
        end)
    end
    Actors.dirty(actor)
    Store.put(trip)
end

function Director.resetRuntimeState()
    lastQuarter, lastGrid, limited = nil, nil, false
    questStages={}
    activated, hops, waiting, fights, roadsAhead = {}, {}, {}, {}, {}
    scanAsked, queued, scannedSinceReset, turning, turnFrom, quarterTurned = false, {}, false, nil, 0, false
    transient = setmetatable({}, { __mode = 'k' })
    epoch = epoch + 1
    Store.resetRuntimeState()
    Actors.resetRuntimeState()
    Sources.resetRuntimeState()
    Routes.resetRuntimeState()
    Roaming.resetRuntimeState()
    Boarding.resetRuntimeState()
    PitchCheck.resetRuntimeState()
end


function Director.diagnostics()
    local result={}
    for sourceId, trip in pairs(Store.trips()) do
        result[sourceId]={trip=trip, last=Store.last(sourceId),
            remainingStayGameHours=math.max(0,trip.departureNotBeforeGameSeconds-core.getGameTime())/3600}
    end
    for sourceId in pairs(Sources.all()) do
        result[sourceId]=result[sourceId] or {last=Store.last(sourceId)}
    end
    return result
end

return Director
