










local storage = require("openmw.storage")

local SaveState = {}

SaveState.FORMAT_VERSION = 2

SaveState.GLOBAL_SAVE_SECTIONS = {
    "PC_CompatibilityMarkers",
    "PC_NPCStates",
    "PC_NPCStateVersions",
    "PC_NPCCooldowns",
    "PC_NativeOrigins",
    "PC_SpatialBindings",
    "PC_HTN_Assignments",
    "PC_GeneratedSchedules",
    "PC_ScheduleRefRegistry",
    "PC_ColdNpcResolved",
    "PC_ScheduleTrack",
    "PC_ScheduleJourneys",
    "PC_SeatHolds",
    "PC_SeatChairHomes",
    "PC_SequenceRuns",
    "PC_SequenceReservations",
    "PC_SequenceLedger",
    "PC_SequenceRoutineHold",
    "PC_SequenceRoutineDone",
    "PC_SequenceFocus",


    "PC_SpatialBakeCache",
    "PC_BedExits",
    "PC_ReturnAnchors",
    "PC_DoorRelocks",
    "PC_EntranceChoices",
}

SaveState.PLAYER_SAVE_SECTIONS = {
    "PC_CompanionDialoguePlayed",
    "PC_CompanionDialogueCooldowns",
    "PC_ProceduralChatterLineCooldowns",
}




SaveState.PLAYER_COMPANION_SECTIONS = {
    "PC_CompanionDialoguePlayed",
    "PC_CompanionDialogueCooldowns",
}

SaveState.PLAYER_LINE_SECTIONS = {
    "PC_ProceduralChatterLineCooldowns",
}

SaveState.GLOBAL_SESSION_LIFETIMES = {
    PC_SessionDataCache = storage.LIFE_TIME.GameSession,
    PC_ListenerActivity = storage.LIFE_TIME.Temporary,
    PC_BehaviorBlocks = storage.LIFE_TIME.Temporary,
    PC_ExternalAiSettings = storage.LIFE_TIME.Temporary,
    PC_WaitRuntime = storage.LIFE_TIME.Temporary,
    PC_ScheduleArrivalHandoffs = storage.LIFE_TIME.Temporary,

    PC_LeanClaims = storage.LIFE_TIME.Temporary,

    PC_JourneyRoaming = storage.LIFE_TIME.Temporary,
}

local function contains(names, wanted)
    for _, name in ipairs(names) do
        if name == wanted then return true end
    end
    return false
end

local function expectedGlobalLifetime(name)
    if contains(SaveState.GLOBAL_SAVE_SECTIONS, name) then
        return "Temporary"
    end
    if SaveState.GLOBAL_SESSION_LIFETIMES[name] == storage.LIFE_TIME.GameSession then
        return "GameSession"
    end
    if SaveState.GLOBAL_SESSION_LIFETIMES[name] == storage.LIFE_TIME.Temporary then
        return "Temporary"
    end
    return nil
end

local configured = {
    global = false,
    player = false,
}

local function copyValue(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, nested in pairs(value) do
        out[key] = copyValue(nested)
    end
    return out
end

local function sectionMap(names, getter)
    local out = {}
    for _, name in ipairs(names) do
        local values = getter(name):asTable()
        if type(values) == "table" and next(values) ~= nil then
            out[name] = copyValue(values)
        end
    end
    return out
end

local function clearSection(name, getter, lifetime)
    local section = getter(name)
    section:setLifeTime(lifetime)
    section:reset()



    section = getter(name)
    section:setLifeTime(lifetime)
end

local function clearSections(names, getter, lifetime)
    for _, name in ipairs(names) do
        clearSection(name, getter, lifetime)
    end
end

local function configureSections(names, getter, lifetime)
    for _, name in ipairs(names) do
        getter(name):setLifeTime(lifetime)
    end
end

local function clearSessionSections(getter)
    for name, lifetime in pairs(SaveState.GLOBAL_SESSION_LIFETIMES) do
        clearSection(name, getter, lifetime)
    end
end

local function restoreSections(names, getter, lifetime, values)
    values = type(values) == "table" and values or {}
    for _, name in ipairs(names) do
        local sectionValues = values[name]
        clearSection(name, getter, lifetime)
        if type(sectionValues) == "table" then
            local section = getter(name)
            for key, value in pairs(sectionValues) do
                section:set(key, copyValue(value))
            end
        end
    end
end

local function validatePayload(data)
    if type(data) ~= "table" then return {} end
    local version = tonumber(data.version) or 0
    if version > SaveState.FORMAT_VERSION then
        error(string.format(
            "[ProceduralChatter] unsupported save-state version %d (maximum %d)",
            version, SaveState.FORMAT_VERSION))
    end
    return type(data.sections) == "table" and data.sections or {}
end

function SaveState.configureGlobal()
    if configured.global then return end
    configured.global = true
    clearSections(SaveState.GLOBAL_SAVE_SECTIONS, storage.globalSection,
        storage.LIFE_TIME.Temporary)
    clearSessionSections(storage.globalSection)
end

function SaveState.configurePlayer()
    if configured.player then return end
    configured.player = true
    clearSections(SaveState.PLAYER_SAVE_SECTIONS, storage.playerSection,
        storage.LIFE_TIME.Temporary)
end

function SaveState.ensurePlayerTemporary(names)
    configureSections(names, storage.playerSection, storage.LIFE_TIME.Temporary)
end

function SaveState.snapshotGlobal()
    SaveState.configureGlobal()
    return {
        version = SaveState.FORMAT_VERSION,
        sections = sectionMap(SaveState.GLOBAL_SAVE_SECTIONS, storage.globalSection),
    }
end

function SaveState.snapshotPlayerSections(names)
    SaveState.ensurePlayerTemporary(names)
    return {
        version = SaveState.FORMAT_VERSION,
        sections = sectionMap(names, storage.playerSection),
    }
end

function SaveState.restoreGlobal(data)
    SaveState.configureGlobal()
    restoreSections(
        SaveState.GLOBAL_SAVE_SECTIONS,
        storage.globalSection,
        storage.LIFE_TIME.Temporary,
        validatePayload(data))
end

function SaveState.restorePlayerSections(names, data)
    SaveState.ensurePlayerTemporary(names)
    restoreSections(
        names,
        storage.playerSection,
        storage.LIFE_TIME.Temporary,
        validatePayload(data))
end

function SaveState.clearGlobalSaveRuntime()
    SaveState.configureGlobal()
    clearSections(SaveState.GLOBAL_SAVE_SECTIONS, storage.globalSection,
        storage.LIFE_TIME.Temporary)
    SaveState.clearGlobalTemporaryRuntime()
end

function SaveState.clearGlobalTemporaryRuntime()
    SaveState.configureGlobal()
    clearSection("PC_ListenerActivity", storage.globalSection,
        storage.LIFE_TIME.Temporary)
    clearSection("PC_ScheduleArrivalHandoffs", storage.globalSection,
        storage.LIFE_TIME.Temporary)
end





function SaveState.auditGlobalStorage()
    local result = {
        known = {},
        unclassified = {},
    }
    for name in pairs(storage.allGlobalSections()) do
        local expected = expectedGlobalLifetime(name)
        if expected then
            result.known[name] = expected
        elseif tostring(name):match("^PC_") then
            result.unclassified[#result.unclassified + 1] = tostring(name)
        end
    end
    table.sort(result.unclassified)
    return result
end

return SaveState
