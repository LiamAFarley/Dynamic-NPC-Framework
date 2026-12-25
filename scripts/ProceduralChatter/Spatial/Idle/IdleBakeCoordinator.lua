











local core = require("openmw.core")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local types = require("openmw.types")
local world = require("openmw.world")
local util = require("openmw.util")

local CellSnapshot = require("scripts.ProceduralChatter.Shared.CellSnapshot")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FramePlayer = require("scripts.ProceduralChatter.Shared.FramePlayer")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local IdleVenue = require("scripts.ProceduralChatter.Spatial.Idle.IdleVenue")
local IdleSampler = require("scripts.ProceduralChatter.Spatial.Idle.IdleSampler")
local IdleAllocator = require("scripts.ProceduralChatter.Spatial.Idle.IdleAllocator")
local IdlePlacement = require("scripts.ProceduralChatter.Spatial.Idle.IdlePlacement")
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Collector = require("scripts.ProceduralChatter.Schedule.ScheduleDestinationCollector")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ReturnAnchor = require("scripts.ProceduralChatter.Shared.ReturnAnchor")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")

local IdleBakeCoordinator = {}

local MAX_FOCALS = 24
local MAX_DOORS = 8
local MAX_OBJECT_ROWS = 600
local QUEUE_STALE_SECONDS = 120
local REQUEST_TIMEOUT_SECONDS = 60
local VISITED_COOLDOWN_SECONDS = 300

local queue = {}
local inFlight = nil
local lastBakeAtByCell = {}
local lastResultByCell = {}
local dryRunSets = {}
local counters = { requests = 0, results = 0, failed = 0, published = 0, dryRuns = 0, dropped = 0 }

local function playerCell()
    local players = world.players
    local player = players and players[1]
    return player and player.cell or nil
end

local function plainPosition(position)
    if not position then return nil end
    return { x = position.x, y = position.y, z = position.z }
end

local function objectYaw(object)
    if not object or not object.rotation then return nil end
    local yaw = object.rotation:getYaw()
    if type(yaw) == "number" then return yaw end
    return nil
end





local function collectFocalRows(snap, grammar)
    local rows = {}
    local classes = grammar.focals or {}
    for i = 1, #classes do
        local className = classes[i]
        local objects = nil
        if className == "bars" then
            objects = snap.bars
        elseif className == "tables" then
            objects = snap.tables
        elseif className == "seats" then
            objects = snap.seats
        elseif className == "beds" then
            objects = snap.beds
        elseif snap.censusObjects then
            objects = snap.censusObjects[className]
        end
        for j = 1, #(objects or {}) do
            if #rows >= MAX_FOCALS then break end
            local object = objects[j]
            local position = object.position
            if position then
                rows[#rows + 1] = {
                    id = tostring(object.id),
                    class = className,
                    recordId = object.recordId,
                    position = plainPosition(position),
                    yaw = objectYaw(object),
                }
            end
        end
        if #rows >= MAX_FOCALS then break end
    end
    return rows
end

local function collectDoorRowsFromCell(cell)
    local rows = {}
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell)
    if not view then return rows end
    local all = RoomView.list(view, "doors")
    for i = 1, #all do
        if #rows >= MAX_DOORS then break end
        local object = all[i]
        if object and types.Door.objectIsInstance(object) then
            local position = object.position
            if position then
                local destPosition = nil
                local destCellKey = nil
                if types.Door.isTeleport(object) then
                    local dest = types.Door.destPosition(object)
                    if dest then destPosition = plainPosition(dest) end



                    local destCell = types.Door.destCell(object)
                    if destCell then
                        destCellKey = SpatialIdentity.normalizeCellKey(destCell)
                    end
                end




                local locked = require("scripts.ProceduralChatter.Shared.DoorAccess").isLocked(object)
                rows[#rows + 1] = {
                    class = "door",
                    id = tostring(object.id),
                    position = plainPosition(position),
                    destPosition = destPosition,
                    destCellKey = destCellKey,
                    isEntrance = destPosition ~= nil and destCellKey ~= nil,
                    locked = locked,
                    closed = types.Door.isClosed(object) == true,
                }
            end
        end
    end
    return rows
end







