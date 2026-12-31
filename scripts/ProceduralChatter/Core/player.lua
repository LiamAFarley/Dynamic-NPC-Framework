
require("scripts.ProceduralChatter.Shared.FastIteration").install()




local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
require("scripts.ProceduralChatter.Shared.DebugSwitch").read()
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local originalPrint = print
_G.PC_ORIGINAL_PRINT = originalPrint
_G.print = function(...)
    if ScheduleConfig.DEBUG_MODE and not ArrivalDiagnostics.isQuietCaptureActive() then
        originalPrint(...)
    end
end

local core = require("openmw.core")
print("[ProceduralChatter] DEBUG: player.lua LOADED")
local nearby = require("openmw.nearby")
local self = require("openmw.self")
local types = require("openmw.types")
local util = require("openmw.util")
local storage = require("openmw.storage")
local async = require("openmw.async")
local SaveState = require("scripts.ProceduralChatter.Persistence.SaveState")
SaveState.configurePlayer()
local ConversationManager = require("scripts.ProceduralChatter.Managers.ConversationManager")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local VoiceManager = require("scripts.ProceduralChatter.Managers.VoiceManager")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local ConversationHistory = require("scripts.ProceduralChatter.Shared.ConversationHistory")
local PlayerConversationScanner = require("scripts.ProceduralChatter.Local.PlayerConversationScanner")
local PlayerUIModeManager = require("scripts.ProceduralChatter.Managers.PlayerUIModeManager")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local IdleBakeWorker = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeWorker")
local FurnitureBakeWorker = require("scripts.ProceduralChatter.Spatial.FurnitureBakeWorker")
local ScreenFade = require("scripts.ProceduralChatter.Core.ui.screen_fade")
local SettingsSync = require("scripts.ProceduralChatter.Core.Player.SettingsSync")


require("scripts.ProceduralChatter.Core.settings")




local settingsGeneral             = storage.playerSection("01_Settings_Chatter_General")


local SCAN_INTERVAL               = 2.0
local SCAN_BACKOFF_INTERMEDIATE   = 5.0
local SCAN_BACKOFF_MAX            = 10.0
local SCAN_WORK_PER_UPDATE        = 24

local lastScanTime                = 0
local globalCooldown              = 0
local scanInterval                = SCAN_INTERVAL
local scanState                   = nil

local lastTalkAt                  = 0
local wasActive                   = false
local pendingSaveLoad             = false
local pendingSaveData             = nil
local pendingNewGame              = false
local resetPlayerSaveState





local SCAN_QUIET_SECONDS           = 5.0
local scanQuietUntil               = 0






local quietProbeArmNow             = nil
local quietProbeDeadline           = nil
local quietProbeReleased           = nil


local lastEnabled                 = nil
local chatterDisabledCleanupDone  = false

local function resetConversationScanCadence(immediate)
    scanState = nil
    scanInterval = SCAN_INTERVAL
    if immediate then
        lastScanTime = core.getSimulationTime() - SCAN_INTERVAL
    else
        lastScanTime = core.getSimulationTime()
    end
end

local function finishConversationScan(scanResult)
    scanState = nil
    local now = core.getSimulationTime()
    if scanResult and scanResult.started then
        wasActive = true
        scanInterval = SCAN_INTERVAL
    elseif scanResult and scanResult.exhausted then
        if scanInterval <= SCAN_INTERVAL then
            scanInterval = SCAN_BACKOFF_INTERMEDIATE
        else
            scanInterval = math.min(SCAN_BACKOFF_MAX, scanInterval * 2)
        end
        if not scanResult.disabled and now - lastTalkAt >= UrgeConfig.TALK_DUE_SECONDS then
            core.sendGlobalEvent("PC_CompanyWanted", {
                reach = ScheduleConfig.CONVERSATION_RANGE,
            })
        end
    else
        scanInterval = SCAN_INTERVAL
    end
    lastScanTime = now

    if scanResult and scanResult.started and scanResult.npc1 and scanResult.npc2 then
        ConversationHistory.add(scanResult.npc1.id, scanResult.npc2.id)
    end
end




