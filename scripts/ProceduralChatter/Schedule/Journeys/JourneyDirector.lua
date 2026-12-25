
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
local Routes = require('scripts.ProceduralChatter.Schedule.Journeys.RouteLoader')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Spread = require('scripts.ProceduralChatter.Schedule.Journeys.JourneySpread')
local DoorGeometry = require('scripts.ProceduralChatter.Shared.DoorGeometry')
local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local Services = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyServices')
local Weekly = require('scripts.ProceduralChatter.Schedule.Journeys.WeeklyJourneys')
local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local FramePlayer = require('scripts.ProceduralChatter.Shared.FramePlayer')
local Endings = require('scripts.ProceduralChatter.Chooser.Endings')
local Director = {}
local lastQuarter
local questStages = {}

local scanAsked, queued, scannedSinceReset = false, {}, false

local placementTimers, placementExpired, walkRetries = {}, {}, {}

local epoch = 0


local watched, dueCells = {}, {}


local activated, spreads, spreadSeq = {}, {}, 0
local SPREAD_TIMEOUT, PLACEMENT_SECONDS, RETRY_SECONDS = 2, 5, 5

local AWAITING_RELEASE = { standing_up = true, waking = true, leaving_lean = true, admission_suspended = true }
local WALK_WINDOW_UNITS = 5000

local PASSED_VERTEX_RADIUS = 200

local function after(seconds, fn)
    local armedIn = epoch
    async:newUnsavableSimulationTimer(seconds, function()
        if armedIn == epoch then fn() end
    end)
end



local function owe(row, debt)
    local owed = row.localPending or {}
    for key, value in pairs(debt) do owed[key] = value end
    row.localPending = owed
end

local function loaded(actor)
    return Observation.isObserved(actor)
end


local function dirty(row, actor)
    if not actor then return end
    if loaded(actor) then actor:sendEvent('PC_HTNIntentDirty', {key='journeyWalk'}) else owe(row, {}) end
end

local function handBack(actor, arrived)
    actor:sendEvent('PC_SetScheduleControlled', {value=false})
    actor:sendEvent('PC_RestoreHello', {})
    if arrived then
        require('scripts.ProceduralChatter.Schedule.PostArrivalCoordinator').evaluate(actor,'arrival_finalized',
            {skipProfileArrival=true,startWander=true})
    end
    actor:sendEvent('PC_HTNIntentDirty', {key='journeyWalk'})
end


function Director.recheck(recordId)
    queued[recordId] = queued[recordId] or FramePlayer.frame()
end


function Director.request()
    scanAsked = true
end

local function invalidate(recordId)
    require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').invalidateEffectiveSchedules(recordId)
    require('scripts.ProceduralChatter.Profiles.ProfileResolver').invalidateQuestCache()
    Blacklist.invalidateQuestLock(recordId)
end



local function block(row, reason)
    row.reason = reason
    row.blockedReason = reason
    row.blockedSinceGameSeconds = row.blockedSinceGameSeconds or core.getGameTime()
end

local function unblock(row)
    row.blockedReason, row.blockedSinceGameSeconds = nil, nil
end

local function suspend(row,actor,reason)
    Rules.rebase(row,core.getGameTime(),row.progressGameSeconds,false)
    if row.npcId and Intents.hasKey(row.npcId,'journeyWalk') then
        Intents.clearKey(row.npcId,'journeyWalk')
        row.generation=row.generation+1
        dirty(row,actor)
    end
    row.reason=reason
end

function Director.cancel(id, reason, currentRow)
    local row = currentRow or Store.forActor(id)
    if not row or row.completed or row.cancelled then return end
    row.cancelled, row.reason = true, reason
    row.clockAtGameSeconds, row.pendingPlacement = nil, nil
    row.generation = row.generation + 1
    watched[row.recordId], dueCells[row.recordId] = nil, nil
    Intents.clearKey(id, 'journeyWalk')
    dirty(row, Registry.resolve(id))
    Store.put(row)
end

