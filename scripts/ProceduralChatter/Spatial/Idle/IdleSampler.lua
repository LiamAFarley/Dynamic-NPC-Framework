












local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")

local IdleSampler = {}


IdleSampler.DEFAULT_SNAP_RADIUS = 64
IdleSampler.DEFAULT_WALL_CLEARANCE = 48
IdleSampler.DEFAULT_MIN_SPACING = 56
IdleSampler.DEFAULT_LANE_CLEARANCE = 48
IdleSampler.DEFAULT_FLOOR_HALF_HEIGHT = 96
IdleSampler.MAX_CANDIDATES = 240





IdleSampler.MIN_VISITOR_SLOTS = 6
IdleSampler.TOPUP_RING_FACTORS = { 1.6, 2.2 }
IdleSampler.MAX_SEEDS = 24
IdleSampler.FOCAL_RING_POINTS = 4
IdleSampler.PERIMETER_STEP = 128
IdleSampler.PERIMETER_INSET = 96
IdleSampler.ROOM_CLUSTER_RADIUS = 1024
IdleSampler.ROOM_PAD = 256


IdleSampler.WALL_STANDOFF = 40
IdleSampler.WALL_RAY_RANGE = 288
IdleSampler.WALL_DIRECTIONS = 16
IdleSampler.WALL_ORIGIN_MARGIN = 128


IdleSampler.CHAIR_CLEARANCE = 64
IdleSampler.DINING_TABLE_SEAT_RADIUS = 128
IdleSampler.DINING_TABLE_CLEARANCE = 80
IdleSampler.WALL_HIT_FURNITURE_RADIUS = 40
IdleSampler.FLOOR_SNAP_TOLERANCE = 8



IdleSampler.FLOOR_CLUSTER_GAP = 64
IdleSampler.WALL_MIN_DISTANCE = 48
IdleSampler.WALL_SNAP_ACCEPT = 24
IdleSampler.CORNER_CLUSTER_RADIUS = 144
IdleSampler.CORNER_MIN_ANGLE = 40


IdleSampler.WALL_CONTINUITY_LOWER_HEIGHT = 24
IdleSampler.WALL_CONTINUITY_UPPER_HEIGHT = 88
IdleSampler.WALL_CONTINUITY_LATERAL_OFFSET = 32
IdleSampler.WALL_CONTINUITY_MAX_DELTA = 24



IdleSampler.BAR_RUN_LINK_RADIUS = 160
IdleSampler.BAR_SPOT_SPACING = 96
IdleSampler.BAR_RUN_SPOTS = 3
IdleSampler.BESIDE_LANE_CLEARANCE = 24



IdleSampler.NATIVE_CLEARANCE = 96



IdleSampler.SERVICE_KEEPOUT_RADIUS = 160
IdleSampler.SERVICE_KEEPOUT_FRONT_ARC = 100


IdleSampler.BAR_SEAT_CLEARANCE = 112








function IdleSampler.newRng(cellKey, solverVersion, areaFingerprint, stream)
    local seedString = table.concat({
        tostring(cellKey), tostring(solverVersion), tostring(areaFingerprint), tostring(stream or 0),
    }, "|")
    local state = tonumber(SpatialIdentity.stableHash(seedString), 16) or 1
    return function()
        state = (state * 1664525 + 1013904223) % 4294967296
        return state / 4294967296
    end
end





local function pointOf(row)
    if type(row) ~= "table" then return nil end
    if row.position ~= nil or row.x ~= nil then
        local px = row.position and row.position.x or row.x
        local py = row.position and row.position.y or row.y
        local pz = row.position and row.position.z or row.z
        if type(px) == "number" and type(py) == "number" and type(pz) == "number" then
            return { x = px, y = py, z = pz }
        end
    end
    return nil
end




