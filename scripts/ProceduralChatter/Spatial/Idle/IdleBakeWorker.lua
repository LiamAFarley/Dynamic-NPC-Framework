













local core = require("openmw.core")
local nearby = require("openmw.nearby")
local util = require("openmw.util")
local self = require("openmw.self")
local types = require("openmw.types")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local BakeAgentBounds = require("scripts.ProceduralChatter.Spatial.BakeAgentBounds")
local IdleSampler = require("scripts.ProceduralChatter.Spatial.Idle.IdleSampler")

local IdleBakeWorker = {}

local DEFAULT_BUDGET_MS = 2
local NAVMESH_WAIT = 8


local LOCKED_DOOR_ROUTE_RADIUS = 64
local SEED_SNAP_TOLERANCE = 24
local RING_RADII = { 64, 128, 192, 256 }
local RING_DIRECTIONS = 8
local FOCAL_RING_STEPS = { 1.0, 2.0, 3.0 }
local PATHCHECK_CAP = 16
local PATHCHECK_ORIGINS = 3
local CLEARANCE_HEIGHT = 48



local FORWARD_SNAP_TOLERANCE = 96


local MAX_FLOOR_DELTA_UP = 8
local MAX_FLOOR_DELTA_DOWN = 12
local MAX_SNAP_VERTICAL = 16


local DOOR_CLEARANCE = 96

local WALL_PROBE_DISTANCE = 160
local FORWARD_FAN_DEG = 90
local FORWARD_MIN_CLEARANCE = 24

local DIRECTIONS = {
    { x = 1, y = 0 },
    { x = -1, y = 0 },
    { x = 0, y = 1 },
    { x = 0, y = -1 },
}

local RAY_OPTIONS = {
    collisionType = nearby.COLLISION_TYPE.Default - nearby.COLLISION_TYPE.Actor,
}

local function isClutterOrFurnitureObject(obj)
    if not obj then return false end
    if types.Miscellaneous.objectIsInstance(obj) then return true end
    if types.Container.objectIsInstance(obj) then return true end
    if types.Weapon.objectIsInstance(obj) then return true end
    if types.Armor.objectIsInstance(obj) then return true end
    if types.Clothing.objectIsInstance(obj) then return true end
    if types.Potion.objectIsInstance(obj) then return true end
    if types.Ingredient.objectIsInstance(obj) then return true end
    if types.Apparatus.objectIsInstance(obj) then return true end
    if types.Book.objectIsInstance(obj) then return true end
    local id = string.lower(tostring(obj.recordId or ""))
    if string.find(id, "pot", 1, true)
        or string.find(id, "urn", 1, true)
        or string.find(id, "basket", 1, true)
        or string.find(id, "crate", 1, true)
        or string.find(id, "barrel", 1, true)
        or string.find(id, "stool", 1, true)
        or string.find(id, "chair", 1, true)
        or string.find(id, "table", 1, true)
        or string.find(id, "shelf", 1, true)
        or string.find(id, "cup", 1, true)
        or string.find(id, "bowl", 1, true)
        or string.find(id, "plate", 1, true)
        or string.find(id, "dish", 1, true)
        or string.find(id, "pitcher", 1, true)
        or string.find(id, "jug", 1, true)
        or string.find(id, "bottle", 1, true)
        or string.find(id, "chest", 1, true)
        or string.find(id, "coffer", 1, true)
        or string.find(id, "bench", 1, true)
        or string.find(id, "cushion", 1, true)
        or string.find(id, "plant", 1, true)
        or string.find(id, "flora", 1, true)
        or string.find(id, "sack", 1, true)
        or string.find(id, "bag", 1, true)
        or string.find(id, "keg", 1, true)
        or string.find(id, "bucket", 1, true)
        or string.find(id, "cauldron", 1, true)
        or string.find(id, "pan", 1, true)
        or string.find(id, "vase", 1, true) then
        return true
    end
    return false
end

local function verifyFloorSurface(snapped, bandFloorZ)
    if bandFloorZ ~= nil then
        local deltaUp = snapped.z - bandFloorZ
        local deltaDown = bandFloorZ - snapped.z
        if deltaUp > MAX_FLOOR_DELTA_UP or deltaDown > MAX_FLOOR_DELTA_DOWN then
            return false, "off_floor", nil
        end
    end



    local probeFrom = util.vector3(snapped.x, snapped.y, snapped.z + 16)
    local probeTo = util.vector3(snapped.x, snapped.y, snapped.z - 24)
    local hit = nearby.castRay(probeFrom, probeTo, RAY_OPTIONS)
    if hit and hit.hit then
        if hit.hitObject and isClutterOrFurnitureObject(hit.hitObject) then
            return false, "on_object", nil
        end
        if bandFloorZ ~= nil and hit.hitPos and (hit.hitPos.z - bandFloorZ) > MAX_FLOOR_DELTA_UP then
            return false, "off_floor", nil
        end
        if hit.hitPos then
            return true, nil, hit.hitPos.z
        end
    end

    return true, nil, snapped.z
end

IdleBakeWorker.isActive = false

local activeJob = nil





local agentBounds = BakeAgentBounds.get

local function vec3(position)
    return util.vector3(position.x, position.y, position.z)
end




local function bandedReason(candidate, reason)
    if candidate and candidate.bandIndex then
        return reason .. "@band" .. tostring(candidate.bandIndex)
    end
    return reason
end

local function pushReject(job, reason, count)
    job.rejections[reason] = (job.rejections[reason] or 0) + (count or 1)
