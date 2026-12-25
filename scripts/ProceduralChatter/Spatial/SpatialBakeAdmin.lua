











local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local core = require('openmw.core')

local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local FurnitureBakeQueue = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")
local SpatialObservation = require("scripts.ProceduralChatter.Spatial.SpatialObservation")
local SleepConfig = require("scripts.ProceduralChatter.Sleep.Config")

local SpatialBakeAdmin = {}

local VALID_KINDS = {
    door = true,
    seat = true,
    bed = true,
    sequenceTarget = true,
    pointSet = true,
    idleSet = true,
    binding = true,
}

local function isDebug()
    return ScheduleConfig.DEBUG_MODE == true
end

local function currentEpoch()
    return SpatialBakeStore.getMeta().activeEpoch
end









function SpatialBakeAdmin.clearSpatialCache(opts)
    if not isDebug() then return nil, "debug_mode_disabled" end
    if type(opts) ~= "table" or opts.all == true
        or (opts.kind == nil and opts.cell == nil and opts.identity == nil and opts.binding == nil) then
        local epoch = SpatialBakeStore.bumpEpoch("manual_clear_all")
        return { mode = "all", epoch = epoch, deleted = 0, truncated = false }
    end

    if opts.binding ~= nil then
        local b = opts.binding
        if type(b) ~= "table" or b.ownerType == nil or b.ownerId == nil or b.purpose == nil or b.cell == nil then
            return nil, "invalid_binding_selector"
        end
        local cellKey = SpatialIdentity.normalizeCellKey(b.cell)
        if not cellKey then return nil, "invalid_cell_key" end
        local identity = SpatialIdentity.bindingKey(b.ownerType, b.ownerId, cellKey, b.purpose)
        local result = SpatialBakeStore.deleteEntry("binding", identity)
        if not result then return nil, "delete_failed" end
        return {
            mode = "binding",
            kind = "binding",
            cell = cellKey,
            deleted = result.deleted,
            truncated = result.truncated,
            epoch = currentEpoch(),
        }
    end

    if opts.identity ~= nil then
        if type(opts.kind) ~= "string" or not VALID_KINDS[opts.kind] then
            return nil, "identity_requires_valid_kind"
        end
        local result = SpatialBakeStore.deleteEntry(opts.kind, opts.identity)
        if not result then return nil, "delete_failed" end
        return {
            mode = "entry",
            kind = opts.kind,
            deleted = result.deleted,
            truncated = result.truncated,
            epoch = currentEpoch(),
        }
    end

    local kind = opts.kind
    if kind ~= nil and not VALID_KINDS[kind] then return nil, "invalid_kind" end
    local result, err = SpatialBakeStore.deleteScope(kind, opts.cell, opts.budget)
    if not result then return nil, err or "delete_failed" end
    return {
        mode = opts.cell ~= nil and "cell" or "kind",
        kind = kind,
        cell = opts.cell,
        deleted = result.deleted,
        truncated = result.truncated,
        epoch = currentEpoch(),
    }
end








function SpatialBakeAdmin.writeMalformedFixtures()
    if not isDebug() then return nil, "debug_mode_disabled" end
    local meta = SpatialBakeStore.getMeta()
    local cellKey = "Fixture: Malformed Row Cell"
    local identity = SpatialIdentity.idleSetKey(cellKey)
    SpatialBakeStore.debugWriteRawEntry("idleSet", identity, {
        schemaVersion = SpatialBakeStore.SCHEMA_VERSION,
        epoch = meta.activeEpoch,
        kind = "idleSet",
        identity = identity,
        cellKey = cellKey,
        canonical = {
            solverVersion = 1,
            areaFingerprint = "fixture",
            venueType = "generic",
            venueProvenance = "generic",
            candidates = {
                { id = "fixture_1", position = { x = 0, y = 0, z = 0 } },
            },
        },
        status = "valid",
        bakedAt = 0,
    })
    local bindingIdentity = SpatialIdentity.bindingKey("npc", "fixture_npc", cellKey, "idle")
    SpatialBakeStore.debugWriteRawEntry("binding", bindingIdentity, {
        schemaVersion = SpatialBakeStore.SCHEMA_VERSION,
        epoch = meta.activeEpoch,
        kind = "binding",
        identity = bindingIdentity,
        cellKey = cellKey,
        canonical = "not-a-table",
        status = "valid",
        bakedAt = 0,
    })
    return {
        cell = cellKey,
        entries = {
            { kind = "idleSet", identity = identity },
            { kind = "binding", identity = bindingIdentity },
        },
    }
end













