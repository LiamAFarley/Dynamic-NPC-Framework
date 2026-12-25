

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local GenerationConfig = require('scripts.ProceduralChatter.Data.Config.ScheduleGenerationConfig')
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local compatibilitySettings = require('openmw.storage').globalSection('PC_ExternalAiSettings')
local lastPublishedCompatibility = nil



local GlobalSettings = {}


local settingsCache = {}
local lastAppliedSittingEnabled = nil
local lastAppliedSleepEnabled = nil
local lastAppliedActivitiesEnabled = nil
local lastAppliedScheduleMovementEnabled = nil
local lastAppliedGeneratedSchedulesEnabled = nil
local lastChatterEnabled = true

local DEBUG_SETTING_FIELDS = {
    sittingEnabled = "sittingEnabled",
    sleepEnabled = "sleepEnabled",
    activitiesEnabled = "activitiesEnabled",
    scheduleMovementEnabled = "scheduleMovementEnabled",
    generatedSchedulesEnabled = "generatedSchedulesEnabled",
    logLevel = "logLevel",
    externalAiTakeoverEnabled = "externalAiTakeoverEnabled",
    spatialObservationLearning = "spatialObservationLearning",
    spatialBackgroundFurniture = "spatialBackgroundFurniture",
    spatialBakeBudgetCount = "spatialBakeBudgetCount",
    spatialBakeBudgetMs = "spatialBakeBudgetMs",
    idleCacheReads = "idleCacheReads",
    idleCacheWrites = "idleCacheWrites",
    idleProactiveBake = "idleProactiveBake",
    idleBakeBudgetMs = "idleBakeBudgetMs",
    idleCensusVenue = "idleCensusVenue",
    forceColdNpcLoad = "forceColdNpcLoad",
    enableDoorSounds = "enableDoorSounds",
    doorSoundCooldown = "doorSoundCooldown",
}

local function applyDebugSettings(data)
    if type(data) ~= "table" then return end
    for field, source in pairs(DEBUG_SETTING_FIELDS) do
        if data[source] ~= nil then settingsCache[field] = data[source] end
    end
    if data.scheduleEnabled ~= nil and data.scheduleMovementEnabled == nil then
        settingsCache.scheduleMovementEnabled = data.scheduleEnabled
    end
end

local function getCachedSetting(key)
    return settingsCache[key]
end



function GlobalSettings.isSettingKnown(key)
    return settingsCache[key] ~= nil
end

local function onChatterSettings(data)
    if not data or data.enabled == nil then return end
    local enabled = data.enabled ~= false
    if enabled == lastChatterEnabled then return end
    lastChatterEnabled = enabled




end