end



local function snapPosition(position, radius, vertical, tolerance)
    local searchVertical = math.min(vertical or IdleSampler.DEFAULT_FLOOR_HALF_HEIGHT, MAX_SNAP_VERTICAL)
    local snapped = nearby.findNearestNavMeshPosition(vec3(position), {
        searchAreaHalfExtents = util.vector3(radius, radius, searchVertical),
        agentBounds = agentBounds(),
    })
    if not snapped then return nil, nil, "no_navmesh" end
    tolerance = tolerance or radius
    local dx, dy, dz = snapped.x - position.x, snapped.y - position.y, snapped.z - position.z
    local horizontal = math.sqrt(dx * dx + dy * dy)
    if horizontal > tolerance or math.abs(dz) > searchVertical then
        return nil, nil, "snap_too_far"
    end
    return { x = snapped.x, y = snapped.y, z = snapped.z }, horizontal, nil
end






local measureClearance

local function measureForwardClearance(position, yaw, radius, halfAngleDeg)
    if not yaw then return measureClearance(position, radius) end
    local minimum = math.min(radius, FORWARD_MIN_CLEARANCE)
    local from = util.vector3(position.x, position.y, position.z + CLEARANCE_HEIGHT)
    local minDistance = radius
    local steps = 5
    for s = 0, steps do
        local offset = math.rad(-halfAngleDeg + (2 * halfAngleDeg * s) / steps)
        local angle = yaw + offset
        local to = util.vector3(from.x + math.sin(angle) * radius, from.y + math.cos(angle) * radius, from.z)
        local result = nearby.castRay(from, to, RAY_OPTIONS)
        if result and result.hit and result.hitPos then
            local distance = (result.hitPos - from):length()
            if distance < minimum then return -1 end
            if distance < minDistance then minDistance = distance end
        end
    end
    return minDistance
end



function measureClearance(position, radius, minimum)
    local minDistance = radius
    local from = util.vector3(position.x, position.y, position.z + CLEARANCE_HEIGHT)
    for i = 1, #DIRECTIONS do
        local direction = DIRECTIONS[i]
        local to = from + util.vector3(direction.x * radius, direction.y * radius, 0)
        local result = nearby.castRay(from, to, RAY_OPTIONS)
        if result and result.hit and result.hitPos then
            local distance = (result.hitPos - from):length()
            if minimum and distance < minimum then return -1 end
            if distance < minDistance then minDistance = distance end
        end
    end
    return minDistance
end



local function recoverSeed(seedPosition, radius, vertical, wallClearance)
    for r = 1, #RING_RADII do
        local ringRadius = RING_RADII[r]
        for d = 1, RING_DIRECTIONS do
            local angle = (2 * math.pi * (d - 1)) / RING_DIRECTIONS
            local candidate = {
                x = seedPosition.x + math.sin(angle) * ringRadius,
                y = seedPosition.y + math.cos(angle) * ringRadius,
                z = seedPosition.z,
            }
            local snapped = snapPosition(candidate, radius, vertical)
            if snapped then
                local floorOk, _, surfaceZ = verifyFloorSurface(snapped, seedPosition.z)
                if floorOk then
                    if surfaceZ ~= nil then
                        snapped.z = surfaceZ
                    end
                    local clearance = measureClearance(snapped, wallClearance, wallClearance)
                    if clearance >= wallClearance then
                        return snapped, clearance
                    end
                end
            end
        end
    end
    return nil, nil
end

local function buildLaneSegments(snapshot)
    return IdleSampler.buildLaneSegments(snapshot.doors, snapshot.focals, 64, snapshot.floorBands)
end





local function reply(job, ok, error)
    core.sendGlobalEvent("PC_IdleBakeResult", {
        requestId = job.requestId,
        cellKey = job.cellKey,
        ok = ok and true or false,
        error = error,
        solverVersion = job.snapshot.solverVersion,
        candidates = job.accepted,
        seedDispositions = job.seedDispositions,
        rejections = job.rejectionList,
        sampled = job.sampled,
        validated = job.validated,
        rawLength = job.raw and #job.raw or -1,
        finalIndex = job.index,
        finalPhase = job.phase,
        snapDebug = job.snapDebug,




        wallProbes = job.wallProbes,
        durationMs = (core.getRealTime() - job.startedReal) * 1000,
    })
end

