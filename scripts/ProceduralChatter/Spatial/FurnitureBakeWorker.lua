

















local core = require("openmw.core")
local nearby = require("openmw.nearby")
local util = require("openmw.util")
local self = require("openmw.self")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local FurnitureSolveKernel = require("scripts.ProceduralChatter.Shared.FurnitureSolveKernel")
local WorkSpotKernel = require("scripts.ProceduralChatter.Shared.WorkSpotKernel")
local WorkSpots = require("scripts.ProceduralChatter.Shared.WorkSpots")
local BakeAgentBounds = require("scripts.ProceduralChatter.Spatial.BakeAgentBounds")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local SitAnimation = require("scripts.ProceduralChatter.Shared.SitAnimation")
local ScalePolicy = require("scripts.ProceduralChatter.Shared.ScalePolicy")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local BedWalks = require("scripts.ProceduralChatter.Spatial.BedWalks")
local SurfaceTiles = require("scripts.ProceduralChatter.Spatial.SurfaceTiles")

local FurnitureBakeWorker = {}




local DEFAULT_BUDGET_MS = 2


local SEAT_SANITY_Z_DELTA = 120

local CHAIR_MIN_BEST_CLEARANCE = 35

FurnitureBakeWorker.isActive = false

local activeJob = nil
local stats = { batches = 0, cancelled = 0, items = 0, itemsStored = 0, itemsRejected = 0, itemsFailed = 0 }

local function count(name, units)
    if SpatialCounters.isEnabled() then SpatialCounters.add("spatialBakeQueue." .. name, units) end
end





local function objectById(objectId)
    if objectId == nil or tostring(objectId) == "" then return nil end
    local obj = nearby.getObjectByFormId("FormId:" .. tostring(objectId))
    if not obj then return nil end
    if not obj:isValid() then return nil end
    return obj
end

local function tableToVec3(value)
    if type(value) ~= "table" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if not x or not y or not z then return nil end
    return util.vector3(x, y, z)
end

local function objectModel(obj)
    local rec = obj.type.record(obj)
    return rec and rec.model or ""
end

local function objectYaw(obj)
    if obj.rotation then return obj.rotation:getYaw() end
    return nil
end



local function objectFacts(obj, profileId, slotIndex)
    local position = obj.position
    return {
        objectId = tostring(obj.id),
        recordId = obj.recordId,
        contentFile = obj.contentFile,
        model = objectModel(obj),
        position = position and { x = position.x, y = position.y, z = position.z } or nil,
        yaw = objectYaw(obj),
        scale = ScalePolicy.placementScale(obj),
        profileId = profileId,
        slotIndex = slotIndex,
    }
end

local inferSeatType = require("scripts.ProceduralChatter.Shared.FurnitureProfileFallbacks").inferSeatType

local function failure(descriptor, reason)
    return {
        status = "failed",
        interaction = descriptor and descriptor.interaction or nil,
        identity = descriptor and descriptor.identity or nil,
        placementKey = descriptor and descriptor.placementKey or nil,
        reason = tostring(reason or "failed"),
    }
end




local function chooseStaticSeatWinner(fan)
    local fallback = nil
    for i = 1, #(fan or {}) do
        local member = fan[i]
        if type(member) == "table" and type(member.id) == "string" and member.id ~= "" then
            if (member.group or "sameGround") == "sameGround" then return member end
            fallback = fallback or member
        end
    end
    return fallback
end

local function identityResult(kind, interaction, payload)
    local identity
    if kind == "seat" then
        identity = FurnitureBakeCodec.seatIdentity(payload.cellKey, payload.object.objectId,
            interaction, payload.profileId, payload.slotIndex, payload.targetHash)
    else
        identity = FurnitureBakeCodec.bedIdentity(payload.cellKey, payload.object.objectId,
            interaction, payload.profileId, payload.slotIndex, payload.targetHash)
    end
    return {
        identity = identity,
        placementKey = SpatialIdentity.entryKey(kind, identity),
    }
end