local function bindActor(row, def)
    if row.npcId then
        local actor=Registry.resolve(row.npcId)
        if not actor then row.reason='actor_unavailable' end
        if actor and not row.startedAtGameSeconds and def.stayCell
            and not Utils.sameCellIdentity(Utils.cellIdentity(actor.cell),def.stayCell) then
            row.reason='stay_location_mismatch'; return nil
        end
        return actor
    end
    local candidate
    for id, reference in pairs(Registry.rows()) do
        if reference.recordId == row.recordId then
            if candidate then row.reason='ambiguous_actor'; return nil end
            candidate = id
        end
    end
    if not candidate then


        candidate = require('scripts.ProceduralChatter.Schedule.ColdNpcResolver').ensureKnown(row.recordId, 'journey')
    end
    if not candidate then row.reason='actor_unavailable'; return nil end
    local actor = Registry.resolve(candidate)
    if not actor then row.reason='actor_unavailable'; return nil end


    row.npcId = tostring(candidate)
    row.stayCellKey = Utils.cellIdentity(actor.cell)
    row.stayPosition = Utils.positionToTable(actor.position)
    if row.stayPolicy == 'schedule' then return actor end
    if Blacklist.isCompanion(actor) or types.Actor.isDead(actor) or actor.enabled ~= true
        or Block.isBlocked(candidate) or NPCState.isHostile(candidate)
        or Blacklist.isQuestLocked(actor,world.players[1])
        or Blacklist.isScheduleBlacklisted(actor,world.players[1]) then return actor end

    require('scripts.ProceduralChatter.Schedule.Relocator').releaseNpc(candidate)
    require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').releaseNpc(candidate)
    require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').abandonNpc(candidate)
    require('scripts.ProceduralChatter.Schedule.Scheduler').clearAssignment(candidate, 'quest_stay')
    Intents.clearKeys(candidate, {'scheduleDeparture', 'pendingTransitionWalk', 'pendingArrivalWalk', 'pendingExteriorTravel', 'scheduleWander'})
    dirty(row, actor)
    if def.stayCell and not Utils.sameCellIdentity(row.stayCellKey,def.stayCell) then
        row.reason='stay_location_mismatch'; return nil
    end
    return actor
end



local function matchesPosition(actor, target, radius, atDoor)
    if not Utils.sameCellIdentity(Utils.cellIdentity(actor.cell), target.cellKey) then return false end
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

local function finish(row, actor)
    row.completed = true
    row.activeVariant = row.desiredVariant
    row.clockAtGameSeconds, row.pendingPlacement, row.reason = nil, nil, 'completed'
    Intents.clearKey(row.npcId, 'journeyWalk')
    invalidate(row.recordId)
    NPCState.set(row.npcId, 'idle')
    if loaded(actor) then
        handBack(actor, true)
    else

        owe(row, {ended={cellKey=Utils.cellIdentity(actor.cell), arrived=true}})
    end
    Store.put(row)
end

local function armPlacementTimer(recordId, generation)
    placementTimers[recordId] = generation
    after(PLACEMENT_SECONDS, function()
        if placementTimers[recordId] ~= generation then return end
        placementTimers[recordId], placementExpired[recordId] = nil, generation
        Director.recheck(recordId)
    end)
end

local function applyPlacement(row, actor, point, now, progress)
    Intents.clearKey(row.npcId, 'journeyWalk')
    row.generation = row.generation + 1
    row.pendingPlacement = {
        cellKey=point.cellKey, position=point.position, legIndex=point.legIndex,
        progressGameSeconds=progress or (row.triggerKind=='weekly'
            and math.max(Rules.elapsed(row,now),point.elapsedGameMinutes*60)
            or point.elapsedGameMinutes * 60),
    }
    Store.put(row)
    local recordId, seen = row.recordId, loaded(actor)
    local opts = point.yaw ~= nil and {rotation=util.transform.rotateZ(point.yaw)} or nil

    if Utils.safeTeleport(actor, point.cellKey,
        util.vector3(point.position.x,point.position.y,point.position.z),opts,
        {keepReset=not seen, onLanded=function() Director.recheck(recordId) end}) then
        if not seen then owe(row, {clear=Utils.SAFE_TELEPORT_RESET}); Store.put(row) end
        armPlacementTimer(recordId, row.generation)
    else
        row.pendingPlacement=nil
        block(row,'placement_retry')
        Store.put(row)
        after(RETRY_SECONDS, function() Director.recheck(recordId) end)
    end
end

local function pinCellsDueBefore(route, row, horizon)
    local cells
    for _, point in ipairs(route.points) do
        if point.legIndex >= row.legIndex then
            if point.elapsedGameMinutes * 60 > horizon then break end
            cells = cells or {}
            cells[point.cellKey] = true
        end
    end
    return cells
end

