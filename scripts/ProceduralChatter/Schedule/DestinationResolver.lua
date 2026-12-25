

























local types = require("openmw.types")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local world = require("openmw.world")
local util  = require("openmw.util")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local Blacklist      = require("scripts.ProceduralChatter.Managers.Blacklist")
local PCLog          = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleUtils  = require("scripts.ProceduralChatter.Shared.ScheduleUtils")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local OccupancyTracker = require("scripts.ProceduralChatter.Schedule.OccupancyTracker")
local DoorRouter = require("scripts.ProceduralChatter.Schedule.DoorRouter")
local DoorKeys = require("scripts.ProceduralChatter.Schedule.DoorKeys")
local EntranceChoice = require("scripts.ProceduralChatter.Schedule.DoorRouter.EntranceChoice")

local SCAN_RANGE_DOORS = ScheduleConfig.SCAN_RANGE_DOORS





local function count(name, units)
    if SpatialCounters.isEnabled() then SpatialCounters.add(name, units) end
end



local function plainVector(value)
    if value == nil then return nil end
    local valueType = type(value)
    if valueType ~= "table" and valueType ~= "userdata" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if type(x) ~= "number" or x ~= x or x == math.huge or x == -math.huge then return nil end
    if type(y) ~= "number" or y ~= y or y == math.huge or y == -math.huge then return nil end
    if type(z) ~= "number" or z ~= z or z == math.huge or z == -math.huge then return nil end
    return { x = x, y = y, z = z }
end

local function resolveCell(actorOrCell)
    if not actorOrCell then return nil end
    local cell
    if actorOrCell.isExterior ~= nil or actorOrCell.name ~= nil then
        cell = actorOrCell
    else
        cell = actorOrCell.cell
    end
    return cell
end

local function cellSnapshotId(cell)
    if not cell then return nil end
    return ScheduleUtils.cellIdentity(cell)
end