function SpatialBakeAdmin.writeFurnitureRowFixture(opts)
    if not isDebug() then return nil, "debug_mode_disabled" end
    opts = opts or {}
    local objectId = opts.objectId
    if objectId == nil or tostring(objectId) == "" then return nil, "missing_object_id" end
    local kind = opts.kind
    if kind ~= "seat" and kind ~= "bed" then
        kind = (opts.interaction == "sleep") and "bed" or "seat"
    end
    local interaction = kind == "bed" and "sleep" or "sit"
    local world = require("openmw.world")
    local util = require("openmw.util")
    local obj = world.getObjectByFormId("FormId:" .. tostring(objectId))
    if not obj or not obj:isValid() then return nil, "object_not_loaded" end
    local cellKey = SpatialIdentity.normalizeCellKey(obj.cell)
    if not cellKey then return nil, "invalid_cell_key" end
    local SpatialPlacementResolver =
        require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
    local profileId = opts.profileId
    if profileId == nil then
        local FurnitureProfiles =
            require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
        local slots = FurnitureProfiles.getSlots(obj, interaction)
        profileId = slots and slots[1] and slots[1].profileId or ("fixture_" .. kind)
    end
    local slotIndex = tonumber(opts.slotIndex) or 1
    local facts = SpatialPlacementResolver.liveObjectFacts(obj, interaction, profileId, slotIndex)
    local pos = facts.position
    if not pos then return nil, "no_object_position" end
    local yaw = facts.yaw or 0
    local fwd = obj.rotation * util.vector3(0, 1, 0)
    local facing = { x = fwd.x, y = fwd.y, z = fwd.z }
    local exitPos = { x = pos.x + facing.x * 50, y = pos.y + facing.y * 50, z = pos.z }

    local payload, encodeErr
    if kind == "bed" then
        local exits = {}
        for i = 1, 8 do
            local ang = (i - 1) / 8 * math.pi * 2
            exits[i] = {
                id = "fixture_" .. i,
                position = { x = pos.x + math.sin(ang) * 90, y = pos.y + math.cos(ang) * 90, z = pos.z },
                score = 0,
                farEnough = true,
                horizontalDistance = 90,
                wallPenalty = 0,
                provenance = "fixture",
            }
        end
        payload, encodeErr = FurnitureBakeCodec.encodeBed({
            surface = {
                hitPosition = pos,
                localZ = 0,
                method = "fallback",
                fallback = true,
                validatedZ = pos.z,
            },
            pose = {
                position = { x = pos.x, y = pos.y, z = pos.z + SleepConfig.BED_Z_OFFSET },
                yaw = yaw + math.pi,
                animationId = "slee8",
            },
            exits = exits,
            ring = {
                expected = 8, attempted = 8, projected = 8, missed = 0,
                aboveMattress = 0, floor = 8, complete = true,
            },
        }, {
            cellKey = cellKey,
            object = facts,
            interaction = "sleep",
            slotIndex = slotIndex,
            slotId = "fixture",
            profileId = profileId,
            winner = {
                source = "static_fan",
                exitId = "fixture_1",
                exitIndex = 1,
                position = exits[1].position,
            },
        })
    else
        local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
        payload, encodeErr = FurnitureBakeCodec.encodeSeat({
            fan = {
                {
                    id = "fixture_primary", group = "sameGround",
                    approachPos = exitPos, groundDelta = 0,
                    navGroundDelta = 0, rayClearance = 0,
                },
            },
            hitPos = pos,
            facingDirection = facing,
            finalPos = { x = pos.x, y = pos.y, z = pos.z - 36 },
            finalYaw = yaw,
            seatType = SittingSeatUtils.inferSeatTypeFromRecordId(obj.recordId),
            surfaceMode = "surface",
            zOffset = -36,
            fwdOffset = -7,
            scale = facts.scale or 1.0,
            animationId = "pcdbssit5",
        }, {
            cellKey = cellKey,
            object = facts,
            slotIndex = slotIndex,
            slotId = "fixture",
            profileId = profileId,
            targetHash = "",
            winner = {
                source = "static_fan", candidateId = "fixture_primary",
                group = "sameGround", position = exitPos,
            },
        })
    end
    if not payload then return nil, "encode:" .. tostring(encodeErr) end

    local row, putErr
    if kind == "bed" then
        row, putErr = SpatialBakeStore.putBed({
            cellKey = cellKey,
            objectId = tostring(objectId),
            interaction = "sleep",
            profileId = profileId,
            slotIndex = slotIndex,
            canonical = payload,
            evidence = { source = "fixture" },
            lastValidatedAt = core.getSimulationTime(),
        })
    else
        row, putErr = SpatialBakeStore.putSeat({
            cellKey = cellKey,
            objectId = tostring(objectId),
            interaction = "sit",
            profileId = profileId,
            slotIndex = slotIndex,
            canonical = payload,
            evidence = { source = "fixture" },
            lastValidatedAt = core.getSimulationTime(),
        })
    end
    if not row then return nil, "put:" .. tostring(putErr) end
    return {
        mode = "write",
        kind = kind,
        identity = row.identity,
        cellKey = cellKey,
        objectId = tostring(objectId),
        slotIndex = slotIndex,
        profileId = profileId,
        placementKey = SpatialIdentity.entryKey(kind, row.identity),
        position = payload.final and payload.final.position or payload.final.position,
        yaw = payload.final and payload.final.yaw,
    }
end
