local function finish(job)
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("idleBake.jobFinished", 1)
        SpatialCounters.add("idleBake.jobValidated", job.validated or 0)
        SpatialCounters.add("idleBake.jobAccepted", #(job.accepted or {}))
    end

    local focals = job.snapshot.focals or {}
    local bounds = job.snapshot.bounds
    local roomCenter = bounds and {
        x = (bounds.min.x + bounds.max.x) / 2,
        y = (bounds.min.y + bounds.max.y) / 2,
        z = (bounds.min.z + bounds.max.z) / 2,
    } or nil



    local wallClusters = {}
    local cornerRadius = tonumber(job.snapshot.cornerClusterRadius) or IdleSampler.CORNER_CLUSTER_RADIUS
    local cornerRadiusSq = cornerRadius * cornerRadius
    local cornerMinAngle = math.rad(tonumber(job.snapshot.cornerMinAngle) or IdleSampler.CORNER_MIN_ANGLE)
    local clusterMax = tonumber(job.snapshot.grammar and job.snapshot.grammar.clusterMax) or 1
    local function angleBetween(a, b)
        local delta = math.abs(a - b) % (2 * math.pi)
        if delta > math.pi then delta = 2 * math.pi - delta end
        return delta
    end
    for i = 1, #job.accepted do
        local candidate = job.accepted[i]
        if candidate.provenance == "wall" and candidate.resolvedYaw then
            local joined = nil
            for c = 1, #wallClusters do
                local cluster = wallClusters[c]
                if #cluster.members < math.max(1, clusterMax) then
                    local dx = candidate.position.x - cluster.x
                    local dy = candidate.position.y - cluster.y
                    if dx * dx + dy * dy <= cornerRadiusSq
                        and candidate.bandIndex == cluster.bandIndex
                        and angleBetween(candidate.resolvedYaw, cluster.yaw) >= cornerMinAngle then
                        joined = cluster
                        break
                    end
                end
            end
            if joined then
                joined.members[#joined.members + 1] = i
                candidate.clusterId = joined.id
            else
                local id = "w" .. tostring(#wallClusters + 1)
                wallClusters[#wallClusters + 1] = {
                    id = id,
                    x = candidate.position.x,
                    y = candidate.position.y,
                    yaw = candidate.resolvedYaw,
                    bandIndex = candidate.bandIndex,
                    members = { i },
                }
                candidate.clusterId = id
            end
        end
    end

    local candidates = {}
    for i = 1, #job.accepted do
        local candidate = job.accepted[i]
        local target = nil
        if candidate.seedYaw then


            target = nil
        elseif candidate.hitPoint then


            target = candidate.hitPoint
        elseif candidate.facePoint then

            target = candidate.facePoint
        elseif candidate.focalIndex and focals[candidate.focalIndex] then
            target = focals[candidate.focalIndex].position
        elseif roomCenter then
            target = roomCenter
        end
        local yaw = candidate.resolvedYaw or candidate.seedYaw
        if yaw == nil then
            yaw = target and IdleSampler.yawToward(candidate.position, target) or nil
        end
        if yaw == nil then
            yaw = candidate.yawFallback or 0
            pushReject(job, "yaw_fallback", 1)
        end
        candidates[#candidates + 1] = {
            id = "cand_" .. tostring(i),
            position = candidate.position,
            yaw = yaw,
            radius = candidate.radius or 32,
            floorBand = candidate.bandIndex or 1,
            tags = candidate.tags or {},
            clusterId = candidate.clusterId,
            faceTarget = target and { x = target.x, y = target.y, z = target.z } or nil,
            provenance = candidate.provenance,
            clearance = candidate.clearance,
            seedNpcId = candidate.seedNpcId,
            seedId = candidate.seedId,
            seedSource = candidate.seedSource,
        }
    end
    job.accepted = candidates
    local rejections = {}
    for reason, count in pairs(job.rejections) do
        rejections[#rejections + 1] = { reason = reason, count = count }
    end
    table.sort(rejections, function(a, b) return a.reason < b.reason end)
    job.rejectionList = rejections
    reply(job, true, nil)
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("idleBake.jobs", 1)
        SpatialCounters.add("idleBake.candidates", #candidates)
        SpatialCounters.observe("idleBake.jobMs", (core.getRealTime() - job.startedReal) * 1000)
    end
    activeJob = nil
end


function IdleBakeWorker.start(data)
    if type(data) ~= "table" or not data.requestId or type(data.snapshot) ~= "table" then
        return false
    end
    local snapshot = data.snapshot
    local cellKey = SpatialIdentity.normalizeCellKey(self.cell)
    if cellKey ~= snapshot.cellKey then


        core.sendGlobalEvent("PC_IdleBakeResult", {
            requestId = data.requestId,
            cellKey = snapshot.cellKey,
            ok = false,
            error = "wrong_cell",
            candidates = {},
            seedDispositions = {},
            rejections = {},
        })
        return false
    end
    local avoid = IdleSampler.buildAvoidZones(snapshot)
    local generated = IdleSampler.generateCandidates(snapshot, avoid)
    activeJob = {
        obstacleList = avoid.obstacles,
        requestId = data.requestId,
        cellKey = snapshot.cellKey,
        snapshot = snapshot,
        phase = "validate",
        index = 0,
        raw = generated.candidates,
        sampled = #generated.candidates,
        rawRejections = generated.rejections,
        truncated = generated.truncated,
        accepted = {},
        seedDispositions = {},
        seedState = {},
        rejections = {},
        laneSegments = buildLaneSegments(snapshot),
        lanesByBand = {},
        validated = 0,
        startedReal = core.getRealTime(),
        startedSim = core.getSimulationTime(),
        pathIndex = 0,
        pathCap = math.min(tonumber(data.pathCheckCap) or PATHCHECK_CAP, PATHCHECK_CAP),
    }
    for _, entry in ipairs(generated.rejections) do
        pushReject(activeJob, entry.reason, entry.count)
    end
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("idleBake.jobStarted", 1)
        SpatialCounters.add("idleBake.jobRaw", #generated.candidates)
    end
    return true
end

function IdleBakeWorker.cancel(reason)
    if not activeJob then return false end
    local job = activeJob
    activeJob = nil
    core.sendGlobalEvent("PC_IdleBakeResult", {
        requestId = job.requestId,
        cellKey = job.cellKey,
        ok = false,
        error = reason or "cancelled",
        candidates = {},
        seedDispositions = {},
        rejections = {},
    })
    return true
end





local WALL_NORMAL_MAX_Z = 0.35



















local function resolveWall(candidate, snapshot, obstacles)
    if not candidate.dir then return nil, nil, nil, "wall_no_dir" end
    local dir = candidate.dir
    local origin = candidate.position
    local standOff = candidate.wallStandOff or IdleSampler.WALL_STANDOFF
    local range = candidate.range or IdleSampler.WALL_RAY_RANGE
    obstacles = obstacles or snapshot.obstacles or {}
    local furnitureRadius = tonumber(snapshot.wallHitFurnitureRadius) or IdleSampler.WALL_HIT_FURNITURE_RADIUS
    local furnitureRadiusSq = furnitureRadius * furnitureRadius
    local minDistance = tonumber(snapshot.wallMinDistance) or IdleSampler.WALL_MIN_DISTANCE
    local lowerHeight = tonumber(snapshot.wallContinuityLowerHeight) or IdleSampler.WALL_CONTINUITY_LOWER_HEIGHT or 24
    local upperHeight = tonumber(snapshot.wallContinuityUpperHeight) or IdleSampler.WALL_CONTINUITY_UPPER_HEIGHT or 88
    local lateralOffset = tonumber(snapshot.wallContinuityLateralOffset) or IdleSampler.WALL_CONTINUITY_LATERAL_OFFSET or 32
    local maxDelta = tonumber(snapshot.wallContinuityMaxDelta) or IdleSampler.WALL_CONTINUITY_MAX_DELTA or 24
    local baseOptions = RAY_OPTIONS

    local MAX_HITS_PER_RAY = 6

    local function blockedByObstacle(hitPos)
        local x, y = hitPos.x, hitPos.y
        for i = 1, #obstacles do
            local obstacle = obstacles[i]
            local ox, oy = x - obstacle.x, y - obstacle.y
            if ox * ox + oy * oy <= furnitureRadiusSq then return true end
        end
        return false
    end

    local function usable(hit)
        if not (hit and hit.hit and hit.hitPos and hit.hitNormal) then return false end
        if math.abs(hit.hitNormal.z) > WALL_NORMAL_MAX_Z then return false end
        local dx, dy = hit.hitPos.x - origin.x, hit.hitPos.y - origin.y
        if math.sqrt(dx * dx + dy * dy) < minDistance then return false end
        local hitRecordId = ""
        if hit.hitObject then
            hitRecordId = string.lower(tostring(hit.hitObject.recordId or ""))
        end
        if string.find(hitRecordId, "window", 1, true) then return true end
        return not blockedByObstacle(hit.hitPos)
    end

    local function testRayDirection(rayDir)
        local from = util.vector3(origin.x, origin.y, origin.z + upperHeight)
        local to = util.vector3(from.x + rayDir.x * range, from.y + rayDir.y * range, from.z)
        local hopOrigin = from
        local hadNonContinuous = false

        for step = 1, MAX_HITS_PER_RAY do
            local hit = nearby.castRay(hopOrigin, to, baseOptions)
            if not (hit and hit.hit and hit.hitPos) then break end

            if usable(hit) then
                local hitPos = hit.hitPos
                local hitDist = (hitPos.x - hopOrigin.x) * rayDir.x + (hitPos.y - hopOrigin.y) * rayDir.y
                local normal = hit.hitNormal
                local nx, ny = normal and normal.x or 0, normal and normal.y or 0
                local nLen = math.sqrt(nx * nx + ny * ny)
                if nLen > 1e-6 then
                    nx, ny = nx / nLen, ny / nLen
                end

                if (nx * -rayDir.x + ny * -rayDir.y) < 0 then
                    nx, ny = -nx, -ny
                end

                local travelledBeforeHop = (hopOrigin.x - from.x) * rayDir.x + (hopOrigin.y - from.y) * rayDir.y
                local remainingRange = range - travelledBeforeHop


                local fromLow = util.vector3(hopOrigin.x, hopOrigin.y, origin.z + lowerHeight)
                local toLow = util.vector3(fromLow.x + rayDir.x * remainingRange, fromLow.y + rayDir.y * remainingRange, fromLow.z)
                local hitLow = nearby.castRay(fromLow, toLow, baseOptions)
                local verticalOk = false
                if hitLow and hitLow.hit and hitLow.hitPos and usable(hitLow) then
                    local distLow = (hitLow.hitPos.x - fromLow.x) * rayDir.x + (hitLow.hitPos.y - fromLow.y) * rayDir.y
                    if math.abs(distLow - hitDist) <= maxDelta then
                        local lnx0, lny0 = hitLow.hitNormal.x, hitLow.hitNormal.y
                        local lnLen0 = math.sqrt(lnx0 * lnx0 + lny0 * lny0)
                        if lnLen0 > 1e-6 then
                            lnx0, lny0 = lnx0 / lnLen0, lny0 / lnLen0
                            if (lnx0 * -rayDir.x + lny0 * -rayDir.y) < 0 then lnx0, lny0 = -lnx0, -lny0 end
                            if (nx * lnx0 + ny * lny0) >= 0.5 then
                                verticalOk = true
                            end
                        else
                            verticalOk = true
                        end
                    end
                end

                if verticalOk then

                    local perpX = -rayDir.y
                    local perpY = rayDir.x
                    local dirDotN = rayDir.x * nx + rayDir.y * ny

                    local function checkLateral(sign)
                        local offX = perpX * lateralOffset * sign
                        local offY = perpY * lateralOffset * sign
                        local expectedDist = hitDist
                        if math.abs(dirDotN) >= 0.1 then
                            local offDotN = offX * nx + offY * ny
                            expectedDist = hitDist - (offDotN / dirDotN)
                        end
                        local fromLat = util.vector3(hopOrigin.x + offX, hopOrigin.y + offY, origin.z + upperHeight)
                        local toLat = util.vector3(fromLat.x + rayDir.x * remainingRange, fromLat.y + rayDir.y * remainingRange, fromLat.z)
                        local hitLat = nearby.castRay(fromLat, toLat, baseOptions)
                        if not (hitLat and hitLat.hit and hitLat.hitPos and usable(hitLat)) then
                            return false
                        end
                        local distLat = (hitLat.hitPos.x - fromLat.x) * rayDir.x + (hitLat.hitPos.y - fromLat.y) * dir.y
                        if math.abs(distLat - expectedDist) > maxDelta then
                            return false
                        end
                        local lnx, lny = hitLat.hitNormal.x, hitLat.hitNormal.y
                        local lnLen = math.sqrt(lnx * lnx + lny * lny)
                        if lnLen > 1e-6 then
                            lnx, lny = lnx / lnLen, lny / lnLen
                            if (lnx * -rayDir.x + lny * -rayDir.y) < 0 then lnx, lny = -lnx, -lny end
                            if (nx * lnx + ny * lny) < 0.5 then
                                return false
                            end
                        end
                        return true
                    end

                    if checkLateral(1) or checkLateral(-1) then
                        local position = {
                            x = hitPos.x - rayDir.x * standOff,
                            y = hitPos.y - rayDir.y * standOff,
                            z = origin.z,
                        }
                        local yaw = math.atan2(nx, ny)
                        local hitPoint = { x = hitPos.x, y = hitPos.y, z = hitPos.z }
                        return position, yaw, hitPoint, nil
                    end
                end

                hadNonContinuous = true
            end

            local hopX = hit.hitPos.x + rayDir.x * 24
            local hopY = hit.hitPos.y + rayDir.y * 24
            local travelled = (hopX - from.x) * rayDir.x + (hopY - from.y) * rayDir.y
            if travelled > range then break end
            hopOrigin = util.vector3(hopX, hopY, from.z)
        end

        if hadNonContinuous then
            return nil, nil, nil, "wall_not_continuous"
        end
        return nil, nil, nil, "wall_not_found"
    end

    local pos, yaw, hitPoint, err = testRayDirection(dir)
    if pos then
        return pos, yaw, hitPoint, nil
    end



    if err == "wall_not_continuous" then
        local baseAngle = math.atan2(dir.x, dir.y)
        local FALLBACK_OFFSETS = { 0.1745, -0.1745 }
        for i = 1, #FALLBACK_OFFSETS do
            local angle = baseAngle + FALLBACK_OFFSETS[i]
            local fDir = { x = math.sin(angle), y = math.cos(angle) }
            local fPos, fYaw, fHitPoint = testRayDirection(fDir)
            if fPos then
                return fPos, fYaw, fHitPoint, nil
            end
        end
    end

    return nil, nil, nil, err
end

local function validateOne(job, candidate)
    local snapshot = job.snapshot
    local snapRadius = tonumber(snapshot.snapRadius) or IdleSampler.DEFAULT_SNAP_RADIUS
    local wallClearance = tonumber(snapshot.wallClearance) or IdleSampler.DEFAULT_WALL_CLEARANCE
    local vertical = snapshot.floorBands and snapshot.floorBands[1]
        and snapshot.floorBands[1].halfHeight or IdleSampler.DEFAULT_FLOOR_HALF_HEIGHT
    local isSeed = candidate.provenance == "native_pinned" or candidate.provenance == "authored_slot"

    local function recordSeed(status, reason, delta)
        job.seedDispositions[#job.seedDispositions + 1] = {
            id = candidate.seedId,
            npcId = candidate.seedNpcId,
            source = candidate.seedSource,
            status = status,
            reason = reason,
            delta = delta,
        }
    end

    local _, targetBandIndex = IdleSampler.nearestFloorBand(candidate.position.z, snapshot.floorBands or {})
    local expectedFloorZ = targetBandIndex and snapshot.floorZByBand and snapshot.floorZByBand[targetBandIndex]








    local attempts = nil
    if candidate.proposal == "wall" then
        local wallPosition, wallYaw, hitPoint, wallReason = resolveWall(candidate, snapshot, job.obstacleList)
        if not wallPosition then


            pushReject(job, bandedReason(candidate, wallReason or "wall_not_found"), 1)
            return
        end
        candidate.resolvedYaw = wallYaw
        candidate.faceTarget = hitPoint
        attempts = { { x = wallPosition.x, y = wallPosition.y, z = expectedFloorZ or wallPosition.z } }
    else
        attempts = { { x = candidate.position.x, y = candidate.position.y, z = expectedFloorZ or candidate.position.z } }
    end
    local focal = candidate.focalIndex and snapshot.focals and snapshot.focals[candidate.focalIndex]
    if focal and focal.position and candidate.ringAngle and not isSeed then
        local standOff = tonumber(snapshot.grammar and snapshot.grammar.standOff) or 56
        for stepIndex = 2, #FOCAL_RING_STEPS do
            local radius = standOff * FOCAL_RING_STEPS[stepIndex]
            attempts[#attempts + 1] = {
                x = focal.position.x + math.sin(candidate.ringAngle) * radius,
                y = focal.position.y + math.cos(candidate.ringAngle) * radius,
                z = expectedFloorZ or focal.position.z,
            }
        end
    end

    local snapped, snapDelta, bandIndex = nil, nil, nil
    local clearance = nil
    local lastReason = "no_navmesh"
    local besideSomething = candidate.proposal == "wall" or candidate.provenance == "bar_run"
    local snapTolerance = besideSomething and FORWARD_SNAP_TOLERANCE or snapRadius
    for i = 1, #attempts do
        local attemptSnapped, attemptDelta, attemptReason = snapPosition(attempts[i], snapRadius, vertical, snapTolerance)
        if not attemptSnapped then
            lastReason = attemptReason or "no_navmesh"


            job.snapDebug = job.snapDebug or {}
            if #job.snapDebug < 4 then
                job.snapDebug[#job.snapDebug + 1] = {
                    reason = lastReason,
                    x = attempts[i].x, y = attempts[i].y, z = attempts[i].z,
                    radius = snapRadius, vertical = vertical, tolerance = snapTolerance,
                    agentBounds = agentBounds() ~= nil,
                }
            end
        else






            local wrongSide = false
            if candidate.proposal == "wall" and candidate.dir and candidate.faceTarget then
                local sx = attemptSnapped.x - candidate.faceTarget.x
                local sy = attemptSnapped.y - candidate.faceTarget.y
                local inward = sx * (-candidate.dir.x) + sy * (-candidate.dir.y)



                if inward < IdleSampler.WALL_STANDOFF * 0.5
                    or inward > IdleSampler.WALL_STANDOFF * 2.5 then
                    wrongSide = true
                end
            end
            local band, attemptBandIndex = IdleSampler.nearestFloorBand(attemptSnapped.z, snapshot.floorBands or {})
            if wrongSide then
                lastReason = "snap_past_wall"
            elseif not band then
                lastReason = "no_active_floor"
            elseif math.abs(attemptSnapped.z - band.z) > (band.halfHeight or IdleSampler.DEFAULT_FLOOR_HALF_HEIGHT) then


                lastReason = "no_active_floor"
            else
                local attemptYaw = candidate.resolvedYaw
                    or (candidate.facePoint and IdleSampler.yawToward(attemptSnapped, candidate.facePoint))
                local attemptClearance
                if besideSomething then
                    attemptClearance = measureForwardClearance(attemptSnapped, attemptYaw, wallClearance, FORWARD_FAN_DEG)
                    if attemptClearance < math.min(wallClearance, FORWARD_MIN_CLEARANCE) then
                        attemptClearance = -1
                    end
                else
                    attemptClearance = measureClearance(attemptSnapped, wallClearance)
                end
                if attemptClearance < 0 then
                    lastReason = "blocked_clearance"
                else
                    local bandFloorZ = snapshot.floorZByBand and snapshot.floorZByBand[attemptBandIndex]
                    local floorOk, floorReason, surfaceZ = verifyFloorSurface(attemptSnapped, bandFloorZ)
                    if not floorOk then
                        lastReason = floorReason or "off_floor"
                    else
                        if surfaceZ ~= nil then
                            attemptSnapped.z = surfaceZ
                        end
                        snapped, snapDelta, bandIndex, clearance = attemptSnapped, attemptDelta, attemptBandIndex, attemptClearance
                        if i > 1 then


                            pushReject(job, "ring_retry", 1)
                        end
                        break
                    end
                end
            end
        end
    end

    if not snapped then
        if isSeed then
            local recovered, recoveredClearance = recoverSeed(candidate.position, snapRadius, vertical, wallClearance)
            if recovered then
                job.accepted[#job.accepted + 1] = {
                    position = recovered,
                    bandIndex = candidate.bandIndex,
                    provenance = "native_recovered",
                    focalIndex = candidate.focalIndex,
                    clusterId = candidate.clusterId,
                    clearance = { wall = recoveredClearance },
                    tags = { "resident" },
                    seedNpcId = candidate.seedNpcId,
                    seedId = candidate.seedId,
                    seedSource = candidate.seedSource,
                }
                recordSeed("native_recovered", lastReason, nil)
            else
                recordSeed("rejected", lastReason, nil)
                pushReject(job, "seed_rejected", 1)
            end
        else
            pushReject(job, lastReason, 1)
        end
        return
    end



    local minLaneDistance = math.huge
    local sameFloorLanes = nil
    if (candidate.provenance == "perimeter" or candidate.provenance == "wall") and #job.laneSegments > 0 then


        sameFloorLanes = job.lanesByBand[bandIndex]
        if not sameFloorLanes then
            sameFloorLanes = {}
            for i = 1, #job.laneSegments do
                local segment = job.laneSegments[i]
                if segment.bandIndex == nil or segment.bandIndex == bandIndex then
                    sameFloorLanes[#sameFloorLanes + 1] = segment
                end
            end
            job.lanesByBand[bandIndex] = sameFloorLanes
        end
    end
    if sameFloorLanes and #sameFloorLanes > 0 then
        local _, distance = IdleSampler.trafficPenalty(snapped, sameFloorLanes, 128)
        minLaneDistance = distance




        local laneClearance = tonumber(snapshot.laneClearance) or IdleSampler.DEFAULT_LANE_CLEARANCE
        if candidate.provenance == "wall" or candidate.provenance == "bar_run" then
            laneClearance = math.min(laneClearance, IdleSampler.BESIDE_LANE_CLEARANCE)
        end
        if distance < laneClearance then
            pushReject(job, bandedReason(candidate, "lane_blocked"), 1)
            return
        end
    end







    if candidate.proposal == "wall" and candidate.resolvedYaw then
        local fx = math.sin(candidate.resolvedYaw)
        local fy = math.cos(candidate.resolvedYaw)
        local probeFrom = util.vector3(snapped.x, snapped.y, snapped.z + 48)
        local probeTo = util.vector3(
            snapped.x - fx * WALL_PROBE_DISTANCE,
            snapped.y - fy * WALL_PROBE_DISTANCE,
            snapped.z + 48)
        local probe = nearby.castRay(probeFrom, probeTo, RAY_OPTIONS)
        if not (probe and probe.hit) then
            pushReject(job, bandedReason(candidate, "wall_not_at_height"), 1)
            return
        end




        local probeDx = probe.hitPos.x - snapped.x
        local probeDy = probe.hitPos.y - snapped.y
        job.wallProbes = job.wallProbes or {}
        job.wallProbes[#job.wallProbes + 1] = {
            id = tostring(candidate.candidateKey or candidate.id or "wall"),
            distance = math.sqrt(probeDx * probeDx + probeDy * probeDy),
            hitZ = probe.hitPos.z,
        }
    end



    if candidate.proposal == "wall" then
        local doors = snapshot.doors or {}
        local bands = snapshot.floorBands or {}
        for i = 1, #doors do
            local door = doors[i]
            if door.position then
                local sameFloor = true
                if bandIndex ~= nil and #bands > 0 then
                    local _, doorBand = IdleSampler.nearestFloorBand(door.position.z, bands)
                    sameFloor = doorBand == nil or doorBand == bandIndex
                end
                if sameFloor then
                    local dx, dy = snapped.x - door.position.x, snapped.y - door.position.y
                    if dx * dx + dy * dy < DOOR_CLEARANCE * DOOR_CLEARANCE then
                        pushReject(job, bandedReason(candidate, "door_clearance"), 1)
                        return
                    end
                end
            end
        end
    end




    if not isSeed then
        local crowded = IdleSampler.serviceCrowdBlock(snapped, snapshot.seeds, bandIndex, snapshot.floorBands)
        if crowded then
            pushReject(job, bandedReason(candidate, "service_keepout"), 1)
            return
        end
    end



    if not isSeed then
        local nativeClearance = tonumber(snapshot.grammar and snapshot.grammar.nativeClearance)
            or IdleSampler.NATIVE_CLEARANCE
        local nativeClearanceSq = nativeClearance * nativeClearance
        local seeds = snapshot.seeds or {}
        local bands = snapshot.floorBands or {}
        for i = 1, #seeds do
            local seedPosition = seeds[i].position
            if seedPosition then


                local sameFloor = true
                if bandIndex ~= nil and #bands > 0 then
                    local _, seedBand = IdleSampler.nearestFloorBand(seedPosition.z, bands)
                    sameFloor = seedBand == nil or seedBand == bandIndex
                end
                if sameFloor then
                    local dx, dy = snapped.x - seedPosition.x, snapped.y - seedPosition.y
                    if dx * dx + dy * dy < nativeClearanceSq then
                        pushReject(job, bandedReason(candidate, "native_clearance"), 1)
                        return
                    end
                end
            end
        end
    end


    local minSpacing = tonumber(snapshot.minSpacing) or IdleSampler.DEFAULT_MIN_SPACING
    for i = 1, #job.accepted do
        local other = job.accepted[i].position
        local otherBand = job.accepted[i].bandIndex
        local sameFloor = otherBand == nil or bandIndex == nil or otherBand == bandIndex
        local dx, dy = snapped.x - other.x, snapped.y - other.y
        if sameFloor and math.sqrt(dx * dx + dy * dy) < minSpacing then
            pushReject(job, bandedReason(candidate, "spacing"), 1)
            if isSeed then recordSeed("rejected", "spacing", snapDelta) end
            return
        end
    end



    local laneValue = nil
    if minLaneDistance ~= math.huge then laneValue = minLaneDistance end
    job.accepted[#job.accepted + 1] = {
        position = snapped,
        bandIndex = bandIndex,
        provenance = candidate.provenance,
        focalIndex = candidate.focalIndex,
        clusterId = candidate.clusterId,
        clearance = { wall = clearance, lane = laneValue },
        tags = candidate.provenance == "perimeter" and { "visitor" }
            or (candidate.provenance == "wall" and { "wall" } or nil),
        resolvedYaw = candidate.resolvedYaw,
        hitPoint = candidate.faceTarget,
        facePoint = candidate.facePoint,
        seedNpcId = candidate.seedNpcId,
        seedId = candidate.seedId,
        seedSource = candidate.seedSource,
    }
    if isSeed then
        local pinned = snapDelta ~= nil and snapDelta <= SEED_SNAP_TOLERANCE
        recordSeed(pinned and "native_pinned" or "native_recovered", nil, snapDelta)
    end
end






local function pathCrossesLockedDoor(job, path, candidate)
    if type(path) ~= "table" or #path == 0 then return nil end
    local doors = job.snapshot.doors or {}
    local bands = job.snapshot.floorBands or {}
    local _, candidateBand = IdleSampler.nearestFloorBand(candidate.position.z, bands)
    for i = 1, #path do
        local point = path[i]
        for d = 1, #doors do
            local door = doors[d]
            if door.locked and door.position then
                local _, doorBand = IdleSampler.nearestFloorBand(door.position.z, bands)
                if doorBand ~= nil and doorBand == candidateBand then
                    local dx, dy = point.x - door.position.x, point.y - door.position.y
                    if dx * dx + dy * dy <= LOCKED_DOOR_ROUTE_RADIUS * LOCKED_DOOR_ROUTE_RADIUS then
                        return door.id
                    end
                end
            end
        end
    end
    return nil
end



local function pathCheckOne(job, candidate)
    local doors = job.snapshot.doors or {}



    local entranceOrigins = {}
    for i = 1, #doors do
        local door = doors[i]
        if door.position and door.isEntrance then
            local dx = door.position.x - candidate.position.x
            local dy = door.position.y - candidate.position.y
            entranceOrigins[#entranceOrigins + 1] = {
                position = door.position,
                distance = dx * dx + dy * dy,
            }
        end
    end
    table.sort(entranceOrigins, function(a, b) return a.distance < b.distance end)
    local tried = math.min(#entranceOrigins, PATHCHECK_ORIGINS)
    if tried > 0 then
        local lockedDoor = nil
        for i = 1, tried do
            local status, path = nearby.findPath(vec3(entranceOrigins[i].position), vec3(candidate.position), {
                includeFlags = nearby.NAVIGATOR_FLAGS.Walk + nearby.NAVIGATOR_FLAGS.OpenDoor,
                agentBounds = agentBounds(),
            })
            if status == nearby.FIND_PATH_STATUS.Success then

                local door = pathCrossesLockedDoor(job, path, candidate)
                if not door then return true end
                lockedDoor = door
            end
        end
        if lockedDoor then return false, "locked_route_door" end
        return false, "unreachable"
    end
    local origin = nil
    if doors[1] and doors[1].position then
        origin = doors[1].position
    elseif job.snapshot.bounds then
        origin = {
            x = (job.snapshot.bounds.min.x + job.snapshot.bounds.max.x) / 2,
            y = (job.snapshot.bounds.min.y + job.snapshot.bounds.max.y) / 2,
            z = (job.snapshot.bounds.min.z + job.snapshot.bounds.max.z) / 2,
        }
    end
    if not origin then return true end
    local status, path = nearby.findPath(vec3(origin), vec3(candidate.position), {
        includeFlags = nearby.NAVIGATOR_FLAGS.Walk + nearby.NAVIGATOR_FLAGS.OpenDoor,
        agentBounds = agentBounds(),
    })
    if status ~= nearby.FIND_PATH_STATUS.Success then return false, "unreachable" end
    if pathCrossesLockedDoor(job, path, candidate) then
        return false, "locked_route_door"
    end
    return true
end


function IdleBakeWorker.update()
    local job = activeJob
    if not job then return false end
    if SpatialIdentity.normalizeCellKey(self.cell) ~= job.cellKey then
        IdleBakeWorker.cancel("cell_changed")
        return false
    end
    local budgetMs = tonumber(ScheduleConfig.IDLE_BAKE_BUDGET_MS)
    if not budgetMs or budgetMs <= 0 then budgetMs = DEFAULT_BUDGET_MS end
    local sliceStart = core.getRealTime()
    if not self.cell.isExterior and ScheduleConfig.INTERIOR_BAKE_AT_ENTRY and job.snapshot.reason ~= "late_surface" then

        if core.getSimulationTime() - job.startedSim < NAVMESH_WAIT and not nearby.findNearestNavMeshPosition(self.position, {
                agentBounds = agentBounds(),
                searchAreaHalfExtents = util.vector3(128, 128, 128),
            }) then
            return true
        end
        budgetMs = math.huge
    else

        local age = sliceStart - job.startedReal
        if age < 0.20 then budgetMs = math.min(budgetMs, age < 0.10 and 0.18 or 0.45) end
    end
    local function overBudget()
        return (core.getRealTime() - sliceStart) * 1000 >= budgetMs
    end

    if job.phase == "validate" then
        while job.index < #job.raw do
            if overBudget() then break end
            job.index = job.index + 1
            validateOne(job, job.raw[job.index])
            job.validated = job.validated + 1
        end
        if job.index >= #job.raw then
            job.phase = job.pathCap > 0 and "pathcheck" or "finish"
        else






            return true
        end
    end

    if job.phase == "pathcheck" then
        while job.pathIndex < math.min(#job.accepted, job.pathCap) do
            if overBudget() then break end
            job.pathIndex = job.pathIndex + 1
            local candidate = job.accepted[job.pathIndex]
            local pathOk, pathReason = pathCheckOne(job, candidate)
            if not pathOk then
                candidate.rejected = true
                pushReject(job, bandedReason(candidate, pathReason or "unreachable"), 1)
            end
        end
        if job.pathIndex >= math.min(#job.accepted, job.pathCap) then
            local kept = {}
            for i = 1, #job.accepted do
                if not job.accepted[i].rejected then kept[#kept + 1] = job.accepted[i] end
            end
            job.accepted = kept
            job.phase = "finish"
        end
    end

    if job.phase == "finish" then
        finish(job)
        return false
    end
    return true
end


function IdleBakeWorker.getStatus()
    if not activeJob then return { active = false } end
    return {
        active = true,
        requestId = activeJob.requestId,
        cellKey = activeJob.cellKey,
        phase = activeJob.phase,
        index = activeJob.index,
        sampled = activeJob.sampled,
        accepted = #activeJob.accepted,
        validated = activeJob.validated,
        truncated = activeJob.truncated,
    }
end



function IdleBakeWorker.resetRuntimeState()
    activeJob = nil
    BakeAgentBounds.reset()
    IdleBakeWorker.isActive = false
end

return IdleBakeWorker
