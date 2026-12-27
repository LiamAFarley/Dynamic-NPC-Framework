
require("scripts.ProceduralChatter.Shared.FastIteration").install()




local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
require("scripts.ProceduralChatter.Shared.DebugSwitch").read()
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local originalPrint = print
_G.PC_ORIGINAL_PRINT = _G.PC_ORIGINAL_PRINT or originalPrint
_G.print = function(...)
    if ScheduleConfig.DEBUG_MODE and not ArrivalDiagnostics.isQuietCaptureActive() then
        originalPrint(...)
    end
end

local ui = require('openmw.ui')
local camera = require('openmw.camera')
local util = require('openmw.util')
local core = require('openmw.core')
local async = require('openmw.async')
local storage = require('openmw.storage')
local anim = require('openmw.animation')
local nearby = require('openmw.nearby')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")



local settingsGroup = storage.playerSection("01_Settings_Chatter_General")

local uiSettingsCache = {}
local uiSettingsStale = true
settingsGroup:subscribe(async:callback(function() uiSettingsStale = true end))

local function refreshUiSettings()
    uiSettingsStale = false
    uiSettingsCache.mode = settingsGroup:get("04_SubtitleMode")
    uiSettingsCache.maxLineLength = settingsGroup:get("06_MaxLineLength") or 60
    uiSettingsCache.textSize = settingsGroup:get("03_SubtitleTextSize") or 18
    uiSettingsCache.fadeEnd = settingsGroup:get("10_SubtitleFadeEnd") or 1000
    uiSettingsCache.fadeStart = settingsGroup:get("09_SubtitleFadeStart") or 300
end

local function ensureUiSettings()
    if uiSettingsStale then refreshUiSettings() end
    return uiSettingsCache
end

local activeSubtitles = {}




local function isNearbyActorId(actorId)
    for _, actor in ipairs(nearby.actors) do
        if actor.id == actorId then return true end
    end
    return false
end

local function splitByPunctuation(text)
    local chunks = {}
    for sentence in text:gmatch("[^%.%!%?]+[%.%!%?]*") do

        sentence = sentence:match("^%s*(.-)%s*$")
        if #sentence > 0 then
            table.insert(chunks, sentence)
        end
    end
    if #chunks == 0 then table.insert(chunks, text) end
    return chunks
end