local function scanConversationsOnce(actors)
    scanState = nil
    if ConversationManager.hasActive() or PlayerUIModeManager.isWaitActive()
        or PlayerUIModeManager.isDialogueActive() then
        return { started = false }
    end
    local result = PlayerConversationScanner.scan({
        player = self,
        settingsGeneral = settingsGeneral,
        conversationHistory = ConversationHistory,
        globalCooldown = globalCooldown,
        actors = actors,
    })
    finishConversationScan(result)
    return result
end


local lastCell                    = nil

local loadHint                    = storage.globalSection('PC_InteriorLoadHint')
local lastDoor                    = loadHint:get("door")

local systemStartupTimer          = 0

local function resolveActorById(actorId)
    if not actorId then return nil end
    for _, actor in ipairs(nearby.actors) do
        if actor.id == actorId then return actor end
    end
    return nil
end


local Timing = require("scripts.ProceduralChatter.Shared.FrameTiming").new("player",
    ScheduleConfig.DEBUG_MODE == true or ScheduleConfig.FRAME_TIMING == true, 1.0)
require("scripts.ProceduralChatter.Shared.FrameTiming").setCurrent(Timing)

local function playerUpdate(dt)
    local t = Timing:start()






    if pendingNewGame then
        pendingNewGame = false
        pendingSaveLoad = false
        pendingSaveData = nil


        resetPlayerSaveState()
    elseif pendingSaveLoad then
        pendingSaveLoad = false
        local data = pendingSaveData
        pendingSaveData = nil
        SaveState.restorePlayerSections(SaveState.PLAYER_LINE_SECTIONS, data)
        resetPlayerSaveState()
    end


    local frameNow = core.getSimulationTime()
    SettingsSync.update()





    t = Timing:detail("player.settings", t)
    IdleBakeWorker.update()
    t = Timing:detail("player.idle", t)


    FurnitureBakeWorker.update()
    t = Timing:detail("player.furniture", t)


    PlayerUIModeManager.updateUiState()




    if PlayerUIModeManager.consumeScanQuietPending() then
        local armNow = core.getSimulationTime()
        scanQuietUntil = math.max(scanQuietUntil, armNow + SCAN_QUIET_SECONDS)
        quietProbeArmNow = armNow
        quietProbeDeadline = scanQuietUntil
        quietProbeReleased = nil
        print(string.format("[QuietProbe] arm reason=wait_update now=%.3f quietUntil=%.3f", armNow, scanQuietUntil))
    end




    if not SettingsSync.get("chatterEnabled") then
        local disabling = lastEnabled ~= false
        if disabling then
            lastEnabled = false
        end
        ConversationManager.setEnabled(false)
        if not chatterDisabledCleanupDone then
            chatterDisabledCleanupDone = true
            wasActive = false
            globalCooldown = 0
            resetConversationScanCadence(false)
            PlayerUIModeManager.clearAllSubtitles()
        end
        return
    end

    chatterDisabledCleanupDone = false
    ConversationManager.setEnabled(true)



    if not PlayerUIModeManager.isWaitActive() and not PlayerUIModeManager.isDialogueActive() then
        ConversationManager.update(dt)
    end


    if systemStartupTimer < 5.0 then
        systemStartupTimer = systemStartupTimer + dt
        if systemStartupTimer % 1.0 < dt then
            print(string.format("[ProceduralChatter] Startup Delay: %.1f / 5.0", systemStartupTimer))
        end
        if systemStartupTimer >= 5.0 then
            print("[ProceduralChatter] System Ready. Starting logic.")
        else
            return
        end
    end


    if lastEnabled ~= true then
        lastEnabled = true
        core.sendGlobalEvent("PC_UpdateSettings", { enabled = true })
    end


    local isActive = ConversationManager.hasActive()
    if wasActive and not isActive then
        resetConversationScanCadence(false)
        local unplayed = ConversationManager.consumeLastEndedWithoutPlayback()
        if unplayed then
            PlayerUIModeManager.setSkipPostWaitCooldown(false)
            ConversationHistory.remove(unplayed.initiatorId, unplayed.targetId)
            print("[ProceduralChatter] Conversation ended before playback; skipping scan cooldown.")
        elseif PlayerUIModeManager.getSkipPostWaitCooldown() then
            PlayerUIModeManager.setSkipPostWaitCooldown(false)
            print("[ProceduralChatter] Conversation ended via wait wrap-up; skipping post-wait scan cooldown.")
        else
            local minTime = SettingsSync.get("minTimer") or 10
            local maxTime = SettingsSync.get("maxTimer") or 30


            if maxTime < minTime then minTime, maxTime = maxTime, minTime end
            local cd = math.random(minTime, maxTime)
            print(string.format("[ProceduralChatter] Conversation ended. Cooldown: %.1fs", cd))
            globalCooldown = cd
            lastTalkAt = frameNow
        end
    end
    wasActive = isActive


    if globalCooldown > 0 then
        globalCooldown = globalCooldown - dt
        return
    end


    if isActive then return end


    if PlayerUIModeManager.isWaitActive() then
        if scanState then resetConversationScanCadence(false) end
        return
    end


    if PlayerUIModeManager.isDialogueActive() then
        if scanState then resetConversationScanCadence(false) end
        return
    end







    if frameNow < scanQuietUntil then
        if scanState then scanState = nil end
        return
    end




    if quietProbeDeadline and not quietProbeReleased and frameNow >= quietProbeDeadline then
        quietProbeReleased = true
        print(string.format("[QuietProbe] gate release now=%.3f quietUntil=%.3f delta=%.3f",
            frameNow, quietProbeDeadline, frameNow - quietProbeDeadline))
    end

    local currentTime = frameNow
    if scanState then
        local done, result = PlayerConversationScanner.stepScan(scanState, SCAN_WORK_PER_UPDATE)
        if done then
            finishConversationScan(result)
        end
        return
    end

    if currentTime - lastScanTime < scanInterval then
        return
    end
    lastScanTime = currentTime

    scanState = PlayerConversationScanner.beginScan({
        player = self,
        settingsGeneral = settingsGeneral,
        conversationHistory = ConversationHistory,
        globalCooldown = globalCooldown,
        lastScanTime = lastScanTime,
        SCAN_INTERVAL = SCAN_INTERVAL,
    })



    if quietProbeArmNow and quietProbeReleased then
        print(string.format("[QuietProbe] beginScan now=%.3f armNow=%.3f quietUntil=%.3f elapsed=%.3f delta=%.3f",
            frameNow, quietProbeArmNow, scanQuietUntil,
            frameNow - quietProbeArmNow, frameNow - scanQuietUntil))
        quietProbeArmNow = nil
        quietProbeDeadline = nil
        quietProbeReleased = nil
    end
    local done, result = PlayerConversationScanner.stepScan(scanState, SCAN_WORK_PER_UPDATE)
    if done then finishConversationScan(result) end
