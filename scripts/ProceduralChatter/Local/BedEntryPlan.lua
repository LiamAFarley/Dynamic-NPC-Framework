












local animation = require('openmw.animation')
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local SeatClipVariants = require("scripts.ProceduralChatter.Shared.SeatClipVariants")
local BedClipVariants = require("scripts.ProceduralChatter.Shared.BedClipVariants")
local AnimKeys = require("scripts.ProceduralChatter.Local.AnimKeys")

local BedEntryPlan = {}

local IN = 6
local OUT = 5
local MIN_EDGE_HEIGHT = 12

local EXIT_REACH = 85
local LEVEL_TOLERANCE = 40

local skeleton, actorHeight

local function actor(npc)
    if not skeleton then skeleton, actorHeight = BedClipVariants.actor(npc) end
    return skeleton, actorHeight
end

local function clipSet(npc)
    local clips = SessionDataCache.getReadonly("bedClips")
    return clips and clips[(actor(npc))]
end

function BedEntryPlan.toWorld(plan, x, y, z, yaw)
    return plan.rootX + x * plan.cos + y * plan.sin,
        plan.rootY - x * plan.sin + y * plan.cos,
        plan.rootZ + z,
        plan.rootYaw + yaw
end


local function nearestExit(exits, x, y)
    local best, bestDist
    for i = 1, #exits, 3 do
        local dx, dy = exits[i] - x, exits[i + 1] - y
        local dist = dx * dx + dy * dy
        if not bestDist or dist < bestDist then best, bestDist = i, dist end
    end
    return best, bestDist
end


local function candidate(plan, set, kind, side, geo)
    local s = plan.actorHeight
    local flat = BedClipVariants.FLAT[kind]
    local hub = kind == BedClipVariants.SLING and plan.poseClips.sling or flat and plan.poseClips.flat
        or plan.poseClips.hub
    local nominal = set.anchor[side == "f" and "foot" or side]
    local dx, dy = 0, 0
    if side == "f" then
        dy = (geo.foot / s - hub.y) - nominal[2]
    else
        local reach = (side == "l" and geo.left or geo.right) / s - set.inset
        dx = ((side == "l" and -reach or reach) - hub.x) - nominal[1]
    end
    return { kind = kind, side = side, dx = dx, dy = dy, anchorZ = nominal[3], hub = hub, flat = flat }
end

local function mountPair(set, c, grid)
    local map = set.mounts[c.kind]
    if c.side ~= "f" then map = map and map[c.side] end
    return map and map[grid]
end


local function place(plan, c, x, y, z, e)
    local s = plan.actorHeight
    local hub = c.hub
    local wx = (x + e * c.dx + hub.x) * s
    local wy = (y + e * c.dy + hub.y) * s
    local az = c.anchorZ
    local wz
    if z >= az then
        wz = plan.edgeZ * (1 - (z - az) / -az)
    else
        wz = plan.edgeZ + (z - az) * (plan.edgeZ - plan.floorZ) / plan.gridDrop
    end
    return wx, wy, wz + hub.z * s
end

local function trackOf(plan, c, groupName, mount)
    local group = plan.set.groups[groupName]
    if not group then return nil end
    local keys, out = group.keys, {}
    local s = plan.actorHeight
    local n = 0
    for i = 1, #keys, IN do
        out[n + 1] = keys[i]
        if mount then
            out[n + 2], out[n + 3], out[n + 4] = place(plan, c, keys[i + 1], keys[i + 2], keys[i + 3], keys[i + 5])
        else
            out[n + 2], out[n + 3], out[n + 4] = keys[i + 1] * s, keys[i + 2] * s, keys[i + 3] * s
        end
        out[n + 5] = keys[i + 4]
        n = n + OUT
    end
    return out, group.length
end

local function base(npc, data, set)
    local seated, geo = data.seatedPos, data.bedGeo
    local pose = set.poses[data.sleepPose]
    if not (seated and geo and pose) then return nil end
    local _, s = actor(npc)
    local yaw = seated.yaw or 0
    local plan = {
        set = set, pose = data.sleepPose, actorHeight = s,
        rootX = seated.x, rootY = seated.y, rootZ = seated.z, rootYaw = yaw,
        sin = math.sin(yaw), cos = math.cos(yaw),
        poseClips = pose, hub = pose.hub, loop = pose.group, slingDeep = geo.slingDeep == true,
    }

    plan.edgeZ = (geo.top - set.seatDrop * s) - (seated.z + pose.hub.z * s)
    return plan
end

