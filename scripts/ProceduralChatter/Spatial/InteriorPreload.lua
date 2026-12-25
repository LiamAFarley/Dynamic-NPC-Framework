














local core = require('openmw.core')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local types = require('openmw.types')
local util = require('openmw.util')
local world = require('openmw.world')

local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local SpatialBakeStore = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
local SpatialCounters = require('scripts.ProceduralChatter.Spatial.SpatialCounters')
local SpatialIdentity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local SpatialPlacementResolver = require('scripts.ProceduralChatter.Spatial.SpatialPlacementResolver')

local InteriorPreload = {}

InteriorPreload.BUDGET_SECONDS = 0.001
InteriorPreload.SETTLE_FRAMES = 2
InteriorPreload.RECIPROCAL_RADIUS = 512

local queue = {}
local queued = {}
local resolved = {}
local sourceSeen = {}
local exitMemo = {}
local handles = {}
local liveLogged = {}
local seq = 0
local lastPlayerCell = false
local settleFrames = 0

local function count(name)
    if SpatialCounters.isEnabled() then SpatialCounters.add(name, 1) end
end

local function epoch()
    return SpatialPlacementResolver.currentEpoch()
end

local function lowerKey(key)
    return key and string.lower(key) or nil
end

local function spaceOf(cell)
    if cell.isExterior then return 'exterior' end
    return lowerKey(ScheduleUtils.cellIdentity(cell))
end

local function playerFrame()
    local player = world.players[1]
    local cell = player and player.cell
    return player, cell
end

local function hasScanRow(key)
    local lower = lowerKey(key)
    local memo = exitMemo[lower]
    if memo and memo.epoch == epoch() and memo.row then return true end
    local row = SpatialBakeStore.getInterior(key)
    if not row then return false end
    exitMemo[lower] = { epoch = epoch(), exits = row.canonical.exits, row = true }
    return true
end

