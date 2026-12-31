
local vfs = require('openmw.vfs')
local json = require('scripts.ProceduralChatter.lib.json')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local Loader = {}
local cache = {}

local decoded = {}
local prefix = 'scripts/ProceduralChatter/Data/Journeys/'


function Loader.sliceId(id, from, step)
    return string.format('%s#%d%s', id, from, step > 0 and '+' or '-')
end

local function read(id)
    assert(type(id) == 'string' and id:match('^[%w_-]+$'), 'invalid journey route id')
    local file = vfs.open(prefix .. id .. '.json')
    if not file then return nil, 'route_unavailable' end
    local content = file:read('*a')
    file:close()
    local ok, route = json.tryDecode(content)
    if not ok or type(route) ~= 'table' then return nil, 'route_json_invalid' end
    return route
end

function Loader.get(id)
    if cache[id] then return cache[id].route, cache[id].reason end
    local whole, from, direction = id:match('^([%w_-]+)#(%d+)([+-])$')
    if whole then
        local route, reason = Loader.get(whole)
        if not route then return nil, reason end
        cache[id] = {route = Rules.slice(route, tonumber(from), direction == '+' and 1 or -1)}
        return cache[id].route
    end
    local route, unread = decoded[id], nil
    decoded[id] = nil
    if not route then route, unread = read(id) end
    if not route then return nil, unread end

    local valid, reason = pcall(function()
        if route.schemaVersion == 3 then route = Rules.expandPath(route) end
        Rules.validateRoute(route)
    end)
    cache[id] = valid and {route = route} or {reason = 'route_invalid: ' .. tostring(reason)}
    return cache[id].route, cache[id].reason
end


function Loader.prepare(id)
    if cache[id] then return true end
    if decoded[id] then
        Loader.get(id)
        return true
    end
    decoded[id] = read(id)
    return decoded[id] == nil
end


function Loader.forget(id)
    cache[id], decoded[id] = nil, nil
end

function Loader.resetRuntimeState() cache, decoded = {}, {} end
return Loader