local function finish(plan, set, c, grid, gridDrop, floorWorld)
    local pair = mountPair(set, c, grid)
    if not (pair and set.groups[pair.enter]) then return nil end
    plan.kind, plan.side, plan.height = c.kind, c.side, grid
    plan.enter, plan.leave = pair.enter, pair.leave
    plan.mount = c
    plan.hub = c.hub
    local pose = plan.poseClips
    if c.kind == BedClipVariants.SLING then
        plan.lie = plan.slingDeep and pose.slingSettleDeep or pose.slingSettle
        plan.rise = plan.slingDeep and pose.slingUnsettleDeep or pose.slingUnsettle
    else
        plan.lie, plan.rise = c.flat and pose.settle or pose.lie, c.flat and pose.unsettle or pose.rise
    end
    plan.gridDrop = gridDrop
    plan.floorZ = floorWorld - (plan.rootZ + plan.hub.z * plan.actorHeight)
    local keys = set.groups[pair.enter].keys
    local x, y, z = place(plan, c, keys[2], keys[3], keys[4], keys[6])
    plan.startX, plan.startY, plan.startZ, plan.startYaw = BedEntryPlan.toWorld(plan, x, y, z, keys[5])
    return plan
end



local SITS = { sit = true, sitfoot = true }
local CRAWLS = { climb = true, foot = true }