end

local function onSave()
    return SaveState.snapshotPlayerSections(SaveState.PLAYER_LINE_SECTIONS)
end

local function onLoad(data)



    PCIntentStore.invalidateAll()
    SequenceRunQuery.resetRuntimeCache()
    require("scripts.ProceduralChatter.Shared.WorkSpots").resetRuntimeState()
    require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles").resetRuntimeState()
    require("scripts.ProceduralChatter.Shared.SessionDataCache").resetRuntimeState()








    pendingSaveLoad = true
    pendingSaveData = data
    pendingNewGame = false
    scanState = nil
    globalCooldown = 0
    wasActive = false
    resetConversationScanCadence(false)
end

resetPlayerSaveState = function()



    scanState = nil
    globalCooldown = 0
    wasActive = false

    lastCell = nil
    lastTalkAt = 0
    scanQuietUntil = 0
    quietProbeArmNow, quietProbeDeadline, quietProbeReleased = nil, nil, nil
    resetConversationScanCadence(false)
    IdleBakeWorker.resetRuntimeState()
    FurnitureBakeWorker.resetRuntimeState()
    require("scripts.ProceduralChatter.Shared.WorkSpots").resetRuntimeState()
    require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles").resetRuntimeState()
    require("scripts.ProceduralChatter.Shared.SessionDataCache").resetRuntimeState()
    ConversationManager.resetRuntimeState()
    PCIntentStore.invalidateAll()
    SequenceRunQuery.resetRuntimeCache()





    ConversationHistory.clear()










end