function GlobalSettings.applyGameplay()
    local sit = getCachedSetting("sittingEnabled")
    local sleep = getCachedSetting("sleepEnabled")
    local act = getCachedSetting("activitiesEnabled")
    local move = getCachedSetting("scheduleMovementEnabled")
    if sit ~= nil then ScheduleConfig.SITTING_GLOBAL_ENABLED = sit end
    if sleep ~= nil then ScheduleConfig.SLEEP_MANAGER_ENABLED = sleep end
    if act ~= nil then ScheduleConfig.ACTIVITY_MANAGER_ENABLED = act end
    if move ~= nil then
        if ScheduleConfig.SCHEDULE_ENABLED ~= move then
            require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').invalidateEffectiveSchedules()
            if move then require('scripts.ProceduralChatter.Schedule.ReturnHome').onSchedulesOn() end
        end
        if (ScheduleConfig.SCHEDULE_ENABLED and ScheduleConfig.SCHEDULE_MOVEMENT_ENABLED) ~= move then
            require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').request()
        end
        ScheduleConfig.SCHEDULE_ENABLED = move
        ScheduleConfig.SCHEDULE_MOVEMENT_ENABLED = move
    end
    local generated = getCachedSetting('generatedSchedulesEnabled') == true
    if GenerationConfig.GENERATED_SCHEDULES_ENABLED ~= generated then
        GenerationConfig.GENERATED_SCHEDULES_ENABLED = generated
        require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').invalidateEffectiveSchedules()
    end


    local spatialObservation = getCachedSetting("spatialObservationLearning")
    local spatialBackground = getCachedSetting("spatialBackgroundFurniture")
    local spatialBudgetCount = getCachedSetting("spatialBakeBudgetCount")
    local spatialBudgetMs = getCachedSetting("spatialBakeBudgetMs")
    if spatialObservation ~= nil then ScheduleConfig.SPATIAL_OBSERVATION_ENABLED = spatialObservation end
    if spatialBackground ~= nil then ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE = spatialBackground end
    if spatialBudgetCount ~= nil then ScheduleConfig.SPATIAL_BAKE_BUDGET_COUNT = spatialBudgetCount end
    if spatialBudgetMs ~= nil then ScheduleConfig.SPATIAL_BAKE_BUDGET_MS = spatialBudgetMs end

    local idleReads = getCachedSetting("idleCacheReads")
    local idleWrites = getCachedSetting("idleCacheWrites")
    local idleProactive = getCachedSetting("idleProactiveBake")
    local idleBudgetMs = getCachedSetting("idleBakeBudgetMs")
    local idleCensus = getCachedSetting("idleCensusVenue")
    if idleReads ~= nil then ScheduleConfig.IDLE_CACHE_READS = idleReads end
    if idleWrites ~= nil then ScheduleConfig.IDLE_CACHE_WRITES = idleWrites end
    if idleProactive ~= nil then ScheduleConfig.IDLE_PROACTIVE_ENABLED = idleProactive end
    if idleBudgetMs ~= nil then ScheduleConfig.IDLE_BAKE_BUDGET_MS = idleBudgetMs end
    if idleCensus ~= nil then ScheduleConfig.IDLE_CENSUS_VENUE = idleCensus end
    local forceColdNpcLoad = getCachedSetting("forceColdNpcLoad")
    if forceColdNpcLoad ~= nil then
        ScheduleConfig.SCHEDULE_FORCE_COLD_NPC_LOAD_ENABLED = forceColdNpcLoad
    end

    return sit, sleep, act, move
end


local disabledFeatures = {}

function GlobalSettings.consumeDisabledFeatures(sit, sleep, act, move)





    local sittingDisabled = sit == false
        and (lastAppliedSittingEnabled == true or lastAppliedSittingEnabled == nil)
    local sleepDisabled = sleep == false and lastAppliedSleepEnabled == true
    local activitiesDisabled = act == false and lastAppliedActivitiesEnabled == true
    local scheduleDisabled = move == false
        and (lastAppliedScheduleMovementEnabled == true or lastAppliedScheduleMovementEnabled == nil)
    local generatedSchedulesDisabled = getCachedSetting('generatedSchedulesEnabled') == false
        and (lastAppliedGeneratedSchedulesEnabled == true or lastAppliedGeneratedSchedulesEnabled == nil)
    lastAppliedSittingEnabled = sit
    lastAppliedSleepEnabled = sleep
    lastAppliedActivitiesEnabled = act
    lastAppliedScheduleMovementEnabled = move
    lastAppliedGeneratedSchedulesEnabled = getCachedSetting('generatedSchedulesEnabled')
    local disabled = disabledFeatures
    disabled.sitting, disabled.sleep, disabled.activities = sittingDisabled, sleepDisabled, activitiesDisabled
    disabled.schedule, disabled.generatedSchedules = scheduleDisabled, generatedSchedulesDisabled
    return disabled
end

function GlobalSettings.applyPresentation()
    local enableDoor = getCachedSetting("enableDoorSounds")
    local cooldownDoor = getCachedSetting("doorSoundCooldown")
    if enableDoor ~= nil then ScheduleConfig.ENABLE_DOOR_SOUNDS = enableDoor end
    if cooldownDoor ~= nil then ScheduleConfig.DOOR_SOUND_COOLDOWN = cooldownDoor end

    local lvl = getCachedSetting("logLevel")
    if lvl then
        SittingLog.setLevel(lvl)
        local numericLevel = 2
        if lvl == "none" then
            numericLevel = 0
        elseif lvl == "error" then
            numericLevel = 1
        elseif lvl == "warn" then
            numericLevel = 2
        elseif lvl == "info" then
            numericLevel = 3
        elseif lvl == "debug" then
            numericLevel = 4
        end
        ScheduleConfig.LOG_LEVEL = numericLevel
    end
    local extAi = getCachedSetting("externalAiTakeoverEnabled") == true
    if ScheduleConfig.EXTERNAL_AI_TAKEOVER_ENABLED ~= extAi then
        ScheduleConfig.EXTERNAL_AI_TAKEOVER_ENABLED = extAi
        if not extAi then
            require('scripts.ProceduralChatter.Managers.ExternalAiTakeover').onDisabled()
            require('scripts.ProceduralChatter.Managers.ExternalAnimationReservation').onDisabled()
        end
    end
    ScheduleConfig.EXTERNAL_ANIMATION_RESERVATION_ENABLED = extAi
    if lastPublishedCompatibility ~= extAi then
        compatibilitySettings:set('enabled', extAi)
        lastPublishedCompatibility = extAi
    end