function IdleSampler.deriveBounds(rows, trimPercent)
    local xs, ys, zs = {}, {}, {}
    for i = 1, #(rows or {}) do
        local p = pointOf(rows[i])
        if p then
            xs[#xs + 1] = p.x
            ys[#ys + 1] = p.y
            zs[#zs + 1] = p.z
        end
    end
    if #xs == 0 then return nil end
    table.sort(xs); table.sort(ys); table.sort(zs)
    local function pick(list, fraction)
        local index = math.floor(#list * fraction) + 1
        if index < 1 then index = 1 end
        if index > #list then index = #list end
        return list[index]
    end
    local trim = (tonumber(trimPercent) or 2) / 100
    return {
        min = { x = pick(xs, trim), y = pick(ys, trim), z = pick(zs, trim) },
        max = { x = pick(xs, 1 - trim), y = pick(ys, 1 - trim), z = pick(zs, 1 - trim) },
        count = #xs,
    }
end









function IdleSampler.deriveNpcFloorBands(npcZs, gap)
    gap = tonumber(gap) or IdleSampler.FLOOR_CLUSTER_GAP
    local sorted = {}
    for i = 1, #(npcZs or {}) do
        local z = tonumber(npcZs[i])
        if z == z and z ~= math.huge and z ~= -math.huge then sorted[#sorted + 1] = z end
    end
    if #sorted == 0 then return {} end
    table.sort(sorted)
    local bands = {}
    for i = 1, #sorted do
        local z = sorted[i]
        local band = bands[#bands]
        if band and (z - band.peak) <= gap then
            band.count = band.count + 1
            band.sum = band.sum + z
            band.peak = z
            if z < band.floorZ then band.floorZ = z end
            band.z = band.sum / band.count
        else
            bands[#bands + 1] = {
                z = z,
                sum = z,
                count = 1,
                floorZ = z,
                peak = z,
                halfHeight = IdleSampler.DEFAULT_FLOOR_HALF_HEIGHT,
            }
        end
    end
    for i = 1, #bands do
        bands[i].sum = nil
        bands[i].peak = nil
    end
    return bands
end




function IdleSampler.nearestFloorBand(z, bands)
    if type(z) ~= "number" or type(bands) ~= "table" then return nil end
    local best, bestIndex, bestDelta = nil, nil, math.huge
    for i = 1, #bands do
        local delta = math.abs(z - bands[i].z)
        if delta < bestDelta then
            best, bestIndex, bestDelta = bands[i], i, delta
        end
    end
    return best, bestIndex
end


function IdleSampler.assignFloorBand(z, bands)
    if type(z) ~= "number" or type(bands) ~= "table" then return nil end
    local best, bestIndex = nil, nil
    local bestDelta = math.huge
    for i = 1, #bands do
        local delta = math.abs(z - bands[i].z)
        if delta <= bands[i].halfHeight and delta < bestDelta then
            best, bestIndex, bestDelta = bands[i], i, delta
        end
    end
    return best, bestIndex
end






function IdleSampler.segmentDistance(p, a, b)
    local abx, aby = b.x - a.x, b.y - a.y
    local apx, apy = p.x - a.x, p.y - a.y
    local abLenSq = abx * abx + aby * aby
    local t = 0
    if abLenSq > 1e-9 then
        t = (apx * abx + apy * aby) / abLenSq
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local cx, cy = a.x + abx * t, a.y + aby * t
    local dx, dy = p.x - cx, p.y - cy
    return math.sqrt(dx * dx + dy * dy)
end



function IdleSampler.trafficPenalty(point, segments, laneWidth)
    laneWidth = tonumber(laneWidth) or 128
    if type(segments) ~= "table" or #segments == 0 then return 0, math.huge end
    local minDistance = math.huge
    local penalty = 0
    for i = 1, #segments do
        local segment = segments[i]
        if segment.a and segment.b then
            local distance = IdleSampler.segmentDistance(point, segment.a, segment.b)
            if distance < minDistance then minDistance = distance end
            if distance < laneWidth then
                penalty = penalty + (1 - distance / laneWidth)
            end
        end
    end
    return penalty, minDistance
end



function IdleSampler.yawToward(position, target)
    if not position or not target then return nil end
    local dx, dy = target.x - position.x, target.y - position.y
    if math.abs(dx) < 1e-6 and math.abs(dy) < 1e-6 then return nil end
    return math.atan2(dx, dy)
end





local function pushReject(histogram, reason)
    histogram[reason] = (histogram[reason] or 0) + 1
end








function IdleSampler.deriveRooms(anchors, opts)
    opts = opts or {}
    local maxRadius = tonumber(opts.maxRadius) or IdleSampler.ROOM_CLUSTER_RADIUS
    local pad = tonumber(opts.pad) or IdleSampler.ROOM_PAD
    local fallbackBounds = opts.fallbackBounds
    local points = {}
    for i = 1, #(anchors or {}) do
        local anchor = anchors[i]
        local position = anchor and anchor.position
        if position then
            points[#points + 1] = {
                x = position.x, y = position.y, z = position.z,
                bandIndex = anchor.bandIndex,
            }
        end
    end
    if #points == 0 then
        if fallbackBounds then
            return { { bounds = fallbackBounds, bandIndex = 1, anchorCount = 0 } }
        end
        return {}
    end
    table.sort(points, function(a, b)
        if a.bandIndex ~= b.bandIndex then
            return (a.bandIndex or 0) < (b.bandIndex or 0)
        end
        if a.x ~= b.x then return a.x < b.x end
        if a.y ~= b.y then return a.y < b.y end
        return a.z < b.z
    end)
    local clusters = {}
    for i = 1, #points do
        local point = points[i]
        local joined = false
        for c = 1, #clusters do
            local cluster = clusters[c]
            if (cluster.bandIndex or 0) == (point.bandIndex or 0) then
                local dx, dy = point.x - cluster.centre.x, point.y - cluster.centre.y
                if math.sqrt(dx * dx + dy * dy) <= maxRadius then
                    cluster.anchorCount = cluster.anchorCount + 1
                    cluster.centre.x = cluster.centre.x + (point.x - cluster.centre.x) / cluster.anchorCount
                    cluster.centre.y = cluster.centre.y + (point.y - cluster.centre.y) / cluster.anchorCount
                    cluster.centre.z = cluster.centre.z + (point.z - cluster.centre.z) / cluster.anchorCount
                    if point.x < cluster.min.x then cluster.min.x = point.x end
                    if point.y < cluster.min.y then cluster.min.y = point.y end
                    if point.z < cluster.min.z then cluster.min.z = point.z end
                    if point.x > cluster.max.x then cluster.max.x = point.x end
                    if point.y > cluster.max.y then cluster.max.y = point.y end
                    if point.z > cluster.max.z then cluster.max.z = point.z end
                    joined = true
                    break
                end
            end
        end
        if not joined then
            clusters[#clusters + 1] = {
                bandIndex = point.bandIndex,
                anchorCount = 1,
                centre = { x = point.x, y = point.y, z = point.z },
                min = { x = point.x, y = point.y, z = point.z },
                max = { x = point.x, y = point.y, z = point.z },
            }
        end
    end
    local rooms = {}
    for c = 1, #clusters do
        local cluster = clusters[c]
        rooms[c] = {
            bandIndex = cluster.bandIndex,
            anchorCount = cluster.anchorCount,
            centre = cluster.centre,
            bounds = {
                min = { x = cluster.min.x - pad, y = cluster.min.y - pad, z = cluster.min.z },
                max = { x = cluster.max.x + pad, y = cluster.max.y + pad, z = cluster.max.z },
            },
        }
    end

    table.sort(rooms, function(a, b)
        if (a.bandIndex or 0) ~= (b.bandIndex or 0) then
            return (a.bandIndex or 0) < (b.bandIndex or 0)
        end
        if a.centre.x ~= b.centre.x then return a.centre.x < b.centre.x end
        return a.centre.y < b.centre.y
    end)
    return rooms
end





















function IdleSampler.serviceCrowdBlock(position, seedList, bandIndex, bands)
    if type(position) ~= "table" then return nil end
    local radius = IdleSampler.SERVICE_KEEPOUT_RADIUS
    local radiusSq = radius * radius
    local arc = math.rad(IdleSampler.SERVICE_KEEPOUT_FRONT_ARC) * 0.5
    for i = 1, #(seedList or {}) do
        local seed = seedList[i]
        local isService = seed and seed.position and not seed.absent
            and (seed.barter == true
                or (type(seed.class) == "string" and string.find(seed.class, "publican", 1, true) ~= nil))
        if isService and bandIndex ~= nil and type(bands) == "table" and #bands > 0 then
            local _, seedBand = IdleSampler.nearestFloorBand(seed.position.z, bands)
            if seedBand ~= nil and seedBand ~= bandIndex then isService = false end
        end
        if isService then
            local dx = position.x - seed.position.x
            local dy = position.y - seed.position.y
            local distSq = dx * dx + dy * dy
            if distSq <= radiusSq and distSq > 1e-6 then
                local front = nil
                if seed.yaw then
                    local dist = math.sqrt(distSq)
                    local facing = (dx * math.sin(seed.yaw) + dy * math.cos(seed.yaw)) / dist
                    if facing > 1 then facing = 1 elseif facing < -1 then facing = -1 end
                    front = math.acos(facing)
                end
                if front == nil or front > arc then
                    return "service"
                end
            end
        end
    end
    return nil
end










function IdleSampler.venuePublicBands(venueType, bands, roster)
    local public = {}
    local signals = false
    local nativeCount = {}
    local publicanBands, bardBands, merchantBands = {}, {}, {}
    for i = 1, #(roster or {}) do
        local entry = roster[i]
        local bandIndex = entry.bandIndex
        if bandIndex then
            if entry.native then
                nativeCount[bandIndex] = (nativeCount[bandIndex] or 0) + 1
                signals = true
            end
            local cls = entry.class or ""
            if string.find(cls, "publican", 1, true) then
                publicanBands[bandIndex] = true
                signals = true
            end
            if string.find(cls, "bard", 1, true) then
                bardBands[bandIndex] = true
                signals = true
            end
            if entry.barter then
                merchantBands[bandIndex] = true
                signals = true
            end
        end
    end
    local maxDensity = 0
    for _, count in pairs(nativeCount) do
        if count > maxDensity then maxDensity = count end
    end
    local hasPublican = next(publicanBands) ~= nil
    local hasMerchant = next(merchantBands) ~= nil
    local function activate(source)
        for bandIndex in pairs(source) do public[bandIndex] = true end
    end
    local function activateBusiest()
        if maxDensity <= 0 then return end
        for bandIndex, count in pairs(nativeCount) do
            if count >= maxDensity then public[bandIndex] = true end
        end
    end
    if venueType == "store" then
        if hasMerchant then activate(merchantBands) else activateBusiest() end
        return public, signals
    end
    if venueType == "tavern" then
        activate(publicanBands)
        activate(bardBands)
        activateBusiest()
        if not hasPublican and hasMerchant then activate(merchantBands) end
        return public, signals
    end
    activateBusiest()
    return public, signals
end

function IdleSampler.generateCandidates(snapshot, avoid)
    snapshot = snapshot or {}
    local candidates = {}
    local histogram = {}
    local truncated = false
    local grammar = snapshot.grammar or {}
    local arm = tostring(snapshot.arm or "D"):upper()
    if arm ~= "A" and arm ~= "B" and arm ~= "C" and arm ~= "D" then arm = "D" end
    local rng = IdleSampler.newRng(snapshot.cellKey, snapshot.solverVersion, snapshot.areaFingerprint, 1)
    local bounds = snapshot.bounds
    local bands = snapshot.floorBands or {}
    local maxCandidates = tonumber(snapshot.maxCandidates) or IdleSampler.MAX_CANDIDATES
    avoid = avoid or IdleSampler.buildAvoidZones(snapshot)

    local function bandFor(z)
        return IdleSampler.assignFloorBand(z, bands)
    end






    local roster = snapshot.roster
    if not roster or #roster == 0 then
        roster = {}
        for i = 1, #(snapshot.seeds or {}) do
            local seed = snapshot.seeds[i]
            if seed.position then
                local _, bandIndex = IdleSampler.nearestFloorBand(seed.position.z, bands)
                roster[#roster + 1] = {
                    bandIndex = bandIndex,
                    class = seed.class,
                    barter = seed.barter,
                    native = true,
                }
            end
        end
    end
    local publicBands = IdleSampler.venuePublicBands(snapshot.venueType, bands, roster)
    if snapshot.venueType ~= "store" and snapshot.venueType ~= "tavern" then


        for i = 1, #(snapshot.focals or {}) do
            local focalPosition = snapshot.focals[i].position
            if focalPosition then
                local _, focalBandIndex = IdleSampler.nearestFloorBand(focalPosition.z, bands)
                if focalBandIndex then publicBands[focalBandIndex] = true end
            end
        end
    end
    local function isPublic(bandIndex)


        if grammar.floorPolicy == "all" then return true end


        if next(publicBands) == nil then return true end
        return bandIndex ~= nil and publicBands[bandIndex] == true
    end





    local function blockedByFurniture(position, bandIndex, seatClearance)
        local clearanceSq = avoid.seatClearanceSq
        if seatClearance then clearanceSq = seatClearance * seatClearance end
        for i = 1, #avoid.seats do
            local seat = avoid.seats[i]
            if seat.bandIndex == bandIndex then
                local dx, dy = position.x - seat.x, position.y - seat.y
                if dx * dx + dy * dy <= clearanceSq then return "seat" end
            end
        end
        for i = 1, #avoid.diningTables do
            local table = avoid.diningTables[i]
            if table.bandIndex == bandIndex then
                local dx, dy = position.x - table.x, position.y - table.y
                if dx * dx + dy * dy <= avoid.diningClearanceSq then return "dining_table" end
            end
        end
        return nil
    end

    local function blockedByServiceCrowd(position, seedList)
        return IdleSampler.serviceCrowdBlock(position, seedList)
    end

    local function addCandidate(position, bandIndex, provenance, focalIndex, clusterId, extra)
        if #candidates >= maxCandidates then
            truncated = true
            return false
        end
        local candidate = {
            position = { x = position.x, y = position.y, z = position.z },
            bandIndex = bandIndex,
            provenance = provenance,
            focalIndex = focalIndex,
            clusterId = clusterId,
        }
        if extra then
            for key, value in pairs(extra) do candidate[key] = value end
        end
        candidates[#candidates + 1] = candidate
        return true
    end



    local seeds = snapshot.seeds or {}
    local seedsEmitted = 0
    for i = 1, #seeds do
        local seed = seeds[i]
        if seed.absent then





            pushReject(histogram, "seed_absent")
        else
            local band, bandIndex = bandFor(seed.position.z)
            if not band then
                pushReject(histogram, "seed_wrong_floor")
            elseif seedsEmitted >= IdleSampler.MAX_SEEDS then
                pushReject(histogram, "seed_capped")
            else
                addCandidate(seed.position, bandIndex, seed.provenance or "native_pinned", nil, nil, {
                    seedId = seed.id,
                    seedNpcId = seed.npcId,
                    seedSource = seed.source,
                    seedYaw = seed.yaw,
                })
                seedsEmitted = seedsEmitted + 1
            end
        end
    end






    local focals = snapshot.focals or {}
    local eligibleFocals = IdleSampler.pickEligibleFocals(snapshot, avoid)
    local ringPoints = tonumber(grammar.ringPoints) or IdleSampler.FOCAL_RING_POINTS
    local standOff = tonumber(grammar.standOff) or 56
    local clusterMax = tonumber(grammar.clusterMax) or 1



    local anchorX, anchorY, anchorCount = 0, 0, 0
    for i = 1, #eligibleFocals do
        anchorX = anchorX + eligibleFocals[i].position.x
        anchorY = anchorY + eligibleFocals[i].position.y
        anchorCount = anchorCount + 1
    end
    for i = 1, #seeds do
        anchorX = anchorX + seeds[i].position.x
        anchorY = anchorY + seeds[i].position.y
        anchorCount = anchorCount + 1
    end
    local anchorCentroid = anchorCount > 0 and { x = anchorX / anchorCount, y = anchorY / anchorCount } or nil

    if arm == "C" or arm == "D" then









        local otherFocals = {}
        for i = 1, #eligibleFocals do
            local focal = eligibleFocals[i]
            if focal.class ~= "bars" then
                otherFocals[#otherFocals + 1] = focal
            end
        end



        for index = 1, #otherFocals do
            local focal = otherFocals[index]
            local focalIndex = focal.focalIndex
            local focalPosition = focal.position
            local points = math.max(1, math.min(ringPoints, clusterMax + 1))
            for k = 1, points do
                local angle = (2 * math.pi * (k - 1)) / points + rng() * 0.35
                local position = {
                    x = focalPosition.x + math.sin(angle) * standOff,
                    y = focalPosition.y + math.cos(angle) * standOff,
                    z = focalPosition.z,
                }
                local band, bandIndex = bandFor(position.z)
                if not band then
                    pushReject(histogram, "focal_wrong_floor")
                elseif not isPublic(bandIndex) then
                    pushReject(histogram, "focal_private_floor")
                else
                    local blocked = blockedByFurniture(position, bandIndex)
                    local crowded = nil
                    if not blocked then crowded = blockedByServiceCrowd(position, seeds) end
                    if blocked then
                        pushReject(histogram, "focal_" .. blocked)
                    elseif crowded then
                        pushReject(histogram, "focal_service_keepout")
                    else
                        addCandidate(position, bandIndex, focal.provenance, focalIndex,
                            "c" .. tostring(focalIndex), {
                                ringAngle = angle,
                                facingMode = focal.facingMode,
                                focalClass = focal.class,
                            })
                    end
                end
                if #candidates >= maxCandidates then truncated = true break end
            end
            if #candidates >= maxCandidates then truncated = true break end
        end
    end






    if arm == "D" and #candidates < maxCandidates and grammar.layout == "walls" then
        local rooms = snapshot.rooms
        if type(rooms) ~= "table" or #rooms == 0 then
            rooms = IdleSampler.deriveRooms(focals, { fallbackBounds = bounds })
        end
        local wallStandOff = tonumber(grammar.wallStandOff) or IdleSampler.WALL_STANDOFF
        local rayRange = tonumber(grammar.wallRayRange) or IdleSampler.WALL_RAY_RANGE
        local directions = tonumber(grammar.wallDirections) or IdleSampler.WALL_DIRECTIONS
        for r = 1, #rooms do
            local room = rooms[r]
            local roomBounds = room.bounds or bounds
            if roomBounds then
                local bandZ = nil
                if room.bandIndex and bands[room.bandIndex] then
                    bandZ = bands[room.bandIndex].z
                end
                if not bandZ and bands[1] then bandZ = bands[1].z end
                local centerX = (roomBounds.min.x + roomBounds.max.x) / 2
                local centerY = (roomBounds.min.y + roomBounds.max.y) / 2
                local spanX = (roomBounds.max.x - roomBounds.min.x) / 2
                local spanY = (roomBounds.max.y - roomBounds.min.y) / 2
                local reach = math.max(spanX, spanY) + IdleSampler.WALL_ORIGIN_MARGIN



                local roomAnchorX, roomAnchorY, roomAnchorCount = 0, 0, 0
                for i = 1, #eligibleFocals do
                    local position = eligibleFocals[i].position
                    if position.x >= roomBounds.min.x and position.x <= roomBounds.max.x
                        and position.y >= roomBounds.min.y and position.y <= roomBounds.max.y then
                        roomAnchorX = roomAnchorX + position.x
                        roomAnchorY = roomAnchorY + position.y
                        roomAnchorCount = roomAnchorCount + 1
                    end
                end
                for i = 1, #seeds do
                    local position = seeds[i].position
                    if position.x >= roomBounds.min.x and position.x <= roomBounds.max.x
                        and position.y >= roomBounds.min.y and position.y <= roomBounds.max.y then
                        roomAnchorX = roomAnchorX + position.x
                        roomAnchorY = roomAnchorY + position.y
                        roomAnchorCount = roomAnchorCount + 1
                    end
                end
                local originX = roomAnchorCount > 0 and (roomAnchorX / roomAnchorCount) or centerX
                local originY = roomAnchorCount > 0 and (roomAnchorY / roomAnchorCount) or centerY



                local origins = { { x = originX, y = originY } }
                if roomAnchorCount > 0 then
                    local cdx, cdy = centerX - originX, centerY - originY
                    if (cdx * cdx + cdy * cdy) >= (48 * 48) then
                        origins[#origins + 1] = { x = centerX, y = centerY }
                    end
                end

                for oi = 1, #origins do
                    local ox = origins[oi].x
                    local oy = origins[oi].y
                    local origin = {
                        x = ox,
                        y = oy,
                        z = bandZ or roomBounds.min.z,
                    }
                    local band, bandIndex = bandFor(origin.z)
                    if band and not isPublic(bandIndex) then
                        pushReject(histogram, "wall_private_floor")
                    elseif band then






                        local rangeBounds = bounds or roomBounds
                        local rMinX = math.min(rangeBounds.min.x, roomBounds.min.x)
                        local rMaxX = math.max(rangeBounds.max.x, roomBounds.max.x)
                        local rMinY = math.min(rangeBounds.min.y, roomBounds.min.y)
                        local rMaxY = math.max(rangeBounds.max.y, roomBounds.max.y)


                        for d = 1, directions do
                            local angle = (2 * math.pi * (d - 1)) / directions + rng() * 0.2
                            local dir = { x = math.sin(angle), y = math.cos(angle) }
                            local toEdge = reach
                            if dir.x ~= 0 then
                                local edgeX = dir.x > 0 and rMaxX or rMinX
                                toEdge = math.min(toEdge, (edgeX - ox) / dir.x)
                            end
                            if dir.y ~= 0 then
                                local edgeY = dir.y > 0 and rMaxY or rMinY
                                toEdge = math.min(toEdge, (edgeY - oy) / dir.y)
                            end
                            if toEdge < 0 or toEdge == math.huge then toEdge = reach end
                            local crowded = blockedByServiceCrowd(origin, seeds)
                            if crowded then
                                pushReject(histogram, "wall_service_keepout")
                            else
                                addCandidate(origin, bandIndex, "wall", nil, nil, {
                                    proposal = "wall",
                                    dir = dir,
                                    range = toEdge + rayRange,
                                    wallStandOff = wallStandOff,
                                })
                            end
                            if #candidates >= maxCandidates then truncated = true break end
                        end


                        if oi == 1 and not truncated then
                            local corners = {
                                { x = roomBounds.min.x, y = roomBounds.min.y },
                                { x = roomBounds.max.x, y = roomBounds.min.y },
                                { x = roomBounds.min.x, y = roomBounds.max.y },
                                { x = roomBounds.max.x, y = roomBounds.max.y },
                            }
                            for ci = 1, #corners do
                                local corner = corners[ci]
                                local cdx, cdy = corner.x - ox, corner.y - oy
                                local clen = math.sqrt(cdx * cdx + cdy * cdy)
                                if clen > 1e-3 then
                                    local dir = { x = cdx / clen, y = cdy / clen }
                                    local toEdge = clen
                                    local crowded = blockedByServiceCrowd(origin, seeds)
                                    if crowded then
                                        pushReject(histogram, "wall_service_keepout")
                                    else
                                        addCandidate(origin, bandIndex, "wall", nil, nil, {
                                            proposal = "wall",
                                            dir = dir,
                                            range = toEdge + rayRange,
                                            wallStandOff = wallStandOff,
                                        })
                                    end
                                end
                                if #candidates >= maxCandidates then truncated = true break end
                            end
                        end
                    else
                        pushReject(histogram, "wall_wrong_floor")
                    end
                    if #candidates >= maxCandidates then truncated = true break end
                end
            end
            if #candidates >= maxCandidates then truncated = true break end
        end
    end




    local visitorCount = 0
    for i = 1, #candidates do
        if candidates[i].provenance ~= "native_pinned" then visitorCount = visitorCount + 1 end
    end
    if visitorCount < IdleSampler.MIN_VISITOR_SLOTS and not truncated then
        local topUp = {}

        if grammar.layout == "walls" and type(snapshot.rooms) == "table" then
            local directions = tonumber(grammar.wallDirections) or IdleSampler.WALL_DIRECTIONS
            local wallStandOff = tonumber(grammar.wallStandOff) or IdleSampler.WALL_STANDOFF
            for r = 1, #snapshot.rooms do
                local room = snapshot.rooms[r]


                local roomBounds = type(room) == "table" and room.bounds or nil
                local bandEntry = type(room) == "table" and room.bandIndex
                    and bands[room.bandIndex] or nil
                if type(roomBounds) == "table" and bandEntry and tonumber(bandEntry.z) then
                    local roomBand = room.bandIndex
                    if isPublic(roomBand) then
                        local centerX = (roomBounds.min.x + roomBounds.max.x) / 2
                        local centerY = (roomBounds.min.y + roomBounds.max.y) / 2
                        for d = 1, directions do
                            local angle = (2 * math.pi * (d - 0.5)) / directions
                            local dir = { x = math.sin(angle), y = math.cos(angle) }
                            local reach = math.max(
                                (roomBounds.max.x - roomBounds.min.x) / 2,
                                (roomBounds.max.y - roomBounds.min.y) / 2) + IdleSampler.WALL_ORIGIN_MARGIN
                            local origin = { x = centerX, y = centerY, z = bandEntry.z }
                            local crowded = blockedByServiceCrowd(origin, seeds)
                            if not crowded then
                                topUp[#topUp + 1] = { origin = origin, dir = dir, bandIndex = roomBand,
                                    reach = reach, standOff = wallStandOff, kind = "wall" }
                            end
                        end
                    end
                end
            end
        end

        if arm ~= "A" then
            for i = 1, #eligibleFocals do
                local focal = eligibleFocals[i]
                if focal.class ~= "bars" then
                    local focalPosition = focal.position
                    local _, focalBand = bandFor(focalPosition.z)
                    if focalBand and isPublic(focalBand) then
                        for f = 1, #IdleSampler.TOPUP_RING_FACTORS do
                            local radius = standOff * IdleSampler.TOPUP_RING_FACTORS[f]
                            for k = 1, 4 do
                                local angle = (2 * math.pi * (k - 1)) / 4 + rng() * 0.4
                                local position = {
                                    x = focalPosition.x + math.sin(angle) * radius,
                                    y = focalPosition.y + math.cos(angle) * radius,
                                    z = focalPosition.z,
                                }
                                local blocked = blockedByFurniture(position, focalBand)
                                local crowded = blocked or blockedByServiceCrowd(position, seeds)
                                if not blocked and not crowded then
                                    topUp[#topUp + 1] = { position = position, bandIndex = focalBand,
                                        angle = angle, kind = "ring", focal = focal }
                                end
                            end
                        end
                    end
                end
            end
        end
        for i = 1, #topUp do
            if #candidates >= maxCandidates then truncated = true break end
            local entry = topUp[i]
            if entry.kind == "wall" then
                addCandidate(entry.origin, entry.bandIndex, "top_up_wall", nil, nil, {
                    proposal = "wall",
                    dir = entry.dir,
                    range = entry.reach + (tonumber(grammar.wallRayRange) or IdleSampler.WALL_RAY_RANGE),
                    wallStandOff = entry.standOff,
                })
            else
                addCandidate(entry.position, entry.bandIndex, "top_up_ring", nil,
                    "c" .. tostring(entry.focal.focalIndex), {
                        ringAngle = entry.angle,
                        facingMode = entry.focal.facingMode,
                        focalClass = entry.focal.class,
                    })
            end
        end
        pushReject(histogram, "top_up_emitted")
    end



    local rooms = snapshot.rooms
    if arm == "B" and #candidates < maxCandidates then
        if type(rooms) ~= "table" or #rooms == 0 then
            rooms = IdleSampler.deriveRooms(focals, { fallbackBounds = bounds })
        end
        local inset = IdleSampler.PERIMETER_INSET
        local step = IdleSampler.PERIMETER_STEP
        for r = 1, #rooms do
            local room = rooms[r]
            local roomBounds = room.bounds or bounds
            if roomBounds then
                local bandZ = nil
                if room.bandIndex and bands[room.bandIndex] then
                    bandZ = bands[room.bandIndex].z
                end
                if not bandZ and bands[1] then bandZ = bands[1].z end
                local width = roomBounds.max.x - roomBounds.min.x - inset * 2
                local depth = roomBounds.max.y - roomBounds.min.y - inset * 2
                local stepsX = math.max(1, math.floor(width / step) + 1)
                local stepsY = math.max(1, math.floor(depth / step) + 1)
                for ix = 1, stepsX do
                    for iy = 1, stepsY do
                        local px = roomBounds.min.x + inset + (ix - 1) * step
                        local py = roomBounds.min.y + inset + (iy - 1) * step
                        if width <= 0 then px = (roomBounds.min.x + roomBounds.max.x) / 2 end
                        if depth <= 0 then py = (roomBounds.min.y + roomBounds.max.y) / 2 end
                        local position = { x = px, y = py, z = bandZ or roomBounds.min.z }
                        local band, bandIndex = bandFor(position.z)
                        if not band then
                            pushReject(histogram, "grid_wrong_floor")
                        else
                            local blocked = blockedByFurniture(position, bandIndex)
                            if blocked then
                                pushReject(histogram, "grid_" .. blocked)
                            else
                                addCandidate(position, bandIndex, "perimeter", nil, nil)
                            end
                        end
                        if #candidates >= maxCandidates then truncated = true break end
                    end
                    if #candidates >= maxCandidates then truncated = true break end
                end
            end
            if #candidates >= maxCandidates then truncated = true break end
        end
    end

    local rejections = {}
    for reason, count in pairs(histogram) do
        rejections[#rejections + 1] = { reason = reason, count = count }
    end
    table.sort(rejections, function(a, b) return a.reason < b.reason end)
    return {
        candidates = candidates,
        rejections = rejections,
        truncated = truncated,
        arm = arm,
        rooms = rooms and #rooms or 0,
        eligibleFocals = #eligibleFocals,
        droppedFocals = #focals - #eligibleFocals,
        seats = #avoid.seats,
        diningTables = #avoid.diningTables,
    }
end





function IdleSampler.buildAvoidZones(snapshot)
    snapshot = snapshot or {}
    local bands = snapshot.floorBands or {}
    local seatClearance = tonumber((snapshot.grammar or {}).chairClearance) or IdleSampler.CHAIR_CLEARANCE
    local diningClearance = tonumber((snapshot.grammar or {}).diningTableClearance) or IdleSampler.DINING_TABLE_CLEARANCE
    local seats, tables = {}, {}
    local census = snapshot.censusObjects or {}
    local function rows(className)
        local list = census[className]
        return type(list) == "table" and list or {}
    end
    for i = 1, #rows("seats") do
        local row = rows("seats")[i]
        if row and row.position then
            local _, bandIndex = IdleSampler.assignFloorBand(row.position.z, bands)
            seats[#seats + 1] = { x = row.position.x, y = row.position.y, z = row.position.z, bandIndex = bandIndex }
        end
    end
    for i = 1, #rows("tables") do
        local row = rows("tables")[i]
        if row and row.position then
            local _, bandIndex = IdleSampler.assignFloorBand(row.position.z, bands)
            tables[#tables + 1] = { x = row.position.x, y = row.position.y, z = row.position.z, bandIndex = bandIndex }
        end
    end
    local diningTables = {}
    local seatRadius = tonumber((snapshot.grammar or {}).tableSeatRadius) or IdleSampler.DINING_TABLE_SEAT_RADIUS
    local radiusSq = seatRadius * seatRadius
    for i = 1, #tables do
        local table = tables[i]
        local hasChairs = false
        for s = 1, #seats do
            local seat = seats[s]
            if seat.bandIndex == table.bandIndex then
                local dx, dy = seat.x - table.x, seat.y - table.y
                if dx * dx + dy * dy <= radiusSq then
                    hasChairs = true
                    break
                end
            end
        end
        if hasChairs then diningTables[#diningTables + 1] = table end
    end
    local obstacles = {}
    local obstacleClasses = { "seats", "tables", "beds", "shelves", "counters", "containers", "bars" }
    for c = 1, #obstacleClasses do
        local list = rows(obstacleClasses[c])
        for i = 1, #list do
            local row = list[i]
            if row and row.position then
                obstacles[#obstacles + 1] = { x = row.position.x, y = row.position.y, z = row.position.z }
            end
        end
    end
    return {
        seats = seats,
        tables = tables,
        diningTables = diningTables,
        obstacles = obstacles,
        seatClearance = seatClearance,
        seatClearanceSq = seatClearance * seatClearance,
        diningClearance = diningClearance,
        diningClearanceSq = diningClearance * diningClearance,
    }
end





function IdleSampler.pickEligibleFocals(snapshot, avoid)
    snapshot = snapshot or {}
    local focals = snapshot.focals or {}
    avoid = snapshot.avoidZones or avoid or IdleSampler.buildAvoidZones(snapshot)
    local eligible = {}
    for i = 1, #focals do
        local focal = focals[i]
        local keep = true
        if focal.class == "tables" then
            for t = 1, #avoid.diningTables do
                local dining = avoid.diningTables[t]
                if math.abs(dining.z - focal.position.z) <= IdleSampler.DEFAULT_FLOOR_HALF_HEIGHT then
                    local dx, dy = dining.x - focal.position.x, dining.y - focal.position.y
                    if dx * dx + dy * dy <= 64 * 64 then
                        keep = false
                        break
                    end
                end
            end
        end
        if keep then
            eligible[#eligible + 1] = {
                focalIndex = focal.focalIndex or i,
                position = focal.position,
                class = focal.class,
                provenance = focal.class == "shelves" and "shelf_side" or
                    (focal.class == "tables" and "table_cluster" or "focal_ring"),
                facingMode = focal.class == "shelves" and "tangent" or "focal",
            }
        end
    end
    return eligible
end










function IdleSampler.buildLaneSegments(doors, focals, maxPairs, bands)
    local segments = {}
    maxPairs = tonumber(maxPairs) or 64
    local useBands = type(bands) == "table" and #bands > 0
    local focalBands = {}
    for i = 1, #(doors or {}) do
        local door = doors[i]
        if door.position then
            local doorBand
            if useBands then
                local _, index = IdleSampler.nearestFloorBand(door.position.z, bands)
                doorBand = index
            end
            for j = 1, #(focals or {}) do
                local focal = focals[j]
                if focal.position then
                    if useBands and focalBands[j] == nil then
                        local _, focalBand = IdleSampler.nearestFloorBand(focal.position.z, bands)
                        focalBands[j] = focalBand or false
                    end
                    if not useBands or doorBand == focalBands[j] then


                        segments[#segments + 1] = {
                            a = door.position,
                            b = focal.position,
                            bandIndex = doorBand,
                        }
                        if #segments >= maxPairs then return segments end
                    end
                end
            end
        end
    end
    return segments
end

return IdleSampler
