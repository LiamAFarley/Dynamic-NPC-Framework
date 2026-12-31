
require("scripts.ProceduralChatter.Shared.FastIteration").install()




local ScheduleConfig           = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
require("scripts.ProceduralChatter.Shared.DebugSwitch").read()
require("scripts.ProceduralChatter.Shared.WorkCounters").on = ScheduleConfig.DEBUG_MODE == true
local Timing = require("scripts.ProceduralChatter.Shared.FrameTiming").new("global",
    ScheduleConfig.DEBUG_MODE == true or ScheduleConfig.FRAME_TIMING == true)
require("scripts.ProceduralChatter.Shared.FrameTiming").setCurrent(Timing)
local ArrivalDiagnostics      = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local originalPrint            = print
_G.PC_ORIGINAL_PRINT           = originalPrint
_G.print                       = function(...)
    if ScheduleConfig.DEBUG_MODE and not ArrivalDiagnostics.isQuietCaptureActive() then
        originalPrint(...)
    end
end

local core                     = require("openmw.core")
local world                    = require("openmw.world")
local SaveState                = require("scripts.ProceduralChatter.Persistence.SaveState")




SaveState.configureGlobal()

local SittingGlobal            = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SleepManager             = require("scripts.ProceduralChatter.Managers.SleepManager")
local TimeService              = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState                 = require("scripts.ProceduralChatter.State.NPCState")
local Blacklist                = require("scripts.ProceduralChatter.Managers.Blacklist")
local types                    = require("openmw.types")
local Scheduler                = require("scripts.ProceduralChatter.Schedule.Scheduler")
local Relocator                = require("scripts.ProceduralChatter.Schedule.Relocator")
local RelocatorState           = require("scripts.ProceduralChatter.Schedule.RelocatorState")
local GeneratedScheduleManager = require("scripts.ProceduralChatter.Schedule.GeneratedScheduleManager")
local ActivityManager          = require("scripts.ProceduralChatter.Managers.ActivityManager")
local SequenceManager          = require("scripts.ProceduralChatter.Managers.SequenceManager")
local AudienceFocus            = require("scripts.ProceduralChatter.Managers.AudienceFocus")
local Utils                    = require("scripts.ProceduralChatter.Shared.Utils")
local ScheduleUtils            = require("scripts.ProceduralChatter.Shared.ScheduleUtils")
local PCIntentStore            = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local StaleStateCleanup        = require("scripts.ProceduralChatter.Managers.StaleStateCleanup")
local CompatibilityTakeover = require("scripts.ProceduralChatter.Managers.CompatibilityTakeover")
local ProfileDataLoader        = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local FurnitureRegistry        = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SessionDataPublisher     = require("scripts.ProceduralChatter.Data.SessionDataPublisher")
local IdleBakeCoordinator      = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
local FurnitureBakeQueue       = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")






SessionDataPublisher.publishAll()

ProfileDataLoader.ensureLoaded()

require("scripts.ProceduralChatter.Profiles.ProfileResolver")
    .setGeneratedNpcProfileSource(GeneratedScheduleManager.getGeneratedProfile)


local JSONScheduleModule     = require("scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule")





local lastReconcileHourByCell = {}
local MAX_RECONCILE_CACHE = 50
local reconcileCacheSize = 0

local function getCellKey(cell)
    if not cell then return nil end


    return ScheduleUtils.cellIdentity(cell)
end

local function reconcileCellIfNeeded(cell, dayIndex, hour, hourInt, force, forceInstant, waitContext)
    local cellKey = getCellKey(cell)
    if not cellKey then return end
    if not force and lastReconcileHourByCell[cellKey] == hourInt then
        local cname = cell.name or "?"
        Utils.log("[global] reconcile SKIP cell='%s' (already reconciled hour=%d)", cname, hourInt)
        return
    end

    if lastReconcileHourByCell[cellKey] == nil then
        reconcileCacheSize = reconcileCacheSize + 1
    end
    lastReconcileHourByCell[cellKey] = hourInt
    if reconcileCacheSize > MAX_RECONCILE_CACHE then


        local wipeCount = 0
        for key in pairs(lastReconcileHourByCell) do
            lastReconcileHourByCell[key] = nil
            reconcileCacheSize = math.max(0, reconcileCacheSize - 1)
            wipeCount = wipeCount + 1
            if wipeCount >= math.floor(MAX_RECONCILE_CACHE / 2) then break end
        end
    end
    local cname = cell.name or "?"
    Utils.log("[global] reconcile cell='%s' hour=%.1f day=%d", cname, hour, dayIndex)
    JSONScheduleModule.reconcileCell(cell, dayIndex, hour, forceInstant, waitContext)
