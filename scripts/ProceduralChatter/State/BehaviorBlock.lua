


local storage = require('openmw.storage')
local async = require('openmw.async')
local section = storage.globalSection('PC_BehaviorBlocks')
local immediate = {}


local published = {}
section:subscribe(async:callback(function(_, key)
    if key then published[key] = nil else published = {} end
end))
local Block = {}

function Block.isBlocked(npcId)
    if not npcId then return false end
    local id = tostring(npcId)
    if immediate[id] ~= nil then return true end
    local blocked = published[id]
    if blocked == nil then
        blocked = section:get(id) == true
        published[id] = blocked
    end
    return blocked
end


function Block.hasReason(npcId, reason)
    if not Block.isBlocked(npcId) then return false end
    local here = immediate[tostring(npcId)]
    return here ~= nil and here[reason] == true or Block.getReasons(npcId)[reason] == true
end

function Block.setImmediate(npcId, reason, held)
    local id = tostring(npcId)
    local reasons = immediate[id] or {}
    reasons[reason] = held and true or nil
    immediate[id] = next(reasons) and reasons or nil
end

function Block.resetLocal()
    immediate = {}
end



function Block.getReasons(npcId)
    return section:getCopy(tostring(npcId) .. '|reasons') or {}
end

function Block.setReason(npcId, reason, held)
    local id = tostring(npcId)
    local reasons = Block.getReasons(id)
    local before = reasons[reason] == true
    if before == held then return false end
    reasons[reason] = held and true or nil
    section:set(id .. '|reasons', next(reasons) and reasons or nil)
    section:set(id, next(reasons) and true or nil)
    return true
end

function Block.resetGlobal()
    section:reset()
    Block.resetLocal()
end

return Block
