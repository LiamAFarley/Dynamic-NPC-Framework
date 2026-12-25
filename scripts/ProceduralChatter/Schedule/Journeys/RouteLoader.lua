
local vfs = require('openmw.vfs')
local json = require('scripts.ProceduralChatter.lib.json')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local Loader = {}
local cache = {}
local prefix = 'scripts/ProceduralChatter/Data/Journeys/'

function Loader.get(id)
    assert(type(id) == 'string' and id:match('^[%w_-]+$'), 'invalid journey route id')
    if cache[id] then return cache[id].route, cache[id].reason end
    local path = prefix .. id .. '.json'
    local file = vfs.open(path)
    if not file then return nil, 'route_unavailable' end
    local content = file:read('*a')
    file:close()
    local ok, route = json.tryDecode(content)
    if not ok then return nil, 'route_json_invalid' end

    local valid, reason = pcall(function()
        if route.schemaVersion == 3 then route = Rules.expandPath(route) end
        Rules.validateRoute(route)
    end)
    cache[id] = valid and {route = route} or {reason = 'route_invalid: ' .. tostring(reason)}
    return cache[id].route, cache[id].reason
end

function Loader.resetRuntimeState() cache = {} end
return Loader
