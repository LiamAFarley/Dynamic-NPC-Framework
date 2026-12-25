
local vfs = require('openmw.vfs')
local json = require('scripts.ProceduralChatter.lib.json')
local Config = require('scripts.ProceduralChatter.Data.Config.FurnitureGeometryConfig')
local Loader = {}

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function vector(value)
    return type(value) == 'table' and finite(value.x) and finite(value.y) and finite(value.z)
end

function Loader.validate(row)
    if type(row) ~= 'table' or type(row.profileId) ~= 'string' or type(row.model) ~= 'string'
        or (row.interactionType ~= 'sit' and row.interactionType ~= 'sleep')
        or (row.facingPolicy ~= 'fixed' and row.facingPolicy ~= 'free' and row.facingPolicy ~= 'two_sided')
        or type(row.slots) ~= 'table' or #row.slots == 0 then return false end
    local ids = {}
    for _, slot in ipairs(row.slots) do
        if type(slot.slotId) ~= 'string' or ids[slot.slotId] or not vector(slot.root)
            or not finite(slot.yaw) then return false end
        ids[slot.slotId] = true
        if row.interactionType == 'sleep' and not vector(slot.support) then return false end
        if row.facingPolicy ~= 'fixed' and (not vector(slot.anchor) or not vector(slot.poseDelta)) then
            return false
        end
    end
    return true
end

function Loader.load()
    local map = { sit = {}, sleep = {} }
    local path = 'scripts/ProceduralChatter/Data/Furniture/Generated/solver-profiles.json'
    local stream = vfs.open(path)
    if not stream then return map end
    local contents = tostring(stream:read('*all'))
    stream:close()
    local ok, payload = json.tryDecode(contents)
    if not ok or type(payload) ~= 'table' or payload.contractVersion ~= Config.contractVersion
        or type(payload.profiles) ~= 'table' then
        print('[AuthoredFurniture] rejected dataset: ' .. path)
        return map
    end
    local count = 0
    for _, row in ipairs(payload.profiles) do
        if Loader.validate(row) then
            map[row.interactionType][row.model:lower():gsub('\\', '/')] = row
            count = count + 1
        else
            print('[AuthoredFurniture] rejected row: ' .. tostring(row.profileId))
        end
    end
    print(string.format('[AuthoredFurniture] loaded=%d sit=%s sleep=%s', count,
        Config.mode('sit'), Config.mode('sleep')))
    return map
end

return Loader