function SpatialBakeAdmin.writeBackgroundBindingFixture(opts)
    if not isDebug() then return nil, "debug_mode_disabled" end
    opts = opts or {}
    local ownerId = opts.ownerId
    local cellKey = SpatialIdentity.normalizeCellKey(opts.cellKey)
    local purpose = opts.purpose
    if ownerId == nil or tostring(ownerId) == "" then return nil, "missing_owner_id" end
    if not cellKey then return nil, "invalid_cell_key" end
    if purpose ~= "seat" and purpose ~= "bed" then return nil, "invalid_purpose" end
    local ownerType = opts.ownerType or "npc"
    local identity = SpatialIdentity.bindingKey(ownerType, tostring(ownerId), cellKey, purpose)
    if opts.deleteBinding == true then
        local result = SpatialBakeStore.deleteEntry("binding", identity)
        if not result then return nil, "delete_failed" end
        return { mode = "delete", identity = identity, deleted = result.deleted }
    end

    local kind = purpose
    local row = nil
    if opts.candidateId ~= nil then
        local read, status, reason = SpatialBakeStore.getRow(kind, tostring(opts.candidateId))
        if not read then return nil, "row_" .. tostring(reason or status) end
        row = read
    elseif opts.objectId ~= nil then
        local rows, reason = SpatialBakeStore.findRowsForObject(kind, cellKey,
            tostring(opts.objectId), {
                slotIndex = tonumber(opts.slotIndex),
                profileId = opts.profileId,
                limit = 64,
            })
        if not rows or #rows == 0 then return nil, "no_baked_row:" .. tostring(reason) end
        row = rows[1]
    else
        return nil, "missing_row_reference"
    end
    if row.cellKey ~= cellKey then return nil, "row_cell_mismatch" end

    local canonical = row.canonical or {}
    local object = canonical.object or {}
    local pointed = {
        kind = kind,
        cellKey = cellKey,
        objectId = tostring(object.objectId or ""),
        interaction = kind == "seat" and "sit" or "sleep",
        profileId = canonical.profileId,
        slotIndex = tonumber(canonical.slotIndex) or 1,
        targetHash = canonical.targetHash,
    }
    if pointed.objectId == "" then return nil, "row_missing_object" end
    local written, err = SpatialBakeStore.putBinding(ownerType, tostring(ownerId), cellKey, purpose, {
        owner = { type = ownerType, id = tostring(ownerId) },
        purpose = purpose,
        mode = opts.mode or "hard",
        stable = opts.stable ~= false,
        fallback = opts.fallback or "door",
        pointed = pointed,
    })
    if not written then return nil, "put_binding:" .. tostring(err) end
    return {
        mode = "write",
        identity = written.identity,
        owner = written.canonical.owner,
        purpose = written.canonical.purpose,
        bindingMode = written.canonical.mode,
        fallback = written.canonical.fallback,
        placementKey = written.canonical.placementKey,
        candidateId = written.canonical.candidateId,
        objectId = pointed.objectId,
        slotIndex = pointed.slotIndex,
        profileId = pointed.profileId,
        targetHash = pointed.targetHash,
    }
end







function SpatialBakeAdmin.getStatus()
    local meta = SpatialBakeStore.getMeta()
    local counts = {}
    local total = 0
    for kind in pairs(VALID_KINDS) do
        local n = SpatialBakeStore.countRows(kind)
        counts[kind] = n
        total = total + n
    end
    return {
        schemaVersion = meta.schemaVersion,
        activeEpoch = meta.activeEpoch,
        loadOrderFingerprint = meta.loadOrderFingerprint,
        dataFingerprints = meta.dataFingerprints,
        resolverVersions = meta.resolverVersions,
        idleSolverVersion = SpatialBakeStore.IDLE_SOLVER_VERSION,
        totalRows = total,
        counts = counts,
        stats = SpatialBakeStore.getStats(),


        queue = FurnitureBakeQueue.getQueueStats(),


        evidence = SpatialObservation.getEvidenceStats(),
        identityNormalization = SpatialIdentity.runNormalizationTests(),
        counters = SpatialCounters.snapshot(),
        config = {
            debugMode = isDebug(),
            spatialObservationLearning = ScheduleConfig.SPATIAL_OBSERVATION_ENABLED == true,
            spatialBackgroundFurniture = ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE == true,
            spatialBakeBudgetCount = ScheduleConfig.SPATIAL_BAKE_BUDGET_COUNT or 0,
            spatialBakeBudgetMs = ScheduleConfig.SPATIAL_BAKE_BUDGET_MS or 0,
            idleCacheReads = ScheduleConfig.IDLE_CACHE_READS == true,
            idleCacheWrites = ScheduleConfig.IDLE_CACHE_WRITES == true,
            idleProactiveBake = ScheduleConfig.IDLE_PROACTIVE_ENABLED == true,
            idleBakeBudgetMs = ScheduleConfig.IDLE_BAKE_BUDGET_MS or 0,
            idleCensusVenue = ScheduleConfig.IDLE_CENSUS_VENUE == true,
        },
    }
end

return SpatialBakeAdmin
