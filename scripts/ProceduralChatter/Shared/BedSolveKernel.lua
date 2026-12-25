

local core        = require('openmw.core')
local util        = require('openmw.util')
local nearby      = require('openmw.nearby')
local ScalePolicy = require("scripts.ProceduralChatter.Shared.ScalePolicy")
local PCLog       = require("scripts.ProceduralChatter.Shared.PCLog")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local BakeAgentBounds = require("scripts.ProceduralChatter.Spatial.BakeAgentBounds")



local FLOOR_BELOW_SURFACE = 6

local FAR_ENOUGH_DISTANCE = 60

local WALL_PENALTY_OUTWARD = 900
local WALL_PENALTY_CROSS = 450




local BED_DESCENT_START_ABOVE = 150
local BED_DESCENT_DEPTH_BELOW = 150
local BED_DESCENT_HIT_BUDGET  = 5
local BED_RING_INSET_SCALE    = 0.65






local FLOOR_KEY_Z_TOL = 3

return function(FurnitureSolveKernel, isFiniteNumber)
    local Bed = {}
    local toVector3 = FurnitureSolveKernel.toVector3
    local BED_EXIT_NAV_HALF_EXTENT_HORIZONTAL = FurnitureSolveKernel.BED_EXIT_NAV_HALF_EXTENTS.x
    local BED_EXIT_NAV_HALF_EXTENT_VERTICAL = FurnitureSolveKernel.BED_EXIT_NAV_HALF_EXTENTS.z
    local BED_EXIT_NAV_MAX_HORIZONTAL = FurnitureSolveKernel.BED_EXIT_NAV_MAX_HORIZONTAL
    local BED_EXIT_NAV_MAX_VERTICAL = FurnitureSolveKernel.BED_EXIT_NAV_MAX_VERTICAL
    local BED_EXIT_NAV_FALLBACK_CAP = FurnitureSolveKernel.BED_EXIT_NAV_FALLBACK_CAP
    local BED_EXIT_HEADROOM_START_ABOVE = FurnitureSolveKernel.BED_EXIT_HEADROOM_START_ABOVE
    local BED_EXIT_HEADROOM_HEIGHT = FurnitureSolveKernel.BED_EXIT_HEADROOM_HEIGHT
    local BED_EXIT_HEADROOM_RADIUS = FurnitureSolveKernel.BED_EXIT_HEADROOM_RADIUS



















    local function descendFirstEligible(x, y, floorCeilingZ, opts)
        opts = opts or {}
        local startZ = floorCeilingZ + BED_DESCENT_START_ABOVE
        local stopZ = floorCeilingZ - BED_DESCENT_DEPTH_BELOW
        local trace = { rays = 0, overheadSkipped = 0, sawHit = false, exhausted = false, vetoed = false }
        local castOpts = { collisionType = nearby.COLLISION_TYPE.World }
        if opts.ignore then castOpts.ignore = opts.ignore end
        for _ = 1, BED_DESCENT_HIT_BUDGET do
            local res = nearby.castRay(
                util.vector3(x, y, startZ), util.vector3(x, y, stopZ), castOpts)
            trace.rays = trace.rays + 1
            if not (res.hit and res.hitPos) then return nil, trace, "no_hit" end
            trace.sawHit = true
            local z = tonumber(res.hitPos.z)
            if not isFiniteNumber(z) then return nil, trace, "non_finite" end
            if opts.vetoObject and res.hitObject == opts.vetoObject then


                trace.vetoed = true
                return nil, trace, "bed_occluded"
            end
            if z <= floorCeilingZ then
                return { hitPos = res.hitPos, hitObject = res.hitObject }, trace, "hit"
            end
            trace.overheadSkipped = trace.overheadSkipped + 1
            startZ = z - 1
            if startZ <= stopZ then
                trace.exhausted = true
                return nil, trace, "exhausted"
            end
        end
        trace.exhausted = true
        return nil, trace, "exhausted"
    end









    local function ringHitMatchesFloorKey(hit, floorKey, bed)
        local hitObject = hit.hitObject
        if not hitObject then return false, "nil_object" end
        if hitObject == bed then return false, "bed_owned" end
        local z = tonumber(hit.hitPos.z)
        if not isFiniteNumber(z) then return false, "non_finite" end
        if math.abs(z - floorKey.z) > FLOOR_KEY_Z_TOL then return false, "foreign_support" end
        return true, nil
    end




    function Bed.solveBedSurface(bed, profile)
        local bp = bed.position
        if not bp then return nil, "missing_bed_position" end
        local minZ = profile and profile.surfaceMinZ or nil
        local maxZ = profile and profile.surfaceMaxZ or nil
        local top = bp.z + (maxZ or 260) + 20
        local bottom = bp.z + (minZ or -50) - 20
        local lastHitZ = nil

        for _ = 1, 6 do
            local from = util.vector3(bp.x, bp.y, top)
            local to = util.vector3(bp.x, bp.y, bottom)
            local result = nearby.castRay(from, to, { collisionType = nearby.COLLISION_TYPE.World })
            if result.hit and result.hitPos then
                local localZ = result.hitPos.z - bp.z
                lastHitZ = result.hitPos.z
                if result.hitObject == bed
                    and (not minZ or localZ >= minZ)
                    and (not maxZ or localZ <= maxZ) then
                    return {
                        hitPosition = { x = result.hitPos.x, y = result.hitPos.y, z = result.hitPos.z },
                        localZ = localZ,
                        method = "raycast",
                    }
                end
                PCLog.debug("[FurnitureSolveKernel] solveBedSurface: skipping non-bed/invalid hit recordId=%s localZ=%.1f",
                    tostring(result.hitObject and result.hitObject.recordId), localZ)
                top = result.hitPos.z - 1
            else
                break
            end
        end

        if lastHitZ then
            PCLog.debug("[FurnitureSolveKernel] solveBedSurface: no profile-valid surface hit for %s, lastHitLocalZ=%.1f",
                tostring(bed.recordId), lastHitZ - bp.z)
        end

        return {
            hitPosition = { x = bp.x, y = bp.y, z = bp.z + 30 },
            localZ = 30,
            method = "fallback",
        }
    end






    function Bed.solveBedPose(bed, opts)
        opts = opts or {}
        local bp = bed.position
        if not bp then return nil, "missing_bed_position" end
        local poseSlot = opts.poseSlot
        local zOffset = tonumber(opts.zOffset) or require("scripts.ProceduralChatter.Sleep.Config").BED_Z_OFFSET

        local longAxisLocal = util.vector3(1, 0, 0)
        local facingAngle
        local forward = bed.rotation and (bed.rotation * longAxisLocal) or nil
        local slotFacing = poseSlot and toVector3(poseSlot.facing) or nil
        if slotFacing then
            facingAngle = math.atan2(slotFacing.x, slotFacing.y)
            forward = slotFacing
        elseif forward then
            facingAngle = math.atan2(forward.x, forward.y) + math.pi
        else
            facingAngle = math.pi
        end

        local seatedPos
        local slotPos = poseSlot and toVector3(poseSlot.pos) or nil
        if poseSlot and poseSlot.isOverride and slotPos then
            seatedPos = slotPos
        else
            local base = slotPos or bp
            seatedPos = util.vector3(base.x, base.y, base.z + zOffset)
        end

        local animationOffset = opts.animationOffset
        if type(animationOffset) == "table" then
            local fwd = util.vector3(math.sin(facingAngle), math.cos(facingAngle), 0)
            local right = util.vector3(fwd.y, -fwd.x, 0)
            seatedPos = util.vector3(
                seatedPos.x + right.x * (animationOffset.finalRightOffset or 0)
                    + fwd.x * (animationOffset.finalForwardOffset or 0),
                seatedPos.y + right.y * (animationOffset.finalRightOffset or 0)
                    + fwd.y * (animationOffset.finalForwardOffset or 0),
                seatedPos.z + (animationOffset.finalZOffset or 0)
            )
            if animationOffset.yawOffset then
                facingAngle = facingAngle + (animationOffset.yawOffset * math.pi / 180)
            end
        end

        local plainOffset = nil
        if type(animationOffset) == "table" then
            plainOffset = {}
            for _, key in ipairs({ "finalRightOffset", "finalForwardOffset", "finalZOffset", "yawOffset" }) do
                local value = tonumber(animationOffset[key])
                if isFiniteNumber(value) then plainOffset[key] = value end
            end
            if next(plainOffset) == nil then plainOffset = nil end
        end

        return {
            position = { x = seatedPos.x, y = seatedPos.y, z = seatedPos.z },
            yaw = facingAngle,
            animationId = opts.animationId or "slee8",
            animationOffset = plainOffset,
        }
    end

















    function Bed.solveBedStatic(bed, profile, opts)
        if not bed then return nil, "missing_bed" end
        opts = opts or {}
        local bp = bed.position
        if not bp then return nil, "missing_bed_position" end
        local loggerTag = opts.loggerTag or "FurnitureSolveKernel"
        local countersEnabled = SpatialCounters.isEnabled()
        local solveStartReal = countersEnabled and core.getRealTime() or nil



        local support = opts.poseSlot and opts.poseSlot.supportPos
        local surface
        if profile and profile.geometryProvider == 'authored' and support then
            surface = {
                hitPosition = FurnitureSolveKernel.plainVector(support),
                localZ = support.z - bp.z, method = 'authored',
            }
        else
            surface = FurnitureSolveKernel.solveBedSurface(bed, profile)
        end
        if not surface then return nil, "surface_unresolved" end



        local bedSurfaceZ = surface.hitPosition.z
        local surfaceFallback = false
        if profile then
            local bedSurfaceLocalZ = bedSurfaceZ - bp.z
            if (profile.surfaceMinZ and bedSurfaceLocalZ < profile.surfaceMinZ)
                or (profile.surfaceMaxZ and bedSurfaceLocalZ > profile.surfaceMaxZ) then
                bedSurfaceZ = bp.z + 30
                surfaceFallback = true
                PCLog.debug("[%s] solveBedStatic: surface outside profile band (localZ=%.1f), using fallback",
                    loggerTag, bedSurfaceLocalZ)
            end
        end






        local floorCeilingZ = math.min(bp.z, bedSurfaceZ) - FLOOR_BELOW_SURFACE

        local exits = {}
        local projected, missed, floor = 0, 0, 0
        local overheadSkipped, descentExhausted, insetAttempted, insetAccepted, rayCount = 0, 0, 0, 0, 0
        local supportRejected, supportRejectedNil, supportRejectedBed, supportRejectedForeign = 0, 0, 0, 0




        local ringWorld = {}
        for index, off in ipairs(FurnitureSolveKernel.BED_RING_OFFSETS) do
            local localOff = bed.rotation * util.vector3(off.x, off.y, 0)
            ringWorld[index] = { x = bp.x + localOff.x, y = bp.y + localOff.y }
        end









        local keySamples = {}
        local floorKeyRays = 0
        for index = 1, #ringWorld do
            local point = ringWorld[index]
            local hit, trace = descendFirstEligible(point.x, point.y, floorCeilingZ, { ignore = bed })
            floorKeyRays = floorKeyRays + (trace and trace.rays or 0)
            local hitObject = hit and hit.hitObject or nil
            local z = hit and hit.hitPos and tonumber(hit.hitPos.z) or nil
            if hitObject and hitObject ~= bed and isFiniteNumber(z) then
                keySamples[#keySamples + 1] = {
                    z = z,
                    object = hitObject,
                    recordId = hitObject.recordId and tostring(hitObject.recordId) or nil,
                }
            end
        end
        table.sort(keySamples, function(a, b) return a.z < b.z end)

        local floorKey = nil
        local floorKeyStatus = nil
        local floorKeyRecordId = nil
        local floorKeyZ = nil
        local floorKeyCluster = 0
        if #keySamples == 0 then
            floorKeyStatus = "no_hit"
        else
            local best, bestCount = nil, 0
            local index = 1
            while index <= #keySamples do
                local plane = keySamples[index].z
                local count, last = 0, index
                while last <= #keySamples and (keySamples[last].z - plane) <= FLOOR_KEY_Z_TOL do
                    count = count + 1
                    last = last + 1
                end
                if count > bestCount then
                    best, bestCount = keySamples[index], count
                end
                index = last
            end
            floorKey = { z = best.z, hitObject = best.object }
            floorKeyZ = best.z
            floorKeyRecordId = best.recordId
            floorKeyCluster = bestCount
            floorKeyStatus = "ok"
        end

        if floorKey then
            for index, off in ipairs(FurnitureSolveKernel.BED_RING_OFFSETS) do
                local world = ringWorld[index]
                local acceptedHit, acceptedTier = nil, nil
                local labelRejectReason = nil
                local sawHit = false



                local outerHit, outerTrace = descendFirstEligible(
                    world.x, world.y, floorCeilingZ, { vetoObject = bed })
                sawHit = sawHit or outerTrace.sawHit
                overheadSkipped = overheadSkipped + outerTrace.overheadSkipped
                rayCount = rayCount + outerTrace.rays
                if outerTrace.exhausted then descentExhausted = descentExhausted + 1 end

                if outerTrace.vetoed then
                    labelRejectReason = "bed_occluded"
                elseif outerHit and ringHitMatchesFloorKey(outerHit, floorKey, bed) then
                    acceptedHit, acceptedTier = outerHit, "outer"
                elseif outerHit then
                    labelRejectReason = select(2, ringHitMatchesFloorKey(outerHit, floorKey, bed))
                end

                if not acceptedHit and not outerTrace.vetoed then


                    insetAttempted = insetAttempted + 1
                    local localInset = bed.rotation * util.vector3(
                        off.x * BED_RING_INSET_SCALE, off.y * BED_RING_INSET_SCALE, 0)
                    local insetHit, insetTrace = descendFirstEligible(
                        bp.x + localInset.x, bp.y + localInset.y, floorCeilingZ, { vetoObject = bed })
                    sawHit = sawHit or insetTrace.sawHit
                    overheadSkipped = overheadSkipped + insetTrace.overheadSkipped
                    rayCount = rayCount + insetTrace.rays
                    if insetTrace.exhausted then descentExhausted = descentExhausted + 1 end

                    if insetTrace.vetoed then
                        labelRejectReason = "bed_occluded"
                    elseif insetHit and ringHitMatchesFloorKey(insetHit, floorKey, bed) then
                        acceptedHit, acceptedTier = insetHit, "inset_0_65"
                        insetAccepted = insetAccepted + 1
                    elseif insetHit then
                        labelRejectReason = select(2, ringHitMatchesFloorKey(insetHit, floorKey, bed))
                    end
                end

                if labelRejectReason then
                    supportRejected = supportRejected + 1
                    if labelRejectReason == "bed_occluded" or labelRejectReason == "bed_owned" then
                        supportRejectedBed = supportRejectedBed + 1
                    elseif labelRejectReason == "nil_object" then
                        supportRejectedNil = supportRejectedNil + 1
                    else
                        supportRejectedForeign = supportRejectedForeign + 1
                    end
                end




                if sawHit then projected = projected + 1 else missed = missed + 1 end

                if acceptedHit then
                    floor = floor + 1
                    local floorPos = acceptedHit.hitPos
                    local horizDist = math.sqrt((floorPos.x - bp.x) ^ 2 + (floorPos.y - bp.y) ^ 2)
                    local farEnough = horizDist >= FAR_ENOUGH_DISTANCE




                    local wallPenalty = 0
                    if horizDist > 0 then
                        local dir = util.vector3((floorPos.x - bp.x) / horizDist,
                            (floorPos.y - bp.y) / horizDist, 0)
                        local outFrom = floorPos + util.vector3(0, 0, 72)
                        local outTo = outFrom + (dir * 60)
                        local outHit = nearby.castRay(outFrom, outTo, { collisionType = nearby.COLLISION_TYPE.World })
                        if outHit.hit then wallPenalty = wallPenalty + WALL_PENALTY_OUTWARD end

                        if horizDist > 50 then
                            local crossFrom = bp + (dir * 50) + util.vector3(0, 0, 72)
                            local crossTo = floorPos + util.vector3(0, 0, 72)
                            local crossHit = nearby.castRay(crossFrom, crossTo, { collisionType = nearby.COLLISION_TYPE.World })
                            if crossHit.hit then wallPenalty = wallPenalty + WALL_PENALTY_CROSS end
                        end
                    end

                    local score = 2000
                    if farEnough then score = score + 1000 end
                    score = score - wallPenalty

                    exits[#exits + 1] = {
                        id = off.label,
                        position = { x = floorPos.x, y = floorPos.y, z = floorPos.z },
                        score = score,
                        farEnough = farEnough,
                        horizontalDistance = horizDist,
                        wallPenalty = wallPenalty,
                        provenance = "raycast_geometry",
                        tier = acceptedTier,
                    }
                end
            end
        else

            missed = FurnitureSolveKernel.RING_EXPECTED
        end

        local aboveMattress = projected - floor

        if countersEnabled then
            SpatialCounters.add("bed.solve.rays", rayCount)
            SpatialCounters.add("bed.solve.overhead_skipped", overheadSkipped)
            SpatialCounters.add("bed.solve.inset_accepted", insetAccepted)
            SpatialCounters.add("bed.solve.exhausted", descentExhausted)
            if not floorKey then
                SpatialCounters.add("bed.solve.floor_key_failed", 1)
            end
            SpatialCounters.observe("bed.solve.ms", (core.getRealTime() - solveStartReal) * 1000)
        end
        if supportRejected > 0 then
            PCLog.debug("[%s] solveBedStatic: supportRejected=%d (nil=%d bed=%d foreign=%d) keyObject=%s keyZ=%s keyProbes=%d/%d keyRays=%d",
                loggerTag, supportRejected, supportRejectedNil, supportRejectedBed, supportRejectedForeign,
                tostring(floorKeyRecordId), floorKeyZ and string.format("%.3f", floorKeyZ) or "nil",
                floorKeyCluster, #ringWorld, floorKeyRays)
        end

        local pose = FurnitureSolveKernel.solveBedPose(bed, opts)
        if not pose then return nil, "pose_unresolved" end

        local bedYaw = nil
        if bed.rotation then
            local forward = bed.rotation * util.vector3(1, 0, 0)
            bedYaw = math.atan2(forward.x, forward.y)
        end

        return {
            surface = {
                hitPosition = surface.hitPosition,
                localZ = surface.localZ,
                method = surface.method,
                fallback = surfaceFallback,

                validatedZ = bedSurfaceZ,

                floorCeilingZ = floorCeilingZ,
            },
            pose = pose,
            exits = exits,
            ring = {
                expected = FurnitureSolveKernel.RING_EXPECTED,
                attempted = #FurnitureSolveKernel.BED_RING_OFFSETS,
                projected = projected,
                missed = missed,
                aboveMattress = aboveMattress,
                floor = floor,
                complete = true,

                overheadSkipped = overheadSkipped,
                descentExhausted = descentExhausted,
                insetAttempted = insetAttempted,
                insetAccepted = insetAccepted,
                rayCount = rayCount,
                floorCeilingZ = floorCeilingZ,




                floorKeyRecordId = floorKeyRecordId,
                floorKeyZ = floorKeyZ,
                floorKeyRays = floorKeyRays,
                floorKeyStatus = floorKeyStatus,
                supportRejected = supportRejected,
            },
            basis = {
                bedPosition = { x = bp.x, y = bp.y, z = bp.z },
                bedYaw = bedYaw,
                scale = ScalePolicy.placementScale(bed),
                profileId = profile and profile.profileId or nil,
                slotIndex = tonumber(opts.slotIndex) or 1,
                slotId = opts.slotId,
            },
        }
    end









    function Bed.rankBedExits(exits, originPos, loggerTag)
        local ranked = {}
        if type(exits) ~= "table" then return ranked, nil end
        for i = 1, #exits do
            local entry = exits[i]
            if type(entry) == "table" and type(entry.position) == "table" then
                ranked[#ranked + 1] = {
                    id = entry.id,
                    position = entry.position,
                    score = tonumber(entry.score) or 0,
                    farEnough = entry.farEnough == true,
                    horizontalDistance = tonumber(entry.horizontalDistance),
                    wallPenalty = tonumber(entry.wallPenalty),
                    provenance = entry.provenance,
                    sourceIndex = i,
                }
            end
        end
        local origin = toVector3(originPos)
        table.sort(ranked, function(a, b)
            if a.farEnough ~= b.farEnough then return a.farEnough end
            if a.score ~= b.score then return a.score > b.score end
            if origin then
                local ax, ay = a.position.x - origin.x, a.position.y - origin.y
                local bx, by = b.position.x - origin.x, b.position.y - origin.y
                local da = ax * ax + ay * ay
                local db = bx * bx + by * by
                if da ~= db then return da < db end
            end
            return a.sourceIndex < b.sourceIndex
        end)
        local selected = ranked[1]
        if selected then
            PCLog.debug("[%s] rankBedExits: chose %s pos=%s score=%.0f",
                loggerTag or "FurnitureSolveKernel", tostring(selected.id),
                string.format("%.1f,%.1f,%.1f", selected.position.x, selected.position.y, selected.position.z),
                selected.score)
        end
        return ranked, selected
    end



































    function Bed.validateBedWinner(bedPosition, floorKeyZ, ranked, agentBounds, opts)
        opts = opts or {}
        local bedPos = toVector3(bedPosition)
        local keyZ = tonumber(floorKeyZ)
        local trace = { queries = 0, ms = 0, probed = {}, geometryRejected = 0, callerRejected = 0 }
        if not bedPos or not isFiniteNumber(keyZ) then
            return nil, "invalid_basis", trace
        end
        if type(ranked) ~= "table" or #ranked == 0 then
            return nil, "no_ranked_candidates", trace
        end
        if not agentBounds then



            return nil, "no_agent_bounds", trace
        end
        local counted = SpatialCounters.isEnabled()
        local queryOptions = {
            agentBounds = agentBounds,
            searchAreaHalfExtents = util.vector3(
                BED_EXIT_NAV_HALF_EXTENT_HORIZONTAL,
                BED_EXIT_NAV_HALF_EXTENT_HORIZONTAL,
                BED_EXIT_NAV_HALF_EXTENT_VERTICAL),
        }
        local probedRejectIndexes = {}
        local maxCandidates = math.min(#ranked, 1 + BED_EXIT_NAV_FALLBACK_CAP)
        for index = 1, maxCandidates do
            local entry = ranked[index]
            local candidatePos = type(entry) == "table" and toVector3(entry.position) or nil
            local snapHorizontal, snapVertical, bedHorizontal
            local status
            if not candidatePos then
                status = "invalid_candidate"
            else
                local queryStart = counted and core.getRealTime() or nil
                local snapped = nearby.findNearestNavMeshPosition(candidatePos, queryOptions)
                if counted then
                    trace.ms = trace.ms + (core.getRealTime() - queryStart) * 1000
                end
                trace.queries = trace.queries + 1
                if not snapped then
                    status = "no_navmesh_point"
                else
                    local dx, dy = snapped.x - candidatePos.x, snapped.y - candidatePos.y
                    snapHorizontal = math.sqrt(dx * dx + dy * dy)
                    snapVertical = math.abs(snapped.z - candidatePos.z)
                    local bdx, bdy = snapped.x - bedPos.x, snapped.y - bedPos.y
                    bedHorizontal = math.sqrt(bdx * bdx + bdy * bdy)
                    if snapHorizontal > BED_EXIT_NAV_MAX_HORIZONTAL then
                        status = "snap_horizontal"
                    elseif snapVertical > BED_EXIT_NAV_MAX_VERTICAL then
                        status = "snap_vertical"
                    elseif bedHorizontal < FAR_ENOUGH_DISTANCE then
                        status = "bed_clearance"
                    elseif math.abs(snapped.z - keyZ) > FLOOR_KEY_Z_TOL then
                        status = "floor_band"
                    else
                        local plain = { x = snapped.x, y = snapped.y, z = snapped.z }
                        local accepted = true
                        if opts.acceptCandidate then
                            accepted = opts.acceptCandidate(entry, plain, {
                                rankedIndex = index,
                                snapHorizontal = snapHorizontal,
                                snapVertical = snapVertical,
                                bedHorizontalDistance = bedHorizontal,
                            }) == true
                        end
                        if accepted then
                            if counted then
                                SpatialCounters.add("bed.nav.queries", trace.queries)
                                SpatialCounters.observe("bed.nav.ms", trace.ms)
                            end
                            PCLog.debug("[%s] validateBedWinner: %s snapped dh=%.3f dv=%.3f queries=%d ms=%.3f",
                                tostring(opts.loggerTag or "FurnitureSolveKernel"), tostring(entry.id),
                                snapHorizontal, snapVertical, trace.queries, trace.ms)
                            return {
                                entry = entry,
                                rankedIndex = index,
                                position = plain,
                                positionChanged = true,
                                gate = "navmesh_snap",
                                snapHorizontal = snapHorizontal,
                                snapVertical = snapVertical,
                                bedHorizontalDistance = bedHorizontal,
                                farEnough = bedHorizontal >= FAR_ENOUGH_DISTANCE,
                                queries = trace.queries,
                                ms = trace.ms,
                                probedRejectIndexes = probedRejectIndexes,
                                probed = trace.probed,
                            }
                        end
                        status = "caller_reject"
                    end
                end
            end
            if status == "caller_reject" then
                trace.callerRejected = trace.callerRejected + 1
            else
                trace.geometryRejected = trace.geometryRejected + 1
                if type(entry) == "table" then
                    local sourceIndex = tonumber(entry.sourceIndex)
                    if sourceIndex and not probedRejectIndexes[sourceIndex] then
                        probedRejectIndexes[sourceIndex] = true
                    end
                end
            end
            trace.probed[#trace.probed + 1] = {
                rankedIndex = index,
                id = type(entry) == "table" and entry.id or nil,
                sourceIndex = type(entry) == "table" and tonumber(entry.sourceIndex) or nil,
                status = status,
                snapHorizontal = snapHorizontal,
                snapVertical = snapVertical,
            }
        end

        if counted then
            SpatialCounters.add("bed.nav.queries", trace.queries)
            SpatialCounters.observe("bed.nav.ms", trace.ms)
            SpatialCounters.add("bed.nav.no_winner", 1)
        end
        PCLog.debug("[%s] validateBedWinner: no winner (queries=%d ms=%.3f geometryRejects=%d callerRejects=%d)",
            tostring(opts.loggerTag or "FurnitureSolveKernel"), trace.queries, trace.ms,
            trace.geometryRejected, trace.callerRejected)
        return nil, "no_validated_winner", trace
    end
























    local function exitOnNavmesh(pos)
        local navPos = nearby.findNearestNavMeshPosition(pos, {
            agentBounds = BakeAgentBounds.get(),
            searchAreaHalfExtents = util.vector3(250, 250, 80),
        })
        if not navPos then return true end
        local dx, dy = navPos.x - pos.x, navPos.y - pos.y
        return math.sqrt(dx * dx + dy * dy) <= 40 and math.abs(navPos.z - pos.z) <= 60
    end

    function Bed.validateBedWinnerHeadroom(bedPosition, ranked, opts)
        opts = opts or {}
        local bedPos = toVector3(bedPosition)
        local trace = { queries = 0, ms = 0, probed = {}, geometryRejected = 0, callerRejected = 0 }
        if type(ranked) ~= "table" or #ranked == 0 then
            return nil, "no_ranked_candidates", trace
        end

        local counted = SpatialCounters.isEnabled()
        local maxCandidates = opts.every and #ranked or math.min(#ranked, 1 + BED_EXIT_NAV_FALLBACK_CAP)
        local probedRejectIndexes = {}
        local found = nil
        for index = 1, maxCandidates do
            local entry = ranked[index]
            local candidatePos = type(entry) == "table" and toVector3(entry.position) or nil
            local status
            if not candidatePos then
                status = "invalid_candidate"
            else
                local castStart = counted and core.getRealTime() or nil
                local result = nearby.castRay(
                    util.vector3(candidatePos.x, candidatePos.y, candidatePos.z + BED_EXIT_HEADROOM_START_ABOVE),
                    util.vector3(candidatePos.x, candidatePos.y, candidatePos.z + BED_EXIT_HEADROOM_HEIGHT),
                    { collisionType = nearby.COLLISION_TYPE.World, radius = BED_EXIT_HEADROOM_RADIUS })
                if counted then
                    trace.ms = trace.ms + (core.getRealTime() - castStart) * 1000
                end
                trace.queries = trace.queries + 1
                if result.hit then
                    status = "headroom_blocked"
                elseif opts.requireNavmesh and not exitOnNavmesh(candidatePos) then
                    status = "off_navmesh"
                else
                    local plain = { x = candidatePos.x, y = candidatePos.y, z = candidatePos.z }
                    local accepted = true
                    if opts.acceptCandidate then
                        accepted = opts.acceptCandidate(entry, plain, {
                            rankedIndex = index,
                            gate = "headroom_72",
                        }) == true
                    end
                    if accepted and found then
                        status = "clear"
                    elseif accepted then
                        local bedHorizontal = nil
                        if bedPos then
                            bedHorizontal = math.sqrt((plain.x - bedPos.x) ^ 2 + (plain.y - bedPos.y) ^ 2)
                        end
                        if counted then
                            SpatialCounters.add("bed.head.queries", trace.queries)
                            SpatialCounters.observe("bed.head.ms", trace.ms)
                        end
                        PCLog.debug("[%s] validateBedWinnerHeadroom: %s clear q=%d ms=%.3f",
                            tostring(opts.loggerTag or "FurnitureSolveKernel"), tostring(entry.id),
                            trace.queries, trace.ms)
                        found = {
                            entry = entry,
                            rankedIndex = index,
                            position = plain,
                            positionChanged = false,
                            gate = "headroom_72",
                            snapHorizontal = 0,
                            snapVertical = 0,
                            bedHorizontalDistance = bedHorizontal,
                            farEnough = bedHorizontal ~= nil and bedHorizontal >= FAR_ENOUGH_DISTANCE or nil,
                            queries = trace.queries,
                            ms = trace.ms,
                            probedRejectIndexes = probedRejectIndexes,
                            probed = trace.probed,
                        }
                        if not opts.every then return found end
                        status = "clear"
                    else
                        status = "caller_reject"
                    end
                end
            end
            if status == "clear" then
                trace.probed[#trace.probed + 1] = { rankedIndex = index, id = entry.id, status = status }
            elseif status == "caller_reject" then
                trace.callerRejected = trace.callerRejected + 1
            else
                trace.geometryRejected = trace.geometryRejected + 1
                if type(entry) == "table" then
                    local sourceIndex = tonumber(entry.sourceIndex)
                    if sourceIndex and not probedRejectIndexes[sourceIndex] then
                        probedRejectIndexes[sourceIndex] = true
                    end
                end
            end
            if status ~= "clear" then
                trace.probed[#trace.probed + 1] = {
                    rankedIndex = index,
                    id = type(entry) == "table" and entry.id or nil,
                    sourceIndex = type(entry) == "table" and tonumber(entry.sourceIndex) or nil,
                    status = status,
                }
            end
        end
        if found then
            found.queries, found.ms = trace.queries, trace.ms
            return found
        end

        if counted then
            SpatialCounters.add("bed.head.queries", trace.queries)
            SpatialCounters.observe("bed.head.ms", trace.ms)
            SpatialCounters.add("bed.head.no_winner", 1)
        end
        PCLog.debug("[%s] validateBedWinnerHeadroom: no winner (queries=%d ms=%.3f geometryRejects=%d callerRejects=%d)",
            tostring(opts.loggerTag or "FurnitureSolveKernel"), trace.queries, trace.ms,
            trace.geometryRejected, trace.callerRejected)
        return nil, "no_validated_winner", trace
    end











    function Bed.applyBedWinnerValidation(geometry, validation)
        if type(geometry) ~= "table" then return nil end
        local out = {}
        for key, value in pairs(geometry) do out[key] = value end
        local ring = {}
        for key, value in pairs(type(geometry.ring) == "table" and geometry.ring or {}) do
            ring[key] = value
        end
        out.ring = ring

        local removed = {}
        local removedCount = 0
        local winnerSourceIndex = nil
        if validation then
            if type(validation.entry) == "table" then
                winnerSourceIndex = tonumber(validation.entry.sourceIndex)
            end
            for sourceIndex in pairs(validation.probedRejectIndexes or {}) do
                sourceIndex = tonumber(sourceIndex)
                if sourceIndex and not removed[sourceIndex] then
                    removed[sourceIndex] = true
                    removedCount = removedCount + 1
                end
            end
        end

        local sourceExits = type(geometry.exits) == "table" and geometry.exits or {}
        local exits = {}
        if validation then
            for index = 1, #sourceExits do
                local entry = sourceExits[index]
                if not removed[index] then
                    local copy = {}
                    if type(entry) == "table" then
                        for key, value in pairs(entry) do copy[key] = value end
                    end
                    if index == winnerSourceIndex and validation.position then
                        copy.position = {
                            x = validation.position.x,
                            y = validation.position.y,
                            z = validation.position.z,
                        }
                        if validation.positionChanged then





                            copy.horizontalDistance = validation.bedHorizontalDistance
                            copy.farEnough = validation.farEnough == true
                            copy.score = 2000 + (copy.farEnough and 1000 or 0)
                                - (tonumber(copy.wallPenalty) or 0)
                        end
                    end
                    exits[#exits + 1] = copy
                end
            end
        end
        out.exits = exits

        if validation then
            ring.floor = (tonumber(ring.floor) or 0) - removedCount
            ring.aboveMattress = (tonumber(ring.aboveMattress) or 0) + removedCount
            ring.winnerGate = validation.gate
            ring.navExitId = validation.entry and validation.entry.id or nil
            ring.navQueries = validation.queries
            ring.navMs = validation.ms
            ring.navSnapHorizontal = validation.snapHorizontal
            ring.navSnapVertical = validation.snapVertical
        else

            ring.floor = 0
            ring.aboveMattress = tonumber(ring.projected) or 0
        end
        return out
    end

    return Bed
end
