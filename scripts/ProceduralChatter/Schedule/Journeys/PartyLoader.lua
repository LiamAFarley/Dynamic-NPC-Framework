


local vfs = require('openmw.vfs')
local json = require('scripts.ProceduralChatter.lib.json')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Loader = {}
local cache = {}

local function read(folder)
    if cache[folder] then return cache[folder] end
    local out, seen = {}, {}
    for path in vfs.pathsWithPrefix('scripts/ProceduralChatter/Data/Journeys/' .. folder .. '/') do
        if path:lower():match('%.json$') then
            local file = vfs.open(path)
            local content = file:read('*a')
            file:close()
            local ok, data = json.tryDecode(content)
            local id = ok and type(data) == 'table' and tostring(data.id) or nil
            if not id then
                PCLog.warn('[Journey] %s is not valid JSON', path)
            elseif seen[id] then
                PCLog.warn('[Journey] %s ignored: id %s is taken by %s', path, id, seen[id])
            else
                seen[id] = path
                out[#out + 1] = data
            end
        end
    end
    cache[folder] = out
    return out
end

function Loader.parties() return read('Parties') end
function Loader.roaming() return read('Roaming') end


function Loader.design(id)
    for _, file in ipairs(read('Made')) do
        if file.designs[id] then return file.designs[id], file end
    end
    return nil
end

function Loader.resetRuntimeState() cache = {} end

return Loader
