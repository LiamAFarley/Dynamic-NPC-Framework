






local types = require('openmw.types')
local animation = require('openmw.animation')
local nearby = require('openmw.nearby')
local util = require('openmw.util')
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local SeatClipVariants = require("scripts.ProceduralChatter.Shared.SeatClipVariants")
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")

local SeatEntryPlan = {}

SeatEntryPlan.BASE_IDLE = "pcdbssit5"
local IDLE_NAME = "pcsit5"
local STRIDE = 5
local FLOOR_PROBE = 40

local actorInfo

local function actor(npc)
    if actorInfo then return actorInfo end
    local record = types.NPC.record(npc)
    local race = types.NPC.races.record(record.race)
    local raceHeight = record.isMale and race.height.male or race.height.female
    actorInfo = {
        skeleton = AnimKeys.skeleton(npc),
        height = SeatClipVariants.actorHeight(raceHeight, npc.scale),
    }
    return actorInfo
end

local function authoredPose(data)
    return data.authoredTrackToken ~= nil
        or (data.animationId ~= nil and data.animationId ~= SeatEntryPlan.BASE_IDLE)
end



local floorSeat, floorX, floorY, floorNavZ, floorZAt

local function approachFloor(data, approach)
    if floorSeat == data.stoolId and floorX == approach.x and floorY == approach.y and floorNavZ == approach.z then
        return floorZAt
    end
    local hit = nearby.castRay(
        util.vector3(approach.x, approach.y, approach.z + FLOOR_PROBE),
        util.vector3(approach.x, approach.y, approach.z - FLOOR_PROBE),
        { collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap })
    floorSeat, floorX, floorY, floorNavZ = data.stoolId, approach.x, approach.y, approach.z
    floorZAt = hit.hit and hit.hitPos.z or approach.z
    return floorZAt
end

local function seatHeight(data)
    local final = data.finalPos
    local approach = data.approachPos or data.exitPos
    if not (final and approach) then return nil end
    return final.z - approachFloor(data, approach)
end

local function toSeatFrame(data, yaw, point)
    local dx, dy = point.x - data.finalPos.x, point.y - data.finalPos.y
    local s, c = math.sin(yaw), math.cos(yaw)
    return dx * c - dy * s, dx * s + dy * c
end

local function hasSide(sides, side)
    return sides ~= nil and string.find(sides, side, 1, true) ~= nil
end




local function entryKind(data, rx, ry)
    local seatType = data.seatType
    if seatType == "stool" or seatType == "barstool" then
        return ry >= 0 and "front" or "back"
    elseif seatType == "bench" then
        return ry >= 0 and "front" or "benchBack"
    elseif seatType == "backed_chair" or seatType == "single_seat_bench" then
        local sides = data.fanSides
        if hasSide(sides, "front") then return "front" end
        local candidate = data.candidateId
        local side = (candidate == "left" or candidate == "right") and candidate or (rx <= 0 and "left" or "right")
        if hasSide(sides, "back") then return "chairPull", side end
        if hasSide(sides, side) then return "chairTurn", side end
    end
    return nil
end

local function build(data, info, set, height, kind, side, grid)
    local map = set[kind]
    if side then map = map and map[side] end
    local pair = map and map[grid]
    local group = pair and set.groups[pair.enter]
    if not group then return nil, string.format("no_%s_clip_at_%d", kind, grid) end

    local final = data.finalPos
    local yaw = data.finalYaw or data.facingYaw or 0
    local plan = {
        kind = kind, side = side, height = grid,
        enter = pair.enter, leave = pair.leave,
        seatX = final.x, seatY = final.y, seatZ = final.z, seatYaw = yaw,
        sin = math.sin(yaw), cos = math.cos(yaw),
        seatHeight = height, actorHeight = info.height, set = set,
    }
    local keys = group.keys
    plan.startX, plan.startY, plan.startZ, plan.startYaw = SeatEntryPlan.toWorld(plan,
        keys[2] * info.height, keys[3] * info.height, -height, keys[5])
    return plan
end



local function overlaySet(set, name)
    return set and set.overlays and type(name) == "string" and set.overlays[name:lower()] or nil
end