local function wrapText(text, maxLength)
    if not maxLength or maxLength <= 0 then return text end

    local lines = {}
    local line = ""
    for word in text:gmatch("%S+") do
        local space = (#line > 0) and 1 or 0
        if #line + space + #word > maxLength then
            if #line > 0 then
                table.insert(lines, line)
                line = word
            else
                table.insert(lines, word)
                line = ""
            end
        else
            if #line > 0 then line = line .. " " .. word else line = word end
        end
    end
    if #line > 0 then table.insert(lines, line) end


    if #lines == 0 then table.insert(lines, text) end

    return lines
end

local function showSubtitle(data)
    if type(data) ~= "table" then return end
    local actor = data.actor
    if not actor then return end
    local text = data.text or ""
    if text == "" then return end

    local settings = ensureUiSettings()
    local mode = settings.mode
    if not data.companionDialogue and (mode == "None" or mode == "Regular") then return end

    if activeSubtitles[actor.id] and activeSubtitles[actor.id].widget then
        activeSubtitles[actor.id].widget:destroy()
    end

    local maxLen = settings.maxLineLength


    local rawChunks = splitByPunctuation(text)
    local processedChunks = {}
    local totalLen = 0

    for _, raw in ipairs(rawChunks) do

        local lines = wrapText(raw, maxLen)

        local fullText = table.concat(lines, " ")
        local weight = #fullText
        totalLen = totalLen + weight
        table.insert(processedChunks, { lines = lines, weight = weight })
    end

    local totalDuration = data.duration or 3.0
    if #processedChunks == 0 or totalLen == 0 then return end
    for _, chunk in ipairs(processedChunks) do
        chunk.duration = (chunk.weight / totalLen) * totalDuration
    end


    local currentLines = processedChunks[1].lines
    local textSize = settings.textSize
    local contentList = {}

    for _, lineStr in ipairs(currentLines) do
        table.insert(contentList, {
            type = ui.TYPE.Text,
            props = {
                text = lineStr,
                textSize = textSize,
                textColor = util.color.rgb(1, 1, 1),
                textShadow = true,
                textShadowColor = util.color.rgb(0, 0, 0),
            }
        })
    end

    local widget = ui.create({
        type = ui.TYPE.Flex,
        layer = 'HUD',
        props = {
            relativePosition = util.vector2(0.5, 0.5),
            anchor = util.vector2(0.5, 1.0),
            horizontal = false,
            arrange = ui.ALIGNMENT.Center,
            visible = false
        },
        content = ui.content(contentList)
    })

    activeSubtitles[actor.id] = {
        widget = widget,
        actor = actor,
        startTime = core.getSimulationTime(),
        chunks = processedChunks,
        currentChunkIndex = 1,
        chunkStartTime = core.getSimulationTime(),
        endTime = core.getSimulationTime() + totalDuration,
        lastLines = currentLines,
        lastSize = textSize,
        lastAlpha = 1.0,
        sitting = false,
        sittingCheckedAt = -math.huge,
        seatedTopOffset = nil,
    }
end


local STANDING_Z_OFFSET = 150
local SEATED_FALLBACK_Z_OFFSET = 115
local SEATED_HEAD_CLEARANCE = 15



local function seatedTopOffset(actor)
    local box = actor:getBoundingBox()
    local offset = box.center.z + box.halfSize.z - actor.position.z
    if offset <= 0 then return nil end
    return offset + SEATED_HEAD_CLEARANCE
end

local function subtitleFrame(dt)
    local settings = ensureUiSettings()
    local mode = settings.mode
    if mode == "None" or mode == "Regular" then
        for id, sub in pairs(activeSubtitles) do
            if sub.widget then sub.widget:destroy() end
            activeSubtitles[id] = nil
        end
        return
    end


    if next(activeSubtitles) == nil then
        return
    end






    local now = core.getSimulationTime()
    local viewportToWorld = camera.viewportToWorldVector(util.vector2(0.5, 0.5))
    local camPos = camera.getPosition()
    local currentTextSize = settings.textSize
    local maxDist = settings.fadeEnd
    local fadeStartDist = settings.fadeStart

    for id, sub in pairs(activeSubtitles) do
        local actorValid = false
        if sub.actor then
            actorValid = sub.actor:isValid() == true and isNearbyActorId(sub.actor.id)
        end
        if not actorValid then
            if sub.widget then sub.widget:destroy() end
            activeSubtitles[id] = nil
            goto continue
        end

        if now > sub.endTime then
            if sub.widget then sub.widget:destroy() end
            activeSubtitles[id] = nil
        else

            local chunk = sub.chunks[sub.currentChunkIndex]
            local chunkElapsed = now - sub.chunkStartTime

            if chunkElapsed > chunk.duration and sub.currentChunkIndex < #sub.chunks then
                sub.currentChunkIndex = sub.currentChunkIndex + 1
                sub.chunkStartTime = now
                chunk = sub.chunks[sub.currentChunkIndex]
            end



            local linesChanged = false
            if #sub.lastLines ~= #chunk.lines then
                linesChanged = true
            else
                for i, l in ipairs(chunk.lines) do
                    if l ~= sub.lastLines[i] then
                        linesChanged = true; break
                    end
                end
            end

            if linesChanged or sub.lastSize ~= currentTextSize then






                local newContent = {}
                for _, lineStr in ipairs(chunk.lines) do
                    table.insert(newContent, {
                        type = ui.TYPE.Text,
                        props = {
                            text = lineStr,
                            textSize = currentTextSize,
                            textColor = util.color.rgba(1, 1, 1, sub.lastAlpha),
                            textShadow = true,
                            textShadowColor = util.color.rgba(0, 0, 0, sub.lastAlpha),
                        }
                    })
                end
                sub.widget.layout.content = ui.content(newContent)

                sub.lastLines = chunk.lines
                sub.lastSize = currentTextSize
            end


            if now - sub.sittingCheckedAt >= 0.5 then

                sub.sitting = Posture.isSeated({ npc = sub.actor, intent = PCIntentStore.get(sub.actor.id) })
                    or anim.isPlaying(sub.actor, 'dbssit5')
                    or anim.isPlaying(sub.actor, 'dbssit6')
                    or anim.isPlaying(sub.actor, 'sdpvasitting6')
                    or anim.isPlaying(sub.actor, 'sitidle1')
                    or anim.isPlaying(sub.actor, 'IdleSit')
                sub.sittingCheckedAt = now
                sub.seatedTopOffset = sub.sitting and seatedTopOffset(sub.actor) or nil
            end

            local zOffset = sub.sitting and (sub.seatedTopOffset or SEATED_FALLBACK_Z_OFFSET) or STANDING_Z_OFFSET
            local headOffset = util.vector3(0, 0, zOffset)
            local worldPos = sub.actor.position + headOffset
            local screenPos = camera.worldToViewportVector(worldPos)
            local distVector = worldPos - camPos
            local dist = distVector:length()
            local inFront = distVector:dot(viewportToWorld) > 0

            if inFront and dist < maxDist and screenPos.z < maxDist then
                local screenSize = ui.screenSize()
                local relX = screenPos.x / screenSize.x
                local relY = screenPos.y / screenSize.y

                sub.widget.layout.props.relativePosition = util.vector2(relX, relY)

                local alpha = 1.0
                if dist > fadeStartDist then
                    local factor = 1.0 - ((dist - fadeStartDist) / (maxDist - fadeStartDist))
                    factor = math.max(0, math.min(1, factor))
                    alpha = factor
                end

                if math.abs(sub.lastAlpha - alpha) > 0.01 then

                    for _, child in ipairs(sub.widget.layout.content) do
                        child.props.textColor = util.color.rgba(1, 1, 1, alpha)
                        child.props.textShadowColor = util.color.rgba(0, 0, 0, alpha)
                    end
                    sub.lastAlpha = alpha
                end

                sub.widget.layout.props.visible = true
            else
                sub.widget.layout.props.visible = false
            end

            sub.widget:update()
        end
        ::continue::
    end
end

local teleported = false

local function clearAllSubtitles(_data)
    for id, sub in pairs(activeSubtitles) do
        if sub.widget then
            sub.widget:destroy()
        end
        activeSubtitles[id] = nil
    end
end



local function onFrame(dt)
    if teleported then
        teleported = false
        clearAllSubtitles()
    end
    subtitleFrame(dt)
end

local Timing = require("scripts.ProceduralChatter.Shared.FrameTiming").new("subtitles",
    ScheduleConfig.DEBUG_MODE == true or ScheduleConfig.FRAME_TIMING == true,
    1.0)
local function timedFrame(dt)
    Timing:begin()
    local t = Timing:start()
    onFrame(dt)
    Timing:stop("frame", t)
end

local scriptHandlers = {




    engineHandlers = {
        onFrame = Timing.on and timedFrame or onFrame,
        onTeleported = function() teleported = true end,
        onLoad = PCIntentStore.invalidateAll,
    },
    eventHandlers = {
        ProceduralChatter_ShowSubtitle = showSubtitle,
        ProceduralChatter_ClearSubtitle = clearAllSubtitles,
    }
}
scriptHandlers.eventHandlers = Timing:wrap(scriptHandlers.eventHandlers)
return scriptHandlers
