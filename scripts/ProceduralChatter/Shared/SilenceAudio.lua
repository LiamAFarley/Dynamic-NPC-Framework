
local vfs = require('openmw.vfs')
local durations = { 2, 4, 6, 8, 10, 12, 14, 16, 18, 20 }
local paths = {}
local SilenceAudio = {}
function SilenceAudio.getFile(duration)
    local best = durations[1]
    local bestDiff = math.abs(best - duration)
    for _, value in ipairs(durations) do
        local diff = math.abs(value - duration)
        if diff < bestDiff then best, bestDiff = value, diff end
    end
    if paths[best] == nil then
        local path = 'Sound/Vo/ProceduralChatter/Silence/silent_' .. string.format('%02d', best) .. '.mp3'
        paths[best] = vfs.fileExists(path) and path or false
    end
    return paths[best] or nil
end
return SilenceAudio