function SeatEntryPlan.choose(npc, data)
    if not data or data.teleport or data.skipWalk or authoredPose(data) then return nil, "placed_or_authored" end
    local clips = SessionDataCache.getReadonly("seatClips")
    local info = actor(npc)
    local set = clips and clips[info.skeleton]
    local height = seatHeight(data)
    if not (set and height and height > 0) then return nil, "no_clips_or_height" end
    local grid = SeatClipVariants.pick(SeatClipVariants.effectiveHeight(height, info.height))
    if not grid then return nil, string.format("height_off_grid %.1f", height / info.height) end

    local rx, ry = toSeatFrame(data, data.finalYaw or data.facingYaw or 0, data.approachPos or data.exitPos)
    local kind, side = entryKind(data, rx, ry)
    if not kind then return nil, "no_open_side" end
    return build(data, info, set, height, kind, side, grid)
end



function SeatEntryPlan.spineOffset(npc, data, setName)
    local clips = SessionDataCache.getReadonly("seatClips")
    local allowed = overlaySet(clips and clips[actor(npc).skeleton], setName)
    if not allowed then return nil end
    local idle = data and data.animationId or SeatEntryPlan.BASE_IDLE
    local idleOffset = tonumber(allowed.offsets[idle:lower()])
    if idleOffset then return idleOffset end
    local plan = SeatEntryPlan.fromEntry(npc, data)
    if not plan then return 0 end


    local reference = plan.set.back[plan.height]
    return tonumber(allowed.offsets[plan.enter]) or (reference and tonumber(allowed.offsets[reference.enter])) or 0
end


function SeatEntryPlan.fromEntry(npc, data)
    local entry = data and data.entry
    if not (entry and data.finalPos) then return nil end
    local clips = SessionDataCache.getReadonly("seatClips")
    local info = actor(npc)
    local set = clips and clips[info.skeleton]
    local height = seatHeight(data)
    if not (set and height and height > 0) then return nil end
    return build(data, info, set, height, entry.kind, entry.side, entry.height)
end

function SeatEntryPlan.toWorld(plan, x, y, z, yaw)
    return plan.seatX + x * plan.cos + y * plan.sin,
        plan.seatY - x * plan.sin + y * plan.cos,
        plan.seatZ + z,
        plan.seatYaw + yaw
end

local function scaled(flat, xyScale, zScale)
    if not flat then return nil end
    local out = {}
    for i = 1, #flat, STRIDE do
        out[i] = flat[i]
        out[i + 1] = flat[i + 1] * xyScale
        out[i + 2] = flat[i + 2] * xyScale
        out[i + 3] = flat[i + 3] * zScale
        out[i + 4] = flat[i + 4]
    end
    return out
end



function SeatEntryPlan.track(plan, groupName)
    local group = plan.set.groups[groupName]
    if not group then return nil end
    return scaled(group.keys, plan.actorHeight, plan.seatHeight / group.height),
        scaled(group.chair, plan.actorHeight, 0),
        group.length
end


function SeatEntryPlan.sample(track, t)
    local n = #track
    if t <= track[1] then return track[2], track[3], track[4], track[5] end
    for i = STRIDE + 1, n, STRIDE do
        local bt = track[i]
        if t <= bt then
            local a = i - STRIDE
            local f = (t - track[a]) / (bt - track[a])
            local ayaw = track[a + 4]
            local turn = ((track[i + 4] - ayaw + math.pi) % (2 * math.pi)) - math.pi
            return track[a + 1] + (track[i + 1] - track[a + 1]) * f,
                track[a + 2] + (track[i + 2] - track[a + 2]) * f,
                track[a + 3] + (track[i + 3] - track[a + 3]) * f,
                ayaw + turn * f
        end
    end
    return track[n - 3], track[n - 2], track[n - 1], track[n]
end



function SeatEntryPlan.idleGroup(npc, data, name)
    if not data or authoredPose(data) then return nil end
    local grid = data.entry and data.entry.height
    if not grid then
        local height = seatHeight(data)
        if not (height and height > 0) then return nil end
        grid = SeatClipVariants.pick(SeatClipVariants.effectiveHeight(height, actor(npc).height))
        if not grid then return nil end
    end
    local group = SeatClipVariants.group(name or IDLE_NAME, grid)
    return (animation.hasAnimation(npc) and animation.hasGroup(npc, group)) and group or nil
end


function SeatEntryPlan.syncIdle(npc, data)
    BehaviorControl.setSeatIdleGroup(SeatEntryPlan.idleGroup(npc, data))
end

return SeatEntryPlan
