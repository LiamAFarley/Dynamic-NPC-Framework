






local vfs = require('openmw.vfs')
local SoundRegistryLoader = require("scripts.ProceduralChatter.Data.Loaders.SoundRegistryLoader")

local SoundResolver = {}

local resolveCache = {}
local logged = {}

local function logOnce(id, message)
    if logged[id] then return end
    logged[id] = true
    print(string.format("[SoundResolver] %s (%s)", message, tostring(id)))
end




function SoundResolver.get(id)
    if not id then return nil end
    local cached = resolveCache[id]
    if cached ~= nil then
        return cached or nil
    end
    local entry = SoundRegistryLoader.get(id)
    if not entry or not entry.file then


        if SoundRegistryLoader.isReady() then
            resolveCache[id] = false
        end
        return nil
    end
    local exists = vfs.fileExists(entry.file)
    if not exists and entry.file:lower():sub(-4) ~= ".mp3" then

        exists = vfs.fileExists(entry.file .. ".mp3")
        if exists then entry.file = entry.file .. ".mp3" end
    end
    if not exists then


        logOnce(id, "registered sound file missing from the VFS")
        return nil
    end
    local resolved = {
        id = entry.id,
        file = entry.file,
        duration = entry.duration,
        playback = entry.playback or "sound",
        text = entry.text,
        source = entry.source,
        resolved = true,
    }
    resolveCache[id] = resolved
    return resolved
end

function SoundResolver.reset()
    resolveCache = {}
    logged = {}
end

return SoundResolver