local function collectPresentNpcs(cell, cellKey, storeNpcs)
    local byId, order = {}, {}
    local function add(object)
        if not object then return end
        local id = tostring(object.id)




        if string.sub(id, 1, 1) == "@" then return end
        if byId[id] then return end
        byId[id] = object
        order[#order + 1] = id
    end

    local all = storeNpcs
    if not all then
        local tWalk = FrameTiming.mark()
        all = cell:getAll(types.NPC)
        FrameTiming.part("walk.IdleBakeCoordinator.collectPresentNpcs", tWalk)
        if WorkCounters.on then WorkCounters.walk("IdleBakeCoordinator.collectPresentNpcs", cell, "NPC", #all) end
    end
    for i = 1, #all do
        local object = all[i]
        if object and types.NPC.objectIsInstance(object) then add(object) end
    end
    for i = 1, #world.activeActors do
        local actor = world.activeActors[i]
        local actorCell = actor and actor.cell
        if actor and types.NPC.objectIsInstance(actor) and actorCell
            and SpatialIdentity.normalizeCellKey(actorCell) == cellKey then
            add(actor)
        end
    end
    return byId, order
end


local function collectSeeds(cell, cellKey)
    local seeds = {}
    local snap = CellSnapshot.build(cell, "IdleBakeCoordinator.collectSeeds")
    local presentById, presentOrder = collectPresentNpcs(cell, cellKey, snap.npcs)
    for oi = 1, #presentOrder do
        local npc = presentById[presentOrder[oi]]
        if npc and npc.id then
            local homeCell, position, rotation = NPCState.loadNativeOrigin(npc)
            if homeCell and position then
                local normalized = SpatialIdentity.normalizeCellKey(homeCell)
                if normalized == cellKey then




                    local yaw = rotation and rotation:getYaw() or nil


                    local record = types.NPC.record(npc)
                    local npcClass = record and string.lower(tostring(record.class or "")) or nil
                    local barter = record and record.servicesOffered
                        and record.servicesOffered.Barter and true or false
                    seeds[#seeds + 1] = {
                        id = "seed_" .. tostring(npc.id),
                        npcId = tostring(npc.id),
                        position = plainPosition(position),
                        yaw = yaw,
                        provenance = "native_pinned",
                        source = "native_home",
                        class = npcClass,
                        barter = barter,
                    }
                end
            end
        end
    end

    return seeds, snap, presentById, presentOrder
end

local function fingerprintSnapshot(rows, extra)
    local fat = {}
    for i = 1, #rows do
        local row = rows[i]
        if row and row.position then
            fat[#fat + 1] = string.format("%s:%.0f,%.0f,%.0f",
                tostring(row.recordId or row.class or i),
                row.position.x, row.position.y, row.position.z)
        end
    end
    table.sort(fat)
    if extra then fat[#fat + 1] = tostring(extra) end
    return SpatialIdentity.stableHash(table.concat(fat, "|"))
end


function IdleBakeCoordinator.buildSnapshot(cell, reason)
    if not cell then return nil, "no_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_key" end

    local seeds, snap, presentById, presentOrder = collectSeeds(cell, cellKey)
    local venueCtx = {
        cell = cell,
        cellName = cell.name or "",
        isExterior = cell.isExterior == true,
        gridX = cell.gridX,
        gridY = cell.gridY,
    }
    local scheduleClass = Collector.classifyCellName(venueCtx.cellName)
    local generatorVenue = nil
    local generatorProvenance = nil
    if scheduleClass and scheduleClass.venueType then
        generatorVenue = scheduleClass.venueType
    else


        for i = 1, #seeds do
            if seeds[i].source == "native_home" then
                generatorVenue = "home"
                generatorProvenance = "home"
                break
            end
        end




        if not generatorVenue then
            local ScheduleRegistry = require("scripts.ProceduralChatter.Schedule.GeneratedScheduleManager")
            local venue = ScheduleRegistry.getVenue(venueCtx.cellName)
            if venue and venue.venueType then
                generatorVenue = venue.venueType
                generatorProvenance = "schedule_registry"
            end
            if not generatorVenue then
                local isHome, owners = ScheduleRegistry.isHomeCell(venueCtx.cellName)
                if isHome then
                    generatorVenue = "home"
                    generatorProvenance = "schedule_home"
                    snap.homeOwners = owners
                end
            end
        end
        if not generatorVenue and IdleVenue.isNamedHome(venueCtx.cellName) then
            generatorVenue = "home"
            generatorProvenance = "name_key"
        end
    end
    local classified = IdleVenue.classify(venueCtx, snap.census, {
        censusEnabled = ScheduleConfig.IDLE_CENSUS_VENUE == true,
        generatorVenue = generatorVenue,
        generatorProvenance = generatorProvenance,
    })
    local grammar = IdleVenue.getGrammar(classified.venueType, classified.venue)


    local rows = {}
    local function addObjects(list, class)
        for i = 1, #(list or {}) do
            if #rows >= MAX_OBJECT_ROWS then return end
            local object = list[i]
            if object and object.position then
                rows[#rows + 1] = {
                    class = class,
                    recordId = object.recordId,
                    position = plainPosition(object.position),
                    yaw = objectYaw(object),
                }
            end
        end
    end
    addObjects(snap.seats, "seat")
    addObjects(snap.beds, "bed")
    addObjects(snap.bars, "bar")
    addObjects(snap.tables, "table")
    if snap.censusObjects then


        local classNames = {}
        for className in pairs(snap.censusObjects) do classNames[#classNames + 1] = className end
        table.sort(classNames)
        for i = 1, #classNames do
            addObjects(snap.censusObjects[classNames[i]], classNames[i])
            if #rows >= MAX_OBJECT_ROWS then break end
        end
    end

    local focals = collectFocalRows(snap, grammar)
    local doors = collectDoorRowsFromCell(cell)
    local entranceCellKey = SpatialIdentity.normalizeCellKey(cell)
    for i = 1, #doors do
        if #rows < MAX_OBJECT_ROWS then
            rows[#rows + 1] = { class = "door", recordId = doors[i].id, position = doors[i].position }
        end
    end

    local bounds = IdleSampler.deriveBounds(rows, 2)




    local npcZs = {}
    for i = 1, #seeds do npcZs[#npcZs + 1] = seeds[i].position.z end



    if #npcZs == 0 then
        for i = 1, #presentOrder do
            local npc = presentById[presentOrder[i]]
            if npc and npc.position then npcZs[#npcZs + 1] = npc.position.z end
        end




        for i = 1, #doors do
            if doors[i].position then
                npcZs[#npcZs + 1] = doors[i].position.z
            end
        end
    end
    local floorBands = IdleSampler.deriveNpcFloorBands(npcZs, IdleSampler.FLOOR_CLUSTER_GAP)








    local floorZByBand = {}
    for i = 1, #floorBands do floorZByBand[i] = floorBands[i].floorZ end
    for i = 1, #seeds do
        local _, bandIndex = IdleSampler.nearestFloorBand(seeds[i].position.z, floorBands)
        if bandIndex and (floorZByBand[bandIndex] == nil or seeds[i].position.z < floorZByBand[bandIndex]) then
            floorZByBand[bandIndex] = seeds[i].position.z
        end
    end





    local anchors = {}
    for i = 1, #focals do
        local _, bandIndex = IdleSampler.nearestFloorBand(focals[i].position.z, floorBands)
        anchors[#anchors + 1] = { position = focals[i].position, bandIndex = bandIndex }
    end
    for i = 1, #seeds do
        local _, bandIndex = IdleSampler.nearestFloorBand(seeds[i].position.z, floorBands)
        anchors[#anchors + 1] = { position = seeds[i].position, bandIndex = bandIndex }
    end
    local rooms = IdleSampler.deriveRooms(anchors, { fallbackBounds = bounds })




    local roster = {}
    local rosterById, rosterOrder = presentById, presentOrder
    for ri = 1, #rosterOrder do
        local npc = rosterById[rosterOrder[ri]]
        if npc and npc.position then
            local record = types.NPC.record(npc)
            local _, bandIndex = IdleSampler.nearestFloorBand(npc.position.z, floorBands)
            local _, homeCell = NPCState.loadNativeOrigin(npc)
            roster[#roster + 1] = {
                npcId = tostring(npc.id),
                z = npc.position.z,
                bandIndex = bandIndex,
                class = record and string.lower(tostring(record.class or "")) or nil,
                barter = record and record.servicesOffered
                    and record.servicesOffered.Barter and true or false,
                native = homeCell ~= nil
                    and SpatialIdentity.normalizeCellKey(homeCell) == cellKey or false,
            }
        end
    end


    local areaFingerprint = fingerprintSnapshot(focals,
        fingerprintSnapshot(doors, table.concat({
            tostring(bounds and bounds.min.x or 0),
            tostring(bounds and bounds.max.x or 0),
            tostring(#floorBands),
            tostring(classified.venueType),
            #rows >= MAX_OBJECT_ROWS and "trunc" or "full",
        }, ":")))

    return {
        cellKey = cellKey,
        cellName = cell.name or "",
        reason = reason,
        solverVersion = SpatialBakeStore.IDLE_SOLVER_VERSION,
        areaFingerprint = areaFingerprint,
        venueType = classified.venueType,
        venueProvenance = classified.venueProvenance,
        venueScores = classified.scores,




        grammar = grammar,
        bounds = bounds,
        floorBands = floorBands,
        floorZByBand = floorZByBand,
        rooms = rooms,
        seeds = seeds,
        roster = roster,
        focals = focals,
        doors = doors,
        counts = {
            objects = #rows,
            objectsTruncated = #rows >= MAX_OBJECT_ROWS,
            focals = #focals,
            doors = #doors,
            seeds = #seeds,
            rooms = #rooms,
            npcs = #snap.npcs,
        },
    }
end







local skipLogged = {}
local function logSkipOnce(tag, message)
    if skipLogged[tag] then return end
    skipLogged[tag] = true
    PCLog.info("%s", message)
end





function IdleBakeCoordinator.requestBake(cellKey, cellName, reason, arm)
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    if not normalized then return nil, "invalid_cell_key" end





    if SpatialIdentity.cellKeyIsExterior(normalized) then
        logSkipOnce("exterior_bake",
            "[IdleBakeCoordinator] idle bake refused: exteriors are never baked (interior-only system)")
        return nil, "exterior_disabled"
    end
    arm = IdleBakeCoordinator.normalizeArm(arm)
    if reason == "visited" and not ScheduleConfig.IDLE_PROACTIVE_ENABLED then
        return nil, "proactive_disabled"
    end
    local dedupeKey = normalized .. "|" .. arm
    if inFlight and (inFlight.cellKey .. "|" .. (inFlight.arm or "D")) == dedupeKey then
        return { queued = false, duplicate = true }
    end






    for i = 1, #queue do
        local pending = queue[i]
        if pending.cellKey == normalized and (pending.arm or "D") == arm then
            pending.reason = reason
            if cellName then pending.cellName = cellName end
            pending.queuedAtReal = core.getRealTime()
            return { queued = true, refreshed = true, depth = #queue, arm = arm }
        end
    end
    local last = lastBakeAtByCell[dedupeKey]
    if reason == "visited" and last and (core.getRealTime() - last) < VISITED_COOLDOWN_SECONDS then
        return { queued = false, cooldown = true }
    end
    queue[#queue + 1] = {
        cellKey = normalized,
        cellName = cellName,
        reason = reason,
        arm = arm,
        queuedAtReal = core.getRealTime(),
    }
    counters.requests = counters.requests + 1
    PCLog.debug("[IdleBake] queued cell='%s' reason=%s arm=%s depth=%d",
        tostring(cellName), tostring(reason), arm, #queue)
    return { queued = true, depth = #queue, arm = arm }
end


function IdleBakeCoordinator.normalizeArm(arm)
    if arm == nil then return "D" end
    local normalized = tostring(arm):upper()
    if normalized ~= "A" and normalized ~= "B" and normalized ~= "C" then return "D" end
    return normalized
end

function IdleBakeCoordinator.onPlayerEnteredCell(cell)
    if not ScheduleConfig.IDLE_PROACTIVE_ENABLED then
        logSkipOnce("proactive_off",
            "[IdleBakeCoordinator] proactive bake skipped: setting 25_IdleProactiveBakeEnabled is off, so visited interiors are never baked")
        return
    end



    if cell and cell.isExterior == true then return end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return end
    IdleBakeCoordinator.requestBake(cellKey, cell and cell.name or "", "visited")
end



local lastVisitedCell = nil
local visitedRequestedAt = {}

function IdleBakeCoordinator.noteVisitedCell(cell)
    if not cell then return end
    if cell == lastVisitedCell then return end
    lastVisitedCell = cell
    if not ScheduleConfig.IDLE_PROACTIVE_ENABLED then return end
    if cell.isExterior == true then return end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return end


    if SpatialBakeStore.getIdleSet(cellKey) then return end
    local now = core.getRealTime()
    local last = visitedRequestedAt[cellKey]
    if last and (now - last) < 30 then return end
    visitedRequestedAt[cellKey] = now
    PCLog.info("[IdleBakeCoordinator] visit bake requested cell='%s'", tostring(cell.name))
    IdleBakeCoordinator.requestBake(cellKey, cell and cell.name or "", "visited")
end




function IdleBakeCoordinator.requestPlayerCellBake(reason, arm)
    local players = world.players
    local player = players and players[1]
    local cell = player and player.cell
    if not cell then return nil, "no_player_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end
    local result, err = IdleBakeCoordinator.requestBake(cellKey, cell.name or "", reason or "interface", arm)
    if type(result) == "table" then
        result.cellKey = cellKey
        result.arm = IdleBakeCoordinator.normalizeArm(arm)
    end
    return result, err
end

local function nextRequestId()
    return string.format("%s:%d", tostring(core.getSimulationTime()), #queue + 1)
end

local function sendRequest(entry, player)
    local cell = player and player.cell
    local snapshot, err = IdleBakeCoordinator.buildSnapshot(cell, entry.reason)
    if not snapshot then
        PCLog.warn("[IdleBake] snapshot failed cell='%s': %s", tostring(entry.cellName), tostring(err))
        return false
    end
    snapshot.arm = entry.arm or "D"
    local requestId = nextRequestId()
    inFlight = {
        requestId = requestId,
        cellKey = snapshot.cellKey,
        cellName = entry.cellName,
        reason = entry.reason,
        arm = snapshot.arm,
        sentAtReal = core.getRealTime(),


        meta = {
            areaFingerprint = snapshot.areaFingerprint,
            venueType = snapshot.venueType,
            venueProvenance = snapshot.venueProvenance,
            floorBands = snapshot.floorBands,
        },
    }
    lastBakeAtByCell[snapshot.cellKey .. "|" .. snapshot.arm] = core.getRealTime()
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("idleBake.requests", 1)
        SpatialCounters.add("idleBake.snapshotRows", snapshot.counts.objects)
        SpatialCounters.add("idleBake.snapshotRooms", snapshot.counts.rooms)
    end
    player:sendEvent("PC_IdleBakeRequest", { requestId = requestId, snapshot = snapshot })
    PCLog.debug("[IdleBake] request sent cell='%s' venue=%s rows=%d focals=%d seeds=%d",
        tostring(snapshot.cellKey), tostring(snapshot.venueType), snapshot.counts.objects,
        snapshot.counts.focals, snapshot.counts.seeds)
    return true
end




local sweepObservationHolds = nil

function IdleBakeCoordinator.onUpdate(dt)
    local playerCell = FramePlayer.cell()
    IdleBakeCoordinator.noteVisitedCell(playerCell)
    sweepObservationHolds()


    if #queue > 0 then
        local now = core.getRealTime()
        for i = #queue, 1, -1 do
            local entry = queue[i]
            if entry.queuedAtReal and (now - entry.queuedAtReal) > QUEUE_STALE_SECONDS then
                table.remove(queue, i)
                counters.dropped = counters.dropped + 1
            end
        end
    end
    local player = FramePlayer.get()
    if not player then return end

    if inFlight then
        if (core.getRealTime() - inFlight.sentAtReal) > REQUEST_TIMEOUT_SECONDS then
            PCLog.warn("[IdleBake] request timed out cell='%s'", tostring(inFlight.cellKey))
            counters.dropped = counters.dropped + 1
            inFlight = nil
        else
            return
        end
    end

    if #queue == 0 then return end
    local playerKey = SpatialIdentity.normalizeCellKey(playerCell)
    for i = 1, #queue do
        local entry = queue[i]
        if entry.cellKey == playerKey then
            table.remove(queue, i)
            if sendRequest(entry, player) then return end

            counters.failed = counters.failed + 1
            return
        end
    end
end





local function buildCanonical(data, snapshotMeta)
    local candidates = {}
    for i = 1, #(data.candidates or {}) do
        local candidate = data.candidates[i]
        candidates[i] = {
            id = candidate.id,
            position = candidate.position,
            yaw = candidate.yaw,
            radius = candidate.radius,
            floorBand = candidate.floorBand,
            tags = candidate.tags,
            clusterId = candidate.clusterId,
            faceTarget = candidate.faceTarget,
            provenance = candidate.provenance,
            clearance = candidate.clearance,



            seedNpcId = candidate.seedNpcId,
            seedId = candidate.seedId,
            seedSource = candidate.seedSource,
        }
    end
    return {
        solverVersion = SpatialBakeStore.IDLE_SOLVER_VERSION,
        venueType = snapshotMeta.venueType,
        venueProvenance = snapshotMeta.venueProvenance,
        areaFingerprint = snapshotMeta.areaFingerprint,
        floorBands = snapshotMeta.floorBands,
        candidates = candidates,
    }
end



local function summarize(entry, data, snapshotMeta, status, reason)
    local rejectionTotal = 0
    for i = 1, #(data.rejections or {}) do
        rejectionTotal = rejectionTotal + (tonumber(data.rejections[i].count) or 0)
    end
    return {
        cellKey = entry.cellKey,
        cellName = entry.cellName,
        reason = entry.reason,
        status = status,
        publishReason = reason,
        candidates = #(data.candidates or {}),
        visitorCandidates = (function()
            local count = 0
            for i = 1, #(data.candidates or {}) do
                local entry = data.candidates[i]
                if entry and entry.provenance ~= "native_pinned" then count = count + 1 end
            end
            return count
        end)(),
        sampled = data.sampled,
        validated = data.validated,
        rejections = data.rejections,
        rejectionTotal = rejectionTotal,
        seedDispositions = data.seedDispositions,
        venueType = snapshotMeta and snapshotMeta.venueType,
        venueProvenance = snapshotMeta and snapshotMeta.venueProvenance,
        durationMs = data.durationMs,
        atReal = core.getRealTime(),
        wallProbes = data.wallProbes,
        snapDebug = data.snapDebug,
        rawLength = data.rawLength,
        finalIndex = data.finalIndex,
        finalPhase = data.finalPhase,
    }
end


function IdleBakeCoordinator.onResult(data)
    if type(data) ~= "table" or not data.requestId then return false end
    if not inFlight or inFlight.requestId ~= data.requestId then
        return false
    end
    local entry = inFlight
    local snapshotMeta = entry.meta
    local arm = entry.arm or "D"
    local resultKey = entry.cellKey .. "|" .. arm
    inFlight = nil
    counters.results = counters.results + 1

    if not data.ok then
        counters.failed = counters.failed + 1
        lastResultByCell[resultKey] = summarize(entry, data, snapshotMeta, "failed", data.error)
        PCLog.warn("[IdleBake] bake failed cell='%s' arm=%s: %s", tostring(entry.cellKey), arm, tostring(data.error))
        return true
    end


    entry.wallProbes = data.wallProbes

    local canonical = buildCanonical(data, snapshotMeta or {})
    local valid, err = SpatialBakeStore.validateIdleCanonical(canonical)
    if not valid then
        counters.failed = counters.failed + 1
        lastResultByCell[resultKey] = summarize(entry, data, snapshotMeta, "invalid", err)
        PCLog.warn("[IdleBake] result rejected cell='%s' arm=%s: %s", tostring(entry.cellKey), arm, tostring(err))
        return true
    end



    if #canonical.candidates == 0 then
        counters.failed = counters.failed + 1
        lastResultByCell[resultKey] = summarize(entry, data, snapshotMeta, "empty", "no_candidates")
        PCLog.warn("[IdleBake] empty result not published cell='%s' arm=%s", tostring(entry.cellKey), arm)
        return true
    end

    local status = "dry_run"
    local publishReason = "writes_disabled"
    if arm ~= "D" then


        dryRunSets[resultKey] = canonical
        counters.dryRuns = counters.dryRuns + 1
        status = "dry_run_arm"
        publishReason = "arm_comparison"
    elseif ScheduleConfig.IDLE_CACHE_WRITES then
        local row, putErr, putDetail = SpatialBakeStore.putIdleSet(entry.cellKey, canonical)
        if row then
            counters.published = counters.published + 1
            status = "published"
            publishReason = nil
        else
            counters.failed = counters.failed + 1
            status = "publish_failed"
            publishReason = tostring(putErr) .. (putDetail and (":" .. tostring(putDetail)) or "")
        end
    else
        dryRunSets[resultKey] = canonical
        counters.dryRuns = counters.dryRuns + 1
    end
    lastResultByCell[resultKey] = summarize(entry, data, snapshotMeta, status, publishReason)
    PCLog.info("[IdleBake] %s cell='%s' arm=%s candidates=%d rejections=%d",
        status, tostring(entry.cellKey), arm, #(data.candidates or {}), #(data.rejections or {}))
    return true
end









function IdleBakeCoordinator.anchorPositionFor(npcId, cellName)
    if not ScheduleConfig.IDLE_CACHE_READS then return nil end
    if not npcId or not cellName then return nil end
    local cellKey = SpatialIdentity.normalizeCellKey(cellName)
    if not cellKey then return nil end
    local listed = SpatialBakeStore.listRows("binding", cellKey, 500)
    local binding = nil
    local wanted = tostring(npcId)
    for i = 1, #listed.rows do
        local canonical = listed.rows[i].canonical
        local owner = type(canonical) == "table" and canonical.owner or nil
        if owner and tostring(owner.id) == wanted then
            binding = canonical
            break
        end
    end
    if not binding or not binding.candidateId then return nil end
    local row = SpatialBakeStore.getIdleSet(cellKey)
    local set = row and row.canonical or nil
    if not set or type(set.candidates) ~= "table" then return nil end
    for i = 1, #set.candidates do
        local candidate = set.candidates[i]



        if candidate and tostring(candidate.id) == tostring(binding.candidateId) then
            local position = candidate.position
            if position then
                return {
                    x = position.x, y = position.y, z = position.z,
                    yaw = candidate.yaw,
                    candidateId = binding.candidateId,
                }
            end
        end
    end
    return nil
end












function IdleBakeCoordinator.resolveCellPosition(npcId, cellName, opts)
    opts = opts or {}
    local key = npcId and tostring(npcId) or nil
    if not key or key == "" then return nil, "no_npc" end
    if not cellName or cellName == "" then return nil, "no_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cellName)
    if not cellKey then return nil, "no_cell_identity" end
    local npc = opts.npc
    local recordId = opts.recordId
    if not recordId and npc then recordId = npc.recordId end
    recordId = recordId and string.lower(tostring(recordId)) or nil

    local function vectorPosition(pos)
        if type(pos) ~= "table" then return nil end
        local x = tonumber(pos.x or pos[1])
        local y = tonumber(pos.y or pos[2])
        local z = tonumber(pos.z or pos[3])
        if not x or not y or not z then return nil end
        return { x = x, y = y, z = z }
    end


    local effective = opts.effective
    if not effective and recordId and recordId ~= "" then
        local ctx = { actor = npc, actorRecordId = recordId, cellName = cellKey }
        if opts.liveCell then ctx.cell = opts.liveCell end
        local native = ProfileResolver.getNativePositionOverride(ctx)
        if type(native) == "table" then effective = { nativePosition = native } end
    end
    local jsonNative = effective and effective.nativePosition or nil
    if type(jsonNative) == "table" then
        local position = vectorPosition(jsonNative.position)
        if position then
            local wanderPkg, isStatic = nil, nil
            if type(jsonNative.wanderPackage) == "table" then
                local wp = jsonNative.wanderPackage
                local kind = string.lower(tostring(wp.type or "wander"))
                if kind == "static" then
                    isStatic = true
                elseif kind == "wander" or kind == "idle" then
                    local distance = tonumber(wp.radius or wp.distance) or 0
                    wanderPkg = {
                        type = "Wander",
                        distance = distance,
                        duration = tonumber(wp.duration) or 0,
                        idle = WanderPackage.copyIdle(wp.idle),
                        isRepeat = wp.isRepeat ~= false,
                    }
                end
            end
            PCLog.info("[IdleBakeCoordinator] resolveCellPosition npc=%s cell=%s source=json_anchor",
                key, cellKey)
            return {
                position = position,
                yaw = tonumber(jsonNative.yaw),
                source = "json_anchor",
                candidateId = nil,
                wanderPackage = wanderPkg,
                static = isStatic,
            }
        end
    end




    local home = NPCState.loadStoredNativeOriginData(key)
    if home and home.cellName and SpatialIdentity.normalizeCellKey(home.cellName) == cellKey then
        local position = vectorPosition({ x = home.x, y = home.y, z = home.z })
        if position then
            PCLog.info("[IdleBakeCoordinator] resolveCellPosition npc=%s cell=%s source=native_home",
                key, cellKey)
            return {
                position = position,
                yaw = tonumber(home.yaw),
                source = "native_home",
                candidateId = nil,
                wanderPackage = nil,
                static = nil,
            }
        end
    end








    if SpatialIdentity.cellKeyIsExterior(cellKey) then
        return nil, "exterior_disabled"
    end
    if recordId and recordId ~= ""
        and not ProfileResolver.getIdleAnchors({ actor = npc, actorRecordId = recordId, cellName = cellKey,
            cell = opts.liveCell }) then
        ReturnAnchor.clear(key, cellKey)
        return nil, "wander_visit"
    end
    if not (ScheduleConfig.IDLE_CACHE_READS or ScheduleConfig.IDLE_CACHE_WRITES) then
        return nil, "idle_disabled"
    end
    if opts.existingOnly then
        local boundAnchor = IdleBakeCoordinator.anchorPositionFor(key, cellKey)
        if boundAnchor and boundAnchor.x and boundAnchor.y and boundAnchor.z
            and boundAnchor.candidateId then







            local served = false
            local row = SpatialBakeStore.getIdleSet(cellKey)
            local set = row and row.canonical or nil
            if set and type(set.candidates) == "table" then
                for i = 1, #set.candidates do
                    local candidate = set.candidates[i]
                    if candidate
                        and tostring(candidate.id) == tostring(boundAnchor.candidateId) then
                        served = IdleAllocator.seedAvailableTo(candidate, key, {})
                        break
                    end
                end
            end
            if served then
                ReturnAnchor.publish(key, cellKey, boundAnchor, tonumber(boundAnchor.yaw), "baked_anchor")
                PCLog.info("[IdleBakeCoordinator] resolveCellPosition npc=%s cell=%s source=baked_anchor candidate=%s (existing)",
                    key, cellKey, tostring(boundAnchor.candidateId))
                return {
                    position = { x = boundAnchor.x, y = boundAnchor.y, z = boundAnchor.z },
                    yaw = tonumber(boundAnchor.yaw),
                    source = "baked_anchor",
                    candidateId = boundAnchor.candidateId,
                    wanderPackage = {
                        type = "Wander",
                        distance = 0,
                        duration = 0,
                        idle = WanderPackage.copyIdle(),
                        isRepeat = true,
                    },
                    static = true,
                }
            end
            return nil, "stale_binding"
        end
        return nil, "no_existing_binding"
    end
    local row = SpatialBakeStore.getIdleSet(cellKey)
    local set = row and row.canonical or nil
    if not set or type(set.candidates) ~= "table" then
        return nil, "no_idle_set"
    end
    local listed = SpatialBakeStore.listRows("binding", cellKey, 500)
    local bindings = {}
    for i = 1, #listed.rows do
        local canonical = listed.rows[i].canonical
        if type(canonical) == "table" and canonical.owner and canonical.owner.id then
            bindings[tostring(canonical.owner.id)] = canonical
        end
    end
    local liveCell = opts.liveCell
    if not liveCell then
        local players = world.players
        local player = players and players[1]
        liveCell = player and player.cell or nil
        if liveCell and SpatialIdentity.normalizeCellKey(liveCell) ~= cellKey then
            liveCell = nil
        end
    end
    local resolved, resolveWhy = IdlePlacement.resolveForIdle(key, cellKey, {
        npc = npc,
        liveCell = liveCell,

        anchorAssignment = true,
        set = set,
        bindings = bindings,
        residents = {},
        seeds = {},
    })
    if not resolved or not resolved.position then
        PCLog.info("[IdleBakeCoordinator] resolveCellPosition npc=%s cell=%s baked_miss reason=%s",
            key, cellKey, tostring(resolveWhy))
        return nil, resolveWhy or "no_placement"
    end
    local postPackage = resolved.postPackage or {}
    local binding = IdleAllocator.toBinding(cellKey, {
        npcId = key,
        candidateId = resolved.candidateId,
        stable = true,
        postPackage = postPackage,
    }, { set = set })
    if binding then
        SpatialBakeStore.putBinding("npc", key, cellKey, "idle", binding,
            { identity = set.identity })
    end
    ReturnAnchor.publish(key, cellKey, resolved.position, tonumber(resolved.yaw), "baked_anchor")
    PCLog.info("[IdleBakeCoordinator] resolveCellPosition npc=%s cell=%s source=baked_anchor candidate=%s",
        key, cellKey, tostring(resolved.candidateId))




    return {
        position = { x = resolved.position.x, y = resolved.position.y, z = resolved.position.z },
        yaw = tonumber(resolved.yaw),
        source = "baked_anchor",
        candidateId = resolved.candidateId,
        wanderPackage = {
            type = "Wander",
            distance = 0,
            duration = 0,
            idle = WanderPackage.copyIdle(),
            isRepeat = true,
        },
        static = postPackage.type == "static" or nil,
    }
end

function IdleBakeCoordinator.getStatus()
    local queueSnapshot = {}
    for i = 1, #queue do
        queueSnapshot[i] = { cellKey = queue[i].cellKey, cellName = queue[i].cellName, reason = queue[i].reason }
    end
    local lastResult = nil
    local playerCellKey = SpatialIdentity.normalizeCellKey(playerCell())
    if playerCellKey and lastResultByCell[playerCellKey .. "|D"] then
        lastResult = lastResultByCell[playerCellKey .. "|D"]
    end
    if not lastResult then
        local newest = nil
        for cellKey, result in pairs(lastResultByCell) do
            if not newest or result.atReal > newest.atReal then newest = result end
        end
        lastResult = newest
    end
    local dryRunCells = {}
    for cellKey in pairs(dryRunSets) do dryRunCells[#dryRunCells + 1] = cellKey end
    table.sort(dryRunCells)
    return {
        queueDepth = #queue,
        queue = queueSnapshot,
        inFlight = inFlight and {
            requestId = inFlight.requestId,
            cellKey = inFlight.cellKey,
            cellName = inFlight.cellName,
            reason = inFlight.reason,
            ageSeconds = core.getRealTime() - inFlight.sentAtReal,
        } or nil,
        counters = counters,
        lastResult = lastResult,
        dryRunCells = dryRunCells,
        dryRunCount = #dryRunCells,
        writesEnabled = ScheduleConfig.IDLE_CACHE_WRITES == true,
        proactiveEnabled = ScheduleConfig.IDLE_PROACTIVE_ENABLED == true,
        readsEnabled = ScheduleConfig.IDLE_CACHE_READS == true,
        budgetMs = ScheduleConfig.IDLE_BAKE_BUDGET_MS or 0,
    }
end


function IdleBakeCoordinator.getSet(cellKey, arm)
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    if not normalized then return nil, "invalid_cell_key" end
    local armName = IdleBakeCoordinator.normalizeArm(arm)
    local dryRun = dryRunSets[normalized .. "|" .. armName]
    if dryRun then return dryRun, "dry_run" end
    if arm ~= nil and armName ~= "D" then return nil, "miss" end
    local row, status, reason = SpatialBakeStore.getIdleSet(normalized)
    if row then return row.canonical, status end
    return nil, status, reason
end

function IdleBakeCoordinator.getLastResult(cellKey, arm)
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    if not normalized then return nil end
    if arm ~= nil then
        local exact = lastResultByCell[normalized .. "|" .. IdleBakeCoordinator.normalizeArm(arm)]
        if exact then return exact end
        return nil
    end
    local newest = nil
    local prefix = normalized .. "|"
    for key, result in pairs(lastResultByCell) do
        if key:sub(1, #prefix) == prefix and (not newest or result.atReal > newest.atReal) then
            newest = result
        end
    end
    return newest
end




function IdleBakeCoordinator.probeCell(cell)
    if not cell then
        local players = world.players
        local player = players and players[1]
        cell = player and player.cell
    end
    if not cell then return nil, "no_cell" end
    local snap = CellSnapshot.build(cell, "IdleBakeCoordinator.probeCell")
    if not snap then return nil, "cell_snapshot_failed" end
    local ctx = {
        cell = cell,
        cellName = cell.name or "",
        isExterior = cell.isExterior == true,
        gridX = cell.gridX,
        gridY = cell.gridY,
    }
    local scheduleClass = Collector.classifyCellName(ctx.cellName)
    local classified = IdleVenue.classify(ctx, snap.census, {
        censusEnabled = ScheduleConfig.IDLE_CENSUS_VENUE == true,
        generatorVenue = scheduleClass and scheduleClass.venueType or nil,
    })
    local scores = {}
    for i, entry in ipairs(classified.scores or {}) do
        scores[i] = { venueType = entry.venueType, score = entry.score }
        if i == 1 then scores[i].contributions = entry.contributions end
    end
    return {
        cell = SpatialIdentity.normalizeCellKey(ctx.cell),
        venueType = classified.venueType,
        venueProvenance = classified.venueProvenance,
        thresholdPassed = classified.thresholdPassed == true,
        censusEnabled = ScheduleConfig.IDLE_CENSUS_VENUE == true,
        scheduleClass = scheduleClass,
        counts = snap.census,
        scores = scores,
    }
end




function IdleBakeCoordinator.dumpSets(cellKey, limit, arm)
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    local armName = IdleBakeCoordinator.normalizeArm(arm)
    if normalized then
        local dryRun = dryRunSets[normalized .. "|" .. armName]
        if dryRun then
            return {
                cell = normalized,
                arm = armName,
                rows = { {
                    cellKey = normalized,
                    kind = "idleSet",
                    status = "dry_run",
                    arm = armName,
                    canonical = dryRun,
                } },
                truncated = false,
                bindings = {},
                bindingsTruncated = false,
            }
        end
    end
    local listed = SpatialBakeStore.listRows("idleSet", cellKey, limit or 50)
    local bindings = SpatialBakeStore.listRows("binding", cellKey, limit or 50)
    return {
        cell = cellKey,
        arm = armName,
        rows = listed.rows,
        truncated = listed.truncated,
        bindings = bindings.rows,
        bindingsTruncated = bindings.truncated,
        error = listed.error,
    }
end


function IdleBakeCoordinator.dumpRows(kind, cellKey, limit)
    local listed = SpatialBakeStore.listRows(kind, cellKey, limit or 50)
    return {
        kind = kind,
        cell = cellKey,
        rows = listed.rows,
        truncated = listed.truncated,
        error = listed.error,
    }
end
















function IdleBakeCoordinator.buildIdleContext(cell, cellKey, npcIds)
    local ctx = {
        cell = cell,
        cellKey = cellKey,
        bindings = {},
        residents = {},
        seeds = {},
        ownedElsewhere = {},
        ids = {},
        objects = {},
    }


    local set = dryRunSets[cellKey .. "|D"]
    ctx.setStatus = set and "dry_run" or nil
    if not set then
        local row, status = SpatialBakeStore.getIdleSet(cellKey)
        if row then
            set = row.canonical
            ctx.setStatus = status
        end
    end
    ctx.set = set
    ctx.setFound = set ~= nil
    ctx.venueType = set and set.venueType

    local listed = SpatialBakeStore.listRows("binding", cellKey, 500)
    for i = 1, #listed.rows do
        local canonical = listed.rows[i].canonical
        if type(canonical) == "table" and canonical.owner and canonical.owner.id then
            ctx.bindings[tostring(canonical.owner.id)] = canonical
        end
    end

    local requested = nil
    if type(npcIds) == "table" and #npcIds > 0 then
        requested = {}
        for i = 1, #npcIds do requested[tostring(npcIds[i])] = true end
    end



    local presentById, presentOrder = collectPresentNpcs(cell, cellKey)
    for i = 1, #presentOrder do
        local object = presentById[presentOrder[i]]
        if object and types.NPC.objectIsInstance(object)
                and not types.Player.objectIsInstance(object) then
            local npcId = tostring(object.id)
            local recordId = string.lower(tostring(object.recordId or ""))
            if not requested or requested[npcId] or requested[recordId] then
                ctx.ids[#ctx.ids + 1] = npcId
                ctx.objects[npcId] = object
                local homeCell, position = NPCState.loadNativeOrigin(object)
                if homeCell and SpatialIdentity.normalizeCellKey(homeCell) == cellKey then
                    ctx.residents[npcId] = true
                    if position then
                        ctx.seeds[npcId] = { position = { x = position.x, y = position.y, z = position.z } }
                    end
                end



                local owned = IdlePlacement.ownedIntentsFor(npcId)
                if owned and #owned > 0 then
                    ctx.ownedElsewhere[npcId] = owned[1].reason
                end
            end
        end
    end
    table.sort(ctx.ids, function(a, b) return a < b end)
    ctx.bindingsFound = 0
    for _ in pairs(ctx.bindings) do ctx.bindingsFound = ctx.bindingsFound + 1 end
    return ctx
end









function IdleBakeCoordinator.dryRunRoster(npcIds)
    if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
    local players = world.players
    local player = players and players[1]
    local cell = player and player.cell
    if not cell then return nil, "no_player_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end

    local ctx = IdleBakeCoordinator.buildIdleContext(cell, cellKey, npcIds)
    local plan = IdleAllocator.planCell(cellKey, ctx.ids, {
        set = ctx.set,
        bindings = ctx.bindings,
        residents = ctx.residents,
        seeds = ctx.seeds,
        ownedElsewhere = ctx.ownedElsewhere,
        venueType = ctx.venueType,
    })
    plan.setStatus = ctx.setStatus
    plan.setFound = ctx.setFound
    plan.residents = ctx.residents
    plan.rosterSize = #ctx.ids
    plan.bindingsFound = ctx.bindingsFound
    return plan
end







function IdleBakeCoordinator.resolveProbe(npcIds, allowInstant, cellName)
    if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
    local players = world.players
    local player = players and players[1]
    local cell = player and player.cell
    if cellName then
        cell = world.getCellByName(tostring(cellName))
        if not cell then return nil, "cell_not_found" end
    end
    if not cell then return nil, "no_player_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end

    local ctx = IdleBakeCoordinator.buildIdleContext(cell, cellKey, npcIds)
    ctx.allowInstant = allowInstant
    ctx.liveAreaFingerprint = IdleBakeCoordinator.areaFingerprintForCell(cell)
    local summary = IdlePlacement.probeCell(cellKey, ctx.ids, ctx)
    summary.liveAreaFingerprint = ctx.liveAreaFingerprint
    summary.setStatus = ctx.setStatus
    summary.setFound = ctx.setFound
    summary.bindingsFound = ctx.bindingsFound
    return summary
end








function IdleBakeCoordinator.areaFingerprintForCell(cell)
    if not cell then return nil end
    local snapshot, err = IdleBakeCoordinator.buildSnapshot(cell, "fingerprint")
    if not snapshot then return nil, err end
    return snapshot.areaFingerprint
end






local observedClaims = {}






local observationHolds = {}


local OBSERVATION_HOLD_SECONDS = 1800
local OBSERVATION_DRIFT_TOLERANCE = 64
local OBSERVATION_REWALK_COOLDOWN = 300





sweepObservationHolds = function()
    if not next(observationHolds) then return end
    local now = core.getSimulationTime() or 0
    for npcId, hold in pairs(observationHolds) do
        if now > hold.expiresAt then
            observationHolds[npcId] = nil
        else
            local npc = nil
            local players = world.players
            local player = players and players[1]
            local all = player and player.cell and player.cell:getAll() or {}
            for i = 1, #all do
                local object = all[i]
                if object and types.NPC.objectIsInstance(object) and tostring(object.id) == npcId then
                    npc = object
                    break
                end
            end
            if npc and hold.slotPos then
                local dx = npc.position.x - hold.slotPos.x
                local dy = npc.position.y - hold.slotPos.y
                local dz = npc.position.z - hold.slotPos.z
                local drifted = (dx * dx + dy * dy + dz * dz) > (OBSERVATION_DRIFT_TOLERANCE * OBSERVATION_DRIFT_TOLERANCE)
                if drifted and now >= (hold.rewalkAt or 0) then

                    PCIntentStore.set(npcId, "pendingArrivalWalk", {
                        slotPos = hold.slotPos,
                        yaw = hold.yaw,
                        createdAt = now,
                        source = "idle_observation_hold",
                        cellKey = hold.cellKey,
                        static = true,
                    })
                    npc:sendEvent("PC_HTNIntentDirty", {})
                    hold.rewalkAt = now + OBSERVATION_REWALK_COOLDOWN
                    PCLog.info("[IdleBakeCoordinator] observation hold re-walk npc=%s", npcId)
                end
            end
        end
    end
end

function IdleBakeCoordinator.onArrivalComplete(ev)
    local npc = ev and ev.npc
    if not npc then return end
    local npcId = tostring(npc.id)
    local hold = observationHolds[npcId]
    if not hold then return end
    if (core.getSimulationTime() or 0) > hold.expiresAt then
        observationHolds[npcId] = nil
        return
    end
    PCIntentStore.set(npcId, "scheduleWander", {
        type = "Wander",
        distance = 0,
        duration = 0,
        idle = WanderPackage.copyIdle(),
        isRepeat = true,
    })
    npc:sendEvent("PC_HTNIntentDirty", {})
    PCLog.info("[IdleBakeCoordinator] observation hold re-asserted npc=%s candidate=%s",
        npcId, tostring(hold.candidateId))
end


function IdleBakeCoordinator.getHoldStatus()
    local out = {
        sweepWired = sweepObservationHolds ~= nil,
        holds = {},
    }
    local now = core.getSimulationTime() or 0
    for npcId, hold in pairs(observationHolds) do
        out.holds[#out.holds + 1] = {
            npcId = npcId,
            candidateId = hold.candidateId,
            slotPos = hold.slotPos,
            remaining = math.floor(hold.expiresAt - now),
            rewalkAt = hold.rewalkAt,
        }
    end
    table.sort(out.holds, function(a, b) return a.npcId < b.npcId end)
    return out
end


function IdleBakeCoordinator.releaseObservationHold(npcId)
    local key = npcId and tostring(npcId) or nil
    if key and observationHolds[key] then
        observationHolds[key] = nil
        return { npcId = key, released = true }
    end
    return { npcId = key, released = false }
end













function IdleBakeCoordinator.assignAnchor(npcId, cellName, opts)
    local function decline(reason)
        if reason == "idle_disabled" then
            logSkipOnce("anchor_disabled",
                "[IdleBakeCoordinator] idle anchor skipped: settings 23/24 (idle cache reads/writes) are off")
        else
            PCLog.info("[IdleBakeCoordinator] idle anchor declined npc=%s cell=%s reason=%s",
                tostring(npcId), tostring(cellName), tostring(reason))
        end
        return nil, reason
    end
    if not (ScheduleConfig.IDLE_CACHE_READS or ScheduleConfig.IDLE_CACHE_WRITES) then
        return decline("idle_disabled")
    end
    local key = npcId and tostring(npcId) or nil
    if not key or key == "" then return decline("no_npc") end
    local players = world.players
    local player = players and players[1]
    local cell = cellName and world.getCellByName(tostring(cellName)) or (player and player.cell)
    if not cell then return decline("no_cell") end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return decline("no_cell_identity") end
    local presentById = collectPresentNpcs(cell, cellKey)
    local target = presentById[key]
    if not target then return decline("npc_not_found") end

    local homeCell = NPCState.loadNativeOrigin(target)
    if homeCell and SpatialIdentity.normalizeCellKey(homeCell) == cellKey then
        return decline("native_covered")
    end
    local ctx = IdleBakeCoordinator.buildIdleContext(cell, cellKey, { key })
    if not ctx or not ctx.set then
        local hasRow = SpatialBakeStore.getIdleSet(cellKey) ~= nil
        PCLog.info("[IdleBakeCoordinator] idle set missing npc=%s key='%s' hasRow=%s",
            tostring(key), tostring(cellKey), tostring(hasRow))
        return decline("no_idle_set")
    end
    local resolved, resolveWhy = IdlePlacement.resolveForIdle(key, cellKey, {
        npc = target,
        liveCell = cell,



        anchorAssignment = true,
        set = ctx.set,
        bindings = ctx.bindings,
        residents = ctx.residents,
        seeds = ctx.seeds,
        ownedElsewhere = ctx.ownedElsewhere,
    })
    if not resolved then
        PCLog.info("[IdleBakeCoordinator] idle anchor unresolved npc=%s cell=%s why=%s",
            tostring(key), tostring(cellKey), tostring(resolveWhy))
        return decline("no_placement")
    end
    local postPackage = resolved.postPackage or {}
    local intent = {
        slotPos = { x = resolved.position.x, y = resolved.position.y, z = resolved.position.z },
        yaw = tonumber(resolved.yaw),
        createdAt = core.getSimulationTime(),
        source = "idle_anchor",
        cellKey = cellKey,
        static = postPackage.type == "static" or nil,
    }
    PCIntentStore.set(key, "pendingArrivalWalk", intent)
    target:sendEvent("PC_HTNIntentDirty", {})
    local binding = IdleAllocator.toBinding(cellKey, {
        npcId = key,
        candidateId = resolved.candidateId,



        stable = true,
        postPackage = postPackage,
    }, { set = ctx.set })
    local bindingIdentity = nil
    if binding then
        bindingIdentity = SpatialBakeStore.putBinding("npc", key, cellKey, "idle", binding,
            { identity = ctx.set.identity })
    end
    PCLog.info("[IdleBakeCoordinator] idle anchor assigned npc=%s candidate=%s cell=%s binding=%s",
        key, tostring(resolved.candidateId), tostring(cellKey), tostring(bindingIdentity ~= nil))
    return {
        npcId = key,
        candidateId = resolved.candidateId,
        position = resolved.position,
        yaw = resolved.yaw,
        provenance = resolved.provenance,
        cellKey = cellKey,
    }
end

function IdleBakeCoordinator.walkToIdle(npcId, cellName, opts)
    if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
    opts = opts or {}
    local players = world.players
    local player = players and players[1]
    local cell = player and player.cell
    if cellName then
        cell = world.getCellByName(tostring(cellName))
        if not cell then return nil, "cell_not_found" end
    end
    if not cell then return nil, "no_player_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end

    local wanted = npcId and string.lower(tostring(npcId)) or nil
    local target, targetId = nil, nil
    local all = cell:getAll()
    for i = 1, #all do
        local object = all[i]
        if object and types.NPC.objectIsInstance(object) then
            local id = tostring(object.id)
            local recordId = string.lower(tostring(object.recordId or ""))
            if not wanted or wanted == id or wanted == recordId then
                target, targetId = object, id
                break
            end
        end
    end
    if not target then return nil, "npc_not_found" end

    local ctx = IdleBakeCoordinator.buildIdleContext(cell, cellKey, { targetId })
    local liveAreaFingerprint = IdleBakeCoordinator.areaFingerprintForCell(cell)
    local resolved
    if opts.candidateId then


        local set = ctx.set
        if not set then return nil, "no_idle_set" end
        local wantedCandidate = tostring(opts.candidateId)
        local chosen = nil
        for i = 1, #(set.candidates or {}) do
            if tostring(set.candidates[i].id) == wantedCandidate then
                chosen = set.candidates[i]
                break
            end
        end
        if not chosen then return nil, "candidate_not_found" end
        resolved = IdlePlacement.describeAssignment(cellKey, {
            npcId = targetId,
            candidateId = chosen.id,
            reason = "assigned",
        }, { set = set, bindings = ctx.bindings })
    elseif opts.ignoreObserved ~= false then


        local set = ctx.set
        if not set then return nil, "no_idle_set" end
        local assignment = IdleAllocator.planCell(cellKey, { targetId }, {
            set = set,
            bindings = ctx.bindings,
            residents = ctx.residents,
            seeds = ctx.seeds,
            ownedElsewhere = ctx.ownedElsewhere,
            claimed = observedClaims,
            venueType = ctx.venueType,
        })
        local first = assignment.assignments[1]
        if not first then return nil, "I3:" .. tostring(assignment.unassigned[1] and assignment.unassigned[1].reason) end
        resolved = IdlePlacement.describeAssignment(cellKey, first, { set = set, bindings = ctx.bindings })
    else
        resolved = IdlePlacement.resolveForIdle(targetId, cellKey, {
            npc = target,
            liveCell = cell,
            liveAreaFingerprint = liveAreaFingerprint,
            set = ctx.set,
            bindings = ctx.bindings,
            residents = ctx.residents,
            seeds = ctx.seeds,
            ownedElsewhere = ctx.ownedElsewhere,
        })
    end
    if not resolved then return nil, "no_placement" end

    local postPackage = resolved.postPackage or {}
    local intent = {
        slotPos = { x = resolved.position.x, y = resolved.position.y, z = resolved.position.z },
        yaw = tonumber(resolved.yaw),
        createdAt = core.getSimulationTime(),
        source = "idle_observation",
        cellKey = cellKey,
        static = postPackage.type == "static" or nil,
    }
    PCIntentStore.set(targetId, "pendingArrivalWalk", intent)
    target:sendEvent("PC_HTNIntentDirty", {})
    observedClaims[resolved.candidateId] = targetId
    observationHolds[targetId] = {
        candidateId = resolved.candidateId,
        cellKey = cellKey,
        slotPos = intent.slotPos,
        yaw = intent.yaw,
        expiresAt = (core.getSimulationTime() or 0) + OBSERVATION_HOLD_SECONDS,
    }
    PCLog.info("[IdleBakeCoordinator] idle observation walk npc=%s candidate=%s static=%s cell=%s",
        tostring(targetId), tostring(resolved.candidateId), tostring(intent.static == true), tostring(cellKey))
    return {
        npcId = targetId,
        candidateId = resolved.candidateId,
        position = resolved.position,
        yaw = resolved.yaw,
        static = intent.static == true,
        provenance = resolved.provenance,
        postPackage = postPackage,
        cellKey = cellKey,
    }
end





local function teleportToSpot(actor, cell, position, yaw)
    if not (actor and cell and position) then return false end

    if types.Player.objectIsInstance(actor) then return false end
    if actor.isPlayer then return false end
    local target = util.vector3(position.x, position.y, position.z)



    if yaw then

        actor:teleport(cell, target, { rotation = util.transform.rotateZ(yaw), onGround = true })
    else
        actor:teleport(cell, target, { onGround = true })
    end
    return true
end





function IdleBakeCoordinator.applyAssignments(opts)
    if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
    opts = opts or {}
    local players = world.players
    local player = players and players[1]
    local cell = player and player.cell
    if opts.cellName then
        cell = world.getCellByName(tostring(opts.cellName))
        if not cell then return nil, "cell_not_found" end
    end
    if not cell then return nil, "no_player_cell" end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_identity" end

    local row = SpatialBakeStore.getIdleSet(cellKey, opts.arm)
    if not row then
        IdleBakeCoordinator.requestBake(cellKey, tostring(cell.name), "harness", opts.arm)
        return {
            cellKey = cellKey,
            status = "bake_requested",
            note = "no idle set for this cell yet; bake queued, call idle_apply again when the bake completes",
        }
    end

    local ctx = IdleBakeCoordinator.buildIdleContext(cell, cellKey, opts.npcIds)
    ctx.allowInstant = true
    ctx.force = true
    local summary = IdlePlacement.probeCell(cellKey, ctx.ids, ctx)

    local applied = {}
    for i = 1, #summary.resolved do
        local entry = summary.resolved[i]
        local actor = ctx.objects[entry.npcId]


        local actorCell = actor and actor.cell
        local inCell = actorCell ~= nil and SpatialIdentity.normalizeCellKey(actorCell) == cellKey
        if actor and inCell and entry.position then
            teleportToSpot(actor, cell, entry.position, entry.yaw)
            applied[#applied + 1] = {
                npcId = entry.npcId,
                name = tostring(actor.recordId or ""),
                candidateId = entry.candidateId,
                provenance = entry.provenance,
                position = entry.position,
                yaw = entry.yaw,
            }
        end
    end

    return {
        cellKey = cellKey,
        status = "applied",
        venueType = ctx.venueType,
        applied = applied,
        vetoed = summary.vetoed,
        counts = summary.counts,
    }
end




function IdleBakeCoordinator.resetRuntimeState()
    queue = {}
    inFlight = nil
    lastBakeAtByCell = {}
    lastResultByCell = {}
    dryRunSets = {}
    counters = { requests = 0, results = 0, failed = 0, published = 0, dryRuns = 0, dropped = 0 }
    skipLogged = {}
    lastVisitedCell = nil
    visitedRequestedAt = {}
    observedClaims = {}
    observationHolds = {}
end

return IdleBakeCoordinator