local function onNewGameStateReset()
    pendingNewGame = true
    pendingSaveLoad = false
    pendingSaveData = nil
    resetPlayerSaveState()
end






local function resolveAgentBounds(actorId, recordId)
    local wantId = actorId and tostring(actorId) or nil
    local wantRecord = recordId and string.lower(tostring(recordId)) or nil
    if wantId or wantRecord then
        for _, actor in ipairs(nearby.actors) do
            if (wantId and tostring(actor.id) == wantId)
                or (wantRecord and string.lower(tostring(actor.recordId or "")) == wantRecord) then
                return types.Actor.getPathfindingAgentBounds(actor)
            end
        end
    end
    return types.Actor.getPathfindingAgentBounds(self)
end

local scriptHandlers = {
    interfaceName = "ProceduralChatterConversations",
    interface = {






















        scan = scanConversationsOnce,
        hasActive = ConversationManager.hasActive,
        cancelAll = ConversationManager.cancelAll,
    },
    engineHandlers = {
        onUpdate = function(dt)
            Timing:begin()
            local t = Timing:start()
            ScreenFade.onUpdate(self.cell.id)
            local door = loadHint:get("door")
            if door ~= lastDoor then
                lastDoor = door
                if not SettingsSync.get("switchedOff") then ScreenFade.beforeDoor() end
            end
            playerUpdate(dt)
            Timing:stop("update", t)
        end,
        onTeleported = function()
            if not SettingsSync.get("switchedOff") then ScreenFade.teleported() end
        end,
        onSave = onSave,
        onLoad = onLoad,
        onQuestUpdate = function(questId)


            core.sendGlobalEvent("PC_QuestUpdated", { questId = questId })
        end,
    },
    eventHandlers = {
        PC_JourneySpawnProbe = function(data)
            require("scripts.ProceduralChatter.Local.JourneySpawnProbe").onRequest(data)
        end,
        PC_PitchProbe = function(data)
            require("scripts.ProceduralChatter.Local.PitchProbe").onRequest(data)
        end,
        PC_JourneyTalk = function(data)
            ConversationManager.startConversation(data.initiator, data.target, ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST)
        end,
        PC_PutBackProgress = function(data)
            if data.begun then return ScreenFade.fadeOut(0) end
            ScreenFade.fadeIn(0.5)
            local text = "Dynamic NPC Framework is switched off (Options, Scripts, Troubleshooting)."
            if data.done then
                text = "Dynamic NPC Framework: everybody is back and the mod is switched off. Save now if you want to remove it."
                if data.missing > 0 then
                    text = text .. " Not put back: " .. data.missing .. ", see openmw.log."
                end
            end
            require("openmw.ui").showMessage(text)
        end,
        PC_TimeStepperFinished = function(data)
            if data and data.rejected then
                print("[ProceduralChatter] Stepped wait request was rejected; releasing hold.")
            end
            PlayerUIModeManager.endVirtualWait()
            ScreenFade.fadeIn(0.2)
        end,
        PC_PlayVoiceLine = function(data)
            if not data or not data.actorId or not data.audioId then return end
            local actor = resolveActorById(data.actorId)
            if not actor or not Utils.isObjValid(actor) then
                print(string.format("[ProceduralChatter] PC_PlayVoiceLine: could not resolve actor id=%s",
                    tostring(data.actorId)))
                return
            end
            local started = VoiceManager.playVoice(actor, data.text, nil, nil, data.audioId, {
                duration = data.duration,
                file = data.file,
                voicePathResolved = data.voicePathResolved == true,
            })
            if started and data.sessionId and data.lineId then
                ConversationManager.onConversationLineStarted(data)
            end
        end,
        PC_CancelAllConversations = function(data)
            ConversationManager.cancelAll(data and data.reason or "event")
        end,
        PC_SequenceEndConversation = function(data)
            if not (data and data.npcIds) then return end
            for _, npcId in ipairs(data.npcIds) do
                ConversationManager.forceEndForNpcId(npcId, nil, data.reason or "sequence_admission")
            end
        end,
        PC_ConversationApproachComplete = function(data)
            ConversationManager.onConversationApproachComplete(data)
        end,
        PC_ConversationLineFinished = function(data)
            ConversationManager.onConversationLineFinished(data)
        end,
        PC_ConversationScanReset = function(_data)
            resetConversationScanCadence(true)
        end,


        PC_PlayerCellEntered = function(_data)
            lastCell = self.cell
            systemStartupTimer = 0
            ConversationHistory.clear()
            resetConversationScanCadence(true)
            local armNow = core.getSimulationTime()
            lastTalkAt = armNow
            scanQuietUntil = math.max(scanQuietUntil, armNow + SCAN_QUIET_SECONDS)
            quietProbeArmNow = armNow
            quietProbeDeadline = scanQuietUntil
            quietProbeReleased = nil
            print(string.format("[QuietProbe] arm reason=cell_change now=%.3f quietUntil=%.3f", armNow, scanQuietUntil))
        end,
        PC_SaveStateLoaded = function(_data)
            resetPlayerSaveState()
        end,
        PC_SaveStateNewGame = function(_data)
            onNewGameStateReset()
        end,
        PC_HTNIntentCompleted = function(data)
            if data and data.key == "convPartner" and data.npcId then
                ConversationManager.forceEndForNpcId(data.npcId, nil, "htn_completed", { sessionId = data.sessionId })
            end
        end,
        PC_HTNIntentFailed = function(data)
            if data and data.key == "convPartner" and data.npcId then
                ConversationManager.forceEndForNpcId(data.npcId, nil, "htn_failed", { sessionId = data.sessionId })
            end
        end,
        PC_ScheduleInterruptConversation = function(data)
            if not data or not data.npcId or not data.requestId then return end
            print(string.format("[ProceduralChatter] PC_ScheduleInterruptConversation npc=%s request=%s",
                tostring(data.npcId), tostring(data.requestId)))
            local started = ConversationManager.interruptForSchedule(data.npcId, data.requestId)
            if not started then
                print(string.format("[ProceduralChatter] schedule interrupt: no conversation, completing request=%s",
                    tostring(data.requestId)))
                core.sendGlobalEvent("PC_ScheduleInterruptComplete", {
                    npcId = data.npcId,
                    requestId = data.requestId,
                    immediate = true,
                })
            end
        end,
        PC_IdleBakeRequest = function(data)
            IdleBakeWorker.start(data)
        end,
        PC_SpatialBakeRequest = function(data)
            FurnitureBakeWorker.start(data)
        end,
        PC_BedWalkQuestion = function(data)
            FurnitureBakeWorker.askBedWalks(data)
        end,
        PC_RequestNavmeshSnap = function(data)
            if not data or not data.requestId or not data.position then return end
            local countersEnabled = SpatialCounters.isEnabled()
            local started = countersEnabled and core.getRealTime() or nil
            local radius = ScheduleConfig.NAVMESH_SNAP_RADIUS or 64
            local maxVertical = 96
            local snapped = nearby.findNearestNavMeshPosition(data.position, {
                searchAreaHalfExtents = util.vector3(radius, radius, maxVertical),
                agentBounds = resolveAgentBounds(data.actorId, data.recordId),
            })
            local result = snapped or data.position
            local snapAccepted = false
            if snapped then
                local delta = snapped - data.position
                local horizontal = math.sqrt(delta.x * delta.x + delta.y * delta.y)
                local vertical = math.abs(delta.z)
                if horizontal > radius * 2 or vertical > maxVertical then
                    result = data.position
                else
                    snapAccepted = true
                end
            end
            if countersEnabled then
                SpatialCounters.observe("navmeshSnap.ms", (core.getRealTime() - started) * 1000)
                SpatialCounters.add("navmeshSnap.calls", 1)
                if not snapAccepted then SpatialCounters.add("navmeshSnap.rejected", 1) end
            end
            core.sendGlobalEvent("PC_NavmeshSnapResolved", {
                requestId = data.requestId,
                snappedPosition = result,
                snapAccepted = snapAccepted,
            })
        end,
        PC_RequestProfileArrivalSample = function(data)
            if not data or not data.requestId or not data.origin then return end
            local agentBounds = resolveAgentBounds(data.actorId, data.recordId)
            local countersEnabled = SpatialCounters.isEnabled()
            local started = countersEnabled and core.getRealTime() or nil

            local function clampNumber(value, fallback, minValue, maxValue)
                value = tonumber(value) or fallback
                if value < minValue then return minValue end
                if value > maxValue then return maxValue end
                return value
            end

            local searchRadius = clampNumber(data.searchRadius, 768, 64, 4096)
            local spacing = clampNumber(data.gridSpacing, math.max(96, math.min(256, searchRadius / 3)), 48, 512)
            local width = math.floor(clampNumber(data.gridWidth, math.floor((searchRadius * 2) / spacing) + 1, 1, 11))
            local height = math.floor(clampNumber(data.gridHeight, width, 1, 11))
            local maxSamples = 81
            while width * height > maxSamples do
                if width >= height and width > 1 then
                    width = width - 1
                elseif height > 1 then
                    height = height - 1
                else
                    break
                end
            end
            local snapRadius = math.max(32, math.min(spacing * 0.6, ScheduleConfig.NAVMESH_SNAP_RADIUS or 96))
            local maxVertical = clampNumber(data.maxVertical, 128, 32, 512)
            local valid = {}

            for ix = 1, width do
                local xOff = (ix - ((width + 1) / 2)) * spacing
                for iy = 1, height do
                    local yOff = (iy - ((height + 1) / 2)) * spacing
                    local candidate = util.vector3(data.origin.x + xOff, data.origin.y + yOff, data.origin.z)
                    local snapped = nearby.findNearestNavMeshPosition(candidate, {
                        searchAreaHalfExtents = util.vector3(snapRadius, snapRadius, maxVertical),
                        agentBounds = agentBounds,
                    })
                    if snapped then
                        local delta = snapped - candidate
                        local horizontal = math.sqrt(delta.x * delta.x + delta.y * delta.y)
                        local vertical = math.abs(delta.z)
                        local fromOrigin = snapped - data.origin
                        local originHorizontal = math.sqrt(fromOrigin.x * fromOrigin.x + fromOrigin.y * fromOrigin.y)
                        if horizontal <= snapRadius and vertical <= maxVertical and originHorizontal <= searchRadius then
                            valid[#valid + 1] = snapped
                        end
                    end
                end
            end

            local sampled = nil
            if #valid > 0 then
                sampled = valid[math.random(#valid)]
            end
            if countersEnabled then
                SpatialCounters.observe("arrivalSample.ms", (core.getRealTime() - started) * 1000)
                SpatialCounters.add("arrivalSample.calls", 1)
                SpatialCounters.add("arrivalSample.candidates", #valid)
                SpatialCounters.add("arrivalSample.gridPoints", width * height)
                if #valid == 0 then SpatialCounters.add("arrivalSample.rejected", 1) end
            end
            core.sendGlobalEvent("PC_ProfileArrivalSampleResolved", {
                requestId = data.requestId,
                sampledPosition = sampled,
                candidateCount = #valid,
            })
        end,
        PC_CombatStarted = function(data)
            if not data then return end
            local actor = data.actor
            local npcId = data.npcId or (actor and actor.id)
            print("Received PC_CombatStarted for: " .. tostring(actor and actor.recordId or npcId))
            ConversationManager.abortHostile(actor or npcId, npcId)
        end,
        PC_HostilityStarted = function(data)
            if not data then return end
            local actor = data.actor
            local npcId = data.npcId or (actor and actor.id)
            print("Received PC_HostilityStarted for: " .. tostring(actor and actor.recordId or npcId))
            ConversationManager.abortHostile(actor or npcId, npcId)
        end,
        UiModeChanged = function(data)
            PlayerUIModeManager.onUiModeChanged(data)



            if PlayerUIModeManager.consumeScanQuietPending() then
                local armNow = core.getSimulationTime()
                scanQuietUntil = math.max(scanQuietUntil, armNow + SCAN_QUIET_SECONDS)
                quietProbeArmNow = armNow
                quietProbeDeadline = scanQuietUntil
                quietProbeReleased = nil
                print(string.format("[QuietProbe] arm reason=wait_event now=%.3f quietUntil=%.3f", armNow, scanQuietUntil))
            end
        end,
    }
}
scriptHandlers.eventHandlers = Timing:wrap(scriptHandlers.eventHandlers)
return scriptHandlers