local function seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode, reason)
    local payload, encodeErr = FurnitureBakeCodec.encodeSeatReject({
        object = objectFacts(obj, profileId, slotIndex),
        cellKey = descriptor.cellKey,
        interaction = "sit",
        slotIndex = slotIndex,
        slotId = descriptor.slotId or (slot and slot.slotId) or nil,
        profileId = profileId,
        targetHash = descriptor.targetHash,
        seatType = seatType,
        surfaceMode = surfaceMode,
        reason = reason,
    })
    if not payload then return failure(descriptor, "reject_encode:" .. tostring(encodeErr)) end
    local ids = identityResult("seat", "sit", payload)
    return {
        status = "rejected",
        interaction = "sit",
        identity = ids.identity,
        placementKey = ids.placementKey,
        rejectReason = reason,
        payload = payload,
    }
end

local function solveSeat(descriptor)
    local t = FrameTiming.mark()
    local obj = objectById(descriptor.objectId)
    if not obj then return failure(descriptor, "object_not_loaded") end
    local slots, profile = FurnitureProfiles.getSlots(obj, "sit")
    t = FrameTiming.part("bake.profile", t)
    if not profile then return failure(descriptor, "no_profile") end
    local slotIndex = math.floor(tonumber(descriptor.slotIndex) or 1)
    if slotIndex < 1 then slotIndex = 1 end
    local slot = slots and (slots[slotIndex] or slots[1]) or nil
    local profileId = tostring(profile.profileId or "")
    if profileId ~= tostring(descriptor.profileId or "") then
        return failure(descriptor, "profile_mismatch")
    end
    local seatType = profile.seatType or inferSeatType(obj.recordId)
    local surfaceMode = profile.surfaceMode or "surface"

    local animationId = SitAnimation.chooseSitAnimation()
    local animationOffset = nil
    if animationId then
        animationOffset = FurnitureProfiles.getAnimationOffset(profile, animationId, "sit", obj, slot)
        if not animationOffset and string.lower(tostring(animationId)) == "pcdbssit5" then

            animationOffset = {
                finalRightOffset = 0,
                finalForwardOffset = 0,
                finalZOffset = 30,
                yawOffset = 0,
            }
        end
    end
    local scale = ScalePolicy.placementScale(obj)
    local opts = {
        seatType = seatType,
        surfaceMode = surfaceMode,
        slotIndex = slotIndex,
        animationId = animationId,
        animationOffset = animationOffset,
        scale = scale,
        barTarget = objectById(descriptor.barTargetId),
        tableTarget = objectById(descriptor.tableTargetId),
        facePoint = descriptor.facePoint,
        named = descriptor.named,
        loggerTag = "FurnitureBakeWorker",
    }

    local static, solveErr
    if seatType == "bench" then
        static, solveErr = FurnitureSolveKernel.solveBenchStatic(obj, profile, slot, opts)
    elseif seatType == "backed_chair" or seatType == "single_seat_bench" then
        static, solveErr = FurnitureSolveKernel.solveChairStatic(obj, profile, slot, opts)
    else
        static, solveErr = FurnitureSolveKernel.solveStoolStatic(obj, profile, slot, opts)
    end
    if not static then
        if FurnitureBakeCodec.isStaticSeatRejectReason(solveErr) then
            return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
                solveErr)
        end
        return failure(descriptor, solveErr or "unresolvable_geometry")
    end
    FurnitureSolveKernel.readTableAhead(static)
    t = FrameTiming.part("bake.static", t)

    local hitVec = tableToVec3(static.hitPos)
    local facingVec = tableToVec3(static.facing)
    if not hitVec or not facingVec then
        return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
            "unresolvable_geometry")
    end

    if not descriptor.named then
        local verticalDelta = math.abs(hitVec.z - obj.position.z)
        if verticalDelta > SEAT_SANITY_Z_DELTA then
            return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
                "vertical_sanity_" .. tostring(math.floor(verticalDelta)))
        end
        local blocked, blockReason = FurnitureSolveKernel.staticClearanceBlocked(
            hitVec, facingVec, obj, ScalePolicy.clearanceObjectScale(obj))
        if blocked then
            return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
                blockReason or "unresolvable_geometry")
        end
        if seatType == "backed_chair" or seatType == "single_seat_bench" then
            if #static.fan == 0 or (tonumber(static.bestClearance) or 0) < CHAIR_MIN_BEST_CLEARANCE then
                return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
                    "no_approachable_position")
            end
        elseif #static.fan == 0 then
            return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
                "no_approachable_position")
        end
    end
    local winner = chooseStaticSeatWinner(static.fan)
    if not winner then
        return seatRejectPayload(descriptor, obj, profileId, slot, slotIndex, seatType, surfaceMode,
            "no_approachable_position")
    end

    local tableTop, tableEdge = static.tableTop, static.tableEdge
    local reachNear, reachFar = FurnitureSolveKernel.tableReachAhead(static.pose and static.pose.position,
        static.facing, tableTop)
    FrameTiming.part("bake.reach", t)
    local payload, encodeErr = FurnitureBakeCodec.encodeSeat({
        fan = static.fan,
        hitPos = static.hitPos,
        facingDirection = static.facing,
        finalPos = static.pose and static.pose.position or nil,
        finalYaw = static.pose and static.pose.yaw or nil,
        animationId = animationId,
        animationOffset = animationOffset,

        exitPos = winner.approachPos,
        seatType = static.seatType or seatType,
        surfaceMode = static.surfaceMode or surfaceMode,
        zOffset = static.zOffset,
        fwdOffset = static.fwdOffset,
        scale = scale,
        tableTop = tableTop,
        tableEdge = tableEdge,
        tableReachNear = reachNear,
        tableReachFar = reachFar,
        serveAt = static.serveAt,
        rejects = static.rejects,
        slotIndex = slotIndex,
    }, {
        object = objectFacts(obj, profileId, slotIndex),
        cellKey = descriptor.cellKey,
        interaction = "sit",
        slotIndex = slotIndex,
        slotId = descriptor.slotId or (slot and slot.slotId) or nil,
        profileId = profileId,
        targetHash = descriptor.targetHash,
        winner = {
            source = "static_fan",
            candidateId = winner.id,
            group = winner.group,
            position = winner.approachPos,
        },
    })
    if not payload then return failure(descriptor, "encode:" .. tostring(encodeErr)) end
    local ids = identityResult("seat", "sit", payload)
    return {
        status = "valid",
        interaction = "sit",
        identity = ids.identity,
        placementKey = ids.placementKey,
        payload = payload,
    }
