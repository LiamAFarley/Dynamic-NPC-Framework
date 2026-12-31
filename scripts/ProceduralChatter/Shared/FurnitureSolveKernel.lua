





























local util        = require('openmw.util')
local nearby      = require('openmw.nearby')

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local Utils       = require("scripts.ProceduralChatter.Shared.Utils")
local PCLog       = require("scripts.ProceduralChatter.Shared.PCLog")
local BakeAgentBounds = require("scripts.ProceduralChatter.Spatial.BakeAgentBounds")

local FurnitureSolveKernel = {}







FurnitureSolveKernel.SOLVER_VERSION = 3


local GROUND = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap

FurnitureSolveKernel.RING_EXPECTED = 8



FurnitureSolveKernel.BED_RING_OFFSETS = {
    { x = 0,   y = -120, label = "foot" },
    { x = 0,   y = 120,  label = "head" },
    { x = -100, y = 0,   label = "left" },
    { x = 100,  y = 0,   label = "right" },
    { x = -80,  y = -100, label = "foot_left" },
    { x = 80,   y = -100, label = "foot_right" },
    { x = -80,  y = 100,  label = "head_left" },
    { x = 80,   y = 100,  label = "head_right" },
}

local function isFiniteNumber(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end


function FurnitureSolveKernel.plainVector(value)
    if value == nil then return nil end
    local valueType = type(value)
    if valueType ~= "table" and valueType ~= "userdata" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if not (isFiniteNumber(x) and isFiniteNumber(y) and isFiniteNumber(z)) then return nil end
    return { x = x, y = y, z = z }
end

local function toVector3(value)
    if value == nil then return nil end
    if type(value) == "userdata" then return value end
    if type(value) == "table" then
        local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
        if isFiniteNumber(x) and isFiniteNumber(y) and isFiniteNumber(z) then
            return util.vector3(x, y, z)
        end
    end
    return nil
end
FurnitureSolveKernel.toVector3 = toVector3











local BED_EXIT_NAV_HALF_EXTENT_HORIZONTAL = 32
local BED_EXIT_NAV_HALF_EXTENT_VERTICAL = 24
local BED_EXIT_NAV_MAX_HORIZONTAL = 32
local BED_EXIT_NAV_MAX_VERTICAL = 12
local BED_EXIT_NAV_FALLBACK_CAP = 3


FurnitureSolveKernel.BED_EXIT_NAV_HALF_EXTENTS = {
    x = BED_EXIT_NAV_HALF_EXTENT_HORIZONTAL,
    y = BED_EXIT_NAV_HALF_EXTENT_HORIZONTAL,
    z = BED_EXIT_NAV_HALF_EXTENT_VERTICAL,
}
FurnitureSolveKernel.BED_EXIT_NAV_MAX_HORIZONTAL = BED_EXIT_NAV_MAX_HORIZONTAL
FurnitureSolveKernel.BED_EXIT_NAV_MAX_VERTICAL = BED_EXIT_NAV_MAX_VERTICAL
FurnitureSolveKernel.BED_EXIT_NAV_FALLBACK_CAP = BED_EXIT_NAV_FALLBACK_CAP

local BED_EXIT_HEADROOM_START_ABOVE = 1
local BED_EXIT_HEADROOM_HEIGHT = 72
local BED_EXIT_HEADROOM_RADIUS = 16


FurnitureSolveKernel.BED_EXIT_HEADROOM_START_ABOVE = BED_EXIT_HEADROOM_START_ABOVE
FurnitureSolveKernel.BED_EXIT_HEADROOM_HEIGHT = BED_EXIT_HEADROOM_HEIGHT
FurnitureSolveKernel.BED_EXIT_HEADROOM_RADIUS = BED_EXIT_HEADROOM_RADIUS


local bedSolver
local function beds()
    if not bedSolver then
        bedSolver = require("scripts.ProceduralChatter.Shared.BedSolveKernel")(FurnitureSolveKernel, isFiniteNumber)
    end
    return bedSolver
end

function FurnitureSolveKernel.solveBedSurface(bed, profile)
    return beds().solveBedSurface(bed, profile)
end

function FurnitureSolveKernel.solveBedPose(bed, opts)
    return beds().solveBedPose(bed, opts)
end

function FurnitureSolveKernel.solveBedStatic(bed, profile, opts)
    return beds().solveBedStatic(bed, profile, opts)
end

function FurnitureSolveKernel.rankBedExits(exits, originPos, loggerTag)
    return beds().rankBedExits(exits, originPos, loggerTag)
end

function FurnitureSolveKernel.validateBedWinner(bedPosition, floorKeyZ, ranked, agentBounds, opts)
    return beds().validateBedWinner(bedPosition, floorKeyZ, ranked, agentBounds, opts)
end

function FurnitureSolveKernel.validateBedWinnerHeadroom(bedPosition, ranked, opts)
    return beds().validateBedWinnerHeadroom(bedPosition, ranked, opts)
end

function FurnitureSolveKernel.applyBedWinnerValidation(geometry, validation)
    return beds().applyBedWinnerValidation(geometry, validation)
end


























FurnitureSolveKernel.SEAT_SOLVER_VERSION = 1




FurnitureSolveKernel.CANONICAL_REFERENCE_ACTOR_SCALE = 1.0

local SEAT_EXIT_OFFSET = 60


local STANDING_MAX_OFF = 60
local CHAIR_BACK_BLOCKED_DISTANCE = 55
local CHAIR_APPROACH_CLEARANCE = 35
local CHAIR_GROUND_Z_TOLERANCE = 35
local DEFAULT_APPROACH_DISTANCE = 60
local SEAT_SANITY_Z_DELTA = 120
local DEFAULT_SEAT_FORWARD_OFFSET = -7
local DEFAULT_SEAT_Z_OFFSET = -36

local SURFACE_RAY_TOP_OFFSET = 160
local SURFACE_RAY_BOTTOM_OFFSET = 80
local SURFACE_SAMPLE_OFFSETS = {
    { x = 0,  y = 0 },
    { x = 20, y = 0 }, { x = -20, y = 0 },
    { x = 0, y = 20 }, { x = 0, y = -20 },
}
local SURFACE_RAY_RETRY_STARTS = { 120, 80, 60, 40 }

local BODY_ENVELOPE_RADIUS = 20
local KNEE_ENVELOPE_RADIUS = 24
local MIN_BENCH_SLOT_SEPARATION = 62

FurnitureSolveKernel.SEAT_SANITY_Z_DELTA = SEAT_SANITY_Z_DELTA





local function hitIsFurnitureSurface(hitObject, obj)
    if not (hitObject and obj) then return false end
    if hitObject == obj then return true end
    local hitId, objId = hitObject.id, obj.id
    if hitId ~= nil and objId ~= nil and hitId == objId then return true end
    local hitRecord = string.lower(tostring(hitObject.recordId or ""))
    return hitRecord ~= "" and hitRecord == string.lower(tostring(obj.recordId or ""))
end







local function sampleSittingSurface(obj, seatType)
    local firstForeignRecord = nil
    local function collectHits(startOffset)
        local hits = {}
        for _, off in ipairs(SURFACE_SAMPLE_OFFSETS) do
            local base = util.vector3(obj.position.x + off.x, obj.position.y + off.y, obj.position.z)
            local from = base + util.vector3(0, 0, startOffset)
            local to   = base - util.vector3(0, 0, SURFACE_RAY_BOTTOM_OFFSET)
            local res  = nearby.castRay(from, to, { collisionType = nearby.COLLISION_TYPE.World })
            if res.hit and res.hitPos then
                if hitIsFurnitureSurface(res.hitObject, obj) then
                    hits[#hits + 1] = res.hitPos
                elseif not firstForeignRecord then
                    firstForeignRecord = tostring(res.hitObject and res.hitObject.recordId or "(nil)")
                end
            end
        end
        return hits
    end

    local hits = collectHits(SURFACE_RAY_TOP_OFFSET)
    if #hits == 0 then
        for _, startOffset in ipairs(SURFACE_RAY_RETRY_STARTS) do
            hits = collectHits(startOffset)
            if #hits > 0 then break end
        end
    end

    local bestZ = nil
    for _, h in ipairs(hits) do
        if not bestZ or h.z > bestZ then bestZ = h.z end
    end
    if not bestZ then return obj.position, false, firstForeignRecord end




    if seatType == "backed_chair" or seatType == "single_seat_bench" then
        local minZ = nil
        local maxZ = bestZ
        for _, h in ipairs(hits) do
            if not minZ or h.z < minZ then minZ = h.z end
        end
        local span = maxZ - (minZ or maxZ)
        if span >= 28 then
            local lowerMaxZ = nil
            for _, h in ipairs(hits) do
                if h.z < maxZ - 18 then
                    if not lowerMaxZ or h.z > lowerMaxZ then lowerMaxZ = h.z end
                end
            end
            if lowerMaxZ then
                local sumX, sumY, sumZ, count = 0, 0, 0, 0
                for _, h in ipairs(hits) do
                    if h.z >= lowerMaxZ - 18 and h.z <= lowerMaxZ + 1 then
                        sumX = sumX + h.x
                        sumY = sumY + h.y
                        sumZ = sumZ + h.z
                        count = count + 1
                    end
                end
                if count > 0 then
                    return util.vector3(sumX / count, sumY / count, sumZ / count), true
                end
            end
        end
    end


    local sumX, sumY, sumZ, count = 0, 0, 0, 0
    for _, h in ipairs(hits) do
        if h.z >= bestZ - 18 then
            sumX = sumX + h.x
            sumY = sumY + h.y
            sumZ = sumZ + h.z
            count = count + 1
        end
    end
    return util.vector3(sumX / count, sumY / count, sumZ / count), true
end
FurnitureSolveKernel.sampleSittingSurface = sampleSittingSurface





local function hitBelongsToObject(hitObject, obj)
    if hitObject == obj then return true end
    if not (hitObject and obj) then return false end
    local hitId = hitObject.id
    local objId = obj.id
    return hitId ~= nil and objId ~= nil and hitId == objId
end

local function benchAxisExtents(obj, axis)
    local center = obj and obj.position
    if not (center and axis) then
        return { length = 0, hits = 0, min = 0, max = 0, zLevel = center and center.z or 0 }
    end

    local minT, maxT, hits = nil, nil, 0
    local zLevel = center.z
    local STEPS = ScheduleConfig.DEBUG_MODE and 16 or 4
    for i = -STEPS, STEPS do
        local t = i * (640 / STEPS)
        local p = center + axis * t
        local result = nearby.castRay(p + util.vector3(0, 0, 140), p - util.vector3(0, 0, 80), {
            collisionType = nearby.COLLISION_TYPE.World,
            radius = 0,
        })
        if result.hit and result.hitPos and hitBelongsToObject(result.hitObject, obj) then
            hits = hits + 1
            minT = minT and math.min(minT, t) or t
            maxT = maxT and math.max(maxT, t) or t
            zLevel = result.hitPos.z
        end
    end

    local length = (minT ~= nil and maxT ~= nil) and math.max(20, maxT - minT + 20) or 0
    return { length = length, hits = hits, min = minT or 0, max = maxT or 0, zLevel = zLevel }
end

local function buildBenchSlotPosition(center, axis, t, zLevel)
    local pos = center + axis * t
    return util.vector3(pos.x, pos.y, zLevel)
end

local function buildBenchSlotPositions(center, axis, minT, maxT, zLevel, slotCount)
    local positions = {}
    local usableLength = math.max(20, maxT - minT)
    if slotCount <= 1 then
        positions[1] = buildBenchSlotPosition(center, axis, (minT + maxT) / 2, zLevel)
    elseif slotCount == 2 then
        positions[1] = buildBenchSlotPosition(center, axis, minT + usableLength / 4, zLevel)
        positions[2] = buildBenchSlotPosition(center, axis, minT + usableLength * 3 / 4, zLevel)
    else
        local step = usableLength / 3
        positions[1] = buildBenchSlotPosition(center, axis, minT + step / 2, zLevel)
        positions[2] = buildBenchSlotPosition(center, axis, minT + step * 1.5, zLevel)
        positions[3] = buildBenchSlotPosition(center, axis, minT + step * 2.5, zLevel)
    end
    return positions
end

local function closestBenchSlotDistance(positions)
    local closest = nil
    for i = 1, #positions - 1 do
        for j = i + 1, #positions do
            local dist = (positions[i] - positions[j]):length()
            closest = closest and math.min(closest, dist) or dist
        end
    end
    return closest
end

function FurnitureSolveKernel.resolveBenchSlots(obj, profile)
    local function objectForwardDirection(o)
        local yaw = o.rotation:getYaw()
        return util.vector3(math.sin(yaw), math.cos(yaw), 0)
    end
    local function objectRightDirection(o)
        local f = objectForwardDirection(o)
        return util.vector3(f.y, -f.x, 0)
    end

    local forward = objectForwardDirection(obj)
    local right = objectRightDirection(obj)
    local fExt = benchAxisExtents(obj, forward)
    local rExt = benchAxisExtents(obj, right)
    local selected = (fExt.length >= rExt.length) and fExt or rExt
    local longAxis = (selected == fExt) and forward or right
    local crossAxis = (selected == fExt) and right or forward

    local desiredSlots = math.max(1, #(profile.slots or {}))
    local slotCount = math.min(math.max(1, desiredSlots), 3)
    local measuredLength = selected.length or 0
    local hasMeasuredSpan = selected.hits and selected.hits > 0 and selected.max > selected.min

    if hasMeasuredSpan then
        if measuredLength < 128 and desiredSlots >= 2 then
            hasMeasuredSpan = false
            measuredLength = 160
            slotCount = math.min(slotCount, 2)
        elseif measuredLength < 128 then
            slotCount = 1
        elseif measuredLength < 176 then
            slotCount = math.min(slotCount, 2)
        end
    else
        measuredLength = math.max(measuredLength, slotCount >= 2 and 160 or 80)
    end

    local usableLength = math.max(measuredLength, slotCount >= 2 and 160 or 80)
    local minT = hasMeasuredSpan and selected.min or -usableLength / 2
    local maxT = hasMeasuredSpan and selected.max or usableLength / 2
    local zLevel = selected.zLevel or obj.position.z
    local positions = buildBenchSlotPositions(obj.position, longAxis, minT, maxT, zLevel, slotCount)

    local closest = closestBenchSlotDistance(positions)
    if closest and closest < MIN_BENCH_SLOT_SEPARATION and desiredSlots >= 2 then
        local safeSpan = math.max(slotCount == 2 and 160 or 240, MIN_BENCH_SLOT_SEPARATION * slotCount)
        minT = -safeSpan / 2
        maxT = safeSpan / 2
        positions = buildBenchSlotPositions(obj.position, longAxis, minT, maxT, zLevel, slotCount)
    end

    return {
        longAxis = longAxis,
        crossAxis = crossAxis,
        perpA = crossAxis,
        perpB = util.vector3(-crossAxis.x, -crossAxis.y, 0),
        positions = positions,
        zLevel = zLevel,
        slotCount = #positions,
    }
end





function FurnitureSolveKernel.normalize2D(vec)
    if not vec then return nil end
    local out = util.vector3(vec.x, vec.y, 0)
    local len = math.sqrt(out.x * out.x + out.y * out.y)
    if len <= 0.001 then return nil end
    return util.vector3(out.x / len, out.y / len, 0)
end

local function yawFromVec(v)
    if not v then return 0 end
    local len = math.sqrt(v.x * v.x + v.y * v.y)
    if len < 0.001 then return 0 end
    return math.atan2(v.x / len, v.y / len)
end

local function yawToVec(yaw)
    return util.vector3(math.sin(yaw), math.cos(yaw), 0)
end

function FurnitureSolveKernel.floorPosNear(pos)
    local navPos = nearby.findNearestNavMeshPosition(pos, { agentBounds = BakeAgentBounds.get() })
    if navPos then return navPos end

    local top = util.vector3(pos.x, pos.y, pos.z + 100)
    local bot = util.vector3(pos.x, pos.y, pos.z - 200)
    local res = nearby.castRay(top, bot, { collisionType = GROUND })
    return res.hit and res.hitPos or pos
end

function FurnitureSolveKernel.groundPosBelow(pos, ignoredObj, lift)
    if not pos then return nil end
    local top = util.vector3(pos.x, pos.y, pos.z + (lift or 120))
    local bot = util.vector3(pos.x, pos.y, pos.z - 220)
    local res = nearby.castRay(top, bot, { collisionType = GROUND, ignore = ignoredObj })
    if res and res.hit then return res.hitPos end
    return nil
end


local function seatGround(seatPos, seat)
    local ground = FurnitureSolveKernel.groundPosBelow(seatPos, seat)
    if ground and ground.z > seatPos.z then return FurnitureSolveKernel.groundPosBelow(seatPos, seat, 0) end
    return ground
end



local function onSeatFloor(spot, ground)
    return ground and util.vector3(spot.x, spot.y, ground.z) or spot
end

function FurnitureSolveKernel.floorPosInDirection(targetPos, anchorPos, direction, minProgress)
    local pos = FurnitureSolveKernel.floorPosNear(targetPos)
    local delta = pos - anchorPos
    local progress = delta.x * direction.x + delta.y * direction.y
    if progress >= (minProgress or 0) then
        return pos
    end
    return nil
end

function FurnitureSolveKernel.horizontalClearance(fromPos, direction, distance, ignoredObj)
    local from = fromPos + util.vector3(0, 0, 80)
    local to = from + direction * distance
    local res = nearby.castRay(from, to, { collisionType = nearby.COLLISION_TYPE.World, ignore = ignoredObj })
    return res.hit and (res.hitPos - from):length() or distance
end

function FurnitureSolveKernel.determineFacingDirection(sitPosition, orientation, obj)
    local directions = {}
    if orientation then
        if orientation == "x" then
            table.insert(directions, util.vector3(0, -1, 0))
            table.insert(directions, util.vector3(0, 1, 0))
        else
            table.insert(directions, util.vector3(-1, 0, 0))
            table.insert(directions, util.vector3(1, 0, 0))
        end
    else
        local angleStep = math.pi / 6
        for i = 0, 11 do
            local angle = i * angleStep
            table.insert(directions, util.vector3(math.cos(angle), math.sin(angle), 0))
        end
    end



    local scanRange = 400
    local bestDirection = nil
    local bestClearance = -1

    for _, direction in ipairs(directions) do
        local from = sitPosition + util.vector3(0, 0, 70)
        local to = from + direction * scanRange
        local result = nearby.castRay(from, to, { collisionType = nearby.COLLISION_TYPE.World, ignore = obj })
        local clearance = result.hit and (result.hitPos - from):length() or scanRange
        if clearance > bestClearance then
            bestClearance = clearance
            bestDirection = direction
        end
    end

    return bestDirection or util.vector3(1, 0, 0)
end

function FurnitureSolveKernel.applyActorSpaceOffset(sitPosition, facingDirection, actorOffset)
    if not actorOffset then return sitPosition end
    local fwd = FurnitureSolveKernel.normalize2D(facingDirection)
    if not fwd then return sitPosition end
    local right = util.vector3(fwd.y, -fwd.x, 0)
    return util.vector3(
        sitPosition.x + right.x * (actorOffset.x or 0) + fwd.x * (actorOffset.y or 0),
        sitPosition.y + right.y * (actorOffset.x or 0) + fwd.y * (actorOffset.y or 0),
        sitPosition.z
    )
end


function FurnitureSolveKernel.scaleAnimationOffset(value, scale)
    if not value or not scale or scale == 1.0 then return value end
    if type(value) == "number" then return value * scale end
    if type(value) ~= "table" then return value end
    return {
        x = (value.x or 0) * scale,
        y = (value.y or 0) * scale,
        z = (value.z or 0) * scale,
        rightOffset = (value.rightOffset or 0) * scale,
        forwardOffset = (value.forwardOffset or 0) * scale,
        zOffset = (value.zOffset or 0) * scale,
        yawOffset = value.yawOffset,
        finalRightOffset = (value.finalRightOffset or value.rightOffset or 0) * scale,
        finalForwardOffset = (value.finalForwardOffset or value.forwardOffset or 0) * scale,
        finalZOffset = (value.finalZOffset or value.zOffset or 0) * scale,
    }
end

local function plainAnimationOffset(value)
    if type(value) ~= "table" then return nil end
    local out = nil
    for _, key in ipairs({ "finalRightOffset", "finalForwardOffset", "finalZOffset", "yawOffset" }) do
        local number = tonumber(value[key])
        if isFiniteNumber(number) then
            out = out or {}
            out[key] = number
        end
    end
    return out
end

local function slotYawNormalization(seatType, baseYaw, targetYaw)
    if not targetYaw then return baseYaw end
    if seatType ~= "bench" and seatType ~= "stool" and seatType ~= "barstool" then
        return targetYaw
    end
    local delta = targetYaw - baseYaw
    while delta > math.pi do delta = delta - 2 * math.pi end
    while delta < -math.pi do delta = delta + 2 * math.pi end
    local maxDelta = math.rad(120)
    if delta > maxDelta then delta = maxDelta end
    if delta < -maxDelta then delta = -maxDelta end
    return baseYaw + delta
end








function FurnitureSolveKernel.solveSeatPose(hitPos, facingDir, seatType, profile, opts)
    opts = opts or {}
    local scale = tonumber(opts.scale) or 1.0
    local fwdOffset = (profile and (profile.finalForwardOffset or DEFAULT_SEAT_FORWARD_OFFSET)
        or DEFAULT_SEAT_FORWARD_OFFSET) * scale
    local zOffset = (profile and (profile.finalZOffset or DEFAULT_SEAT_Z_OFFSET)
        or DEFAULT_SEAT_Z_OFFSET) * scale
    local fwd = FurnitureSolveKernel.normalize2D(facingDir) or util.vector3(0, 1, 0)
    local basePos = util.vector3(
        hitPos.x + fwd.x * fwdOffset,
        hitPos.y + fwd.y * fwdOffset,
        hitPos.z + zOffset
    )
    local baseYaw = yawFromVec(facingDir)
    local finalPos, finalYaw = basePos, baseYaw

    local offset = opts.animationOffset
    if offset then
        local scaledOffset = FurnitureSolveKernel.scaleAnimationOffset(offset, scale) or offset
        local f = yawToVec(baseYaw)
        local right = util.vector3(f.y, -f.x, 0)
        local pos = util.vector3(basePos.x, basePos.y, basePos.z)
        pos = pos + right * (scaledOffset.finalRightOffset or 0)
        pos = pos + f * (scaledOffset.finalForwardOffset or 0)
        pos = util.vector3(pos.x, pos.y, pos.z + (scaledOffset.finalZOffset or 0))
        finalPos = pos
        finalYaw = baseYaw + ((scaledOffset.yawOffset or 0) * math.pi / 180)
    end
    finalYaw = slotYawNormalization(opts.seatType or seatType, baseYaw, finalYaw)

    return {
        position = FurnitureSolveKernel.plainVector(finalPos),
        yaw = finalYaw,
        baseYaw = baseYaw,
        animationId = opts.animationId,
        animationOffset = plainAnimationOffset(offset),
        zOffset = profile and profile.finalZOffset or nil,
        fwdOffset = profile and profile.finalForwardOffset or nil,
    }
end





local function envelopeBlocked(seatPos, facingDir, stool, scale)
    local bodyRadius = BODY_ENVELOPE_RADIUS * scale
    local kneeRadius = KNEE_ENVELOPE_RADIUS * scale
    local right = util.vector3(facingDir.y, -facingDir.x, 0)
    local checks = {
        { dir = facingDir,                                   dist = bodyRadius, label = "fwd" },
        { dir = util.vector3(-facingDir.x, -facingDir.y, 0), dist = bodyRadius, label = "back" },
        { dir = right,                                       dist = bodyRadius, label = "right" },
        { dir = util.vector3(-right.x, -right.y, 0),         dist = bodyRadius, label = "left" },
        { dir = util.vector3(0, 0, -1),                      dist = kneeRadius, label = "down" },
    }
    for _, c in ipairs(checks) do
        local from = seatPos + util.vector3(0, 0, 40)
        local to = from + c.dir * c.dist
        local result = nearby.castRay(from, to, { collisionType = nearby.COLLISION_TYPE.World, ignore = stool })
        if result.hit and result.hitObject ~= stool then
            local hitDist = (result.hitPos - from):length()
            if hitDist < c.dist * 0.6 then
                return true, c.label .. "_blocked"
            end
        end
    end
    return false, nil
end




function FurnitureSolveKernel.staticClearanceBlocked(seatPos, facingDir, stool, objectScale)
    local scale = (objectScale or 1.0) * FurnitureSolveKernel.CANONICAL_REFERENCE_ACTOR_SCALE
    local blocked, reason = envelopeBlocked(seatPos, facingDir, stool, scale)
    if blocked then return true, "static_" .. tostring(reason) end
    return false, nil
end





local function isBarCounter(obj)
    if not obj then return false end
    local rid = string.lower(tostring(obj.recordId or ""))
    return rid:find("bar", 1, true) ~= nil and rid:find("barstool", 1, true) == nil
end



local TABLE_SEAT_BACK = 3

local function nearestLocalFaceTarget(obj)
    if not (obj and obj.position) then return nil end

    local best, bestScore = nil, math.huge
    local function consider(candidate)
        if not (candidate and candidate.position and candidate ~= obj) then return end
        local isTable = FurnitureProfiles.isTableObject(candidate)
        local isBar = isBarCounter(candidate)
        if not (isTable or isBar) then return end

        local delta = candidate.position - obj.position
        local horiz = math.sqrt(delta.x * delta.x + delta.y * delta.y)
        local vertical = math.abs(delta.z)
        if horiz > 550 or vertical > 160 then return end

        local score = horiz + vertical * 0.35
        if score < bestScore then
            best = candidate
            bestScore = score
        end
    end

    for _, candidate in ipairs(nearby.statics or {}) do consider(candidate) end
    for _, candidate in ipairs(nearby.activators or {}) do consider(candidate) end
    return best
end

local function canFaceTarget(profile)
    if not profile then return true end
    return profile.rotationMode == "faceNearestTableOrCounter"
        and (profile.seatType == "stool" or profile.seatType == "barstool" or profile.seatType == "bench")
end

local function getFaceTarget(data, profile)
    if type(data) ~= "table" then return nil end
    if not canFaceTarget(profile) then return nil end
    if data.barTarget and Utils.isObjValid(data.barTarget) then return data.barTarget end
    if data.tableTarget and Utils.isObjValid(data.tableTarget) then return data.tableTarget end
    return nil
end



local function facePointOf(data)
    local fp = type(data) == "table" and data.facePoint or nil
    if type(fp) == "table" and fp.x and fp.y then
        return util.vector3(fp.x, fp.y, fp.z or 0)
    end
    return nil
end



local BENCH_FACE_POINT_MAX_RAD = math.rad(20)
local function clampedTurn(dir, toward, maxRad)
    local a = math.atan2(dir.x, dir.y)
    local b = math.atan2(toward.x, toward.y)
    local d = (b - a + math.pi) % (2 * math.pi) - math.pi
    d = math.max(-maxRad, math.min(maxRad, d))
    return util.vector3(math.sin(a + d), math.cos(a + d), 0)
end




local FACE_TARGET_REACH = 80
local FACE_TARGET_HEIGHTS = { 14, 18, 22, 26, 30, 34, 38, 42 }
local function topWithinReach(seatPos, target)
    local dir = FurnitureSolveKernel.normalize2D(target.position - seatPos)
    if not dir then return true end
    for _, height in ipairs(FACE_TARGET_HEIGHTS) do
        local from = util.vector3(seatPos.x, seatPos.y, seatPos.z + height)
        local hit = nearby.castRay(from, from + dir * FACE_TARGET_REACH, { collisionType = nearby.COLLISION_TYPE.World })
        if hit.hit and hit.hitObject and hit.hitObject.id == target.id then return true end
    end
    return false
end

local function reachableTarget(target, seatPos)
    if target and topWithinReach(seatPos, target) then return target end
    return nil
end

local function getFaceTargetPosition(data, profile, obj, seatPos)
    local fp = facePointOf(data)
    if fp then return fp end
    local target = reachableTarget(getFaceTarget(data, profile), seatPos)
        or reachableTarget(nearestLocalFaceTarget(obj), seatPos)
    return target and target.position or nil
end

local function getSurfaceTargetPosition(data, obj, seatPos)
    local fp = facePointOf(data)
    if fp then return fp end
    if type(data) ~= "table" then return nil end
    local target = (Utils.isObjValid(data.barTarget) and reachableTarget(data.barTarget, seatPos))
        or (Utils.isObjValid(data.tableTarget) and reachableTarget(data.tableTarget, seatPos))
        or reachableTarget(nearestLocalFaceTarget(obj), seatPos)
    return target and target.position or nil
end


local ENTRY_RAY_HEIGHTS = { 20, 45, 75 }
local function reachableFromSeat(seatPos, point, stool)
    for _, height in ipairs(ENTRY_RAY_HEIGHTS) do
        local from = util.vector3(seatPos.x, seatPos.y, point.z + height)
        local to = util.vector3(point.x, point.y, point.z + height)
        if nearby.castRay(from, to, { collisionType = nearby.COLLISION_TYPE.World, ignore = stool }).hit then
            return false
        end
    end
    return true
end



local function namedApproach(seatPos, facing, hasTable, stool)
    local spot = seatPos + facing * (hasTable and -SEAT_EXIT_OFFSET or SEAT_EXIT_OFFSET)
    return nearby.findNearestNavMeshPosition(onSeatFloor(spot, seatGround(seatPos, stool)),
        { agentBounds = BakeAgentBounds.get() }) or FurnitureSolveKernel.groundPosBelow(spot, stool) or seatPos
end

local function namedFan(...)
    return { { id = "named", group = "sameGround", groundDelta = 0, navGroundDelta = 0,
        approachPos = FurnitureSolveKernel.plainVector(namedApproach(...)) } }
end





local function buildApproachPos(seatPos, facingDir, stool)
    local back = util.vector3(-facingDir.x, -facingDir.y, 0)
    local ground = seatGround(seatPos, stool)
    for _, dir in ipairs({ back, -back }) do
        local point = FurnitureSolveKernel.floorPosInDirection(
            onSeatFloor(seatPos + dir * DEFAULT_APPROACH_DISTANCE, ground), seatPos, dir, CHAIR_APPROACH_CLEARANCE)
        if point and not (ground and point.z - ground.z > CHAIR_GROUND_Z_TOLERANCE)
            and reachableFromSeat(seatPos, point, stool) then
            return point
        end
    end
    return nil
end












function FurnitureSolveKernel.solveChairApproachFan(stoolObj, sitPosition, front, hasTable, loggerTag, sides)
    loggerTag = loggerTag or "FurnitureSolveKernel"
    local right = FurnitureSolveKernel.normalize2D(util.vector3(front.y, -front.x, 0)) or util.vector3(0, -1, 0)
    local left = util.vector3(-right.x, -right.y, 0)
    local back = util.vector3(-front.x, -front.y, 0)
    local chairGround = seatGround(sitPosition, stoolObj)
    local specs = {}

    if hasTable then
        table.insert(specs, { label = "back", dir = back, requiredClearance = CHAIR_BACK_BLOCKED_DISTANCE })
        table.insert(specs, { label = "left", dir = left, requiredClearance = CHAIR_APPROACH_CLEARANCE })
        table.insert(specs, { label = "right", dir = right, requiredClearance = CHAIR_APPROACH_CLEARANCE })
    else
        table.insert(specs, { label = "front", dir = front, requiredClearance = CHAIR_APPROACH_CLEARANCE })
        table.insert(specs, { label = "left", dir = left, requiredClearance = CHAIR_APPROACH_CLEARANCE })
        table.insert(specs, { label = "right", dir = right, requiredClearance = CHAIR_APPROACH_CLEARANCE })
        table.insert(specs, { label = "back", dir = back, requiredClearance = CHAIR_APPROACH_CLEARANCE })
    end

    if sides then
        local kept = {}
        for _, spec in ipairs(specs) do
            for _, side in ipairs(sides) do
                if spec.label == side then kept[#kept + 1] = spec end
            end
        end
        specs = kept
    end

    local members = {}
    local rejected = {}
    local bestClearance = -1

    for _, spec in ipairs(specs) do
        local requiredClearance = spec.requiredClearance or CHAIR_APPROACH_CLEARANCE
        local clearance = FurnitureSolveKernel.horizontalClearance(sitPosition, spec.dir, SEAT_EXIT_OFFSET, stoolObj)
        if clearance > bestClearance then bestClearance = clearance end
        if clearance >= requiredClearance then
            local targetPos = sitPosition + spec.dir * SEAT_EXIT_OFFSET
            local groundPos = FurnitureSolveKernel.groundPosBelow(targetPos, stoolObj)
            if not groundPos then
                rejected[#rejected + 1] = { id = spec.label, reason = "ground_missing", rayClearance = clearance }
            else
                local delta = groundPos - sitPosition
                local progress = delta.x * spec.dir.x + delta.y * spec.dir.y
                if progress < CHAIR_APPROACH_CLEARANCE then
                    rejected[#rejected + 1] = {
                        id = spec.label, reason = "ground_progress",
                        progress = progress, rayClearance = clearance,
                    }
                else
                    local navPos = FurnitureSolveKernel.floorPosInDirection(onSeatFloor(targetPos, chairGround),
                        sitPosition, spec.dir, CHAIR_APPROACH_CLEARANCE)
                    local off = navPos and util.vector3(navPos.x - targetPos.x, navPos.y - targetPos.y, 0):length()
                    if not navPos then
                        rejected[#rejected + 1] = { id = spec.label, reason = "navmesh_progress", rayClearance = clearance }
                    elseif off > STANDING_MAX_OFF
                        or navPos.z - (chairGround or groundPos).z > CHAIR_GROUND_Z_TOLERANCE then
                        rejected[#rejected + 1] = { id = spec.label, reason = "navmesh_far", rayClearance = clearance }
                    else
                        local groundDelta = chairGround and math.abs(groundPos.z - chairGround.z) or 0
                        local navGroundDelta = math.abs(navPos.z - groundPos.z)
                        local group = (groundDelta <= CHAIR_GROUND_Z_TOLERANCE
                            and navGroundDelta <= CHAIR_GROUND_Z_TOLERANCE) and "sameGround" or "fallback"
                        members[#members + 1] = {
                            id = spec.label,
                            group = group,
                            approachPos = FurnitureSolveKernel.plainVector(navPos),
                            groundDelta = groundDelta,
                            navGroundDelta = navGroundDelta,
                            rayClearance = clearance,
                        }
                    end
                end
            end
        else
            rejected[#rejected + 1] = {
                id = spec.label, reason = "ray_clearance",
                clearance = clearance, required = requiredClearance,
            }
        end
    end

    PCLog.debug("[%s] chair=%s fan=%d rejected=%d bestClearance=%.1f",
        loggerTag, tostring(stoolObj and stoolObj.recordId or "unknown"),
        #members, #rejected, bestClearance)
    return { members = members, rejected = rejected, bestClearance = bestClearance }
end










local TABLE_SCAN, TABLE_STEP, TABLE_TOP_MIN, TABLE_TOP_MAX = 40, 2, 15, 45
local NOT_A_TABLE = { "chair", "stool", "bench" }

local function isSeat(obj)
    local id = string.lower(tostring(obj.recordId or ""))
    for _, word in ipairs(NOT_A_TABLE) do
        if id:find(word, 1, true) then return true end
    end
    return false
end




local REACH_SIDES = { 3, 18, -18 }


local REACH_SCAN, REACH_STEP, REACH_Z = 100, 2, 4

local function topRunAlong(seatPos, facing, side, top, limit, options)
    local rx, ry = facing.y * side, -facing.x * side
    local near, far, previous, previousIsTop
    for d = 0, limit, REACH_STEP do
        local x, y = seatPos.x + rx + facing.x * d, seatPos.y + ry + facing.y * d
        local hit = nearby.castRay(util.vector3(x, y, top + REACH_Z), util.vector3(x, y, top - REACH_Z), options)
        local obj = hit.hit and hit.hitObject
        if obj and obj ~= previous then
            previous, previousIsTop = obj, not isSeat(obj)
        end
        if obj and previousIsTop then
            near = near or d
            far = d
        elseif near then
            break
        end
    end
    return near, far
end

function FurnitureSolveKernel.tableReachAhead(seatPos, facing, top)
    if not (seatPos and facing and top) then return nil end
    local near, far = 0, REACH_SCAN
    local options = { collisionType = nearby.COLLISION_TYPE.World }
    for _, side in ipairs(REACH_SIDES) do

        local n, f = topRunAlong(seatPos, facing, side, top, far, options)
        if not n then return nil end
        near, far = math.max(near, n), f
        if far < near then return nil end
    end
    return near, far
end

function FurnitureSolveKernel.tableTopAhead(seatPos, facing)
    if not (seatPos and facing) then return nil end
    for d = 0, TABLE_SCAN, TABLE_STEP do
        local x, y = seatPos.x + facing.x * d, seatPos.y + facing.y * d
        local hit = nearby.castRay(util.vector3(x, y, seatPos.z + TABLE_TOP_MAX),
            util.vector3(x, y, seatPos.z + TABLE_TOP_MIN), { collisionType = nearby.COLLISION_TYPE.World })
        if hit.hit and hit.hitPos and hit.hitObject and not isSeat(hit.hitObject) then
            return hit.hitPos.z, d, hit.hitObject
        end
    end
    return nil
end




local SERVE_DISTANCE, SERVE_FURTHER, SERVE_ASIDE = 122, 10, 4
local SEAT_RISE, SERVE_SEARCH = 43, util.vector3(24, 24, 30)


function FurnitureSolveKernel.servePlace(seatPos, facing, ahead)
    local id = string.lower(tostring(ahead and ahead.recordId or ""))
    if not id:find("bar", 1, true) or id:find("barrel", 1, true) then return nil end
    local ideal = util.vector3(seatPos.x + facing.x * SERVE_DISTANCE, seatPos.y + facing.y * SERVE_DISTANCE,
        seatPos.z - SEAT_RISE)
    local place = nearby.findNearestNavMeshPosition(ideal,
        { agentBounds = BakeAgentBounds.get(), searchAreaHalfExtents = SERVE_SEARCH })
    if not place then return nil end
    local dx, dy = place.x - ideal.x, place.y - ideal.y
    local further, aside = dx * facing.x + dy * facing.y, math.abs(dx * facing.y - dy * facing.x)
    if further < -2 or further > SERVE_FURTHER or aside > SERVE_ASIDE then return nil end
    return place
end




function FurnitureSolveKernel.readTableAhead(static)
    local top, edge, ahead = FurnitureSolveKernel.tableTopAhead(static.pose and static.pose.position, static.facing)
    static.tableTop, static.tableEdge = top, edge
    static.serveAt = top and FurnitureSolveKernel.servePlace(static.pose.position, static.facing, ahead) or nil
    if not top or type(static.fan) ~= "table" then return end
    local kept = {}
    for i = 1, #static.fan do
        if static.fan[i].id ~= "front" then kept[#kept + 1] = static.fan[i] end
    end
    if #kept == #static.fan then return end
    static.fan = kept
    if static.exit then static.exit = kept[1] and kept[1].approachPos or nil end
end

local function staticSeatBase(obj, profile, opts, seatType, surfaceMode, rotationMode)
    return {
        seatType = seatType,
        surfaceMode = surfaceMode,
        rotationMode = rotationMode or (profile and profile.rotationMode),
        zOffset = profile and profile.finalZOffset or nil,
        fwdOffset = profile and profile.finalForwardOffset or nil,
        scale = opts and opts.scale,
        rejects = {},
    }
end




function FurnitureSolveKernel.solveChairStatic(obj, profile, slot, opts)
    if not obj then return nil, "missing_object" end
    opts = opts or {}
    local loggerTag = opts.loggerTag or "FurnitureSolveKernel"
    local sitPosition = (slot and slot.pos) or obj.position
    if not sitPosition then return nil, "missing_sit_position" end
    local facing = slot and slot.facing or nil
    local front
    if facing then
        front = FurnitureSolveKernel.normalize2D(util.vector3(facing.x, facing.y, 0))
    end
    if not front then
        local backRaw = obj.rotation * util.vector3(0, 1, 0)
        local back = FurnitureSolveKernel.normalize2D(util.vector3(backRaw.x, backRaw.y, 0)) or util.vector3(0, 1, 0)
        front = util.vector3(-back.x, -back.y, 0)
    end

    local actorOffset = slot and slot.actorSpaceOffset or nil
    if actorOffset then
        sitPosition = FurnitureSolveKernel.applyActorSpaceOffset(sitPosition, front, actorOffset)
    end

    local seatType = opts.seatType or (profile and profile.seatType) or "backed_chair"
    local surfaceMode = opts.surfaceMode or (profile and profile.surfaceMode) or "surface"
    local hasTable = getSurfaceTargetPosition(opts, obj, sitPosition) ~= nil
    if hasTable then
        sitPosition = sitPosition - front * TABLE_SEAT_BACK
    end
    local fanResult = FurnitureSolveKernel.solveChairApproachFan(obj, sitPosition, front, hasTable, loggerTag)
    local pose = FurnitureSolveKernel.solveSeatPose(sitPosition, front, seatType, profile, {
        animationId = opts.animationId,
        animationOffset = opts.animationOffset,
        scale = opts.scale,
        seatType = seatType,
    })

    local result = staticSeatBase(obj, profile, opts, seatType, surfaceMode, profile and profile.rotationMode)
    result.hitPos = FurnitureSolveKernel.plainVector(sitPosition)
    result.facing = FurnitureSolveKernel.plainVector(front)
    result.baseYaw = pose.baseYaw
    result.pose = pose
    result.fan = fanResult.members
    if opts.named and #result.fan == 0 then result.fan = namedFan(sitPosition, front, hasTable, obj) end
    result.rejects = fanResult.rejected
    result.bestClearance = fanResult.bestClearance
    result.hasTable = hasTable
    return result
end








local SQUARE_SIDE = 6
local SQUARE_HEIGHT = 18
local SQUARE_REACH = 60
local SQUARE_MIN_DOT = math.cos(math.rad(40))

local function frontPoint(from, dir, ignore)
    local hit = nearby.castRay(from, from + dir * SQUARE_REACH,
        { collisionType = nearby.COLLISION_TYPE.World, ignore = ignore })
    if hit.hit and hit.hitPos and hit.hitObject and not isSeat(hit.hitObject) then return hit.hitPos end
    return nil
end

local function squareToEdge(seatPos, dir, ignore)
    local side = util.vector3(-dir.y, dir.x, 0)
    local from = seatPos + util.vector3(0, 0, SQUARE_HEIGHT)
    local a = frontPoint(from + side * SQUARE_SIDE, dir, ignore)
    local b = frontPoint(from - side * SQUARE_SIDE, dir, ignore)
    if not (a and b) then return dir end
    local along = FurnitureSolveKernel.normalize2D(a - b)
    if not along then return dir end
    local face = util.vector3(-along.y, along.x, 0)
    if face.x * dir.x + face.y * dir.y < 0 then face = face * -1 end
    if face.x * dir.x + face.y * dir.y < SQUARE_MIN_DOT then return dir end
    return face
end

function FurnitureSolveKernel.solveStoolStatic(obj, profile, slot, opts)
    if profile and profile.geometryProvider == 'authored' then
        return FurnitureSolveKernel.solveAuthoredSeatStatic(obj, profile, slot, opts)
    end
    if not obj or not profile then return nil, "missing_input" end
    opts = opts or {}
    local seatType = opts.seatType or profile.seatType
    local surfaceHit, ok, firstForeignRecord = sampleSittingSurface(obj, seatType)
    local hitPos
    if ok then
        hitPos = surfaceHit
    elseif profile.surfaceMode == "origin" then


        hitPos = obj.position
    else
        PCLog.debug("[FurnitureSolveKernel] %s no_own_surface_hit (first foreign hit: %s)",
            tostring(obj.recordId), tostring(firstForeignRecord or "(nil)"))
        return nil, "no_own_surface_hit", { id = "primary", reason = "no_own_surface_hit" }
    end

    if profile.surfaceMode == "origin" then
        hitPos = util.vector3(hitPos.x, hitPos.y, obj.position.z)
    end

    local facingDir
    local rotationMode = profile.rotationMode or "faceNearestTableOrCounter"
    local faceTargetPos = getFaceTargetPosition(opts, profile, obj, hitPos)
    if faceTargetPos and (rotationMode == "faceNearestTableOrCounter" or facePointOf(opts)) then
        facingDir = FurnitureSolveKernel.normalize2D(faceTargetPos - obj.position)
        if facingDir and not facePointOf(opts) then facingDir = squareToEdge(hitPos, facingDir, obj) end
    else
        facingDir = FurnitureSolveKernel.determineFacingDirection(hitPos, nil, obj)
    end
    facingDir = facingDir or FurnitureSolveKernel.determineFacingDirection(hitPos, nil, obj)

    local actorOffset = slot and slot.actorSpaceOffset or nil
    if actorOffset then
        hitPos = FurnitureSolveKernel.applyActorSpaceOffset(hitPos, facingDir, actorOffset)
    end

    local approachPos = slot and slot.approachPos or buildApproachPos(hitPos, facingDir, obj)
        or opts.named and namedApproach(hitPos, facingDir, faceTargetPos ~= nil, obj) or nil
    if not approachPos then return nil, "no_approachable_position" end
    local exitPos = approachPos

    local seatTypeValue = seatType or profile.seatType or "stool"
    local pose = FurnitureSolveKernel.solveSeatPose(hitPos, facingDir, seatTypeValue, profile, {
        animationId = opts.animationId,
        animationOffset = opts.animationOffset,
        scale = opts.scale,
        seatType = seatTypeValue,
    })

    local result = staticSeatBase(obj, profile, opts, seatTypeValue,
        opts.surfaceMode or profile.surfaceMode or "surface", profile.rotationMode)
    result.hitPos = FurnitureSolveKernel.plainVector(hitPos)
    result.facing = FurnitureSolveKernel.plainVector(facingDir)
    result.baseYaw = pose.baseYaw
    result.pose = pose
    result.exit = FurnitureSolveKernel.plainVector(exitPos)
    result.fan = {
        {
            id = "primary",
            group = "sameGround",
            approachPos = FurnitureSolveKernel.plainVector(approachPos),
            groundDelta = 0,
            navGroundDelta = 0,
        },
    }
    return result
end




local function benchResult(result, obj, seatPos, facing, hasTable, named)
    local fan = FurnitureSolveKernel.solveChairApproachFan(obj, seatPos, facing, hasTable, "FurnitureSolveKernel",
        hasTable and { "back" } or { "front", "back" })
    if named and #fan.members == 0 then fan.members = namedFan(seatPos, facing, hasTable, obj) end
    if #fan.members == 0 then return nil, "no_approachable_position" end
    result.fan = fan.members
    result.rejects = fan.rejected
    result.bestClearance = fan.bestClearance
    result.hasTable = hasTable
    result.exit = fan.members[1].approachPos
    return result
end





function FurnitureSolveKernel.solveBenchStatic(obj, profile, slot, opts)
    if profile and profile.geometryProvider == 'authored' then
        return FurnitureSolveKernel.solveAuthoredSeatStatic(obj, profile, slot, opts)
    end
    if not obj or not profile then return nil, "missing_input" end
    opts = opts or {}
    local benchSlots = FurnitureSolveKernel.resolveBenchSlots(obj, profile)
    local index = tonumber(opts.slotIndex) or 1
    if index < 1 or index > #benchSlots.positions then index = 1 end
    local hitPos = benchSlots.positions[index]

    local perpA = benchSlots.perpA
    local perpB = benchSlots.perpB
    local facingDir
    local rotationMode = profile.rotationMode or "faceOpenSide"
    local faceTargetPos = getSurfaceTargetPosition(opts, obj, hitPos)
    if facePointOf(opts) then
        local toward = FurnitureSolveKernel.normalize2D(faceTargetPos - hitPos)
        local side = (toward and (toward.x * perpA.x + toward.y * perpA.y) >= 0) and perpA or perpB
        facingDir = toward and clampedTurn(side, toward, BENCH_FACE_POINT_MAX_RAD) or side
    elseif faceTargetPos then
        facingDir = FurnitureSolveKernel.normalize2D(faceTargetPos - obj.position)
    else
        local from = hitPos + util.vector3(0, 0, 70)
        local scanRange = 400
        local resA = nearby.castRay(from, from + perpA * scanRange,
            { collisionType = nearby.COLLISION_TYPE.World, ignore = obj })
        local resB = nearby.castRay(from, from + perpB * scanRange,
            { collisionType = nearby.COLLISION_TYPE.World, ignore = obj })
        local clearA = resA.hit and (resA.hitPos - from):length() or scanRange
        local clearB = resB.hit and (resB.hitPos - from):length() or scanRange
        facingDir = (clearA >= clearB) and perpA or perpB
    end

    local actorOffset = slot and slot.actorSpaceOffset or nil
    if actorOffset then
        hitPos = FurnitureSolveKernel.applyActorSpaceOffset(hitPos, facingDir, actorOffset)
    end

    local seatType = opts.seatType or profile.seatType or "bench"
    local pose = FurnitureSolveKernel.solveSeatPose(hitPos, facingDir, seatType, profile, {
        animationId = opts.animationId,
        animationOffset = opts.animationOffset,
        scale = opts.scale,
        seatType = seatType,
    })

    local result = staticSeatBase(obj, profile, opts, seatType,
        opts.surfaceMode or profile.surfaceMode or "surface", rotationMode)
    result.hitPos = FurnitureSolveKernel.plainVector(hitPos)
    result.facing = FurnitureSolveKernel.plainVector(facingDir)
    result.baseYaw = pose.baseYaw
    result.pose = pose
    return benchResult(result, obj, hitPos, facingDir, faceTargetPos ~= nil and not facePointOf(opts), opts.named)
end




function FurnitureSolveKernel.solveAuthoredSeatStatic(obj, profile, slot, opts)
    if not slot then return nil, 'missing_authored_slot' end
    opts = opts or {}
    if profile.facingPolicy == 'fixed' then
        local fixedOpts = {}
        for key, value in pairs(opts) do fixedOpts[key] = value end
        fixedOpts.seatType = 'backed_chair'
        return FurnitureSolveKernel.solveChairStatic(obj, profile, slot, fixedOpts)
    end
    local anchor = slot.anchorPos
    if not anchor then return nil, 'missing_authored_anchor' end
    local target = getSurfaceTargetPosition(opts, obj, anchor)
    local isBench = profile.facingPolicy == 'two_sided'
    local dirA, dirB, facing
    if isBench then
        dirA = FurnitureSolveKernel.normalize2D(slot.facing)
        dirB = -dirA
        if target then
            local toward = FurnitureSolveKernel.normalize2D(target - anchor)
            local dot = toward and (toward.x * dirA.x + toward.y * dirA.y) or 0
            facing = dot >= 0 and dirA or dirB
            if toward and facePointOf(opts) then
                facing = clampedTurn(facing, toward, BENCH_FACE_POINT_MAX_RAD)
            end
        else
            local from = anchor + util.vector3(0, 0, 70)
            local a = nearby.castRay(from, from + dirA * 400, { collisionType = nearby.COLLISION_TYPE.World, ignore = obj })
            local b = nearby.castRay(from, from + dirB * 400, { collisionType = nearby.COLLISION_TYPE.World, ignore = obj })
            local clearA = a.hit and (a.hitPos - from):length() or 400
            local clearB = b.hit and (b.hitPos - from):length() or 400
            facing = clearA >= clearB and dirA or dirB
        end
    else
        facing = target and FurnitureSolveKernel.normalize2D(target - anchor)
        if facing and not facePointOf(opts) then facing = squareToEdge(anchor, facing, obj) end
        facing = facing or FurnitureSolveKernel.determineFacingDirection(anchor, nil, obj)
    end
    local delta = slot.poseDelta
    local scale = opts.scale or 1
    local root = FurnitureSolveKernel.applyActorSpaceOffset(anchor, facing,
        { x = delta.x * scale, y = delta.y * scale })
    local pose = FurnitureSolveKernel.solveSeatPose(root, facing, profile.seatType, profile, opts)
    local result = staticSeatBase(obj, profile, opts, profile.seatType, 'origin', profile.rotationMode)
    result.hitPos = FurnitureSolveKernel.plainVector(root)
    result.facing = FurnitureSolveKernel.plainVector(facing)
    result.baseYaw = pose.baseYaw
    result.pose = pose
    if isBench then
        return benchResult(result, obj, root, facing, target ~= nil and not facePointOf(opts), opts.named)
    end
    local approach = buildApproachPos(root, facing, obj)
        or opts.named and namedApproach(root, facing, target ~= nil, obj) or nil
    if not approach then return nil, "no_approachable_position" end
    result.exit = FurnitureSolveKernel.plainVector(approach)
    result.fan = { { id = 'primary', group = 'sameGround',
        approachPos = FurnitureSolveKernel.plainVector(approach), groundDelta = 0, navGroundDelta = 0 } }
    return result
end

return FurnitureSolveKernel