local function push(entry)
    local existing = queued[entry.id]
    if existing then
        if entry.depth < existing.depth then
            existing.depth, existing.pos, existing.space = entry.depth, entry.pos, entry.space
        end
        return
    end
    seq = seq + 1
    entry.seq = seq
    queued[entry.id] = entry
    queue[#queue + 1] = entry
end


local function enqueueCell(cell, depth, pos, space)
    if not cell or cell.isExterior then return end
    if Blacklist.isDestinationBlacklisted(cell.name or '', 'cache') then return end
    local key = ScheduleUtils.cellIdentity(cell)
    if not key or hasScanRow(key) then return end
    push({ id = lowerKey(key), cell = cell, key = key, depth = depth, pos = pos, space = space })
end


local function enqueueDoor(door, doorIndex, space, sourceKey)
    push({ id = tostring(door.id), door = door, doorIndex = doorIndex, key = tostring(door.id),
        depth = 0, pos = door.position, space = space, sourceKey = sourceKey })
end



local function resort()
    local player, cell = playerFrame()
    local here = cell and spaceOf(cell)
    local origin = player and player.position
    for _, entry in ipairs(queue) do
        entry.dist = (origin and entry.pos and entry.space == here) and (entry.pos - origin):length() or math.huge
    end
    table.sort(queue, function(a, b)
        if a.dist ~= b.dist then return a.dist < b.dist end
        if a.depth ~= b.depth then return a.depth < b.depth end
        return a.seq < b.seq
    end)
end

local function exitFor(door, destCell, doorIndex)
    local landing = types.Door.destPosition(door)
    if not landing then return nil end
    local rotation = types.Door.destRotation(door)
    local basis = rotation and SpatialPlacementResolver.rotationBasis(rotation)
    local destKey = ScheduleUtils.cellIdentity(destCell)
    local locked = types.Lockable.isLocked(door)
    local keyRecord = locked and types.Lockable.getKeyRecord(door) or nil
    local pos = door.position
    local exit = {
        id = tostring(door.id),
        x = pos.x, y = pos.y, z = pos.z,
        dest = destKey,
        ext = destCell.isExterior == true or nil,
        name = destCell.name ~= destKey and destCell.name or nil,
        lx = landing.x, ly = landing.y, lz = landing.z,
        yaw = basis and basis.yaw or nil,
        seq = doorIndex,
        locked = locked or nil,
        key = keyRecord and keyRecord.id or nil,
    }
    return exit, { _door = door, _pos = pos, _landing = landing, _rot = rotation, _destCell = destCell }
end

local function plainCopy(exit)
    local out = {}
    for k, v in pairs(exit) do
        if type(k) ~= 'string' or k:sub(1, 1) ~= '_' then out[k] = v end
    end
    return out
end


local function recordDoorRoute(door, doorIndex, destCell)
    local DestinationResolver = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
    if DestinationResolver.recordDoorRoute(door, doorIndex) then
        require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane')
            .onDoorRow(ScheduleUtils.cellIdentity(destCell))
    end
end


local function inboundDoors(key)
    local inbound = {}
    local active = epoch()
    for _, row in ipairs(SpatialBakeStore.listDoorsTo(key, 256).rows) do
        local door = row.canonical and row.canonical.door
        local source, landing = door and door.sourcePosition, door and door.destinationPosition
        if row.epoch == active and source and landing and SpatialIdentity.cellKeyIsExterior(row.cellKey) then
            inbound[#inbound + 1] = {
                cellKey = row.cellKey,
                source = util.vector3(source.x, source.y, source.z),
                landing = util.vector3(landing.x, landing.y, landing.z),
            }
        end
    end
    return inbound
end




local function knownExterior(door, inbound)
    if not inbound[1] then return nil end
    local landing = types.Door.destPosition(door)
    if not landing then return nil end
    local radius = InteriorPreload.RECIPROCAL_RADIUS
    for _, known in ipairs(inbound) do
        if (known.source - landing):length() <= radius and (known.landing - door.position):length() <= radius then
            local gx, gy = ScheduleUtils.parseExteriorGridIdentity(known.cellKey)
            if gx then
                count('interior.exit.known_exterior')
                return world.getExteriorCell(gx, gy)
            end
        end
    end
    return nil
end



local function scan(cell, depth)
    local key = ScheduleUtils.cellIdentity(cell)
    local lower = lowerKey(key)
    local wasLoaded = cell.hasBeenLoaded == true
    local maxLegs = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain').MAX_LEGS
    local inbound = inboundDoors(key)
    local exits, plain, npcs = {}, {}, {}
    local doorIndex = 0
    local tWalk = FrameTiming.mark()
    local all = cell:getAll()
    FrameTiming.part("walk.InteriorPreload.scan", tWalk)
    if WorkCounters.on then WorkCounters.walk("InteriorPreload.scan", cell, nil, #all) end
    for _, obj in ipairs(all) do
        local objType = obj.type
        if objType == types.Door then
            doorIndex = doorIndex + 1
            local destCell = types.Door.isTeleport(obj)
                and (knownExterior(obj, inbound) or types.Door.destCell(obj)) or nil
            if destCell then
                local exit, live = exitFor(obj, destCell, doorIndex)
                if exit then
                    plain[#plain + 1] = exit
                    local full = plainCopy(exit)
                    for k, v in pairs(live) do full[k] = v end
                    exits[#exits + 1] = full
                    handles[exit.id] = obj
                    if not destCell.isExterior then
                        recordDoorRoute(obj, doorIndex, destCell)
                        if depth + 1 < maxLegs then enqueueCell(destCell, depth + 1, obj.position, lower) end
                    end
                end
            end
        elseif objType == types.NPC then
            npcs[#npcs + 1] = { id = tostring(obj.id), recordId = string.lower(tostring(obj.recordId or '')) }
        end
    end
    local stored = SpatialBakeStore.putInterior(key, { exits = plain, npcs = npcs }) ~= nil
    exitMemo[lower] = { epoch = epoch(), exits = exits, row = stored }
    count('interior.scan')
    count(wasLoaded and 'interior.scan.loaded' or 'interior.scan.cold')
    PCLog.debug('[InteriorPreload] scanned cell=%s depth=%d exits=%d npcs=%d cold=%s stored=%s',
        tostring(key), depth, #exits, #npcs, tostring(not wasLoaded), tostring(stored))
    return exits
end



local function knownDestinations(source, key)
    local known = {}
    if source.isExterior then
        local active = epoch()
        local version = SpatialBakeStore.ensureMeta().resolverVersions.door
        for _, row in ipairs(SpatialBakeStore.listRows('door', key, 10000).rows) do
            local door = row.canonical and row.canonical.door
            if row.epoch == active and row.resolverVersion == version and door and door.objectId then
                known[tostring(door.objectId)] = row.canonical.destinationCellKey
            end
        end
    elseif hasScanRow(key) then
        for _, exit in ipairs(exitMemo[lowerKey(key)].exits) do
            known[exit.id] = (not exit.ext) and exit.dest or false
        end
    end
    return known
end



function InteriorPreload.onPlayerEnteredCell(cell)
    if not cell then return end
    local sources = { cell }
    local started = FrameTiming.mark()
    if cell.isExterior then
        for dx = -1, 1 do
            for dy = -1, 1 do
                if dx ~= 0 or dy ~= 0 then
                    local grid = world.getExteriorCell(cell.gridX + dx, cell.gridY + dy, cell)
                    if grid and grid.hasBeenLoaded then sources[#sources + 1] = grid end
                end
            end
        end
    end
    FrameTiming.part("preload.grids", started)
    local active = epoch()
    for _, source in ipairs(sources) do
        local key = ScheduleUtils.cellIdentity(source)
        local space = spaceOf(source)
        local seenKey = lowerKey(key)
        if seenKey and sourceSeen[seenKey] ~= active then
            sourceSeen[seenKey] = active
            if not source.isExterior then enqueueCell(source, 0, nil, space) end
            started = FrameTiming.mark()
            local known = knownDestinations(source, key)
            FrameTiming.part("preload.known", started)
            local tWalk = FrameTiming.mark()
            local doors = source:getAll(types.Door)
            FrameTiming.part("walk.InteriorPreload.onPlayerEnteredCell", tWalk)
            if WorkCounters.on then WorkCounters.walk("InteriorPreload.onPlayerEnteredCell", source, "Door", #doors) end
            started = FrameTiming.mark()
            for doorIndex, door in ipairs(doors) do
                local id = tostring(door.id)
                if types.Door.isTeleport(door) and resolved[id] ~= active then
                    local dest = known[id]
                    if dest == nil then
                        if source.isExterior then enqueueDoor(door, doorIndex, space, seenKey) end
                    elseif dest then
                        resolved[id] = active
                        if not hasScanRow(dest) then
                            enqueueCell(world.getCellByName(dest), 0, door.position, space)
                        end
                    end
                end
            end
            FrameTiming.part("preload.queue", started)
        end
    end
    started = FrameTiming.mark()
    resort()
    FrameTiming.part("preload.sort", started)
end

local function resolve(entry)
    if entry.cell then
        if not hasScanRow(entry.key) then scan(entry.cell, entry.depth) end
        return
    end
    local door = entry.door
    if not door:isValid() then
        sourceSeen[entry.sourceKey] = nil
        return
    end
    local destCell = types.Door.destCell(door)
    resolved[entry.id] = epoch()
    if not destCell or destCell.isExterior then return end
    if Blacklist.isDestinationBlacklisted(destCell.name or '', 'cache') then return end
    recordDoorRoute(door, entry.doorIndex, destCell)
    if not hasScanRow(ScheduleUtils.cellIdentity(destCell)) then scan(destCell, entry.depth) end
end



function InteriorPreload.onUpdate(waitHolding, dialogueActive)
    local _, cell = playerFrame()
    local cellKey = cell and ScheduleUtils.cellIdentity(cell) or false
    if cellKey ~= lastPlayerCell then
        lastPlayerCell = cellKey
        settleFrames = InteriorPreload.SETTLE_FRAMES
    end
    if settleFrames > 0 then
        settleFrames = settleFrames - 1
        return
    end
    if queue[1] == nil or waitHolding or dialogueActive then return end
    local started = core.getRealTime()
    repeat
        local entry = table.remove(queue, 1)
        queued[entry.id] = nil
        resolve(entry)
    until queue[1] == nil or core.getRealTime() - started >= InteriorPreload.BUDGET_SECONDS
end




function InteriorPreload.exitsFor(cellName, purpose)
    local key = ScheduleUtils.canonicalIdentityString(cellName)
    if not key or SpatialIdentity.cellKeyIsExterior(key) then return nil end
    local lower = lowerKey(key)
    local memo = exitMemo[lower]
    if memo and memo.epoch == epoch() then
        count('door.read.interior_row')
        return memo.exits
    end
    local row = SpatialBakeStore.getInterior(key)
    if row then
        exitMemo[lower] = { epoch = epoch(), exits = row.canonical.exits, row = true }
        count('door.read.interior_row')
        return row.canonical.exits
    end
    local cell = world.getCellByName(key)
    if not cell or cell.isExterior then return nil end
    count('door.live_scan.unbaked')
    if not liveLogged[lower] then
        liveLogged[lower] = true
        PCLog.debug('[InteriorPreload] live scan of unbaked interior cell=%s purpose=%s',
            tostring(key), tostring(purpose))
    end
    local exits = scan(cell, 0)
    resort()
    return exits
end

function InteriorPreload.position(exit)
    return exit._pos or util.vector3(exit.x, exit.y, exit.z)
end

function InteriorPreload.landing(exit)
    return exit._landing or util.vector3(exit.lx, exit.ly, exit.lz)
end

function InteriorPreload.landingRotation(exit)
    return exit._rot or SpatialPlacementResolver.yawRotation(exit.yaw)
end

function InteriorPreload.destName(exit)
    return exit.name or exit.dest
end


function InteriorPreload.door(exit)
    local door = exit._door or handles[exit.id]
    if door and door:isValid() then return door end
    if not tostring(exit.id):match('^0x%x+$') then return nil end
    door = world.getObjectByFormId('FormId:' .. exit.id)
    if door and door:isValid() then
        handles[exit.id] = door
        return door
    end
    return nil
end


function InteriorPreload.destCell(exit)
    if exit._destCell then return exit._destCell end
    local gx, gy = ScheduleUtils.parseExteriorGridIdentity(exit.dest)
    if gx then return world.getExteriorCell(gx, gy) end
    return world.getCellByName(exit.dest)
end



function InteriorPreload.canPass(actor, exit)
    local DoorKeys = require('scripts.ProceduralChatter.Schedule.DoorKeys')
    local door = InteriorPreload.door(exit)
    if door then return DoorKeys.canPass(actor, door) end
    return DoorKeys.canPassRecorded(actor, exit.locked, exit.key)
end


function InteriorPreload.queued()
    local out = {}
    for i, entry in ipairs(queue) do out[i] = entry.key end
    return out
end

function InteriorPreload.resetRuntimeState()
    queue, queued, exitMemo, handles, liveLogged = {}, {}, {}, {}, {}
    resolved, sourceSeen = {}, {}
    seq = 0
    lastPlayerCell, settleFrames = false, 0
end

return InteriorPreload
