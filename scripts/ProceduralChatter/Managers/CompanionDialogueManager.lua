



require("scripts.ProceduralChatter.Shared.FastIteration").install()




local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
require("scripts.ProceduralChatter.Shared.DebugSwitch").read()
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local originalPrint = print
_G.PC_ORIGINAL_PRINT = originalPrint
_G.print = function(...)
    if ScheduleConfig.DEBUG_MODE and not ArrivalDiagnostics.isQuietCaptureActive() then
        originalPrint(...)
    end
end

local core = require("openmw.core")
local async = require("openmw.async")
local nearby = require("openmw.nearby")
local I = require("openmw.interfaces")
local self = require("openmw.self")
local types = require("openmw.types")
local storage = require("openmw.storage")
local vfs = require("openmw.vfs")
local SaveState = require("scripts.ProceduralChatter.Persistence.SaveState")
SaveState.ensurePlayerTemporary(SaveState.PLAYER_COMPANION_SECTIONS)

local Dialogue = require("scripts.ProceduralChatter.Companion.CompanionDialogueLoader")
local Requirements = require("scripts.ProceduralChatter.Conversation.Requirements")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local getSilenceFile = require("scripts.ProceduralChatter.Shared.SilenceAudio").getFile

local settingsCompanion = storage.playerSection("02_Settings_Companion_Dialogue")
local settingsGeneral = storage.playerSection("01_Settings_Chatter_General")
local settingsTroubleshooting = storage.playerSection("08_Settings_Troubleshooting")
local playedStore = storage.playerSection("PC_CompanionDialoguePlayed")
local cooldownStore = storage.playerSection("PC_CompanionDialogueCooldowns")

local TRIGGER_DELAY = 1.5
local LINE_GAP = 0.15
local SPEAKER_BUSY_RETRY = 0.25
local COMPANION_NEAR_DIST = 2500

local settings = {}
local companions = {}
local active = false
local stale = true
local untilRandom = 0
local playback = nil
local queue = {}
local played, cooling = nil, nil
local pendingLoad = nil

local markStale = async:callback(function() stale = true end)
settingsCompanion:subscribe(markStale)
settingsGeneral:subscribe(markStale)
settingsTroubleshooting:subscribe(markStale)

local function rollInterval()
    local low, high = settings.intervalMin, settings.intervalMax
    if high < low then low, high = high, low end
    return math.random(low, high)
end

local function refresh()
    stale = false
    settings.enabled = settingsCompanion:get("01_CompanionDialogueEnabled") ~= false
        and settingsTroubleshooting:get("02_PutBack") ~= true
    settings.intervalMin = settingsCompanion:get("02_CompanionIntervalMin") or 10
    settings.intervalMax = settingsCompanion:get("03_CompanionIntervalMax") or 30
    settings.subtitleMode = string.lower(settingsCompanion:get("04_CompanionSubtitleMode") or "both")
    settings.cooldownSeconds = (settingsCompanion:get("05_CompanionRepeatCooldownHours") or 48) * 3600
    settings.audioEnabled = settingsGeneral:get("02_AudioEnabled") ~= false

    local now = false
    if settings.enabled then
        for _, recordId in pairs(companions) do
            now = now or Dialogue.hasLines(recordId)
        end
    end
    if now == active then return end
    active, playback, queue = now, nil, {}
    untilRandom = rollInterval()
    PCLog.debug("[CompanionDialogue] %s", active and "a companion with lines is here" or "nothing to do")
end

local function loadHistory()
    if cooling then return end
    cooling = cooldownStore:getCopy("entries") or {}
    played = playedStore:getCopy("ids") or {}
end

local function remember(entry)
    local now = core.getGameTime()
    for id, at in pairs(cooling) do
        if now - at >= settings.cooldownSeconds then cooling[id] = nil end
    end
    cooling[entry.id] = now
    cooldownStore:set("entries", cooling)
    if entry.repeatable == false then
        played[entry.id] = true
        playedStore:set("ids", played)
    end
end



local function presentCompanions()
    local present = {}
    for _, actor in ipairs(nearby.actors) do
        local recordId = companions[actor.id]
        if recordId and not types.Actor.isDead(actor)
            and (actor.position - self.position):length() <= COMPANION_NEAR_DIST then
            present[recordId] = actor
        end
    end
    return present
end


local function canPlay(entry, present)
    if entry.repeatable == false and played[entry.id] then return false end
    local last = cooling[entry.id]
    if last and core.getGameTime() - last < settings.cooldownSeconds then return false end
    for _, recordId in ipairs(entry.cast) do
        local actor = present[recordId]
        if not actor or core.sound.isSayActive(actor) then return false end
    end
    return Requirements.check(present[entry.companionId], entry.partnerId and present[entry.partnerId],
        entry.requirements)
end

