


















local core                           = require('openmw.core')
local world                          = require('openmw.world')
local PCIntentStore                  = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local BehaviorBlock                  = require('scripts.ProceduralChatter.State.BehaviorBlock')

local Config                         = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local NPCState                       = require('scripts.ProceduralChatter.State.NPCState')
local Blacklist                      = require('scripts.ProceduralChatter.Managers.Blacklist')
local OccupancyTracker               = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local DestinationResolver            = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
local JSONScheduleManager            = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local GeneratedScheduleManager       = require('scripts.ProceduralChatter.Schedule.GeneratedScheduleManager')
local TimeService                    = require('scripts.ProceduralChatter.Shared.TimeService')
local Utils                          = require('scripts.ProceduralChatter.Shared.Utils')
local ScheduleUtils                  = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local PostArrivalCoordinator         = require('scripts.ProceduralChatter.Schedule.PostArrivalCoordinator')
local SequenceManager                = require('scripts.ProceduralChatter.Managers.SequenceManager')
local ScheduleLifecycleHelper        = require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
local ScheduleRelocationHelper       = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local ScheduleConversationRelocate   = require('scripts.ProceduralChatter.Schedule.modules.ScheduleConversationRelocate')
local ScheduleCellReconciler         = require('scripts.ProceduralChatter.Schedule.modules.ScheduleCellReconciler')
local ProfileResolver                = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local PCLog                          = require('scripts.ProceduralChatter.Shared.PCLog')






local ARRIVAL_HELLO_SUPPRESS_SECONDS = 30





local JSONScheduleModule             = {
    id               = "JSONSchedule",
    priority         = 100,
}


JSONScheduleModule.activeAssignments = {}
JSONScheduleModule.pendingNpcs       = {}
JSONScheduleModule.knownNpcs         = {}
JSONScheduleModule.knownNpcRecordIds = {}
JSONScheduleModule.lastReconcileQuarter = -1






local function dbg(fmt, ...)
    PCLog.debug("[JSONScheduleModule] " .. fmt, ...)
end

local function warn(fmt, ...)
    PCLog.warn("[JSONScheduleModule] " .. fmt, ...)
end


local function isObjValid(npc)
    return Utils.isObjValid(npc)
end


local function getRecordId(npc)
    if not npc then return nil end
    return string.lower(npc.recordId)
end


local function getScheduler()
    return require("scripts.ProceduralChatter.Schedule.Scheduler")
end


local function buildProfileContext(npc, recordId, cellName, subsystem)
    local cell = npc and npc.cell or nil
    local currentCellName = cellName or ""
    local isExterior, gridX, gridY = false, nil, nil
    if cell then
        if currentCellName == "" then currentCellName = cell.name or "" end
        isExterior = cell.isExterior == true
        gridX = cell.gridX
        gridY = cell.gridY
    end
    return {
        actor = npc,
        actorRecordId = recordId,
        cell = cell,
        cellName = currentCellName,
        isExterior = isExterior,
        gridX = gridX,
        gridY = gridY,
        dayIndex = TimeService.getDayIndex(),
        hour = TimeService.getHour(),
        subsystem = subsystem or "schedule",
    }
end















