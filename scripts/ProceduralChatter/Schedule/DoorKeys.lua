










local core = require('openmw.core')
local storage = require('openmw.storage')
local types = require('openmw.types')
local world = require('openmw.world')

local DoorAccess = require('scripts.ProceduralChatter.Shared.DoorAccess')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local CellIdentity = require('scripts.ProceduralChatter.Shared.CellIdentity')

local DoorKeys = {}

local RELOCK_AFTER = 60

local RELOCK_CLEAR = 200

local RETRY = 1
local SECTION = DoorAccess.RELOCK_SECTION

local wakeAt = 0

function DoorKeys.isEntitled(actor)

    return require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').isAuthored(actor.recordId)
end

local function doorKey(door)
    return tostring(door.id)
end

local function relocks()
    return storage.globalSection(SECTION)
end


function DoorKeys.canPass(actor, door)
    if DoorAccess.actorCanPass(actor, door) then return true end
    return DoorKeys.isEntitled(actor)
end



function DoorKeys.canPassRecorded(actor, locked, keyId)
    if not locked then return true end
    if keyId and types.Actor.inventory(actor):countOf(keyId) > 0 then return true end
    return DoorKeys.isEntitled(actor)
end





function DoorKeys.provision(actor, doors)
    local entitled = DoorKeys.isEntitled(actor)
    local now = core.getSimulationTime()
    for _, door in ipairs(doors) do
        if types.Door.isTeleport(door) then goto continue end
        if not (entitled or DoorAccess.holdsKey(actor, door)) then goto continue end
        local held = relocks():getCopy(doorKey(door))
        if held then

            if entitled and types.Lockable.isLocked(door) then types.Lockable.unlock(door) end
            held.needAt = now
            relocks():set(doorKey(door), held)
            wakeAt = math.min(wakeAt, now + RELOCK_AFTER)
        elseif types.Lockable.isLocked(door) then
            relocks():set(doorKey(door), { level = types.Lockable.getLockLevel(door), needAt = now,
                cell = CellIdentity.key(door.cell) })
            wakeAt = math.min(wakeAt, now + RELOCK_AFTER)
            if entitled then types.Lockable.unlock(door) end
            PCLog.info("[DoorKeys] %s door=%s %s for npc=%s", entitled and "unlocked" or "key walk through",
                tostring(door.recordId), doorKey(door), tostring(actor.recordId))
        end
        ::continue::
    end
end


function DoorKeys.onRequest(data)
    local actor, door = data.npc, data.door
    if not (data.walk and actor and actor:isValid() and door and door:isValid()) then return end
    if not types.Door.objectIsInstance(door) then return end
    DoorKeys.provision(actor, { door })
end


function DoorKeys.onEntitlementQuery(data)
    local actor = data and data.npc
    if not (actor and actor:isValid()) then return end
    actor:sendEvent('PC_DoorEntitlement', { entitled = DoorKeys.isEntitled(actor) })
end

local function leafLength(door)
    local half = door:getBoundingBox().halfSize
    return 2 * math.sqrt(half.x * half.x + half.y * half.y)
end



local function inUse(door)
    local pos = door.position
    local reach = not types.Door.isClosed(door) and leafLength(door) or 0
    for _, actor in ipairs(world.activeActors) do
        if actor.cell == door.cell then
            local offset = actor.position - pos
            local near = types.Actor.getCurrentSpeed(actor) > 0 and RELOCK_CLEAR or reach
            if near > 0 and math.abs(offset.z) < RELOCK_CLEAR
                and offset.x * offset.x + offset.y * offset.y < near * near then
                return true
            end
        end
    end
    return false
end

local BODY = 22



local function wouldHit(door, walker)
    local leaf = door:getBoundingBox().center - door.position
    local shut = door.startingRotation * door.rotation:inverse() * leaf
    local function side(a, b) return a.x * b.y - a.y * b.x end
    local way, reach = side(leaf, shut), leafLength(door)
    local inDoorway = -BODY * math.abs(way) * math.sqrt(shut.x * shut.x + shut.y * shut.y)
    for _, actor in ipairs(world.activeActors) do
        local offset = actor.position - door.position
        if actor ~= walker and actor.cell == door.cell and math.abs(offset.z) < RELOCK_CLEAR
            and offset.x * offset.x + offset.y * offset.y < reach * reach
            and side(leaf, offset) * way >= 0 and side(offset, shut) * way >= inDoorway then
            return true
        end
    end
    return false
end


function DoorKeys.onShut(data)
    local npc, door = data.npc, data.door
    if not (npc:isValid() and door:isValid() and types.Door.isOpen(door)) then return end
    if npc.cell ~= door.cell or wouldHit(door, npc) then return end
    types.Door.activateDoor(door, false)
    PCLog.info("[DoorKeys] shut door=%s %s, its leaf stood in the way of npc=%s", tostring(door.recordId), doorKey(door),
        tostring(npc.recordId))
end


function DoorKeys.onUpdate(now)
    if now < wakeAt then return end
    local nextAt = math.huge
    local section = relocks()
    for id, entry in pairs(section:asTable()) do
        local door = world.getObjectByFormId("FormId:" .. id:gsub("^FormId:", ""))
        local due = (tonumber(entry.needAt) or 0) + RELOCK_AFTER
        if not (door and door:isValid()) then

        elseif now < due then
            nextAt = math.min(nextAt, due)
        elseif inUse(door) then
            nextAt = now + RETRY
        elseif types.Door.isClosed(door) then
            types.Lockable.lock(door, tonumber(entry.level))
            section:set(id, nil)
            PCLog.info("[DoorKeys] re-locked door=%s %s level=%s", tostring(door.recordId), id,
                tostring(entry.level))
        else

            if types.Door.isOpen(door) then types.Door.activateDoor(door, false) end
            nextAt = now + RETRY
        end
    end
    wakeAt = nextAt
end



function DoorKeys.lockAll(load, atOnce)
    local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
    local allLocked = true
    for id, entry in pairs(relocks():asTable()) do
        load(entry.cell)
        local door = world.getObjectByFormId("FormId:" .. id:gsub("^FormId:", ""))
        if not (door and door:isValid()) then
            PCLog.warn("[DoorKeys] door %s in \"%s\" is not to be found and stays unlocked", id, tostring(entry.cell))
        elseif types.Door.isClosed(door) or atOnce or not Observation.isCellLoaded(CellIdentity.key(door.cell)) then
            types.Lockable.lock(door, tonumber(entry.level))
            relocks():set(id, nil)
        else
            if types.Door.isOpen(door) then types.Door.activateDoor(door, false) end
            allLocked = false
        end
    end
    return allLocked
end


function DoorKeys.onPlayerCell()
    wakeAt = 0
end

function DoorKeys.resetRuntimeState()
    wakeAt = 0
end

return DoorKeys
