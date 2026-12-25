


local storage = require('openmw.storage')
local section = storage.globalSection('PC_WaitRuntime')
local readSection = require('scripts.ProceduralChatter.Shared.FrameMemo').getter(section)
local holdKeys = {}
local Wait = {}
function Wait.sameValue(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= 'table' then return a == b end
    for k, v in pairs(a) do if not Wait.sameValue(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
function Wait.isHolding(npcId)
    if readSection('holding') == true then return true end
    if npcId == nil then return false end
    local id = tostring(npcId)
    local key = holdKeys[id]
    if not key then
        key = 'hold:' .. id
        holdKeys[id] = key
    end
    return readSection(key) == true
end
function Wait.token() return section:get('token') end
function Wait.begin(token)
    section:set('token', token)
    section:set('holding', true)
end
function Wait.finish() section:set('holding', false) end
function Wait.holdActor(npcId, active)
    section:set('hold:' .. tostring(npcId), active and true or nil)
end
function Wait.resetRuntimeState()
    section:setLifeTime(storage.LIFE_TIME.Temporary)
    section:reset()
end
return Wait
