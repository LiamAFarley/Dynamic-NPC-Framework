


local core = require("openmw.core")
local storage = require("openmw.storage")
local async = require("openmw.async")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FixedSettings = require("scripts.ProceduralChatter.Data.Config.FixedSettings")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")

local SettingsSync = {}

local general = storage.playerSection("01_Settings_Chatter_General")
local exclusions = storage.playerSection("05_Settings_Blacklist_Whitelist")

local values, isRead, stale = {}, false, true
local markStale = async:callback(function() stale = true end)
general:subscribe(markStale)
exclusions:subscribe(markStale)





local function fixed(key)




    return FixedSettings[key]
end

local function readToggles()
    local schedules = general:get("16_SchedulesEnabled") ~= false and fixed("04_ScheduleMovementEnabled")
    return {
        sleepEnabled = fixed("01_SleepEnabled"),
        sittingEnabled = fixed("02_SittingEnabled"),
        activitiesEnabled = fixed("03_ActivitiesEnabled"),
        scheduleEnabled = schedules,
        scheduleMovementEnabled = schedules,
        generatedSchedulesEnabled = fixed("07_GeneratedSchedulesEnabled"),
        logLevel = fixed("05_LogLevel"),
        externalAiTakeoverEnabled = fixed("06_ExternalCompatibilityEnabled"),
        spatialObservationLearning = fixed("19_SpatialObservationLearningEnabled"),
        spatialBackgroundFurniture = fixed("20_SpatialBackgroundFurnitureEnabled"),
        spatialBakeBudgetCount = fixed("21_SpatialBakeMaxPerFrame"),
        spatialBakeBudgetMs = fixed("22_SpatialBakeMaxMsPerFrame"),
        idleCacheReads = fixed("23_IdleCacheReadsEnabled"),
        idleCacheWrites = fixed("24_IdleCacheWritesEnabled"),
        idleProactiveBake = fixed("25_IdleProactiveBakeEnabled"),
        idleBakeBudgetMs = fixed("26_IdleBakeMaxMsPerFrame"),
        idleCensusVenue = fixed("27_IdleCensusVenueEnabled"),
        forceColdNpcLoad = fixed("28_ForceColdNpcLoadEnabled"),
        enableDoorSounds = general:get("14_EnableDoorSounds"),
        doorSoundCooldown = general:get("15_DoorSoundCooldown"),
    }
end

local function readExclusions()
    return {
        npcBlacklist = exclusions:get("01_UserNpcBlacklist"),
        furnitureBlacklist = exclusions:get("02_UserFurnitureBlacklist"),
        cellBlacklist = exclusions:get("03_UserCellBlacklist"),
        furnitureWhitelist = exclusions:get("04_UserFurnitureWhitelist"),
        verifiedLocationsOnly = exclusions:get("05_VerifiedLocationsOnly") == true,
        allowModMerchants = exclusions:get("06_AllowModMerchants") == true,
    }
end

local sent = {}

local function sendIfChanged(event, payload)
    local before, changed = sent[event], false
    for key, value in pairs(payload) do
        if not before or before[key] ~= value then changed = true end
    end
    if changed then
        sent[event] = payload
        core.sendGlobalEvent(event, payload)
    end
    return changed
end

function SettingsSync.update()
    if not stale then return end
    stale, isRead = false, true
    values.chatterEnabled = general:get("01_ChatterEnabled")
    values.minTimer = general:get("11_MinTimer")
    values.maxTimer = general:get("12_MaxTimer")

    local toggles = readToggles()

    ScheduleConfig.IDLE_BAKE_BUDGET_MS = toggles.idleBakeBudgetMs
    ScheduleConfig.IDLE_CENSUS_VENUE = toggles.idleCensusVenue
    ScheduleConfig.SPATIAL_BAKE_BUDGET_COUNT = toggles.spatialBakeBudgetCount
    ScheduleConfig.SPATIAL_BAKE_BUDGET_MS = toggles.spatialBakeBudgetMs
    sendIfChanged("PC_UpdateDebugToggles", toggles)
    if sendIfChanged("PC_BlacklistSettingsChanged", readExclusions()) then Blacklist.refreshUserLists() end
end


function SettingsSync.get(key)
    return values[key]
end

function SettingsSync.isRead()
    return isRead
end

return SettingsSync