local function candidates(data, plan, set)
    local geo = data.bedGeo
    local list = {}


    local drop = geo.drop
    if geo.exits then
        local floor = geo.exits[3]
        for i = 6, #geo.exits, 3 do floor = math.max(floor, geo.exits[i]) end
        drop = geo.top - floor
    end
    if drop > BedClipVariants.TOP_BUNK_DROP * plan.actorHeight then
        for _, side in ipairs({ "l", "r" }) do list[#list + 1] = candidate(plan, set, "bunk", side, geo) end
        return list
    end

    if geo.sling then
        if plan.poseClips.sling then
            for _, side in ipairs({ "l", "r" }) do list[#list + 1] = candidate(plan, set, BedClipVariants.SLING, side, geo) end
        end
        return list
    end
    local room = geo.overhead and geo.overhead / plan.actorHeight or math.huge

    local sit, crawl = not geo.bunk and room >= BedClipVariants.MIN_OVERHEAD, room >= BedClipVariants.MIN_CRAWL_OVERHEAD
    for _, side in ipairs({ "l", "r" }) do
        local rail = side == "l" and geo.railL or geo.railR
        local sitRail = side == "l" and geo.sitRailL or geo.sitRailR
        if sit and (sitRail or rail) <= BedClipVariants.MAX_SIT_RAIL then
            list[#list + 1] = candidate(plan, set, "sit", side, geo)
        end
        if crawl and rail <= BedClipVariants.MAX_CLIMB_RAIL then list[#list + 1] = candidate(plan, set, "climb", side, geo) end
    end
    if sit and geo.footboard <= BedClipVariants.MAX_SIT_RAIL then list[#list + 1] = candidate(plan, set, "sitfoot", "f", geo) end
    if crawl and geo.footboard <= BedClipVariants.MAX_FOOTBOARD then list[#list + 1] = candidate(plan, set, "foot", "f", geo) end
    return list
end


local function survey(plan, set, c, geo, near)
    local s = plan.actorHeight

    plan.floorZ, plan.gridDrop = plan.edgeZ - 48 * s, 48
    local pair = mountPair(set, c, c.kind == "bunk" and 135 or c.kind == BedClipVariants.SLING and 36 or 48)
    local group = pair and set.groups[pair.enter]
    if not group then return nil, "no_clip" end
    local keys = group.keys
    local x, y = place(plan, c, keys[2], keys[3], keys[4], keys[6])
    local wx, wy = BedEntryPlan.toWorld(plan, x, y, 0, 0)

    local exits = geo.exits
    local at, apart = nil, nil
    if exits then at, apart = nearestExit(exits, wx, wy) end
    local reach = EXIT_REACH * s
    if not at or apart > reach * reach then return nil, c.kind .. "_no_baked_exit" end
    local floor = exits[at + 2]
    if geo.top - floor < MIN_EDGE_HEIGHT then return nil, c.kind .. "_height" end
    local grid, gridDrop
    if c.kind == "bunk" then
        grid = BedClipVariants.pickBunk((geo.top - floor) / s)

        gridDrop = grid and grid - set.seatDrop
    else
        grid = BedClipVariants.pickEdge(SeatClipVariants.effectiveHeight((geo.top - set.seatDrop * s) - floor, s),
            SeatClipVariants.pick)
        gridDrop = grid
    end
    if not (grid and mountPair(set, c, grid)) then return nil, c.kind .. "_height" end
    if math.abs(floor - near.z) > LEVEL_TOLERANCE then return nil, c.kind .. "_other_level" end
    local dx, dy = wx - near.x, wy - near.y
    return { c = c, grid = grid, gridDrop = gridDrop, floor = floor, dist = dx * dx + dy * dy }
end

local function record(way)
    return { kind = way.c.kind, side = way.c.side, height = way.grid, gridDrop = way.gridDrop, floor = way.floor }
end


local function floorPlan(plan)
    plan.kind = "floor"
    plan.startX, plan.startY, plan.startZ, plan.startYaw = plan.rootX, plan.rootY, plan.rootZ, plan.rootYaw
    plan.entry = { kind = "floor" }
    return plan
end

local function hold(clip)
    local length = AnimKeys.span(clip.group, "start", "stop")
    return { group = clip.group, length = length, speed = clip.speed, skip = clip.skip }
end


function BedEntryPlan.entrySteps(plan)
    if plan.kind == "floor" then return { hold(BedClipVariants.FLOOR.down) } end
    local mountTrack, mountLength = trackOf(plan, plan.mount, plan.enter, true)
    local lieTrack, lieLength = trackOf(plan, plan.mount, plan.lie, false)
    return {
        { group = plan.enter, track = mountTrack, length = mountLength },
        { group = plan.lie, track = lieTrack, length = lieLength },
    }
end


function BedEntryPlan.exitSteps(plan)
    if plan.kind == "floor" then return { hold(BedClipVariants.FLOOR.up) } end
    if not plan.leave then return nil end
    local riseTrack, riseLength = trackOf(plan, plan.mount, plan.rise, false)
    local leaveTrack, leaveLength = trackOf(plan, plan.mount, plan.leave, true)
    return {
        { group = plan.rise, track = riseTrack, length = riseLength },
        { group = plan.leave, track = leaveTrack, length = leaveLength },
    }
end


function BedEntryPlan.hasSteps(npc, steps)
    for _, step in ipairs(steps) do
        if not animation.hasGroup(npc, step.group) then return false end
    end
    return true
end

local cacheKey, cachePlan, cacheReason



function BedEntryPlan.choose(npc, data)
    if not data or data.teleport or not (data.bedGeo and data.sleepPose) then return nil, "placed_or_unbaked" end
    local key = tostring(data.bedId) .. ":" .. tostring(data.slotIndex) .. ":" .. tostring(data.gameTime)
    if cacheKey == key then return cachePlan, cacheReason end
    cacheKey, cachePlan, cacheReason = key, nil, nil

    local set = clipSet(npc)
    local plan = set and base(npc, data, set)
    if not plan then cacheReason = "no_clips"; return nil, cacheReason end
    if data.bedGeo.onFloor then
        cachePlan = floorPlan(plan)
        return cachePlan
    end
    local near = data.exitPos or npc.position
    local ways, sitOpen, reason = {}, {}, nil
    for _, c in ipairs(candidates(data, plan, set)) do
        local way, why = survey(plan, set, c, data.bedGeo, near)
        if way then
            ways[#ways + 1] = way
            if SITS[c.kind] then sitOpen[c.side] = true end
        else
            reason = reason or why
        end
    end

    local sits = BedClipVariants.coin(npc.id, "bedsit", 4, 3)
    local best, leave, climbOut
    for _, way in ipairs(ways) do
        local c = way.c
        local skip = (CRAWLS[c.kind] and sits and sitOpen[c.side]) or (SITS[c.kind] and not sits)
        if not skip and (not best or way.dist < best.dist) then best = way end
        if (SITS[c.kind] or c.kind == "bunk" or c.kind == BedClipVariants.SLING) and (not leave or way.dist < leave.dist) then
            leave = way
        end
        if c.kind == "climb" and (not climbOut or way.dist < climbOut.dist) then climbOut = way end
    end
    leave = leave or climbOut
    if not best then
        cacheReason = reason or "no_open_side"
        return nil, cacheReason
    end
    if leave and sitOpen[best.c.side] then
        for _, way in ipairs(ways) do
            if SITS[way.c.kind] and way.c.side == best.c.side then leave = way end
        end
    end
    cachePlan = finish(plan, set, best.c, best.grid, best.gridDrop, best.floor)
    if not cachePlan then
        cacheReason = "no_clip_at_height"
        return nil, cacheReason
    end
    cachePlan.entry = record(best)
    cachePlan.entry.leave = leave and record(leave) or nil
    return cachePlan
end



function BedEntryPlan.leave(npc, data)
    if not (data and data.bedGeo and data.sleepPose) then return nil end
    local set = clipSet(npc)
    local plan = set and base(npc, data, set)
    if not plan then return nil end
    if data.bedGeo.onFloor then return floorPlan(plan) end
    local leave = data.entry and data.entry.leave
    if leave then
        local c = candidate(plan, set, leave.kind, leave.side, data.bedGeo)
        return finish(plan, set, c, leave.height, leave.gridDrop, leave.floor)
    end
    if data.entry then return nil end
    local near = data.exitPos or npc.position
    local best, climbOut
    for _, c in ipairs(candidates(data, plan, set)) do
        if SITS[c.kind] or c.kind == "bunk" or c.kind == "climb" or c.kind == BedClipVariants.SLING then
            local way = survey(plan, set, c, data.bedGeo, near)
            if way and c.kind == "climb" then
                if not climbOut or way.dist < climbOut.dist then climbOut = way end
            elseif way and (not best or way.dist < best.dist) then
                best = way
            end
        end
    end
    best = best or climbOut
    return best and finish(plan, set, best.c, best.grid, best.gridDrop, best.floor) or nil
end


function BedEntryPlan.sample(track, t)
    local n = #track
    if t <= track[1] then return track[2], track[3], track[4], track[5] end
    for i = OUT + 1, n, OUT do
        local bt = track[i]
        if t <= bt then
            local a = i - OUT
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

return BedEntryPlan
