



local storage = require('openmw.storage')
local types = require('openmw.types')

local DoorAccess = {}

DoorAccess.RELOCK_SECTION = 'PC_DoorRelocks'



function DoorAccess.awaitingRelock(door)
    return storage.globalSection(DoorAccess.RELOCK_SECTION):get(tostring(door.id)) ~= nil
end

function DoorAccess.isLocked(door)
    return types.Lockable.isLocked(door) == true or DoorAccess.awaitingRelock(door)
end

function DoorAccess.holdsKey(actor, door)
    local key = types.Lockable.getKeyRecord(door)
    return key ~= nil and types.Actor.inventory(actor):countOf(key.id) > 0
end


function DoorAccess.actorCanPass(actor, door)
    if not DoorAccess.isLocked(door) then return true end
    return DoorAccess.holdsKey(actor, door)
end

return DoorAccess
