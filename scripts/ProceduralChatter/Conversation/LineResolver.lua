

local core = require("openmw.core")
local storage = require("openmw.storage")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local ConversationLibrary = require("scripts.ProceduralChatter.Data.Libraries.ConversationLibrary")

local VoiceManager = require("scripts.ProceduralChatter.Managers.VoiceManager")



local settingsGroup = Context.isPlayer and storage.playerSection("01_Settings_Chatter_General")
    or { get = function(_) return false end }
local lineCooldownStore = Context.isPlayer
    and storage.playerSection("PC_ProceduralChatterLineCooldowns") or nil

local LineResolver = {}
local lineCooldowns = nil

local function getLineCooldownTable()
    if type(lineCooldowns) == "table" then
        return lineCooldowns
    end

    if lineCooldownStore then
        local stored = lineCooldownStore:getCopy("entries")
        if type(stored) == "table" then
            lineCooldowns = stored
            return lineCooldowns
        end
    end

    lineCooldowns = {}
    if lineCooldownStore then
        lineCooldownStore:set("entries", lineCooldowns)
    end
    return lineCooldowns
end

function LineResolver.getLineCooldownKey(line)
    if not line then return nil end



    if line.type == "Generic" then return nil end
    local id = line.id or line.lineId or line.text
    if not id or id == "" then return nil end
    return "line_" .. tostring(id)
end

local function getLineRepeatCooldownGameSeconds()
    local hours = settingsGroup:get("13_LineRepeatCooldownHours")
    if type(hours) ~= "number" then hours = 24 end
    if hours < 0 then hours = 0 end
    return hours * 3600
end

local function copyAnimationSpec(spec)
    if type(spec) ~= "table" then return nil end
    local copy = {}
    for k, v in pairs(spec) do copy[k] = v end
    return copy
end

function LineResolver.resolveAnimationSpec(line, defaultTemplate)
    local spec = line and line.animation
    if type(spec) ~= "table" and defaultTemplate then
        spec = { template = defaultTemplate }
    end
    if type(spec) ~= "table" then return nil end

    if spec.anim then
        return copyAnimationSpec(spec)
    end

    local templateName = spec.template
    if type(templateName) ~= "string" or templateName == "" then return nil end

    local templates = ConversationLibrary.AnimationTemplates or {}
    local pool = templates[templateName]
    if type(pool) ~= "table" or #pool == 0 then
        print(string.format("[ConversationManager] WARNING: animation template '%s' not found", templateName))
        return nil
    end

    return copyAnimationSpec(pool[math.random(#pool)])
end

function LineResolver.isLineOnCooldown(line)
    local key = LineResolver.getLineCooldownKey(line)
    if not key then return false end

    local cooldownSeconds = getLineRepeatCooldownGameSeconds()
    if cooldownSeconds <= 0 then return false end

    local cooldownTable = getLineCooldownTable()
    local lastPlayed = cooldownTable[key]
    if not lastPlayed then return false end

    local elapsed = core.getGameTime() - lastPlayed
    local onCooldown = elapsed < cooldownSeconds
    if not onCooldown then
        cooldownTable[key] = nil
        if lineCooldownStore then
            lineCooldownStore:set("entries", cooldownTable)
        end
    end
    return onCooldown
end





function LineResolver.peekLineOnCooldown(line)
    local key = LineResolver.getLineCooldownKey(line)
    if not key then return false end
    local cooldownSeconds = getLineRepeatCooldownGameSeconds()
    if cooldownSeconds <= 0 then return false end
    local cooldownTable = lineCooldowns
    if type(cooldownTable) ~= "table" and lineCooldownStore then
        cooldownTable = lineCooldownStore:getCopy("entries")
    end
    if type(cooldownTable) ~= "table" then return false end
    local lastPlayed = cooldownTable[key]
    if not lastPlayed then return false end
    return (core.getGameTime() - lastPlayed) < cooldownSeconds
end

function LineResolver.setLineCooldown(line)
    local key = LineResolver.getLineCooldownKey(line)
    if not key then return end

    local cooldownTable = getLineCooldownTable()
    cooldownTable[key] = core.getGameTime()
    if lineCooldownStore then
        lineCooldownStore:set("entries", cooldownTable)
    end
end




function LineResolver.clearLineCooldowns(lines)
    if type(lines) ~= "table" or #lines == 0 then return 0 end
    local cooldownTable = getLineCooldownTable()
    local cleared = 0
    for _, line in ipairs(lines) do
        local key = LineResolver.getLineCooldownKey(line)
        if key and cooldownTable[key] ~= nil then
            cooldownTable[key] = nil
            cleared = cleared + 1
        end
    end
    if cleared > 0 and lineCooldownStore then
        lineCooldownStore:set("entries", cooldownTable)
    end
    return cleared
end








function LineResolver.pickAvailableLine(candidates, opts)
    if opts and opts.cooldown == "session" then
        if #candidates == 0 then return nil end
        return candidates[math.random(#candidates)]
    end
    local available = {}
    for _, line in ipairs(candidates) do
        if not LineResolver.isLineOnCooldown(line) then
            table.insert(available, line)
        end
    end
    if #available == 0 then
        if #candidates == 0 then return nil end


        local oldest, exhausted = nil, {}
        local history = getLineCooldownTable()
        for _, line in ipairs(candidates) do
            local key = LineResolver.getLineCooldownKey(line)
            local playedAt = key and history[key] or -math.huge
            if oldest == nil or playedAt < oldest then
                oldest, exhausted = playedAt, { line }
            elseif playedAt == oldest then
                exhausted[#exhausted + 1] = line
            end
        end
        local forced = exhausted[math.random(#exhausted)]
        LineResolver.setLineCooldown(forced)
        return forced
    end
    local picked = available[math.random(#available)]
    LineResolver.setLineCooldown(picked)
    return picked
end

function LineResolver.buildConversationLineData(conv, speaker, line, lineId)
    if not line then return nil end
    local speakerRole = (speaker == conv.initiator) and "initiator" or "receiver"
    local duration = 2.0
    local file = nil
    local voicePathResolved = false

    if VoiceManager then
        local wantPath = true
        local audioEnabled = settingsGroup:get("02_AudioEnabled")
        if audioEnabled == false then
            wantPath = false
        end
        local d, path, resolved = VoiceManager.resolveVoice(speaker, line.id, line.text, wantPath)
        if type(d) == "number" then duration = d end
        file = path
        voicePathResolved = resolved == true

    end

    local animSpec = LineResolver.resolveAnimationSpec(line, "talk")

    return {
        audioId = line.id,
        text = line.text,
        subtitleText = line.subtitleText or line.text,
        speakerRole = speakerRole,
        duration = duration,
        lineId = lineId,
        animation = animSpec,
        file = file,
        voicePathResolved = voicePathResolved,
    }
end

return LineResolver
