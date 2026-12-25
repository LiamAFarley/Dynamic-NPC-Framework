








local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")

local SoundRegistryLoader = {}

local PREFIX = "scripts/proceduralchatter/data/sounddata/"

local loaded = false
local Registry = {}

local function mergeFile(data)
    for id, entry in pairs(data) do
        if type(entry) == "table" and entry.file then
            Registry[id] = {
                id = id,
                file = entry.file,
                duration = tonumber(entry.duration),
                playback = entry.playback or "sound",
                text = entry.text,
                source = entry.source,
            }
        end
    end
end

local function ensureLoaded()
    if loaded then return end


    JsonMergeLoader.scan(PREFIX, mergeFile)
    if next(Registry) ~= nil then
        loaded = true
    end
end


function SoundRegistryLoader.get(id)
    if not id then return nil end
    ensureLoaded()
    return Registry[id]
end


function SoundRegistryLoader.isReady()
    return loaded
end


function SoundRegistryLoader.all()
    ensureLoaded()
    return Registry
end


function SoundRegistryLoader.reset()
    Registry = {}
    loaded = false
end

return SoundRegistryLoader