end

local _staleCleanupTimer = 0

local scheduledToRoute = {}
local STALE_CLEANUP_INTERVAL = 30.0
local menus = { waitMenuActive = false, dialogueMenuActive = false }
local JourneyDirector = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector')
local JourneyStore = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local RoamingParties = require('scripts.ProceduralChatter.Schedule.Journeys.RoamingParties')
local MadePeople = require('scripts.ProceduralChatter.Schedule.Journeys.MadePeople')




local lastFurnitureCellKey = nil

local enteredKey, enteredName
local storage = require('openmw.storage')
local loadHint = storage.globalSection('PC_InteriorLoadHint')
local lastSitEnabled

local GlobalSettings = require("scripts.ProceduralChatter.Core.Global.Settings")

local function collectCurrentCellNpcs(cell)
    return Utils.collectCellNpcs(cell, { useActiveActors = false })
end

local function teardownDisabledFeatures(cell, flags)
    if not cell then return end
    local npcs = collectCurrentCellNpcs(cell)

    if flags.sitting then
        SittingGlobal.teardownDisabled(cell, "sitting_disabled")
    end

    if flags.activities then
        for _, npc in ipairs(npcs) do
            if npc and npc.id then
                SequenceManager.cancelForNpc(npc.id, "activities_disabled")
                ActivityManager.clearForNpc(npc, "disabled")
                npc:sendEvent("PC_ActivitiesDisabled", {
                    resetHTN = true,
                    reason = "activities_disabled",
                })
            end
        end
    end

    if flags.sleep then


        SleepManager.wakeAll(false)
    end

end

local FurnitureBakeEnumerator = require("scripts.ProceduralChatter.Spatial.FurnitureBakeEnumerator")

local FramePlayer = require("scripts.ProceduralChatter.Shared.FramePlayer")
local BeastClips = require("scripts.ProceduralChatter.Managers.BeastClips")
local GlobalEvents = require("scripts.ProceduralChatter.Core.Global.Events")
local PutBack = require("scripts.ProceduralChatter.Managers.PutBack")
local wipeEverything