end





local function solveBed(descriptor)
    local obj = objectById(descriptor.objectId)
    if not obj then return failure(descriptor, "object_not_loaded") end
    local slots, profile = FurnitureProfiles.getSlots(obj, "sleep")



    local profileId = profile and tostring(profile.profileId or "") or ""
    if profileId ~= tostring(descriptor.profileId or "") then
        return failure(descriptor, "profile_mismatch")
    end
    local slotIndex = math.floor(tonumber(descriptor.slotIndex) or 1)
    if slotIndex < 1 then slotIndex = 1 end
    local poseSlot = slots and slots[slotIndex] or nil
    if not poseSlot and slotIndex > 1 then return failure(descriptor, "slot_missing") end
    if not poseSlot then

        local bp = obj.position
        poseSlot = {
            pos = util.vector3(bp.x, bp.y, bp.z),
            facing = util.vector3(0, 1, 0),
            isOverride = false,
        }
    end
    local animationOffset = profile
        and FurnitureProfiles.getAnimationOffset(profile, "slee8", "sleep")
        or nil
    local static, solveErr = FurnitureSolveKernel.solveBedStatic(obj, profile, {
        poseSlot = poseSlot,
        animationOffset = animationOffset,
        animationId = "slee8",
        slotIndex = slotIndex,
        slotId = poseSlot.slotId,
        loggerTag = "FurnitureBakeWorker",
    })
    if not static then return failure(descriptor, solveErr or "surface_unresolved") end
    local exits = static.exits
    if type(exits) ~= "table" or #exits == 0 then
        return failure(descriptor, "no_exit")
    end
    local ranked, selected = FurnitureSolveKernel.rankBedExits(exits, nil, "FurnitureBakeWorker")
    if not selected then return failure(descriptor, "no_exit") end



    local validation, navReason, navTrace = FurnitureSolveKernel.validateBedWinnerHeadroom(
        obj.position, ranked, { loggerTag = "FurnitureBakeWorker", requireNavmesh = true, every = true })
    if not validation then



        local empty = FurnitureSolveKernel.applyBedWinnerValidation(static, nil)
        local _, refusal = FurnitureBakeCodec.encodeBed(empty, {
            object = objectFacts(obj, profileId, slotIndex),
            cellKey = descriptor.cellKey,
            interaction = "sleep",
            slotIndex = slotIndex,
            slotId = poseSlot.slotId,
            profileId = profileId,
            winner = nil,
        })
        PCLog.debug("[FurnitureBakeWorker] headroom gate no winner for %s (%s) casts=%d refusal=%s",
            tostring(obj.recordId), tostring(navReason), navTrace and navTrace.queries or 0,
            tostring(refusal))
        return failure(descriptor, "no_validated_exit:" .. tostring(navReason))
    end




    local validated = FurnitureSolveKernel.applyBedWinnerValidation(static, validation)
    local payload, encodeErr = FurnitureBakeCodec.encodeBed(validated, {
        object = objectFacts(obj, profileId, slotIndex),
        cellKey = descriptor.cellKey,
        interaction = "sleep",
        slotIndex = slotIndex,
        slotId = poseSlot.slotId,
        profileId = profileId,
        winner = {
            source = "static_fan",
            exitId = validation.entry.id,
            exitIndex = validation.entry.sourceIndex,
            position = validation.position,
        },
    })
    if not payload then return failure(descriptor, "encode:" .. tostring(encodeErr)) end
    local ids = identityResult("bed", "sleep", payload)
    return {
        status = "valid",
        interaction = "sleep",
        identity = ids.identity,
        placementKey = ids.placementKey,
        payload = payload,
    }