local function getDoorsInCell(npc)
    local doors = {}
    local tWalk = FrameTiming.mark()
    local all = npc.cell:getAll(types.Door)
    FrameTiming.part("walk.DestinationResolver.getDoorsInCell", tWalk)
    if WorkCounters.on then WorkCounters.walk("DestinationResolver.getDoorsInCell", npc.cell, "Door", #all) end
    for _, obj in ipairs(all) do doors[#doors + 1] = obj end
    count("door.scan.source", #doors)
    return doors, #doors
end





local function buildDoorDescriptors(cell, purpose)
    local descriptors = {}
    if not cell then return descriptors, 0 end
    local sourceCellKey = cellSnapshotId(cell)
    local tWalk = FrameTiming.mark()
    local all = cell:getAll(types.Door)
    FrameTiming.part("walk.DestinationResolver.buildDoorDescriptors", tWalk)
    if WorkCounters.on then WorkCounters.walk("DestinationResolver.buildDoorDescriptors", cell, "Door", #all) end
    for _, obj in ipairs(all) do
        local desc = { door = obj }
        desc.position = obj.position
        desc.sourceCellKey = sourceCellKey
        desc.sourceDoorId = obj.id and tostring(obj.id) or nil

        desc.isTeleport = types.Door.isTeleport(obj)

        if desc.isTeleport then
            local destCell = types.Door.destCell(obj)
            if destCell then
                desc.destCell = destCell
                desc.destCellName = destCell.name
                desc.destIsExterior = destCell.isExterior
                desc.destinationCellKey = ScheduleUtils.cellIdentity(destCell)
            end
            desc.destPosition = types.Door.destPosition(obj)
            desc.destRotation = types.Door.destRotation(obj)
        end
        desc.scanIndex = #descriptors + 1
        descriptors[#descriptors + 1] = desc
    end
    count("door.scan." .. (purpose or "source"), #descriptors)
    return descriptors, #descriptors
end







local function buildDest(door, destCell, sourceCellKey, scanIndex)

    local exteriorPos = door.position




    local insidePos = types.Door.destPosition(door)
    local insideRot = types.Door.destRotation(door)

    if not insidePos then return nil end
    if not insideRot then insideRot = door.rotation end

    return {
        door            = door,
        destCellName    = destCell.name,
        doorExteriorPos = exteriorPos,
        doorInsidePos   = insidePos,
        doorInsideRot   = insideRot,
        sourceCellKey   = sourceCellKey,
        destinationCellKey = destCell and ScheduleUtils.cellIdentity(destCell) or nil,
        sourceDoorId    = door.id and tostring(door.id) or nil,
        scanIndex       = scanIndex,
    }
end

local function buildDestFromDescriptor(desc)
    if not desc or not desc.door or not desc.destCell then return nil end
    local exteriorPos = desc.position or desc.door.position
    local insidePos = desc.destPosition
    if not insidePos then return nil end
    local insideRot = desc.destRotation or desc.door.rotation
    return {
        door            = desc.door,
        destCellName    = desc.destCellName or (desc.destCell and desc.destCell.name),
        doorExteriorPos = exteriorPos,
        doorInsidePos   = insidePos,
        doorInsideRot   = insideRot,
        sourceCellKey   = desc.sourceCellKey,
        destinationCellKey = desc.destinationCellKey
            or (desc.destCell and ScheduleUtils.cellIdentity(desc.destCell)),
        sourceDoorId    = desc.sourceDoorId or (desc.door.id and tostring(desc.door.id) or nil),
        scanIndex       = desc.scanIndex,
    }
end

local function doorHandleValid(door)
    return door ~= nil
end





local DestinationResolver = {}

DestinationResolver.getDoorsInCell = getDoorsInCell








local doorCacheByRoute = {}
local doorRoutesByDest = {}
local doorWriteMarks = {}
local primedCells = {}

local function routeKeyForDest(dest)
    if not dest or not dest.sourceCellKey or not dest.destinationCellKey or not dest.sourceDoorId then
        return nil
    end
    return SpatialIdentity.doorRouteKey(dest.sourceCellKey, dest.destinationCellKey, dest.sourceDoorId)
end

local function cloneDest(dest)
    if not dest then return nil end
    return {
        door            = dest.door,
        destCellName    = dest.destCellName,
        doorExteriorPos = dest.doorExteriorPos,
        doorInsidePos   = dest.doorInsidePos,
        doorInsideRot   = dest.doorInsideRot,
        sourceCellKey   = dest.sourceCellKey,
        destinationCellKey = dest.destinationCellKey,
        sourceDoorId    = dest.sourceDoorId,
        placementKey    = dest.placementKey,
        placementSource = dest.placementSource,
        scanIndex       = dest.scanIndex,
    }
end



local function chainDest(npc, targetCellName)
    if not (npc and npc.cell and not npc.cell.isExterior) then return nil end
    local legs = DoorRouter.Chain.chainFor(npc, targetCellName)
    if not legs then return nil end
    local final = legs[#legs]
    if not final.landingPos then return nil end
    local base = {
        door            = final.door,
        destCellName    = final.toCell,
        doorExteriorPos = final.doorPos,
        doorInsidePos   = final.landingPos,
        doorInsideRot   = final.landingRot or (final.door and final.door.rotation),
        sourceCellKey   = ScheduleUtils.canonicalIdentityString(final.fromCell),
        destinationCellKey = final.toCellKey,
        sourceDoorId    = final.doorId,
    }
    return DoorRouter.Chain.destForChain(base, legs)
end

local function destIndexKey(cellKey)
    local canonical = cellKey and ScheduleUtils.canonicalIdentityString(cellKey)
    return canonical and string.lower(canonical)
end

local function cacheDest(dest)
    local routeKey = routeKeyForDest(dest)
    if not routeKey then return end
    doorCacheByRoute[routeKey] = {
        dest = cloneDest(dest),
        epoch = SpatialPlacementResolver.currentEpoch(),
    }
    local key = destIndexKey(dest.destinationCellKey)
    if key then
        local routes = doorRoutesByDest[key] or {}
        doorRoutesByDest[key] = routes
        routes[routeKey] = true
    end
end





local function findFrontCachedDest(sourceCellKey, targetCellKey)
    local key = destIndexKey(targetCellKey)
    local routes = key and doorRoutesByDest[key]
    if not routes then return nil end
    local epoch = SpatialPlacementResolver.currentEpoch()
    local bestKey, bestEntry, bestScore
    for routeKey in pairs(routes) do
        local entry = doorCacheByRoute[routeKey]
        if type(entry) ~= "table" or entry.epoch ~= epoch then
            doorCacheByRoute[routeKey] = nil
            routes[routeKey] = nil
        else
            local dest = entry.dest
            if dest and (sourceCellKey == nil or dest.sourceCellKey == nil
                    or ScheduleUtils.sameCellIdentity(dest.sourceCellKey, sourceCellKey)) then
                local score = tonumber(dest.scanIndex) or math.huge
                if bestKey == nil or score < bestScore
                    or (score == bestScore and routeKey < bestKey) then
                    bestKey, bestEntry, bestScore = routeKey, entry, score
                end
            end
        end
    end
    if bestEntry then return cloneDest(bestEntry.dest) end
    return nil
end




local function destFromResolverHit(hit)
    if type(hit) ~= "table" or hit.status ~= "hit" then return nil end
    local position = hit.position
    if type(position) ~= "table" then return nil end
    local rotation = SpatialPlacementResolver.yawRotation(hit.yaw)
    if not rotation then return nil end

    local doorExtras = hit.door or {}
    local sourcePosition = plainVector(doorExtras.sourcePosition)
    if not sourcePosition and hit.sourcePosition then
        sourcePosition = plainVector(hit.sourcePosition)
    end

    local doorObject = nil
    if doorExtras.objectId ~= nil then
        local candidate = world.getObjectByFormId("FormId:" .. tostring(doorExtras.objectId))
        if candidate and candidate:isValid() then
            doorObject = candidate
        end
    end

    return {
        door            = doorObject,
        destCellName    = hit.destinationCellName or hit.cellKey,
        doorExteriorPos = sourcePosition and util.vector3(sourcePosition.x, sourcePosition.y, sourcePosition.z),
        doorInsidePos   = util.vector3(position.x, position.y, position.z),
        doorInsideRot   = rotation,
        sourceCellKey   = hit.sourceCellKey,
        destinationCellKey = hit.destinationCellKey or hit.cellKey,
        sourceDoorId    = doorExtras.objectId,
        placementKey    = hit.placementKey,
        placementSource = hit.source,
        scanIndex       = tonumber(hit.discoverySeq),
    }
end




local function maybeWriteDoorRow(dest)
    local routeKey = routeKeyForDest(dest)
    if not routeKey then
        count("door.write.skipped")
        return false
    end
    local epoch = SpatialPlacementResolver.currentEpoch()
    if doorWriteMarks[routeKey] == epoch then return false end
    if not dest.doorInsidePos or not dest.doorInsideRot then
        count("door.write.skipped")
        return false
    end

    local basis, basisErr = SpatialPlacementResolver.rotationBasis(dest.doorInsideRot)
    if not basis then
        count("door.write.skipped")
        PCLog.debug("[DestinationResolver] door write skipped route=%s basis=%s",
            tostring(routeKey), tostring(basisErr))
        return false
    end

    local sourcePosition = plainVector(dest.doorExteriorPos)
    local destinationPosition = plainVector(dest.doorInsidePos)
    if not sourcePosition or not destinationPosition then
        count("door.write.skipped")
        return false
    end

    local sourceYaw = nil
    if dest.door and dest.door.rotation then
        local sourceBasis = SpatialPlacementResolver.rotationBasis(dest.door.rotation)
        if sourceBasis then sourceYaw = sourceBasis.yaw end
    end

    local locked = dest.door and types.Lockable.isLocked(dest.door) or false
    local keyRecord = locked and types.Lockable.getKeyRecord(dest.door) or nil
    local canonical = {
        sourceCellKey = dest.sourceCellKey,
        destinationCellKey = dest.destinationCellKey,
        door = {
            objectId = tostring(dest.sourceDoorId),
            locked = locked or nil,
            keyId = keyRecord and keyRecord.id or nil,


            recordId = dest.door and dest.door.recordId or nil,
            contentFile = dest.door and dest.door.contentFile or nil,
            sourcePosition = sourcePosition,
            sourceYaw = sourceYaw,
            destinationPosition = destinationPosition,
            destinationYaw = basis.yaw,
        },
        destinationRotation = {
            yaw = basis.yaw,
            forward = basis.forward,
            up = basis.up,
            yawOnly = basis.yawOnly,
        },
    }

    if not basis.yawOnly then
        local row = SpatialBakeStore.putDoor({
            sourceCellKey = dest.sourceCellKey,
            destinationCellKey = dest.destinationCellKey,
            sourceDoorId = dest.sourceDoorId,
            canonical = canonical,
            evidence = { discoverySeq = tonumber(dest.scanIndex) },
            status = "rejected",
            rejectionReason = "unsupported_rotation",
        })
        count("door.write.rejected")
        if row then doorWriteMarks[routeKey] = epoch end
        return row ~= nil
    end



    local insidePos = dest.doorInsidePos
    local insideRot = dest.doorInsideRot
    local soloPos = plainVector(OccupancyTracker.getGridSlot(
        dest.destinationCellKey, insidePos, insideRot, 1,
        ScheduleConfig.DOOR_ARRIVAL_SPACING, ScheduleConfig.DOOR_ARRIVAL_FORWARD))
    if not soloPos then
        count("door.write.skipped")
        return false
    end

    local capacity = tonumber(ScheduleConfig.SAFE_PLACE_MAX_OCCUPANCY) or 6
    local slots = {}
    for i = 1, capacity do
        local slotPos = plainVector(OccupancyTracker.getGridSlot(
            dest.destinationCellKey, insidePos, insideRot, i,
            ScheduleConfig.DOOR_ARRIVAL_SPACING, nil))
        if not slotPos then
            count("door.write.skipped")
            return false
        end
        slots[i] = { index = i, position = slotPos, yaw = basis.yaw, variant = "spread" }
    end
    canonical.solo = { position = soloPos, yaw = basis.yaw, variant = "door" }
    canonical.spread = { capacity = capacity, slots = slots }

    local row = SpatialBakeStore.putDoor({
        sourceCellKey = dest.sourceCellKey,
        destinationCellKey = dest.destinationCellKey,
        sourceDoorId = dest.sourceDoorId,
        canonical = canonical,
        evidence = { discoverySeq = tonumber(dest.scanIndex) },
        status = "valid",
    })
    if row then
        doorWriteMarks[routeKey] = epoch
        count("door.write.ok")
    else
        count("door.write.failed")
    end
    return row ~= nil
end



function DestinationResolver.buildDoorSnapshot(actorOrCell)
    local cell = resolveCell(actorOrCell)
    if not cell then return nil end
    local id = cellSnapshotId(cell)
    if not id then return nil end
    local descriptors, totalObjs = buildDoorDescriptors(cell)
    return {
        cellId = id,
        cell = cell,
        descriptors = descriptors,
        totalObjs = totalObjs or 0,
    }
end


function DestinationResolver.isDoorSnapshotValid(snapshot, actorOrCell)
    if not snapshot or not snapshot.cellId then return false end
    local cell = resolveCell(actorOrCell)
    if not cell then return false end
    local id = cellSnapshotId(cell)
    if not id then return false end
    return ScheduleUtils.sameCellIdentity(snapshot.cellId, id)
end



local function resolveSnapshot(npc, snapshot)
    if type(snapshot) == "function" then snapshot = snapshot(npc) end
    if snapshot and DestinationResolver.isDoorSnapshotValid(snapshot, npc) then
        return snapshot
    end
    return DestinationResolver.buildDoorSnapshot(npc)
end


local function primeSnapshot(snap)
    if snap.primed then return end
    snap.primed = true
    for _, desc in ipairs(snap.descriptors) do
        if desc.isTeleport and not desc.destIsExterior and doorHandleValid(desc.door)
            and not Blacklist.isDestinationBlacklisted(desc.destCellName or "", "cache") then
            local resolved = buildDestFromDescriptor(desc)
            if resolved then
                cacheDest(resolved)
                maybeWriteDoorRow(resolved)
            end
        end
    end
end










local function chosenEntranceDest(npc, targetCellName)
    local door, approach, floorZ = EntranceChoice.get(targetCellName)
    if not door or (npc and not DoorKeys.canPass(npc, door)) then return nil end
    local resolved = buildDest(door, types.Door.destCell(door), cellSnapshotId(door.cell))
    if not resolved then return nil end
    resolved.entranceChosen = true
    resolved.entranceApproach, resolved.entranceFloorZ = approach, floorZ
    return resolved
end

local function preload()
    return require("scripts.ProceduralChatter.Spatial.InteriorPreload")
end

local function toVector(p)
    return util.vector3(p.x, p.y, p.z)
end

local function canPassDest(npc, dest)
    if dest.door then return DoorKeys.canPass(npc, dest.door) end
    return DoorKeys.canPassRecorded(npc, dest.locked, dest.keyId)
end


local function destFromExit(exit, fromKey)
    local P = preload()
    local door = P.door(exit)
    return {
        door            = door,
        destCellName    = P.destName(exit),
        doorExteriorPos = P.position(exit),
        doorInsidePos   = P.landing(exit),
        doorInsideRot   = P.landingRotation(exit) or (door and door.rotation),
        sourceCellKey   = fromKey,
        destinationCellKey = exit.dest,
        sourceDoorId    = exit.id,
        scanIndex       = exit.seq,
        locked          = exit.locked,
        keyId           = exit.key,
        rowServed       = exit._door == nil,
    }
end


local function destFromDoorRow(row)
    local canonical = row.canonical
    local door = canonical.door or {}
    local source, landing = plainVector(door.sourcePosition), plainVector(door.destinationPosition)
    if not source or not landing then return nil end
    local object = nil
    if door.objectId and tostring(door.objectId):match("^0x%x+$") then
        local candidate = world.getObjectByFormId("FormId:" .. tostring(door.objectId))
        if candidate and candidate:isValid() then object = candidate end
    end
    return {
        door            = object,
        destCellName    = canonical.destinationCellKey,
        doorExteriorPos = toVector(source),
        doorInsidePos   = toVector(landing),
        doorInsideRot   = SpatialPlacementResolver.yawRotation(canonical.destinationRotation.yaw),
        sourceCellKey   = row.cellKey,
        destinationCellKey = canonical.destinationCellKey,
        sourceDoorId    = door.objectId and tostring(door.objectId) or nil,
        scanIndex       = tonumber(row.evidence and row.evidence.discoverySeq),
        locked          = door.locked,
        keyId           = door.keyId,
        rowServed       = true,
    }
end



local function gridRowsCurrent(gridKey)
    local listed = SpatialBakeStore.listRows("door", gridKey, 1)
    local row = listed.rows[1]
    return row ~= nil and row.epoch == SpatialPlacementResolver.currentEpoch()
end



local function reciprocalFor(exit, targetCellName)
    local P = preload()
    local landing = P.landing(exit)
    local targetLower = targetCellName:lower()
    if not exit.ext then
        local best, bestDistance
        for _, candidate in ipairs(P.exitsFor(exit.dest, "reciprocal") or {}) do
            if ScheduleUtils.sameCellIdentity(candidate.dest, targetCellName) then
                local distance = (P.position(candidate) - landing):length()
                if not bestDistance or distance < bestDistance then
                    best, bestDistance = candidate, distance
                end
            end
        end
        return best and destFromExit(best, exit.dest) or nil
    end
    if gridRowsCurrent(exit.dest) then
        local candidates = {}
        for _, row in ipairs(SpatialBakeStore.listDoorsTo(targetCellName, 256).rows) do
            if ScheduleUtils.sameCellIdentity(row.cellKey, exit.dest) then candidates[#candidates + 1] = row end
        end
        table.sort(candidates, function(a, b)
            local sa = tonumber(a.evidence and a.evidence.discoverySeq) or math.huge
            local sb = tonumber(b.evidence and b.evidence.discoverySeq) or math.huge
            if sa ~= sb then return sa < sb end
            return tostring(a.identity) < tostring(b.identity)
        end)
        local best, bestDistance
        for _, row in ipairs(candidates) do
            local source = plainVector(row.canonical.door and row.canonical.door.sourcePosition)
            if source then
                local distance = (toVector(source) - landing):length()
                if not bestDistance or distance < bestDistance then
                    best, bestDistance = row, distance
                end
            end
        end
        local valid = best and SpatialBakeStore.getRow("door", best.identity)
        if valid then
            count("door.read.reciprocal_row")
            return destFromDoorRow(valid)
        end
    end


    local cell = P.destCell(exit)
    if not (cell and cell.hasBeenLoaded) then return nil end
    count("door.live_scan.reciprocal")
    local best, bestDistance
    for _, candidate in ipairs(buildDoorDescriptors(cell, "reciprocal")) do
        if candidate.isTeleport and candidate.destCell and not candidate.destIsExterior
            and doorHandleValid(candidate.door)
            and not Blacklist.isDestinationBlacklisted(candidate.destCellName or "", "cache") then
            local primed = buildDestFromDescriptor(candidate)
            if primed then maybeWriteDoorRow(primed) end
        end
        if candidate.isTeleport and candidate.destPosition
            and (candidate.destCellName or ""):lower() == targetLower then
            local distance = (candidate.position - landing):length()
            if not bestDistance or distance < bestDistance then
                best, bestDistance = candidate, distance
            end
        end
    end
    return best and buildDestFromDescriptor(best) or nil
end



local function preferredEntranceDest(npc, targetCellName)
    local preferred = require("scripts.ProceduralChatter.Schedule.DoorRouter.Recommendations").entrancesFor(targetCellName)
    if not preferred then return nil end
    local P = preload()
    local exits = P.exitsFor(targetCellName, "destination")
    if not exits then return nil end
    for _, exit in ipairs(exits) do
        if exit.ext then
            local position = P.position(exit)
            for _, pos in ipairs(preferred) do
                if (position - pos):length() <= 1 then
                    local best = reciprocalFor(exit, targetCellName)
                    if best and (not npc or canPassDest(npc, best)) then
                        count("door.entrance.preferred")
                        return best
                    end
                end
            end
        end
    end
    return nil
end

function DestinationResolver.findDoorByDestCell(npc, targetCellName, snapshot)
    if not targetCellName or targetCellName == "" then return nil end
    local targetLower = targetCellName:lower()
    local targetKey = ScheduleUtils.canonicalIdentityString(targetCellName)
    local targetIsExterior = targetKey ~= nil and SpatialIdentity.cellKeyIsExterior(targetKey)
    local sourceCell = npc and resolveCell(npc) or nil
    local sourceKey = sourceCell and ScheduleUtils.cellIdentity(sourceCell) or nil

    if targetKey and not targetIsExterior and sourceCell and sourceCell.isExterior then
        local chosen = preferredEntranceDest(npc, targetCellName) or chosenEntranceDest(npc, targetCellName)
        if chosen then return chosen end
    end



    if targetKey and not targetIsExterior then
        local front = sourceKey and findFrontCachedDest(sourceKey, targetKey)
        if front then
            count("door.read.front")
            PCLog.debug("[DestinationResolver] front-cache door hit target='%s' source='%s'",
                tostring(targetCellName), tostring(sourceKey))
            return front
        end
        if sourceKey and not Blacklist.isDestinationBlacklisted(targetCellName, "exact") then
            local hit = SpatialPlacementResolver.resolveDoorRouteForDestination(sourceKey, targetKey)
            if hit then
                local dest = destFromResolverHit(hit)
                if dest then
                    count("door.read.durable")
                    cacheDest(dest)
                    PCLog.debug("[DestinationResolver] durable door hit target='%s' source='%s'",
                        tostring(targetCellName), tostring(sourceKey))
                    return dest
                end
            end
        end
    end

    local snap = resolveSnapshot(npc, snapshot)
    if snap and snap.descriptors then
        local epoch = SpatialPlacementResolver.currentEpoch()
        if snap.cellId and primedCells[snap.cellId] ~= epoch then

            primedCells[snap.cellId] = epoch
            primeSnapshot(snap)
        end
        for _, desc in ipairs(snap.descriptors) do
            if not desc.isTeleport then goto skipDoor end
            if not doorHandleValid(desc.door) then goto skipDoor end
            if desc.destIsExterior then goto skipDoor end
            if Blacklist.isDestinationBlacklisted(desc.destCellName or "", "exact") then goto skipDoor end
            if (desc.destCellName or ""):lower() == targetLower then
                local resolved = buildDestFromDescriptor(desc)
                if resolved then
                    cacheDest(resolved)
                    maybeWriteDoorRow(resolved)
                    return resolved
                end
            end
            ::skipDoor::
        end
    else
        local allDoors = getDoorsInCell(npc)
        for doorIndex, door in ipairs(allDoors) do
            if not types.Door.isTeleport(door) then goto skipDoor2 end

            local destCell = types.Door.destCell(door)
            if not destCell or destCell.isExterior then goto skipDoor2 end

            if Blacklist.isDestinationBlacklisted(destCell.name or "", "exact") then goto skipDoor2 end
            if (destCell.name or ""):lower() == targetLower then
                local resolved = buildDest(door, destCell, sourceKey, doorIndex)
                if resolved then
                    cacheDest(resolved)
                    maybeWriteDoorRow(resolved)
                    return resolved
                end
            end

            ::skipDoor2::
        end
    end


    if targetKey and not targetIsExterior then
        local chained = chainDest(npc, targetCellName)
        if chained then
            PCLog.debug("[DestinationResolver] door chain target='%s' source='%s' legs=%d",
                tostring(targetCellName), tostring(sourceKey), chained.doorChainLegs or 0)
            return chained
        end

        local chosen = preferredEntranceDest(npc, targetCellName) or chosenEntranceDest(npc, targetCellName)
        if chosen then return chosen end
    end




    if not Blacklist.isDestinationBlacklisted(targetCellName, "exact") then


        if targetKey and not targetIsExterior then
            local hit = SpatialPlacementResolver.resolveDoorRouteAnySource(targetKey)
            if hit then
                local dest = destFromResolverHit(hit)
                if dest then
                    count("door.read.durable_any_source")
                    cacheDest(dest)
                    PCLog.debug("[DestinationResolver] durable any-source door hit target='%s'",
                        tostring(targetCellName))
                    return dest
                end
            end
        end
        local exits = preload().exitsFor(targetCellName, "destination")
        if exits then


            for pass = 1, 2 do
                for _, exit in ipairs(exits) do
                    if pass == 2 or exit.ext then
                        local resolved = reciprocalFor(exit, targetCellName)
                        if resolved then
                            cacheDest(resolved)
                            if not resolved.rowServed then maybeWriteDoorRow(resolved) end
                            count("door.reciprocal.recovered")
                            PCLog.debug("[DestinationResolver] recovered entrance from target exits cell='%s' pos=%s",
                                targetCellName, tostring(resolved.doorInsidePos))
                            return resolved
                        end
                    end
                end
            end
        end
    end
    return nil
end




function DestinationResolver.findStreetLanding(dest, interiorName)
    if not dest.doorExteriorPos then return nil end
    local P = preload()
    local best, bestDistance
    for _, exit in ipairs(P.exitsFor(interiorName, "landing") or {}) do
        if exit.ext then
            local landing = P.landing(exit)
            local distance = (landing - dest.doorExteriorPos):length()
            if not bestDistance or distance < bestDistance then
                best, bestDistance = landing, distance
            end
        end
    end
    return best
end




function DestinationResolver.primeDoorCacheFromNpcCell(npc, snapshot)
    if not npc then return end


    local cellId = cellSnapshotId(resolveCell(npc))
    local epoch = SpatialPlacementResolver.currentEpoch()
    if cellId and primedCells[cellId] == epoch then return end


    if cellId and SpatialBakeStore.hasRows("door", cellId) then return end
    if cellId then primedCells[cellId] = epoch end
    local snap = resolveSnapshot(npc, snapshot)
    if snap and snap.descriptors then
        primeSnapshot(snap)
        return
    end
    local sourceKey = cellSnapshotId(resolveCell(npc))
    for doorIndex, door in ipairs(getDoorsInCell(npc)) do
        if not types.Door.isTeleport(door) then goto skipDoor2 end

        local destCell = types.Door.destCell(door)
        if not destCell or destCell.isExterior then goto skipDoor2 end

        if Blacklist.isDestinationBlacklisted(destCell.name or "", "cache") then goto skipDoor2 end
        local resolved = buildDest(door, destCell, sourceKey, doorIndex)
        if resolved then
            cacheDest(resolved)
            maybeWriteDoorRow(resolved)
        end
        ::skipDoor2::
    end
end


local function asWords(text)
    return " " .. text:lower():gsub("'s%f[%W]", ""):gsub("[^%w]+", " ") .. " "
end

local STOP_WORDS = {
    ["the"] = true, ["and"] = true, ["for"] = true, ["out"] = true,
    ["boy"] = true, ["guy"] = true, ["old"] = true, ["new"] = true,
    ["gro"] = true, ["gra"] = true,
}

local NOT_A_HOME = { "argonian mission", "temple", "guild", "barracks", "canton", "prison", "tomb", "cave", "ruin",
    "mine", "citadel" }


local function homeNames(recordId)
    local stripped = recordId:lower()
    for _, prefix in ipairs({ "^tr_m%d+_", "^tr_", "^pc_m%d+_", "^pc_", "^slf_", "^ab_" }) do
        stripped = stripped:gsub(prefix, "")
    end
    local tokens = {}
    for token in stripped:gmatch("[^_%-%s]+") do
        if #token >= 3 and not STOP_WORDS[token] then tokens[#tokens + 1] = token end
    end
    local names = {}
    for _, name in ipairs({ stripped, tokens[1], tokens[2] }) do
        local words = asWords(name)
        if words:find("%w") then names[#names + 1] = words end
    end
    return names
end

local function namesHome(names, cellName)
    local lower = cellName:lower()
    if Blacklist.isDestinationBlacklisted(lower, "home") then return false end
    for _, room in ipairs(NOT_A_HOME) do
        if lower:find(room, 1, true) then return false end
    end
    local words = asWords(cellName)
    for _, name in ipairs(names) do
        if words:find(name, 1, true) then return true end
    end
    return false
end


function DestinationResolver.isHomeOf(recordId, cellName)
    return namesHome(homeNames(recordId), cellName)
end






function DestinationResolver.findPersonalHome(npc, recordId)
    if not recordId or recordId == "" then return nil end

    local names = homeNames(recordId)
    local bestDoor     = nil
    local bestDestCell = nil
    local bestDist     = math.huge
    local bestScanIndex = nil

    for doorIndex, door in ipairs(getDoorsInCell(npc)) do
        local dist = (door.position - npc.position):length()
        if dist <= SCAN_RANGE_DOORS then

            local destCell = types.Door.destCell(door)
            if destCell then

                if not destCell.isExterior and dist < bestDist and namesHome(names, destCell.name) then
                    bestDist      = dist
                    bestDoor      = door
                    bestDestCell  = destCell
                    bestScanIndex = doorIndex
                end
            end
        end
    end

    if bestDoor then
        local d = buildDest(bestDoor, bestDestCell, cellSnapshotId(npc.cell), bestScanIndex)
        d.isSafePlace = false
        cacheDest(d)
        maybeWriteDoorRow(d)
        return d
    end
    return nil
end









function DestinationResolver.findExitDoor(npc, snapshot)
    if not npc then return nil end


    if not (npc.cell and not npc.cell.isExterior) then return nil end

    local npcPos = npc.position
    if not npcPos then return nil end

    local snap = resolveSnapshot(npc, snapshot)
    local candidates = {}
    if snap and snap.descriptors then
        for _, desc in ipairs(snap.descriptors) do
            if desc.isTeleport and desc.destIsExterior and desc.position
                and doorHandleValid(desc.door) and DoorKeys.canPass(npc, desc.door) then
                candidates[#candidates + 1] = { door = desc.door, desc = desc, position = desc.position }
            end
        end
    else
        for doorIndex, door in ipairs(getDoorsInCell(npc)) do
            if types.Door.isTeleport(door) then
                local destCell = types.Door.destCell(door)
                if destCell and destCell.isExterior and DoorKeys.canPass(npc, door) then
                    candidates[#candidates + 1] = { door = door, position = door.position, scanIndex = doorIndex }
                end
            end
        end
    end

    local best = DoorRouter.pickExit(npc, candidates)
    if not best then return nil end

    local bestDoor = best.door
    DoorKeys.provision(npc, { bestDoor })
    if best.desc then
        local data = buildDestFromDescriptor(best.desc)
        if data then
            return bestDoor.position or best.position, data.doorInsidePos, data.destCellName, bestDoor
        end
    end
    local dc = types.Door.destCell(bestDoor)
    if dc then
        local data = buildDest(bestDoor, dc, cellSnapshotId(npc.cell), best.scanIndex)
        return bestDoor.position, data.doorInsidePos, data.destCellName, bestDoor
    end
    return bestDoor.position, nil, nil, bestDoor
end




function DestinationResolver.recordDoorRoute(door, scanIndex)
    local destCell = types.Door.destCell(door)
    if not destCell or destCell.isExterior then return false end
    if Blacklist.isDestinationBlacklisted(destCell.name or "", "cache") then return false end
    local resolved = buildDest(door, destCell, cellSnapshotId(door.cell), scanIndex)
    return resolved ~= nil and maybeWriteDoorRow(resolved)
end

function DestinationResolver.resetRuntimeState()
    doorCacheByRoute = {}
    doorRoutesByDest = {}
    doorWriteMarks = {}
    primedCells = {}
    DoorRouter.Chain.resetRuntimeState()
end

return DestinationResolver