end


function GlobalSettings.resetRuntimeState()
    settingsCache.generatedSchedulesEnabled = nil
    GenerationConfig.GENERATED_SCHEDULES_ENABLED = false
    settingsCache.externalAiTakeoverEnabled = nil
    ScheduleConfig.EXTERNAL_AI_TAKEOVER_ENABLED = false
    ScheduleConfig.EXTERNAL_ANIMATION_RESERVATION_ENABLED = false
    lastPublishedCompatibility = nil
    lastAppliedSittingEnabled = nil
    lastAppliedSleepEnabled = nil
    lastAppliedActivitiesEnabled = nil
    lastAppliedScheduleMovementEnabled = nil
    lastAppliedGeneratedSchedulesEnabled = nil
end

function GlobalSettings.onUpdated(data)
    applyDebugSettings(data)
    if data == nil then return end
    local moving = ScheduleConfig.SCHEDULE_ENABLED and ScheduleConfig.SCHEDULE_MOVEMENT_ENABLED
    if data.sleepEnabled ~= nil then ScheduleConfig.SLEEP_MANAGER_ENABLED = data.sleepEnabled end
    if data.sittingEnabled ~= nil then ScheduleConfig.SITTING_GLOBAL_ENABLED = data.sittingEnabled end
    if data.activitiesEnabled ~= nil then ScheduleConfig.ACTIVITY_MANAGER_ENABLED = data.activitiesEnabled end
    if data.scheduleEnabled ~= nil then
        if ScheduleConfig.SCHEDULE_ENABLED ~= data.scheduleEnabled then
            require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').invalidateEffectiveSchedules()
        end
        ScheduleConfig.SCHEDULE_ENABLED = data.scheduleEnabled
    end
    if data.scheduleMovementEnabled ~= nil then
        ScheduleConfig.SCHEDULE_MOVEMENT_ENABLED = data.scheduleMovementEnabled
    end
    if (ScheduleConfig.SCHEDULE_ENABLED and ScheduleConfig.SCHEDULE_MOVEMENT_ENABLED) ~= moving then
        require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').request()
    end



    if data.spatialObservationLearning ~= nil then ScheduleConfig.SPATIAL_OBSERVATION_ENABLED = data.spatialObservationLearning end
    if data.spatialBackgroundFurniture ~= nil then ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE = data.spatialBackgroundFurniture end
    if data.spatialBakeBudgetCount ~= nil then ScheduleConfig.SPATIAL_BAKE_BUDGET_COUNT = data.spatialBakeBudgetCount end
    if data.spatialBakeBudgetMs ~= nil then ScheduleConfig.SPATIAL_BAKE_BUDGET_MS = data.spatialBakeBudgetMs end
    if data.idleCacheReads ~= nil then ScheduleConfig.IDLE_CACHE_READS = data.idleCacheReads end
    if data.idleCacheWrites ~= nil then ScheduleConfig.IDLE_CACHE_WRITES = data.idleCacheWrites end
    if data.idleProactiveBake ~= nil then ScheduleConfig.IDLE_PROACTIVE_ENABLED = data.idleProactiveBake end
    if data.idleBakeBudgetMs ~= nil then ScheduleConfig.IDLE_BAKE_BUDGET_MS = data.idleBakeBudgetMs end
    if data.idleCensusVenue ~= nil then ScheduleConfig.IDLE_CENSUS_VENUE = data.idleCensusVenue end
    if data.forceColdNpcLoad ~= nil then
        ScheduleConfig.SCHEDULE_FORCE_COLD_NPC_LOAD_ENABLED = data.forceColdNpcLoad
    end

end

GlobalSettings.onChatterSettings = onChatterSettings
return GlobalSettings