local function say(actor, line)
    local text = line.text or ""
    local duration = line.duration and line.duration > 0 and line.duration
        or text == "" and 3.0 or #text * 0.085 + 0.5
    local mode = settings.subtitleMode
    if mode == "floating" or mode == "both" then
        self:sendEvent("ProceduralChatter_ShowSubtitle", {
            actor = actor,
            text = text,
            duration = duration,
            companionDialogue = true,
        })
    end

    local engineSubtitles = mode == "regular" or mode == "both"
    local file = nil
    if line.sound and settings.audioEnabled then
        if vfs.fileExists(line.sound) then
            file = line.sound
        else
            PCLog.debug("[CompanionDialogue] Missing sound file: %s", line.sound)
        end
    end

    if not file and engineSubtitles then file = getSilenceFile(duration) end
    if file then
        actor:sendEvent("PC_Say", { file = file, text = engineSubtitles and text or "" })
    end
    return duration
end

local function nextLine()
    local line = playback.entry.lines[playback.line + 1]
    local actor = line and presentCompanions()[line.speaker]
    if not actor then
        playback = nil
        return
    end
    if core.sound.isSayActive(actor) then
        playback.wait = SPEAKER_BUSY_RETRY
        return
    end
    playback.line = playback.line + 1
    playback.wait = say(actor, line) + LINE_GAP
end

local function start(entry)
    PCLog.debug("[CompanionDialogue] Playing '%s' (%d lines)", entry.id, #entry.lines)
    remember(entry)
    playback = { entry = entry, line = 0, wait = 0 }
    nextLine()
end


local function drawPlayable(entries, present)
    for last = #entries, 1, -1 do
        local i = math.random(last)
        entries[i], entries[last] = entries[last], entries[i]
        if canPlay(entries[last], present) then return entries[last] end
    end
    return nil
end

local function startRandom()
    loadHistory()
    local present = presentCompanions()
    local ids = {}
    for recordId in pairs(present) do ids[#ids + 1] = recordId end
    while #ids > 0 do
        local recordId = table.remove(ids, math.random(#ids))
        local entry = drawPlayable(Dialogue.ambientFor(recordId), present)
        if entry then return start(entry) end
    end
end

local function startQueued()
    loadHistory()
    local present = presentCompanions()
    for _, entry in ipairs(table.remove(queue, 1).entries) do
        if canPlay(entry, present) then return start(entry) end
    end
end

local function questMatches(quest, stage)
    return (quest.stage == nil or stage == quest.stage)
        and (quest.min == nil or stage >= quest.min)
        and (quest.max == nil or stage < quest.max)
end

local function cellMatches(cell, cellName)
    return string.find(string.lower(cellName or ""), cell, 1, true) ~= nil
end

local function enqueue(entries, fromCell)
    queue[#queue + 1] = { entries = entries, fromCell = fromCell, fireAt = core.getSimulationTime() + TRIGGER_DELAY }
end


local function onQuestUpdate(questId, stage)
    if not active then return end
    for _, entry in ipairs(Dialogue.setOffByQuest(questId)) do
        local trigger = entry.trigger
        if questMatches(trigger.quest, stage) and (not trigger.cell or cellMatches(trigger.cell, self.cell.name)) then
            local queued = false
            for _, item in ipairs(queue) do queued = queued or item.entries[1] == entry end
            if not queued then enqueue({ entry }) end
        end
    end
end


local function onCellEntered(data)
    if not active then return end
    for i = #queue, 1, -1 do
        if queue[i].fromCell then table.remove(queue, i) end
    end
    local entries = {}
    for _, entry in ipairs(Dialogue.setOffByCell()) do
        local quest = entry.trigger.quest
        if cellMatches(entry.trigger.cell, data.cellName)
            and (not quest or questMatches(quest, Requirements.getPlayerQuestStage(quest.id))) then
            entries[#entries + 1] = entry
        end
    end
    if entries[1] then enqueue(entries, true) end
end

local function reset()



    companions, active, stale = {}, false, true
    playback, queue = nil, {}
    played, cooling = nil, nil




end

local function onUpdate(dt)
    if pendingLoad then
        SaveState.restorePlayerSections(SaveState.PLAYER_COMPANION_SECTIONS, pendingLoad.data)
        pendingLoad, played, cooling = nil, nil, nil
    end
    if stale then refresh() end
    if not active then return end

    untilRandom = untilRandom - dt
    if playback then playback.wait = playback.wait - dt end
    local lineDue = playback and playback.wait <= 0
    local queuedDue = not playback and queue[1] and core.getSimulationTime() >= queue[1].fireAt
    if not (lineDue or queuedDue or untilRandom <= 0) or I.UI.getMode() == "Dialogue" then return end

    if untilRandom <= 0 then
        untilRandom = rollInterval()
        if not playback and not queue[1] then startRandom() end
    end
    if lineDue then
        nextLine()
    elseif queuedDue then
        startQueued()
    end
end

return {










    engineHandlers = {
        onUpdate = onUpdate,
        onQuestUpdate = onQuestUpdate,
        onSave = function() return SaveState.snapshotPlayerSections(SaveState.PLAYER_COMPANION_SECTIONS) end,
        onLoad = function(data)
            pendingLoad = { data = data }
            reset()
        end,
    },
    eventHandlers = {

        PC_PlayerCellEntered = onCellEntered,
        PC_CompanionChanged = function(data)
            companions[data.npcId] = data.present and string.lower(data.recordId) or nil
            stale = true
        end,
        PC_SaveStateLoaded = reset,
        PC_SaveStateNewGame = function()
            pendingLoad = nil
            reset()
        end,
    },
}