local function onUpdate(dt)
    Timing:begin()
    local t = Timing:start()
    FramePlayer.begin()
    if PutBack.update(GlobalSettings.isPutBackWanted(), wipeEverything) then return end

    local cell = FramePlayer.cell()
    local room, visit = require('scripts.ProceduralChatter.Spatial.RoomView').preparePlayerCell(cell, "entered")

    require('scripts.ProceduralChatter.Shared.TeleportRollover').tick()
    local waitCleanup = require('scripts.ProceduralChatter.Managers.WaitCleanup')
    waitCleanup.tick()
    local waitHolding = menus.waitMenuActive or require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding()
    CompatibilityTakeover.update()

    local frameNow = core.getSimulationTime()
    local sit, sleep, act, move = GlobalSettings.applyGameplay()
    local current = cell and getCellKey(cell)
    JourneyDirector.spreadActivated()
    require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').takeUpLanded()


    if current and current ~= enteredKey and not waitHolding and not menus.dialogueMenuActive
        and sit ~= nil and sleep ~= nil and act ~= nil and move ~= nil then
        local prevName = enteredName or ""
        enteredKey, enteredName = current, cell.name or ""
        local start = Timing:start()
        GlobalEvents.enterCell(cell, prevName)

        if lastFurnitureCellKey == current then SittingGlobal.requestUpkeep() end
        Timing:detail("update.entry", start)
    end
    require("scripts.ProceduralChatter.Schedule.ColdNpcResolver").startupTick()
    t = Timing:stop("update.early", t)
    require("scripts.ProceduralChatter.Managers.LeanGlobal").update(frameNow)
    t = Timing:stop("update.lean", t)



    IdleBakeCoordinator.onUpdate(dt)
    require("scripts.ProceduralChatter.Spatial.InteriorPreload").onUpdate(waitHolding, menus.dialogueMenuActive)
    if not waitHolding then require("scripts.ProceduralChatter.Schedule.Background.BackgroundLane").onPreloadProgress() end
    t = Timing:stop("update.bakeAndPreload", t)

    if not waitHolding then SequenceManager.updatePendingCycles(frameNow) end
    require('scripts.ProceduralChatter.Schedule.DoorKeys').onUpdate(frameNow)

    SequenceManager.onUpdate(frameNow)
    t = Timing:stop("update.sequences", t)

    local disabled = GlobalSettings.consumeDisabledFeatures(sit, sleep, act, move)
    if disabled.sitting or disabled.sleep or disabled.activities then
        local playerForTeardown = world.players[1]
        teardownDisabledFeatures(playerForTeardown and playerForTeardown.cell, disabled)
    end
    if disabled.schedule then
        JSONScheduleModule.teardownOwnedSchedules(false)
        Relocator.clearAll()
    elseif disabled.generatedSchedules then
        JSONScheduleModule.teardownOwnedSchedules(true)
    end
    GlobalSettings.applyPresentation()




    local player = FramePlayer.get()
    local cellKey = current
    if cellKey and (lastFurnitureCellKey ~= cellKey or lastSitEnabled ~= sit) then
        lastSitEnabled = sit
        loadHint:set("previous", cellKey)
        loadHint:set("sitting", sit == true)
    end
    if cellKey and cellKey ~= lastFurnitureCellKey then
        local previousCellKey = lastFurnitureCellKey
        lastFurnitureCellKey = cellKey
        FurnitureRegistry.reset()



        if previousCellKey then FurnitureBakeQueue.cancelForCell(previousCellKey) end
        FurnitureBakeEnumerator.enqueueForCell(FramePlayer.cell())
        BeastClips.follow(player, cell)
        require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').poke()
    end



    t = Timing:stop("update.settingsAndCell", t)
    SittingGlobal.onUpdate(dt, waitHolding, menus.dialogueMenuActive)
    t = Timing:stop("update.sitting", t)
    if not waitHolding then SleepManager.onUpdate(dt) end
    t = Timing:stop("update.sleep", t)
    if player then
        local stage, began = t, core.getRealTime()
        local hour = TimeService.getHour()



        if ScheduleConfig.SCHEDULE_ENABLED and not waitHolding then
            JSONScheduleModule.onUpdate(dt, hour)
            stage = Timing:detail("schedule.quarter", stage)
            JSONScheduleModule.tickPendingRelocations(dt)
        end

        if not waitHolding then JourneyDirector.drain(menus) end
        stage = Timing:detail("schedule.journeys", stage)
        Relocator.onUpdate(dt)
        require('scripts.ProceduralChatter.Managers.TimeStepper').onUpdate()
        stage = Timing:detail("schedule.relocationAndTime", stage)
        require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').drain(waitHolding,
            (core.getRealTime() - began) * 1000)
        stage = Timing:detail("schedule.background", stage)
        local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
        if waitHolding then

            Track.poke()
        elseif not menus.dialogueMenuActive then
            Track.onUpdate()
        end
        stage = Timing:detail("schedule.track", stage)




        local BedQuestion = require('scripts.ProceduralChatter.Sleep.BedQuestion')
        FurnitureBakeQueue.tick(dt, BedQuestion.rider)

        if not waitHolding then BedQuestion.flush(Track.passing()) end
        stage = Timing:detail("schedule.bake", stage)






        if GeneratedScheduleManager.isGenerationEnabled() and not waitHolding then
            local generatedThisFrame, generatedActors = GeneratedScheduleManager.processQueue(player,
                ScheduleConfig.GENERATED_SCHEDULE_MAX_PER_FRAME or 2)
            for _, actor in ipairs(generatedActors or {}) do scheduledToRoute[#scheduledToRoute + 1] = actor end
            if #scheduledToRoute > 0 and player.cell and (generatedThisFrame == 0 or #scheduledToRoute >= 16) then
                local actors, ids = {}, {}
                for _, actor in ipairs(scheduledToRoute) do
                    if actor:isValid() then
                        actors[#actors + 1] = actor
                        ids[actor.id] = true
                    end
                end
                scheduledToRoute = {}
                JSONScheduleModule.reconcileNpcs(player.cell, TimeService.getDayIndex(), TimeService.getHour(), actors)
                require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').crossover('generation', ids)
            end
        end

        Timing:detail("schedule.generated", stage)

        _staleCleanupTimer = _staleCleanupTimer + dt
        if _staleCleanupTimer >= STALE_CLEANUP_INTERVAL and not waitHolding then
            _staleCleanupTimer = 0
            if player.cell then
                StaleStateCleanup.cleanupStaleStates(player.cell, menus.dialogueMenuActive)
            end
        end
    end

    t = Timing:stop("update.schedule", t)

    if room and visit ~= "visit" and not cell.isExterior and not waitHolding then
        require('scripts.ProceduralChatter.Chooser.Chooser').warmInterior(cell)
        t = Timing:stop("update.prime", t)
    end
    ActivityManager.update(dt, menus)
    Timing:stop("update.activity", t)
end





local function onActorActive(actor)
    require('scripts.ProceduralChatter.Shared.ActorIndex').onActive(actor)
    if PutBack.isRunning() then return PutBack.onActorActive(actor) end
    if types.Creature.objectIsInstance(actor) or JourneyStore.isSpawned(actor.id) then
        return JourneyDirector.noteActive(actor)
    end
    SequenceManager.onActorPresence(actor.id)
    if types.NPC.objectIsInstance(actor) then
        require('scripts.ProceduralChatter.Chooser.Chooser').noteActive(actor.id)
        JourneyDirector.noteActive(actor)
        CompatibilityTakeover.reconcileActorActive(actor)
        if Blacklist.isHostileByDefault(actor) then
            Relocator.releaseNpc(actor.id)
            require('scripts.ProceduralChatter.Schedule.Scheduler').clearAssignment(actor.id, "hostile_by_default")
            return
        end
        local actorId = actor.id
        local recordId = actor.recordId
        local arrivalTransientOwner = RelocatorState.activeTransitions[actorId]
            or RelocatorState.activeDepartures[actorId]
            or RelocatorState.activeExteriorTravels[actorId]
            or RelocatorState.graceTable[actorId]
            or RelocatorState.pendingInstantArrivals[actorId]
            or RelocatorState.pendingExteriorReturns[actorId]
            or RelocatorState.arrivingNpcs[actorId]
        if not arrivalTransientOwner then
            local Scheduler = ScheduleUtils.getScheduler()
            local assignment = Scheduler.getAssignment(actorId)
            if assignment and assignment.directTeleport then
                arrivalTransientOwner = assignment
            end
        end
        local hasArrivalEvidence = arrivalTransientOwner ~= nil
            or PCIntentStore.getKey(actorId, "pendingArrivalWalk") ~= nil




        local arrivalId = nil
        local activeStart = nil
        if hasArrivalEvidence then
            arrivalId = ArrivalDiagnostics.ensureTrace(arrivalTransientOwner, actorId, recordId,
                arrivalTransientOwner and (arrivalTransientOwner._pcOperationId
                    or arrivalTransientOwner.operationId) or nil,
                arrivalTransientOwner and arrivalTransientOwner.dest
                    and arrivalTransientOwner.dest.destCellName or nil,
                arrivalTransientOwner and arrivalTransientOwner._pcAdmissionMode or nil,
                arrivalTransientOwner == nil)
            activeStart = ArrivalDiagnostics.start()
        end
        StaleStateCleanup.cleanupStaleConversationIntents(
            actor, actor.id, NPCState.get(actor.id), core.getSimulationTime(), menus.dialogueMenuActive)
        NPCState.saveNativeOrigin(actor)
        require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').learn(actor)
        require('scripts.ProceduralChatter.Schedule.QuestLives').onActorActive(actor)
        if GeneratedScheduleManager.isGenerationEnabled() and not menus.waitMenuActive
            and not require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding() then
            GeneratedScheduleManager.requestGeneration(actor)
        end
        Relocator.onActorActive(actor)
        local BackgroundLane = require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane')
        BackgroundLane.onActorActive(actor)


        local arrivalOwned = RelocatorState.activeTransitions[actorId]
            or RelocatorState.activeDepartures[actorId]
            or RelocatorState.activeExteriorTravels[actorId]
            or RelocatorState.graceTable[actorId]
            or RelocatorState.pendingInstantArrivals[actorId]
            or RelocatorState.pendingExteriorReturns[actorId]
            or RelocatorState.arrivingNpcs[actorId]
            or PCIntentStore.getKey(actorId, "pendingArrivalWalk")
            or BackgroundLane.hasPendingArrival(actorId)
        if not arrivalOwned then
            require('scripts.ProceduralChatter.Chooser.Endings').ended(actorId, "activated")
        end
        if hasArrivalEvidence then
            ArrivalDiagnostics.emit(activeStart, "actor_active", "success", actorId,
                recordId, arrivalTransientOwner
                    and (arrivalTransientOwner._pcOperationId or arrivalTransientOwner.operationId) or nil,
                arrivalId, arrivalTransientOwner and arrivalTransientOwner.dest
                    and arrivalTransientOwner.dest.destCellName or nil,
                arrivalTransientOwner and arrivalTransientOwner._pcAdmissionMode or nil)
            ArrivalDiagnostics.finalizeDeferred(actorId)
        end
    end
end

local GlobalRuntimeReset = require("scripts.ProceduralChatter.Persistence.GlobalRuntimeReset")

local function resetRuntimeStateAfterSaveLoad(savedHolder)



    GlobalRuntimeReset.reset()

    lastReconcileHourByCell = {}
    scheduledToRoute = {}
    reconcileCacheSize = 0
    lastFurnitureCellKey = nil
    enteredKey, enteredName = nil, nil
    lastSitEnabled = nil
    loadHint:setLifeTime(storage.LIFE_TIME.Temporary)
    loadHint:reset()
    FurnitureBakeEnumerator.resetRuntimeState()
    GlobalSettings.resetRuntimeState()
    FramePlayer.resetRuntimeState()
    BeastClips.restore(savedHolder)



    _staleCleanupTimer = 0
    menus.waitMenuActive = false
    menus.dialogueMenuActive = false








end

wipeEverything = function()
    SaveState.clearGlobalSaveRuntime()
    resetRuntimeStateAfterSaveLoad()
end

local function onSave()

    require('scripts.ProceduralChatter.Chooser.Returns').writeAll()
    GeneratedScheduleManager.writeRoot()
    local data = SaveState.snapshotGlobal()
    data.beastClips = BeastClips.saved()
    data.roaming = RoamingParties.saved()
    data.made = MadePeople.saved()
    return data
end

local ScheduleQueryServer = require('scripts.ProceduralChatter.Schedule.QueryServer')

local function onLoad(data)
    ScheduleQueryServer.invalidateRoster()
    SaveState.restoreGlobal(data)
    SaveState.clearGlobalTemporaryRuntime()
    resetRuntimeStateAfterSaveLoad(data and data.beastClips)
    RoamingParties.purge(data and data.roaming)
    MadePeople.restore(data and data.made)
    SequenceManager.prepareTableEdges()




    require('scripts.ProceduralChatter.Sequences.SequenceRunStore').rebuildAfterLoad()

    require('scripts.ProceduralChatter.Managers.LeanGlobal').rebuild()
    local player = world.players[1]

    if player then require('scripts.ProceduralChatter.Spatial.RoomView').preparePlayerCell(player.cell, "loaded", true) end
    SequenceManager.recoverRuns()
    AudienceFocus.recover()

    if player then require('scripts.ProceduralChatter.Chooser.Chooser').warmInterior(player.cell) end
    core.sendGlobalEvent("PC_SaveStateLoaded", {})

    if player then
        player:sendEvent("PC_SaveStateLoaded", {})
    end
end

local function onNewGame()
    ScheduleQueryServer.invalidateRoster()


    SaveState.clearGlobalSaveRuntime()
    resetRuntimeStateAfterSaveLoad()
    SequenceManager.prepareTableEdges()
    local player = world.players[1]
    if player then require('scripts.ProceduralChatter.Spatial.RoomView').preparePlayerCell(player.cell, "new_game", true) end
    if player then require('scripts.ProceduralChatter.Chooser.Chooser').warmInterior(player.cell) end
    core.sendGlobalEvent("PC_SaveStateNewGame", {})

    if player then
        player:sendEvent("PC_SaveStateNewGame", {})
    end
end

require("scripts.ProceduralChatter.Sleep.WakeController").installSleeperActivationGuard()

require('openmw.interfaces').Activation.addHandlerForType(types.Door, function(door, actor)
    if types.Player.objectIsInstance(actor) and types.Door.isTeleport(door) then
        loadHint:set("door", core.getRealTime())
    end
end)

local GlobalInterface = require("scripts.ProceduralChatter.Core.Global.Interface")

local globalEventHandlers = GlobalEvents.create({
    menus = menus,
    reconcileCellIfNeeded = reconcileCellIfNeeded,
})

require("scripts.ProceduralChatter.Managers.TimeStepper").bindWaitEnd(globalEventHandlers.PC_WaitTimeElapsed)

return {
    engineHandlers = {
        onUpdate = onUpdate,
        onActorActive = onActorActive,
        onSave = onSave,
        onLoad = onLoad,
        onNewGame = onNewGame,
    },
    interfaceName = "ProceduralChatter",
    interface = GlobalInterface.create(),
    eventHandlers = Timing:wrap(globalEventHandlers),
}