function JSONScheduleModule.shouldEngage(triggerState, candidates)
    local proposals = {}
    local dayIndex  = TimeService.getDayIndex()
    local hour      = TimeService.getHour()




    for npcId, npc in pairs(JSONScheduleModule.pendingNpcs) do
        if not isObjValid(npc) then
            JSONScheduleModule.pendingNpcs[npcId] = nil
        else
            local state = NPCState.get(npcId)
            if NPCState.canActivity(npcId) then
                JSONScheduleModule.pendingNpcs[npcId] = nil
                table.insert(candidates, npc)
            end

        end
    end




    if #candidates > 0 then
        DestinationResolver.primeDoorCacheFromNpcCell(candidates[1])
    end




    for _, npc in ipairs(candidates) do
        if not isObjValid(npc) then goto continue end

        local recordId = getRecordId(npc)
        if not recordId then goto continue end

        local player = world.players[1]
        local genStatus = GeneratedScheduleManager.ensureGeneratedForActor(npc, player)


        if genStatus == "queued" or genStatus == "pending" then goto continue end
        if not JSONScheduleManager.hasSchedule(recordId) then goto continue end



        if Blacklist.isActorBlacklisted(npc, "schedule", player) then goto continue end
        if not ProfileResolver.isSubsystemEnabled(buildProfileContext(npc, recordId, nil, "schedule")) then goto continue end
        if NPCState.isHostile(npc.id) then goto continue end


        local state = NPCState.get(npc.id)
        if state == "conversation" then
            if not NPCState.isInTransit(npc.id) and not NPCState.isScheduled(npc.id)
                and ScheduleLifecycleHelper.preemptNpcForSchedule(npc, "shouldEngage", { windDown = true }) then
                goto continue
            end
        elseif not NPCState.canActivity(npc.id) then
            goto continue
        end


        local cellName, cellType = JSONScheduleManager.getCurrentAssignment(recordId, dayIndex, hour)


        if not cellName or cellType == "exterior" then goto continue end


        if Blacklist.isCellBlacklisted(cellName, "schedule") then
            dbg("shouldEngage SKIP destination '%s' (schedule-blacklisted) npc=%s", cellName, recordId)
            goto continue
        end

        if not ProfileResolver.isSubsystemEnabled({
                actor = npc,
                actorRecordId = recordId,
                cellName = cellName,
                dayIndex = dayIndex,
                hour = hour,
                subsystem = "schedule",
            }) then
            dbg("shouldEngage SKIP destination '%s' (profile disabled schedule) npc=%s", cellName, recordId)
            goto continue
        end


        OccupancyTracker.reserve(cellName, npc.id)


        local dest = nil
        DestinationResolver.primeDoorCacheFromNpcCell(npc)
        dest = DestinationResolver.findDoorByDestCell(npc, cellName)
        if not dest then
            dest = { destCellName = cellName, label = "JSON Schedule" }
        else
            dest.label = "JSON Schedule"
        end


        JSONScheduleModule.knownNpcs[npc.id] = npc
        JSONScheduleModule.knownNpcRecordIds[npc.id] = recordId

        dbg("shouldEngage PROPOSAL npc=%s (%s) -> '%s' doorInsidePos=%s",
            tostring(npc.id), recordId, cellName, tostring(dest.doorInsidePos))
        table.insert(proposals, { npc = npc, dest = dest })

        ::continue::
    end

    if #proposals > 0 then
        dbg("shouldEngage END proposals=%d", #proposals)
    end
    return proposals
end








function JSONScheduleModule.onArrived(npc, dest, arrivalEvent)
    if not isObjValid(npc) then
        warn("onArrived ABORT invalid npc")
        return
    end

    local recordId = getRecordId(npc)
    dbg("onArrived npc=%s (%s) cell='%s'",
        tostring(npc.id), tostring(recordId), tostring(dest and dest.destCellName or "?"))

    NPCState.set(npc.id, "at_destination")
    require('scripts.ProceduralChatter.Chooser.Endings').ended(npc.id, "arrived")


    JSONScheduleModule.knownNpcs[npc.id] = npc
    JSONScheduleModule.knownNpcRecordIds[npc.id] = recordId


    JSONScheduleModule.activeAssignments[npc.id] = {
        recordId = recordId,
        cellName = dest and dest.destCellName or nil,
    }



    npc:sendEvent("PC_SuppressHello", { seconds = ARRIVAL_HELLO_SUPPRESS_SECONDS })
    PostArrivalCoordinator.evaluate(npc, "materialized", arrivalEvent)
    dbg("onArrived coordinator evaluated npc=%s", tostring(npc.id))
end











function JSONScheduleModule.onDepart(npc, assignment)
    local dest = assignment and assignment.dest
    local npcId = isObjValid(npc) and npc.id or "INVALID"

    if isObjValid(npc) then
        SequenceManager.cancelScheduleRuns(npc.id, "schedule_departure")
    end
    dbg("onDepart START npc=%s dest='%s'", tostring(npcId), tostring(dest and dest.destCellName or "nil"))


    if dest and dest.destCellName then
        if isObjValid(npc) then
            OccupancyTracker.release(dest.destCellName, npc.id)
            dbg("onDepart released occupancy '%s' npc=%s", dest.destCellName, tostring(npc.id))
        end
    end


    if isObjValid(npc) then
        JSONScheduleModule.activeAssignments[npc.id] = nil
    end


    if isObjValid(npc) then
        local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")

        local recordId = string.lower(npc.recordId)
        local _, _, assignDetails = JSONScheduleManager.getCurrentAssignment(recordId, TimeService.getDayIndex(),
            TimeService.getHour())
        local anchorId = assignDetails and assignDetails.exteriorAnchorId or nil
        local originCellD, originPosD, originRotD, anchorOrNative =
            ScheduleRelocationHelper.getExteriorNativeTarget(npc, recordId, anchorId)
        local extPos = JSONScheduleManager.getBaseExteriorPos(recordId)
        dbg("onDepart npc=%s originCell='%s' originPos=%s baseExtPos=%s anchor=%s",
            tostring(npc.id), tostring(originCellD), tostring(originPosD), tostring(extPos), tostring(anchorId))
        local policy = assignDetails or JSONScheduleManager.getLastEndedInteriorAssignment(recordId,
            TimeService.getDayIndex(), TimeService.getHour()) or {}
        if originPosD then
            local opts = ScheduleRelocationHelper.buildExteriorReturnOptions(anchorOrNative)
            opts.allowInstant, opts.graceDuration = policy.allowInstant ~= false, policy.graceDuration
            if Relocator.isPlayerObservingNpc(npc) then
                Relocator.queueReturnSmooth(npc, originCellD or "", originPosD, originRotD, opts)
            else
                Relocator.dispatchInstantExterior(npc, originCellD or "", originPosD, originRotD, opts, "JSONSchedule")
            end
        else

            if extPos then
                Relocator.dispatchInstantExterior(npc, "", extPos, nil,
                    { exterior = true, allowInstant = policy.allowInstant ~= false }, "JSONSchedule")
            else
                warn("onDepart no origin, disabling npc=%s", tostring(npc.id))
                ScheduleUtils.safeSetEnabled(npc, false)
                NPCState.clear(npc.id)
            end
        end
    else
        dbg("onDepart SKIP invalid npc handle")
    end
    dbg("onDepart END npc=%s", tostring(npcId))
end












function JSONScheduleModule.onAssignmentCleared(npcId, reason)
    if not npcId then return end
    SequenceManager.cancelScheduleRuns(npcId, "schedule_assignment_cleared")
    JSONScheduleModule.activeAssignments[npcId] = nil
    JSONScheduleModule.pendingNpcs[npcId] = nil
    dbg("onAssignmentCleared npc=%s reason=%s", tostring(npcId), tostring(reason or "unspecified"))
end




function JSONScheduleModule.teardownOwnedSchedules(generatedOnly)
    local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
    local BackgroundLane = require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane')
    local TrackDirector = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
    local TrackCursor = require('scripts.ProceduralChatter.Schedule.Track.TrackCursor')
    local Relocator = require('scripts.ProceduralChatter.Schedule.Relocator')
    local ScheduleManager = require('scripts.ProceduralChatter.Schedule.GeneratedScheduleManager')
    local Scheduler = getScheduler()
    local ids, seen = {}, {}
    local function include(id)
        id = id and tostring(id) or nil
        if id and not seen[id] then seen[id] = true; ids[#ids + 1] = id end
    end
    for id, row in pairs(Registry.rows()) do
        if row and (row.pendingArrival or row.lastPlacement or row.walkDestination or row.disabledBySchedule
                or (row.recordId and PCIntentStore.hasKey(id, 'scheduleWander'))) then include(id) end
    end
    for id in pairs(JSONScheduleModule.activeAssignments) do include(id) end
    for id in pairs(JSONScheduleModule.pendingNpcs) do include(id) end
    for id in pairs(TrackCursor.rows()) do include(id) end

    local cleared, onTheWay = 0, {}
    for _, id in ipairs(ids) do
        local row = Registry.get(id)
        local recordId = (row and row.recordId) or JSONScheduleModule.knownNpcRecordIds[id]


        local authored = recordId and JSONScheduleManager.hasSchedule(recordId) == true
        local generated = recordId and ScheduleManager.dumpNpc(recordId) ~= nil
        local intents = PCIntentStore.get(id)
        local hasMovement = intents.scheduleDeparture ~= nil or intents.pendingTransitionWalk ~= nil
            or intents.pendingArrivalWalk ~= nil or intents.pendingExteriorTravel ~= nil
        onTheWay[id] = hasMovement
        local scheduleWanderOwned = intents.scheduleWander ~= nil and (authored or generated)
        local cursor = TrackCursor.get(id)
        local hasOwnedWork = hasMovement or scheduleWanderOwned
            or (cursor ~= nil and cursor.stepState ~= 'complete' and cursor.stepState ~= 'fallback')
            or JSONScheduleModule.activeAssignments[id] ~= nil
            or JSONScheduleModule.pendingNpcs[id] ~= nil
            or (row and (row.pendingArrival or row.walkDestination or row.disabledBySchedule))
        if hasOwnedWork and (not generatedOnly or (generated and not authored)) then
            TrackDirector.disableNpcSchedule(id, generatedOnly and 'generated_schedules_disabled' or 'schedule_disabled')
            Scheduler.clearAssignment(id, generatedOnly and 'generated_schedules_disabled' or 'schedule_disabled')
            BackgroundLane.releaseNpc(id)
            BackgroundLane.releaseScheduleDisable(id)
            Relocator.releaseNpc(id)
            intents = PCIntentStore.get(id)
            PCIntentStore.clearScheduleMovementKeys(id)
            local npc = Registry.resolve(id)
            local conflictingIntentKeys = {
                'waitWrapUp', 'assignedSeat', 'assignedBed', 'wakeRequest',
                'convPartner', 'convReturn', 'sequenceAction', 'seatedSequence',
                'sequenceReturn', 'attend', 'floorSleep',
            }
            local hasOtherBehavior = false
            for _, key in ipairs(conflictingIntentKeys) do
                if intents[key] ~= nil then hasOtherBehavior = true; break end
            end
            local state = NPCState.get(id)
            local canResetLocal = not hasOtherBehavior and not BehaviorBlock.isBlocked(id)
            if scheduleWanderOwned then
                PCIntentStore.clearKey(id, 'scheduleWander')
                if canResetLocal and (state == 'at_destination' or state == 'at_home') then
                    NPCState.clear(id)
                end
            end
            if npc and npc:isValid() and canResetLocal then
                if hasMovement then
                    npc:sendEvent('PC_ClearMovementState', {
                        resetHTN = true,
                        reason = generatedOnly and 'generated_schedules_disabled' or 'schedule_disabled',
                    })
                end
                if scheduleWanderOwned then


                    npc:sendEvent('PC_StartWander', {})
                end
            end
            if not hasOtherBehavior and not BehaviorBlock.isBlocked(id)
                and (state == 'arriving' or state == 'departing' or state == 'transitioning'
                    or state == 'returning' or state == 'traveling_to_destination' or state == 'traveling_home') then
                NPCState.clear(id)
            end
            JSONScheduleModule.activeAssignments[id] = nil
            JSONScheduleModule.pendingNpcs[id] = nil
            cleared = cleared + 1
        end
    end
    if not generatedOnly then
        JSONScheduleModule.lastReconcileQuarter = -1
        BackgroundLane.resetRuntimeState()
        require('scripts.ProceduralChatter.Schedule.ReturnHome').onSchedulesOff(ids, onTheWay)
    end
    return cleared
end





local quarterPass = nil

local quarterStart = nil

function JSONScheduleModule.resetRuntimeState()

    for _, rows in ipairs({ JSONScheduleModule.activeAssignments, JSONScheduleModule.pendingNpcs,
        JSONScheduleModule.knownNpcs, JSONScheduleModule.knownNpcRecordIds }) do
        for id in pairs(rows) do rows[id] = nil end
    end
    JSONScheduleModule.lastReconcileQuarter = -1
    quarterPass, quarterStart = nil, nil
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register(
    'JSONScheduleModule.resetRuntimeState', JSONScheduleModule.resetRuntimeState)

function JSONScheduleModule.reconcileCell(playerCell, dayIndex, hour, forceInstant, waitContext)
    quarterPass = nil
    if quarterStart then quarterStart.reconciled = true end



    JSONScheduleModule.lastReconcileQuarter = math.floor(core.getGameTime() / 900)
    local FrameTiming = require('scripts.ProceduralChatter.Shared.FrameTiming')
    local t = FrameTiming.mark()
    local activeByCell = Utils.activeNpcsByCell()
    FrameTiming.part("reconcile.active", t)
    ScheduleCellReconciler.reconcileCell(JSONScheduleModule, playerCell, dayIndex, hour, forceInstant, waitContext,
        activeByCell)
    t = FrameTiming.mark()



    if playerCell then
        local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
        local playerKey = Utils.cellIdentity(playerCell)
        for _, actor in ipairs(playerKey and activeByCell[string.lower(playerKey)] or {}) do
            if not NPCState.isInTransit(actor.id) then
                Track.startSegment(actor)
            end
        end
    end
    FrameTiming.part("reconcile.track", t)
end





function JSONScheduleModule.reconcileNpcs(playerCell, dayIndex, hour, actors, recordIds, activeIndex)
    actors = actors or {}
    if not playerCell or (#actors == 0 and not (recordIds and recordIds[1])) then return end
    local only = { ids = {}, records = {}, actors = actors, activeIndex = activeIndex }
    for _, actor in ipairs(actors) do
        only.ids[actor.id] = true
        only.records[string.lower(tostring(actor.recordId or ""))] = true
    end
    for _, rid in ipairs(recordIds or {}) do only.records[rid] = true end
    ScheduleCellReconciler.reconcileCell(JSONScheduleModule, playerCell, dayIndex, hour, false, nil, nil, only)
    local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
    for _, actor in ipairs(actors) do
        if actor:isValid() and Utils.sameCellIdentity(actor.cell, playerCell)
            and not NPCState.isInTransit(actor.id) then
            Track.startSegment(actor)
        end
    end
end

function JSONScheduleModule.clearNpcMovementForSchedule(npc, reason)
    ScheduleLifecycleHelper.clearNpcMovementForSchedule(npc, reason)
end

function JSONScheduleModule.preemptNpcForSchedule(npc, reason)
    ScheduleLifecycleHelper.preemptNpcForSchedule(npc, reason)
end

function JSONScheduleModule.deferRelocationForConversation(npc, npcId, plan)
    ScheduleConversationRelocate.deferRelocationForConversation(JSONScheduleModule, npc, npcId, plan)
end

function JSONScheduleModule.tickPendingRelocations(dt)
    ScheduleConversationRelocate.tickPendingRelocations(JSONScheduleModule, dt)
end

function JSONScheduleModule.onScheduleInterruptComplete(ev)
    ScheduleConversationRelocate.onScheduleInterruptComplete(JSONScheduleModule, ev)
end










local QUARTER_CHUNK = 4

local PREPARED_A_FRAME = 16




local function beginQuarterPass(playerCell, dayIndex, hour)
    local snapshot = JSONScheduleManager.buildReconcileSnapshot(dayIndex, hour)
    local priority = ScheduleCellReconciler.occupancyPriority
    local activeByCell = Utils.activeNpcsByCell()
    local cells = { playerCell }
    if playerCell.isExterior then
        local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
        for _, grid in ipairs(Support.gridsAround(playerCell, activeByCell)) do
            cells[#cells + 1] = world.getExteriorCell(grid.x, grid.y, playerCell)
        end
    end
    local actors, seen, rank = {}, {}, {}
    for _, cell in ipairs(cells) do
        for _, actor in ipairs(cell and Utils.collectCellNpcs(cell, { activeByCell = activeByCell }) or {}) do
            if not seen[actor.id] then
                seen[actor.id] = true
                actors[#actors + 1] = actor
                rank[actor.id] = priority(snapshot, actor, string.lower(tostring(actor.recordId or "")))
            end
        end
    end
    table.sort(actors, function(a, b)
        local pa, pb = rank[a.id] or 2, rank[b.id] or 2
        if pa ~= pb then return pa < pb end
        return tostring(a.recordId or "") < tostring(b.recordId or "")
    end)
    local lo = string.lower(Utils.cellIdentity(playerCell) or "")

    local records, seenRecord = {}, {}
    for _, actor in ipairs(actors) do seenRecord[string.lower(tostring(actor.recordId or ""))] = true end
    local function addRecords(list)
        for _, rid in ipairs(list or {}) do
            if not seenRecord[rid] then
                seenRecord[rid] = true
                records[#records + 1] = rid
            end
        end
    end
    if playerCell.isExterior then
        addRecords(snapshot.recordIdsByExteriorTargetCell[lo])
        addRecords(snapshot.recordIdsByBaseExteriorCell[lo])
    else
        addRecords(snapshot.recordIdsByInteriorCell[lo])
        local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
        local known, homes, homeRecords = JSONScheduleModule.knownNpcRecordIds, {}, {}
        Support.addGapHomeIds(homes, known, JSONScheduleModule.knownNpcs, snapshot, Utils.cellIdentity(playerCell))
        for id in pairs(homes) do homeRecords[#homeRecords + 1] = known[id] end
        addRecords(homeRecords)
    end
    local recordRank = {}
    for _, rid in ipairs(records) do recordRank[rid] = priority(snapshot, nil, rid) end
    table.sort(records, function(a, b)
        local pa, pb = recordRank[a], recordRank[b]
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    quarterPass = { cell = playerCell, cellKey = lo, dayIndex = dayIndex, hour = hour,
        actors = actors, records = records, ai = 1, ri = 1 }
end


local function advanceQuarterPass()
    local p = quarterPass
    if not p then return end
    local playerCell = world.players[1].cell
    if not playerCell or string.lower(Utils.cellIdentity(playerCell) or "") ~= p.cellKey then
        quarterPass = nil
        return
    end
    local budget = tonumber(Config.RECONCILE_FRAME_BUDGET_MS)
    local deadline = budget and budget > 0 and core.getRealTime() + budget / 1000 or nil
    local activeIndex = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support').activeNpcIndex()
    repeat
        local actors, records = {}, {}
        while p.ai <= #p.actors and #actors < QUARTER_CHUNK do
            actors[#actors + 1] = p.actors[p.ai]
            p.ai = p.ai + 1
        end
        if #actors == 0 then
            while p.ri <= #p.records and #records < QUARTER_CHUNK do
                records[#records + 1] = p.records[p.ri]
                p.ri = p.ri + 1
            end
        end
        if #actors == 0 and #records == 0 then
            quarterPass = nil
            return
        end
        JSONScheduleModule.reconcileNpcs(p.cell, p.dayIndex, p.hour, actors, records, activeIndex)
    until deadline and core.getRealTime() >= deadline
end

function JSONScheduleModule.onUpdate(dt, gameHour)
    local hourInt = math.floor(core.getGameTime() / 900)
    if hourInt ~= JSONScheduleModule.lastReconcileQuarter then
        JSONScheduleModule.lastReconcileQuarter = hourInt
        require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onQuarter()
        quarterStart = { quarter = hourInt }
        return
    end
    if quarterStart then
        local start = quarterStart
        quarterStart = nil



        local dayIndex = TimeService.getDayIndex()
        local playerCell = world.players[1].cell
        if playerCell then
            dbg("QUARTER CROSSED -> %d; reconciling player cell", start.quarter)

            if not start.reconciled then beginQuarterPass(playerCell, dayIndex, gameHour) end
            require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').crossover('quarter')
        else
            quarterPass = nil
            dbg("QUARTER CROSSED -> %d; SKIP no player cell", start.quarter)
        end
        return
    end
    if quarterPass then advanceQuarterPass() else JSONScheduleManager.prepareTurn(PREPARED_A_FRAME) end
end





local Scheduler = require('scripts.ProceduralChatter.Schedule.Scheduler')
Scheduler.registerModule(JSONScheduleModule)



return JSONScheduleModule
