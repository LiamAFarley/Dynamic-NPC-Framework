

local VoiceManager = {}
local vfs = require("openmw.vfs")


local BasePath = "Sound/Vo"

local getSilenceFile = require("scripts.ProceduralChatter.Shared.SilenceAudio").getFile



local types = require("openmw.types")

local VoiceDataLoader = require("scripts.ProceduralChatter.Data.Loaders.VoiceDataLoader")
local SoundResolver = require("scripts.ProceduralChatter.Shared.SoundResolver")
local VoiceData = VoiceDataLoader.getVoiceData()

require("scripts.ProceduralChatter.Data.Loaders.SoundRegistryLoader").all()


local RaceBindings = {}
local function loadRaceBindings()
    local json = require("scripts.ProceduralChatter.lib.json")
    local path = "scripts/ProceduralChatter/Data/Dialogue/VoiceRaceBindings.json"
    local stream = vfs.open(path)
    if not stream then
        print("[VoiceManager] No VoiceRaceBindings.json found; using built-in races only.")
        return
    end
    local chunks = {}
    for line in stream:lines() do
        chunks[#chunks + 1] = line .. "\n"
    end
    stream:close()
    if #chunks == 0 then
        print("[VoiceManager] VoiceRaceBindings.json empty or unreadable.")
        return
    end
    local text = table.concat(chunks)
    local decodeOk, data = json.tryDecode(text)
    if decodeOk and type(data) == "table" then
        RaceBindings = data
        local count = 0
        for _ in pairs(RaceBindings) do count = count + 1 end
        print(string.format("[VoiceManager] Loaded %d race voice bindings.", count))
    else
        print("[VoiceManager] Failed to parse VoiceRaceBindings.json.")
    end
end
loadRaceBindings()





local raceMapCache = {}
local pathCache = {}
local durationCache = {}

local function normalizeRace(race)
    if not race or race == "" then
        return ""
    end
    return string.lower(tostring(race)):gsub("%s+", "")
end

local function getMappedRace(race)
    local normalized = normalizeRace(race)
    if normalized == "" then
        return ""
    end
    local cached = raceMapCache[normalized]
    if cached ~= nil then
        return cached
    end

    local mapped = normalized

    if VoiceData[normalized] then
        mapped = normalized
    else

        local bound = RaceBindings[normalized]
        if bound then
            local boundMapped = normalizeRace(bound)
            if boundMapped ~= "" and VoiceData[boundMapped] then
                mapped = boundMapped
            end
        else

            local parts = {}
            for part in string.gmatch(normalized, "[^_]+") do
                table.insert(parts, part)
            end
            if #parts > 1 then
                for i = 2, #parts do
                    local suffix = table.concat(parts, "_", i)
                    if VoiceData[suffix] then
                        mapped = suffix
                        break
                    end
                    if RaceBindings[suffix] then
                        local boundMapped = normalizeRace(RaceBindings[suffix])
                        if boundMapped ~= "" and VoiceData[boundMapped] then
                            mapped = boundMapped
                            break
                        end
                    end
                end
            end
        end
    end

    raceMapCache[normalized] = mapped
    return mapped
end

local function voiceCacheKey(mappedRace, gender, audioId)
    return tostring(mappedRace) .. "|" .. tostring(gender) .. "|" .. tostring(audioId)
end


local function resolveActorProfile(npc)
    local record = types.NPC.record(npc)
    if not record then return "", "m" end
    local mapped = getMappedRace(record.race)
    local gender = record.isMale and "m" or "f"
    return mapped, gender
end

local function estimateDurationFromText(text)
    if text then
        return (#text * 0.085) + 0.5
    end
    return 3.0
end

local function probeVoicePath(mappedRace, gender, audioId)
    local path_mp3 = string.format("%s/ProceduralChatter/%s/%s/%s.mp3", BasePath, mappedRace, gender, audioId)
    local path_wav = string.format("%s/ProceduralChatter/%s/%s/%s.wav", BasePath, mappedRace, gender, audioId)

    if vfs.fileExists(path_mp3) then
        return path_mp3
    elseif vfs.fileExists(path_wav) then
        return path_wav
    end

    local dc_mp3 = string.format("%s/ProceduralChatter_DC/%s/%s/%s.mp3", BasePath, mappedRace, gender, audioId)
    local dc_wav = string.format("%s/ProceduralChatter_DC/%s/%s/%s.wav", BasePath, mappedRace, gender, audioId)

    if vfs.fileExists(dc_mp3) then
        return dc_mp3
    elseif vfs.fileExists(dc_wav) then
        return dc_wav
    end

    return nil, path_mp3
end




function VoiceManager.resolveVoice(npc, audioId, text, wantPath)
    if not audioId then
        return 0, nil, false
    end




    local registered = SoundResolver.get(audioId)
    if registered and registered.playback == "say" then
        local duration = registered.duration or estimateDurationFromText(text or registered.text)
        if wantPath == false then
            return duration, nil, false
        end
        return duration, registered.file, true
    end

    local mappedRace, gender = resolveActorProfile(npc)
    local key = voiceCacheKey(mappedRace, gender, audioId)


    local cachedDur = durationCache[key]
    local duration
    if cachedDur == nil then
        if mappedRace == "" then
            durationCache[key] = false
            print(string.format("[ProceduralChatter] Warning: NPC has no race; cannot resolve voice duration for '%s'",
                tostring(audioId)))
            duration = estimateDurationFromText(text)
            if text then
                print(string.format("[ProceduralChatter] Fallback duration (no race): %.2fs (Len: %d)", duration, #text))
            end
        elseif VoiceData[mappedRace] and VoiceData[mappedRace][gender] and VoiceData[mappedRace][gender][audioId] then
            duration = VoiceData[mappedRace][gender][audioId]
            durationCache[key] = duration
            print(string.format("[DEBUG] VoiceManager found duration for %s (%s/%s): %.3fs", audioId, mappedRace, gender, duration))
        else
            durationCache[key] = false
            print(string.format("[ProceduralChatter] WARNING: Duration MISSING for '%s' (Race: '%s', Gender: '%s')", audioId,
                tostring(mappedRace), tostring(gender)))
            if not VoiceData[mappedRace] then
                print(string.format("DEBUG: VoiceData['%s'] is NIL. Available races:", mappedRace))
                local raceList = {}
                for k, _ in pairs(VoiceData) do table.insert(raceList, k) end
                print(table.concat(raceList, ", "))
            elseif not VoiceData[mappedRace][gender] then
                print(string.format("DEBUG: VoiceData['%s']['%s'] is NIL.", mappedRace, gender))
            else
                print(string.format("DEBUG: Entry missing in VoiceData['%s']['%s']. Checking simplified ID match...", mappedRace,
                    gender))
            end
            duration = estimateDurationFromText(text)
            if text then
                print(string.format("[ProceduralChatter] Fallback duration: %.2fs (Len: %d)", duration, #text))
            end
        end
    elseif cachedDur == false then
        duration = estimateDurationFromText(text)
    else
        duration = cachedDur
    end

    if wantPath == false then
        return duration, nil, false
    end


    local cachedPath = pathCache[key]
    if cachedPath == nil then
        if mappedRace == "" then
            pathCache[key] = false
            print(string.format("[ProceduralChatter] Warning: NPC has no race; cannot resolve voice path for '%s'",
                tostring(audioId)))
            return duration, nil, true
        end
        local found, probeHint = probeVoicePath(mappedRace, gender, audioId)
        if found then
            pathCache[key] = found
            return duration, found, true
        end
        pathCache[key] = false
        print(string.format("[ProceduralChatter] Warning: Voice file missing: %s (.mp3/.wav)",
            tostring(probeHint)))
        return duration, nil, true
    elseif cachedPath == false then
        return duration, nil, true
    else
        return duration, cachedPath, true
    end
end

local storage = require("openmw.storage")



local function getSettingsGeneral()
    return storage.playerSection("01_Settings_Chatter_General")
end



local localSelf = require("scripts.ProceduralChatter.Shared.Context").self



function VoiceManager.playVoice(npc, text, race, gender, audioId, opts)
    opts = opts or {}
    if localSelf and require("openmw.interfaces").UI.getMode() == "Dialogue" then return end
    local settingsGeneral = getSettingsGeneral()
    local audioEnabled = settingsGeneral and settingsGeneral:get("02_AudioEnabled")
    if audioEnabled == nil then audioEnabled = true end

    local duration = opts.duration
    local path = nil
    local pathResolved = opts.voicePathResolved == true

    if pathResolved then
        path = opts.file
    elseif audioEnabled then

        local d, p, resolved = VoiceManager.resolveVoice(npc, audioId, text, true)
        if type(duration) ~= "number" then duration = d end
        path = p
        pathResolved = resolved
    else

        if type(duration) ~= "number" then
            duration = VoiceManager.resolveVoice(npc, audioId, text, false)
        end
    end

    if type(duration) ~= "number" then
        duration = estimateDurationFromText(text)
    end

    local mode = (settingsGeneral and settingsGeneral:get("04_SubtitleMode")) or "Floating"


    if mode == "Floating" or mode == "Both" then
        if localSelf then
            localSelf:sendEvent("ProceduralChatter_ShowSubtitle", {
                actor = npc,
                text = text,
                duration = duration
            })
        end
    end


    local subtitleText = text
    if mode == "Floating" or mode == "None" then
        subtitleText = ""
    end

    local fileToPlay = nil
    if path and audioEnabled then
        fileToPlay = path
    elseif mode == "Regular" or mode == "Both" then


        fileToPlay = getSilenceFile(duration)
    end

    if fileToPlay then
        npc:sendEvent("PC_Say", { file = fileToPlay, text = subtitleText })
    elseif mode == "Regular" or mode == "Both" then
        print("[ProceduralChatter] Text-Only Mode: Standard subtitles skipped (Requires Audio). Use Floating Subtitles.")
    end
    return true
end

return VoiceManager