end







local NAVMESH_WAIT = 8
local NAVMESH_PROBE = 128

local function navmeshReady()
    return nearby.findNearestNavMeshPosition(self.position, {
        agentBounds = BakeAgentBounds.get(),
        searchAreaHalfExtents = util.vector3(NAVMESH_PROBE, NAVMESH_PROBE, NAVMESH_PROBE),
    }) ~= nil
end


function FurnitureBakeWorker.askBedWalks(question)
    BedWalks.ask(question, core.getSimulationTime())
end



local function spotsTaken(job, objectId)
    local taken = {}
    for _, object in ipairs(WorkSpots.objects(self.cell) or {}) do
        if object.objectId ~= objectId and not job.workSpots[object.objectId] then
            for _, spot in ipairs(object.spots) do taken[#taken + 1] = spot end
        end
    end
    for otherId, spots in pairs(job.workSpots) do
        if otherId ~= objectId then
            for _, spot in ipairs(spots) do taken[#taken + 1] = spot end
        end
    end
    return taken
end

local function solveWorkSpot(job, descriptor)
    local obj = objectById(descriptor.objectId)
    if not obj then return failure(descriptor, "object_not_loaded") end
    if not navmeshReady() then return failure(descriptor, "navmesh_unavailable") end
    local objectId = tostring(obj.id)
    local spots, rejects = WorkSpotKernel.solve(obj, {
        agentBounds = BakeAgentBounds.get(),
        maxSpots = WorkSpotKernel.MAX_SPOTS[descriptor.surface] or WorkSpotKernel.MAX_SPOTS.counter,
        taken = spotsTaken(job, objectId),
    })
    job.workSpots[objectId] = spots
    local position = obj.position
    local payload, encodeErr = FurnitureBakeCodec.encodeWorkSpotObject(descriptor.cellKey, {
        objectId = objectId,
        recordId = obj.recordId,
        position = { x = position.x, y = position.y, z = position.z },
        yaw = objectYaw(obj),
        scale = obj.scale,
    }, spots)
    if not payload then return failure(descriptor, "encode:" .. tostring(encodeErr)) end
    if PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4) then
        local parts = {}
        for reason, n in pairs(rejects) do parts[#parts + 1] = reason .. "=" .. n end
        table.sort(parts)
        PCLog.debug("[FurnitureBakeWorker] workSpot %s spots=%d rejects: %s",
            tostring(obj.recordId), #spots, table.concat(parts, " "))
    end
    return {
        status = "valid",
        interaction = "workSpot",
        identity = descriptor.identity,
        placementKey = descriptor.placementKey,
        payload = payload,
    }
end





local function reply(job, ok, error)
    core.sendGlobalEvent("PC_SpatialBakeResult", {
        batchId = job.batchId,
        cellKey = job.cellKey,
        ok = ok and true or false,
        error = error,
        results = ok and job.results or {},

        walks = ok and job.walks and BedWalks.answer(job.walks, job.results) or nil,
        durationMs = (core.getRealTime() - job.startedReal) * 1000,
    })
end



local LATE_ASK_SECONDS = 0.5
local LATE_SECONDS = 20
local late = nil

local function watchLateTiles(job, now)
    local objects, byId = {}, {}
    for _, descriptor in ipairs(job.descriptors) do
        local object = byId[descriptor.objectId]
        if not object then
            local obj = objectById(descriptor.objectId)
            object = { position = obj and obj.position, items = {} }
            byId[descriptor.objectId] = object
            if obj then objects[#objects + 1] = object end
        end
        object.items[#object.items + 1] = descriptor
    end
    local tiles, unseen = SurfaceTiles.missing(objects), {}
    for key in pairs(tiles or {}) do unseen[#unseen + 1] = key end
    PCLog.debug("[FurnitureBakeWorker] cell=%s objects=%d surface tiles not seen yet: %s", job.cellKey, #objects,
        #unseen > 0 and table.concat(unseen, " ") or "none")
    late = tiles and { cellKey = job.cellKey, tiles = tiles, askAt = now + LATE_ASK_SECONDS,
        untilSim = now + LATE_SECONDS }
end


local function askAgain(now)
    if now < late.askAt then return end
    late.askAt = now + LATE_ASK_SECONDS
    if SpatialIdentity.normalizeCellKey(self.cell) ~= late.cellKey then
        late = nil
        return
    end
    local descriptors = SurfaceTiles.arrived(late.tiles)
    if #descriptors > 0 then
        PCLog.info("[FurnitureBakeWorker] cell=%s walkable surface arrived late: %d measured again",
            late.cellKey, #descriptors)
        core.sendGlobalEvent("PC_SpatialBakeAgain", { cellKey = late.cellKey, descriptors = descriptors })
    end
    if not next(late.tiles) or now >= late.untilSim then late = nil end
end

local function finish(job)
    if job.entered then watchLateTiles(job, core.getSimulationTime()) end
    reply(job, true, nil)
    PCLog.debug("[FurnitureBakeWorker] batch=%s item=%d results=%d",
        tostring(job.batchId), job.index, #job.results)
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("spatialBakeQueue.workerBatches", 1)
        SpatialCounters.add("spatialBakeQueue.workerItems", #job.results)
        SpatialCounters.observe("spatialBakeQueue.workerMs", (core.getRealTime() - job.startedReal) * 1000)
    end
    job.finished = true
    activeJob = nil
end


function FurnitureBakeWorker.start(data)
    if type(data) ~= "table" or type(data.batchId) ~= "string"
        or type(data.descriptors) ~= "table" then
        return false
    end
    local cellKey = SpatialIdentity.normalizeCellKey(self.cell)
    local requestedKey = SpatialIdentity.normalizeCellKey(data.cellKey)
    if not cellKey or not requestedKey or cellKey ~= requestedKey then
        core.sendGlobalEvent("PC_SpatialBakeResult", {
            batchId = data.batchId,
            cellKey = data.cellKey,
            ok = false,
            error = "wrong_cell",
            results = {},
        })
        return false
    end
    if activeJob then


        FurnitureBakeWorker.cancel("superseded")
    end
    activeJob = {
        batchId = data.batchId,
        cellKey = requestedKey,
        descriptors = data.descriptors,
        walks = data.walks,
        entered = data.entered,
        index = 0,
        results = {},
        workSpots = {},
        startedReal = core.getRealTime(),
        startedSim = core.getSimulationTime(),
    }
    stats.batches = stats.batches + 1
    count("workerStarted")
    FurnitureBakeWorker.isActive = true
    return true
end



function FurnitureBakeWorker.cancel(reason)
    local job = activeJob
    if not job then return false end
    activeJob = nil
    FurnitureBakeWorker.isActive = false
    stats.cancelled = stats.cancelled + 1
    count("workerCancelled")
    core.sendGlobalEvent("PC_SpatialBakeResult", {
        batchId = job.batchId,
        cellKey = job.cellKey,
        ok = false,
        cancelled = true,
        error = reason or "cancelled",
        results = {},
    })
    return true
end




function FurnitureBakeWorker.update()
    BedWalks.update(navmeshReady, core.getSimulationTime(), NAVMESH_WAIT)
    if late then askAgain(core.getSimulationTime()) end
    local job = activeJob
    if not job then return false end
    if SpatialIdentity.normalizeCellKey(self.cell) ~= job.cellKey then
        FurnitureBakeWorker.cancel("cell_changed")
        return false
    end
    local budgetMs = tonumber(ScheduleConfig.SPATIAL_BAKE_BUDGET_MS)
    if not budgetMs or budgetMs <= 0 then budgetMs = DEFAULT_BUDGET_MS end
    if not self.cell.isExterior and ScheduleConfig.INTERIOR_BAKE_AT_ENTRY then budgetMs = math.huge end
    local sliceStart = core.getRealTime()
    local processed = 0
    while job.index < #job.descriptors do
        if processed > 0 and (core.getRealTime() - sliceStart) * 1000 >= budgetMs then break end
        local descriptor = job.descriptors[job.index + 1]
        if not job.navmesh and core.getSimulationTime() - job.startedSim < NAVMESH_WAIT then
            job.navmesh = navmeshReady()
            if not job.navmesh then break end
        end
        job.index = job.index + 1
        local itemStart = core.getRealTime()
        local result
        if type(descriptor) ~= "table" then
            result = { status = "failed", reason = "invalid_descriptor" }
        elseif descriptor.interaction == "workSpot" then
            result = solveWorkSpot(job, descriptor)
            FrameTiming.part("bake.workSpot", itemStart)
        elseif descriptor.interaction == "sleep" then
            result = solveBed(descriptor)
            FrameTiming.part("bake.sleep", itemStart)
        else
            result = solveSeat(descriptor)
            FrameTiming.part("bake.sit", itemStart)
        end
        result.ms = (core.getRealTime() - itemStart) * 1000
        if type(descriptor) == "table" then
            result.interaction = result.interaction or descriptor.interaction
            result.identity = result.identity or descriptor.identity
            result.placementKey = result.placementKey or descriptor.placementKey
        end
        job.results[#job.results + 1] = result
        processed = processed + 1
        stats.items = stats.items + 1
        if result.status == "valid" then
            stats.itemsStored = stats.itemsStored + 1
            count("workerItemsValid")
        elseif result.status == "rejected" then
            stats.itemsRejected = stats.itemsRejected + 1
            count("workerItemsRejected")
        else
            stats.itemsFailed = stats.itemsFailed + 1
            count("workerItemsFailed")
        end
    end
    if job.index >= #job.descriptors then
        finish(job)
        return false
    end
    return true
end



function FurnitureBakeWorker.resetRuntimeState()
    activeJob, late = nil, nil
    BedWalks.reset()
    BakeAgentBounds.reset()
    FurnitureBakeWorker.isActive = false
    stats = { batches = 0, cancelled = 0, items = 0, itemsStored = 0, itemsRejected = 0, itemsFailed = 0 }
end

return FurnitureBakeWorker