local function execute(row, route, actor, now, backgroundTick, wait)
    dueCells[row.recordId] = nil
    if row.routeRevision ~= route.revision then
        suspend(row,actor,'route_revision_changed'); return
    end
    if row.pendingPlacement then
        local pending = row.pendingPlacement
        if matchesPosition(actor, pending) then
            row.legIndex = pending.legIndex + 1
            local running=row.triggerKind=='weekly' and not Observation.isObserved(actor)
            local progress=row.triggerKind=='weekly' and math.max(pending.progressGameSeconds,Rules.elapsed(row,now))
                or pending.progressGameSeconds
            Rules.rebase(row,now,progress,running)
            row.pendingPlacement=nil
            placementTimers[row.recordId], placementExpired[row.recordId] = nil, nil
            unblock(row)


            local leg = route.legs[row.legIndex]
            if running and row.departureCatchUpPending and not wait and leg and leg.kind == 'walk'
                and leg.background ~= 'immediate' and Utils.exteriorGridIdentity(pending.cellKey)
                and not Intents.hasKey(row.npcId, 'journeyWalk') then
                local point = Rules.checkpoint(route, progress, row.legIndex)
                if point and Utils.exteriorGridIdentity(point.cellKey)
                    and not Observation.isObserved(actor, point.cellKey) then
                    row.departureCatchUpPending = nil
                    applyPlacement(row, actor, point, now, progress)
                end
            end
            if not row.pendingPlacement then Director.recheck(row.recordId) end
        elseif placementExpired[row.recordId] == row.generation then
            placementExpired[row.recordId] = nil
            row.pendingPlacement=nil
            block(row,'placement_unconfirmed')
        elseif placementTimers[row.recordId] ~= row.generation then

            armPlacementTimer(row.recordId, row.generation)
        end
        return
    end
    if row.legIndex > #route.legs then finish(row,actor); return end
    local observed = Observation.isObserved(actor)
    local intent = Intents.getKey(row.npcId, 'journeyWalk')
    local leg = route.legs[row.legIndex]


    if row.legIndex == 1 then
        if matchesPosition(actor,route.legs[1]) then
            Intents.clearKey(row.npcId,'journeyWalk')
            row.legIndex=2
            row.progressGameSeconds=row.triggerKind=='weekly'
                and math.max(row.progressGameSeconds,route.legs[1].elapsedGameMinutes*60)
                or route.legs[1].elapsedGameMinutes*60
            unblock(row)
            dirty(row,actor)
            Director.recheck(row.recordId)
            return
        end
        if leg.background ~= 'immediate' then observed=true end
    end


    if leg.kind == 'service' or (route.schemaVersion == 2 and leg.kind == 'door') then
        if not matchesPosition(actor,{cellKey=leg.sourceCellKey,position=leg.sourcePosition},
            leg.kind == 'door' and (Config.ARRIVAL_DIST or 200) or 140, leg.kind == 'door') then
            block(row,leg.kind .. '_source_mismatch'); return
        end
        if leg.kind == 'service' then
            local provider, reason = Services.boardingProvider(actor,leg)
            if not provider then block(row,reason); return end
        end
        applyPlacement(row,actor,{cellKey=leg.cellKey,position=leg.position,yaw=leg.yaw,
            legIndex=row.legIndex,elapsedGameMinutes=leg.elapsedGameMinutes},now)
        return
    end



    if leg.background == 'immediate' then
        local current = Utils.cellIdentity(actor.cell)
        if not Utils.sameCellIdentity(current,leg.cellKey)
            and not (Utils.exteriorGridIdentity(current) and Utils.exteriorGridIdentity(leg.cellKey)) then
            block(row,'walk_cell_mismatch'); return
        end
        if wait or (not observed and not Observation.isObserved(actor,leg.cellKey)) then
            applyPlacement(row,actor,{cellKey=leg.cellKey,position=leg.position,yaw=leg.yaw,
                legIndex=row.legIndex,elapsedGameMinutes=leg.elapsedGameMinutes},now)
            return
        end
        observed=true
    end


    if observed and row.legIndex > 1 and leg.kind == 'walk' and leg.background ~= 'immediate'
        and Utils.exteriorGridIdentity(leg.cellKey) and not Observation.isObserved(actor,leg.cellKey) then
        observed=false
    end
    if not observed or wait then
        if not row.clockAtGameSeconds then Rules.rebase(row,now,row.progressGameSeconds,true) end

        local toEnd = route.mode == 'waypoint' and row.triggerKind ~= 'weekly'
        local progress = toEnd and route.legs[#route.legs].elapsedGameMinutes*60 or Rules.elapsed(row,now)
        dueCells[row.recordId] = pinCellsDueBefore(route, row, toEnd and progress or progress + 900)
        if not backgroundTick and not wait and not row.departureCatchUpPending then return end
        local point = Rules.checkpoint(route,progress,row.legIndex)
        row.departureCatchUpPending=nil
        if point then applyPlacement(row,actor,point,now,progress) end
        return
    end


    if row.clockAtGameSeconds then
        Rules.rebase(row,now,row.triggerKind=='weekly' and Rules.elapsed(row,now) or row.progressGameSeconds,false)
    end
    if intent or walkRetries[row.recordId] then return end
    if spreads[row.recordId] then return end
    if leg.kind == 'door' then
        if not matchesPosition(actor,{cellKey=leg.sourceCellKey,position=leg.sourcePosition},
            Config.ARRIVAL_DIST or 200,true) then
            block(row,'door_source_mismatch'); return
        end
        applyPlacement(row,actor,{cellKey=leg.cellKey,position=leg.position,legIndex=row.legIndex,
            elapsedGameMinutes=leg.elapsedGameMinutes},now)
        return
    end
    local current = Utils.cellIdentity(actor.cell)
    if not Utils.sameCellIdentity(current,leg.cellKey)
        and not (Utils.exteriorGridIdentity(current) and Utils.exteriorGridIdentity(leg.cellKey)) then
        block(row,'walk_cell_mismatch'); return
    end
    row.generation = row.generation + 1


    local last, length, waypoints = row.legIndex, 0, {leg.position}
    while leg.background ~= 'immediate' and last < #route.legs do
        local following, from = route.legs[last+1], route.legs[last].position
        if following.kind ~= 'walk' or following.background == 'immediate' then break end
        if not Observation.isObserved(actor,following.cellKey) then break end
        local to = following.position
        length = length + math.sqrt((to.x-from.x)^2+(to.y-from.y)^2+(to.z-from.z)^2)
        if length > WALK_WINDOW_UNITS then break end
        last = last + 1
        waypoints[#waypoints+1] = to
    end
    local final = route.legs[last]
    local value={journeyId=row.transitionId,routeRevision=row.routeRevision,generation=row.generation,
        legIndex=row.legIndex,lastLegIndex=last,waypoints=waypoints,position=final.position,cellKey=final.cellKey,
        approachDoor=route.legs[last+1] and route.legs[last+1].kind=='door' or false}
    if Intents.set(row.npcId,'journeyWalk',value) then dirty(row,actor) end
end

local function updateRow(row, def, actor, route, now, menus, backgroundTick, wait)
    if not actor then return end
    if Blacklist.isCompanion(actor) then Director.cancel(row.npcId,'follower_takeover',row); return end
    if types.Actor.isDead(actor) then Director.cancel(row.npcId,'dead',row); return end
    if actor.enabled ~= true then suspend(row,actor,'actor_disabled'); return end


    local hostile = NPCState.isHostile(row.npcId)
    local suspended = hostile or Block.isBlocked(row.npcId)
        or not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED
        or (menus and (menus.dialogueMenuActive or (menus.waitMenuActive and not wait)))
        or Blacklist.isQuestLocked(actor,world.players[1])
        or Blacklist.isScheduleBlacklisted(actor,world.players[1])
    if suspended then
        if row.startedAtGameSeconds then
            suspend(row,actor,'admission_suspended')
        end
        unblock(row)
        row.reason='admission_suspended'; return
    end


    if row.triggerKind=='weekly' and not row.startedAtGameSeconds
        and now-row.occurrenceGameSeconds >= (def.departureWindowGameHours or 1)*3600 then
        row.catchUp=true
    end
    if wait and row.startedAtGameSeconds and type(wait)=='table'
        and Rules.finite(wait.startGameTime) and Rules.finite(wait.endGameTime)
        and wait.endGameTime > wait.startGameTime
        and row.lastWaitEndGameSeconds ~= wait.endGameTime then
        local progress = row.clockAtGameSeconds and Rules.elapsed(row,now)
            or row.progressGameSeconds + math.max(0,wait.endGameTime-math.max(wait.startGameTime,row.startedAtGameSeconds))
        Rules.rebase(row,now,progress,true)
        row.lastWaitEndGameSeconds=wait.endGameTime
    end
    if not row.startedAtGameSeconds then
        local ready, reason = Rules.departureReady(row,def,now)
        row.reason=reason
        if not ready then return end
        if not route then row.reason='route_unavailable'; return end


        if row.triggerKind=='weekly' and row.activeVariant==row.desiredVariant
            and now-row.occurrenceGameSeconds >= route.legs[#route.legs].elapsedGameMinutes*60 then
            finish(row,actor)
            row.reason='already_at_destination'
            Store.put(row)
            return
        end
        local weeklyBackground=row.triggerKind=='weekly' and
            (wait or not Observation.isObserved(actor))
        local bootstrap=weeklyBackground and route.points[1].legIndex==1
        if bootstrap and not wait and Observation.isObserved(actor,route.legs[1].cellKey) then
            row.reason='departure_start_observed'; return
        end
        if row.catchUp and not weeklyBackground then row.reason='catch_up_observed'; return end
        if row.catchUp and not bootstrap then row.reason='departure_start_checkpoint_missing'; return end
        local attachment
        if not bootstrap and (def.attachment == 'current_position' or (def.departure or {}).exitRoutes) then
            attachment,reason=Rules.buildAttachment(route,def,Utils.cellIdentity(actor.cell),actor.position)
            if not attachment then row.reason=reason; return end
        end
        row.movementClaimed=true
        local intents = Intents.get(row.npcId)

        local seen = loaded(actor)
        if seen and intents.assignedSeat then
            local recordId = row.recordId
            require('scripts.ProceduralChatter.Managers.SittingGlobal').requestStand(actor, {departure=true,
                onResult=function(ok) if ok then Director.recheck(recordId) end end})
            row.reason='standing_up'; return
        end
        if seen and intents.assignedBed then
            Intents.set(row.npcId,'wakeRequest',{reason='journey_departure'})
            dirty(row,actor); row.reason='waking'; return
        end

        if intents.leanHold then
            local lean = require('scripts.ProceduralChatter.Managers.LeanGlobal')
            if wait or weeklyBackground or not seen then
                lean.drop(row.npcId,'journey_departure')
            else
                lean.requestLeave(row.npcId,{reason='journey_departure'})

                Director.recheck(row.recordId)
                row.reason='leaving_lean'; return
            end
        end
        local label = NPCState.get(row.npcId)
        if seen and (label=='sitting' or label=='waking') then
            row.reason = label=='sitting' and 'standing_up' or 'waking'; return
        end
        if seen then
            require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(row.npcId,actor,'journey_departure')
        else
            require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(row.npcId,nil,'journey_departure')
            owe(row, {clear={reason='journey_departure', resetHTN=true, preserveAiPackages=true, preserveSchedule=true},
                hello=true})
        end

        if row.triggerKind ~= 'weekly' then
            require('scripts.ProceduralChatter.Sleep.BedPreference').releaseAll(row.npcId)
        end
        row.startedAtGameSeconds, row.routeRevision, row.routeId =
            weeklyBackground and row.occurrenceGameSeconds or now, route.revision, def.route
        if attachment then
            row.routeAttachment=attachment
            row.legIndex,row.progressGameSeconds=1,0
            row.departurePosition=Utils.positionToTable(actor.position)
        end
        Rules.rebase(row,now,weeklyBackground and math.max(0,now-row.occurrenceGameSeconds) or 0,weeklyBackground)
        row.reason='travelling'
        Store.put(row)
        NPCState.set(row.npcId,'traveling_to_destination')
        if bootstrap then
            local first=route.points[1]
            row.departureCatchUpPending=true
            applyPlacement(row,actor,first,now,Rules.elapsed(row,now))
            return
        end
    end
    if not route then suspend(row,actor,'route_unavailable'); return end
    NPCState.set(row.npcId,'traveling_to_destination')
    row.reason='travelling'
    execute(row,Rules.routeForRow(route,row),actor,now,backgroundTick,wait)
    local since=row.blockedSinceGameSeconds
    if since and now-since >= (Config.JOURNEY_STALL_GAME_HOURS or 6)*3600 then
        Director.cancel(row.npcId,'stalled_' .. tostring(row.blockedReason),row)
        invalidate(row.recordId)
        NPCState.set(row.npcId,'idle')
        if loaded(actor) then
            actor:sendEvent('PC_SetScheduleControlled',{value=false})
            actor:sendEvent('PC_RestoreHello',{})
        else
            owe(row, {ended={cellKey=Utils.cellIdentity(actor.cell), arrived=false}})
            Store.put(row)
        end
    end
end



local journeyProfileIds, journeyProfileGeneration, invalidProfiles = {}, nil, {}

local function validateProfile(profile)
    for _, def in ipairs(profile.journeyTransitions or {}) do
        Rules.validateTransition(def, profile.scheduleVariants)
    end
    Weekly.select(profile, 0, 0, {})
end

local function journeyCandidates(profiles)
    local generation = Profiles.getGeneration()
    if generation ~= journeyProfileGeneration then
        journeyProfileIds, journeyProfileGeneration, invalidProfiles = {}, generation, {}
        for recordId, profile in pairs(profiles) do
            if profile.journeyTransitions ~= nil or (profile.schedule and profile.schedule.journeys ~= nil) then

                local valid, reason = pcall(validateProfile, profile)
                if valid then
                    journeyProfileIds[#journeyProfileIds + 1] = recordId
                else
                    invalidProfiles[recordId] = tostring(reason)
                    PCLog.warn('[Journey] %s: journey definitions ignored: %s', recordId, tostring(reason))
                end
            end
        end
    end
    local candidates = {}
    for _, recordId in ipairs(journeyProfileIds) do candidates[recordId] = true end
    for recordId in pairs(Store.rows()) do
        if profiles[recordId] and not invalidProfiles[recordId] then candidates[recordId] = true end
    end
    return candidates
end

function Director.tick(menus, wait, forceBackground, pending)
    local now = core.getGameTime()
    local quarter = math.floor(now / 900)
    local backgroundTick = forceBackground or quarter ~= lastQuarter
    local player = world.players[1]
    if not player then return end

    if not pending then
        lastQuarter, scannedSinceReset = quarter, true
    end
    local quests = types.Player.quests(player)
    local dayIndex = TimeService.getDayIndex()
    local profiles=Profiles.getNpcs()
    local candidates = pending or journeyCandidates(profiles)
    if not pending then questStages, watched, dueCells = {}, {}, {} end
    for recordId in pairs(candidates) do
        watched[recordId], dueCells[recordId] = nil, nil
        local profile = profiles[recordId]
        local selected
        for _, def in ipairs(profile.journeyTransitions or {}) do
            local quest = quests[def.quest]
            questStages[def.quest] = quest and quest.stage or 0
            if Rules.matches(def,quest and quest.stage or 0) then selected=def end
        end
        if not pending and profile.schedule and profile.schedule.journeys then
            for _, def in ipairs(profile.schedule.journeys.departures) do
                if def.quest then
                    local quest = quests[def.quest]
                    questStages[def.quest] = quest and quest.stage or 0
                end
            end
        end
        local row = Store.get(recordId)
        if not selected then
            local weekly, due, initialVariant = Weekly.pick(profile,now,dayIndex,quests)


            if row and row.triggerKind=='weekly' and not row.completed and not row.cancelled
                and (row.startedAtGameSeconds or not weekly or due <= row.occurrenceGameSeconds) then
                for _, def in ipairs((profile.schedule and profile.schedule.journeys
                    and profile.schedule.journeys.departures) or {}) do
                    local quest=def.quest and quests[def.quest]
                    if def.id==row.transitionId and (not def.quest or Rules.matches(def,quest and quest.stage or 0)) then
                        selected=def; break
                    end
                end
            elseif weekly and (not row or row.triggerKind~='weekly'
                or due > row.occurrenceGameSeconds) then
                if row and not row.completed and not row.cancelled then
                    if row.npcId then Director.cancel(row.npcId,'quest_condition_revoked',row)
                    else row.cancelled=true end
                end
                local previous=row
                row=Weekly.newRow(recordId,weekly,due,now,row,initialVariant)
                row.localPending=previous and previous.localPending
                invalidate(recordId)
                selected=weekly
            elseif weekly and row and row.triggerKind=='weekly' and row.transitionId==weekly.id then
                selected=weekly
            end
        elseif row and row.triggerKind=='weekly' then
            if not row.completed and not row.cancelled then
                if row.npcId then Director.cancel(row.npcId,'quest_override',row)
                else row.cancelled=true end
            end
            local previous=row
            row=Rules.newRow(recordId,selected,now)
            row.activeVariant=previous.activeVariant
            row.generation=previous.generation+1
            row.localPending=previous.localPending
            invalidate(recordId)
        end
        if selected then
            if not row or (row.transitionId ~= selected.id and (row.completed or row.cancelled)) then
                local active = row and row.activeVariant
                local generation = row and row.generation or 0
                local owed = row and row.localPending
                row=Rules.newRow(recordId,selected,now)
                row.activeVariant=active
                row.generation=generation+1
                row.localPending=owed
                invalidate(recordId)
            end
            if row.transitionId ~= selected.id then row.reason='transition_owned'
            elseif row.definitionRevision ~= selected.revision then
                suspend(row,row.npcId and Registry.resolve(row.npcId),'definition_revision_changed')
            elseif not row.completed and not row.cancelled then
                local actor
                if Config.SCHEDULE_ENABLED and Config.SCHEDULE_MOVEMENT_ENABLED then
                    actor=bindActor(row,selected)
                elseif row.npcId then
                    actor=Registry.resolve(row.npcId)
                end
                Store.put(row)
                local route, reason=Routes.get(selected.route)
                if actor then
                    updateRow(row,selected,actor,route,now,menus,backgroundTick,wait)
                    watched[recordId] = not row.completed and not row.cancelled
                        and {npcId=row.npcId, observed=Observation.isObserved(actor),
                            startObserved=row.reason=='departure_start_observed'} or nil
                elseif not Config.SCHEDULE_ENABLED or not Config.SCHEDULE_MOVEMENT_ENABLED then
                    row.reason='schedules_disabled'
                else

                    if row.reason == 'actor_unavailable' then watched[recordId] = {npcId=row.npcId, unresolved=true} end
                end
                if not route and row.reason=='route_unavailable' then row.reason=reason end
            end
            Store.put(row)
        elseif row and not row.completed and not row.cancelled then
            local reason=row.triggerKind=='weekly' and 'weekly_condition_revoked' or 'quest_condition_revoked'
            if row.npcId then Director.cancel(row.npcId,reason)
            else row.cancelled=true; row.reason=reason; Store.put(row) end
        end
    end
    if pending then return end
    for recordId, row in pairs(Store.rows()) do
        assert(row.schemaVersion == 1, 'unsupported schedule journey row version')
        if not profiles[recordId] and not row.completed and not row.cancelled then
            if row.npcId then Director.cancel(row.npcId,'profile_removed')
            else row.cancelled=true; row.reason='profile_removed'; Store.put(row) end
        elseif invalidProfiles[recordId] and not row.completed and not row.cancelled
            and row.reason ~= 'definition_invalid' then
            suspend(row,row.npcId and Registry.resolve(row.npcId),'definition_invalid')
            Store.put(row)
        end
    end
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
    if not scanAsked and next(queued) == nil then return end

    if menus.dialogueMenuActive then return end
    local frame, scanned, due = FramePlayer.frame(), scanAsked, nil
    if scanned then
        scanAsked = false
        Director.tick(menus,false)
    end
    for recordId, askedIn in pairs(queued) do
        if askedIn < frame then
            queued[recordId] = nil
            if not scanned then due = due or {}; due[recordId] = true end
        end
    end
    if due then Director.tick(menus,false,false,due) end
end


function Director.onQuarter()
    if math.floor(core.getGameTime() / 900) ~= lastQuarter then Director.request() end
end


function Director.onQuestUpdated()
    if questChanged() then Director.request(); return end
    for recordId, row in pairs(Store.rows()) do
        if row.reason == 'admission_suspended' and not row.completed and not row.cancelled then
            Director.recheck(recordId)
        end
    end
end



function Director.onEnded(npcId)
    local recordId = Store.liveRecordFor(npcId)
    if not recordId or queued[recordId] then return end
    if AWAITING_RELEASE[Store.get(recordId).reason] then Director.recheck(recordId) end
end
Endings.setListener(Director.onEnded)



function Director.onPlayerCrossed(menus)


    if not scannedSinceReset or math.floor(core.getGameTime() / 900) ~= lastQuarter then
        Director.request()
        return
    end
    local subset
    for recordId, w in pairs(watched) do
        local actor = w.npcId and Registry.resolve(w.npcId)
        if w.unresolved then

            if actor or not w.npcId then
                subset = subset or {}
                subset[recordId] = true
            end
        elseif actor then
            local concerned = w.startObserved or Observation.isObserved(actor) ~= w.observed
            if not concerned and dueCells[recordId] then
                for cellKey in pairs(dueCells[recordId]) do
                    if Observation.isObserved(actor, cellKey) then concerned = true; break end
                end
            end
            if concerned then
                subset = subset or {}
                subset[recordId] = true
            end
        end
    end
    if not subset then return end
    Director.tick(menus, false, true, subset)
end



function Director.noteActive(actor)
    if Store.travelling(actor.id) or Store.owesLocal(actor.id) then activated[#activated + 1] = actor end
end



function Director.noteInactive(npcId)
    if Store.travelling(npcId) then Director.recheck(Store.liveRecordFor(npcId)) end
end

local function deliver(row, actor)
    local owed = row.localPending
    row.localPending = nil
    Store.put(row)
    if owed.clear then actor:sendEvent('PC_ClearMovementState', owed.clear) end
    if owed.hello then actor:sendEvent('PC_RestoreHello', {}) end
    local ended = owed.ended

    if ended and Utils.sameCellIdentity(Utils.cellIdentity(actor.cell), ended.cellKey) then
        handBack(actor, ended.arrived and row.completed)
    else
        actor:sendEvent('PC_HTNIntentDirty', {key='journeyWalk'})
    end
end

local function roadAhead(row, from)
    local route = Routes.get(row.routeId)
    route = route and Rules.routeForRow(route, row)
    local index = row.pendingPlacement and row.pendingPlacement.legIndex + 1 or row.legIndex
    local leg = route and route.legs[index]
    local to = leg and (leg.position or leg.sourcePosition)
    return to and { x = to.x - from.x, y = to.y - from.y } or { x = 1, y = 0 }
end


function Director.spreadActivated()
    if not activated[1] then return end
    local batch = activated
    activated = {}
    local items, seen = {}, {}
    for _, actor in ipairs(batch) do
        local row = actor:isValid() and Store.forActor(actor.id)
        if row and row.localPending then deliver(row, actor) end
        if row and not row.completed and not row.cancelled then
            Director.recheck(row.recordId)
            if not spreads[row.recordId] and not seen[row.recordId] then
                seen[row.recordId] = true
                items[#items + 1] = { id = actor.id, position = actor.position, actor = actor, row = row }
            end
        end
    end
    if not items[1] then return end
    table.sort(items, function(a, b) return a.row.recordId < b.row.recordId end)
    local actors = {}
    for _, other in ipairs(world.activeActors) do actors[#actors + 1] = { id = other.id, position = other.position } end
    for _, mover in ipairs(Spread.movers(items, actors, Rules.VERTEX_HEIGHT_BAND)) do
        local actor, row = mover.item.actor, mover.item.row
        spreadSeq = spreadSeq + 1
        local requestId = 'spread' .. spreadSeq
        local recordId = row.recordId
        spreads[recordId] = { requestId = requestId, npcId = actor.id, generation = row.generation }
        actor:sendEvent('PC_JourneySpread', { requestId = requestId,
            points = Spread.points(actor.position, roadAhead(row, actor.position), mover.slot) })
        after(SPREAD_TIMEOUT, function()
            local request = spreads[recordId]
            if request and request.requestId == requestId then
                spreads[recordId] = nil
                Director.recheck(recordId)
            end
        end)
    end
end


function Director.onSpreadResolved(ev)
    local recordId, request
    for id, candidate in pairs(spreads) do
        if candidate.requestId == ev.requestId then recordId, request = id, candidate end
    end
    if not request then return end
    spreads[recordId] = nil
    Director.recheck(recordId)
    PCLog.debug('[JourneyDirector] spread npc=%s to %s', recordId,
        ev.position and string.format('(%.0f, %.0f, %.0f)', ev.position.x, ev.position.y, ev.position.z) or 'none')
    if not ev.position then return end
    local row = Store.get(recordId)
    local actor = Registry.resolve(request.npcId)
    if not row or row.completed or row.cancelled or row.generation ~= request.generation or not actor
        or not actor:isValid() or Intents.hasKey(request.npcId, 'journeyWalk') then return end
    Utils.safeTeleport(actor, Utils.cellIdentity(actor.cell), util.vector3(ev.position.x, ev.position.y,
        ev.position.z), { onGround = true, rotation = actor.rotation })
end

function Director.onResult(ev, success)
    local row=Store.forActor(ev.npcId)
    if not row or row.completed or row.cancelled or ev.journeyId ~= row.transitionId
        or ev.routeRevision ~= row.routeRevision or ev.generation ~= row.generation then return end
    local intent=Intents.getKey(row.npcId,'journeyWalk')
    if not intent or intent.generation ~= ev.generation or intent.legIndex ~= ev.legIndex then return end
    local route=Routes.get(row.routeId)
    if not route or route.revision ~= row.routeRevision then return end
    route=Rules.routeForRow(route,row)
    local actor=Registry.resolve(row.npcId)
    local last=intent.lastLegIndex or intent.legIndex

    local partial=success and ev.partial==true
    if success then
        local reached=partial and ev.reachedLegIndex or last
        if type(reached)~='number' or reached < row.legIndex or reached > last
            or (partial and reached == last) then return end
        local atDoor=not partial and route.legs[reached+1] and route.legs[reached+1].kind=='door' or false
        local radius=partial and PASSED_VERTEX_RADIUS or (atDoor and (Config.ARRIVAL_DIST or 200) or 140)
        if not actor or not matchesPosition(actor,route.legs[reached],radius,atDoor) then return end
        row.progressGameSeconds=route.legs[reached].elapsedGameMinutes*60
        row.legIndex=reached+1
        unblock(row)
        if partial then Store.put(row); return end
        row.reason='leg_complete'
    end
    Intents.clearKey(row.npcId,'journeyWalk')
    local recordId = row.recordId
    if success then

        Director.recheck(recordId)
    else
        block(row,ev.reason or 'walk_failed')
        local retry = {}
        walkRetries[recordId] = retry
        after(RETRY_SECONDS, function()
            if walkRetries[recordId] ~= retry then return end
            walkRetries[recordId] = nil
            Director.recheck(recordId)
        end)
    end
    dirty(row,actor)
    Store.put(row)
end

function Director.resetRuntimeState()
    lastQuarter=nil
    questStages,watched,dueCells={},{},{}
    activated, spreads = {}, {}
    scanAsked, queued, scannedSinceReset = false, {}, false
    placementTimers, placementExpired, walkRetries = {}, {}, {}
    epoch = epoch + 1
    journeyProfileIds, journeyProfileGeneration, invalidProfiles = {}, nil, {}
    Routes.resetRuntimeState()
end

function Director.diagnostics()
    local result={}
    for recordId in pairs(Store.rows()) do
        local row=Store.get(recordId)
        row.remainingStayGameHours=math.max(0,row.departureNotBeforeGameSeconds-core.getGameTime())/3600
        result[recordId]=row
    end
    return result
end

return Director
