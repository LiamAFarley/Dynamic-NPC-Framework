






local core = require("openmw.core")
local util = require("openmw.util")
local nearby = require("openmw.nearby")
local types = require("openmw.types")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local NPCCommon = require("scripts.ProceduralChatter.Local.NPCCommon")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local EngineSimulation = require("scripts.ProceduralChatter.Local.EngineSimulation")

local TargetedTravelUnstuck = {}

local function cfg(name, fallback)
    local value = ScheduleConfig and ScheduleConfig[name]
    if value == nil then return fallback end
    return value
end

local function safeLength(vec)
    if not vec then return math.huge end
    return vec:length()
end

local function copyVec(pos)
    if not pos then return nil end
    return util.vector3(pos.x, pos.y, pos.z)
end

local function normalize2d(vec)
    if not vec then return nil end
    local x, y = vec.x or 0, vec.y or 0
    local len = math.sqrt(x * x + y * y)
    if len <= 0.001 then return nil end
    return util.vector3(x / len, y / len, 0)
end

local function actorIsSwimming(actor)
    return types.Actor.isSwimming(actor) == true
end

local function actorCanMove(actor)
    return types.Actor.canMove(actor) ~= false
end

local function activePackageIsTravel(ai)
    local pkg = ai.getActivePackage()
    return pkg and pkg.type == "Travel"
end

local function rayClear(fromPos, toPos, actor)
    if not (fromPos and toPos) then return false end
    local collisionType = nearby.COLLISION_TYPE.Default + nearby.COLLISION_TYPE.VisualOnly
    local result = nearby.castRay(fromPos, toPos, {
        collisionType = collisionType,
        ignore = actor,
    })
    return not (result and result.hit)
end

local function snapToNavmesh(actor, pos)
    if not pos then return pos end
    local navPos = NavPath.nearest(actor, pos, util.vector3(80, 80, 80))
    if navPos and safeLength(navPos - pos) <= 75 then
        return navPos
    end
    return pos
end

local function hasGround(pos, actor)
    local fromPos = pos + util.vector3(0, 0, 40)
    local toPos = pos - util.vector3(0, 0, 90)
    local result = nearby.castRay(fromPos, toPos, {
        collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap,
        ignore = actor,
    })
    return result and result.hit == true
end

local function buildOffsets(actor, target, distance)
    local yaw = actor.rotation:getYaw()
    local actorTransform = util.transform.move(actor.position) * util.transform.rotateZ(yaw)
    local toTarget = normalize2d(target - actor.position)
    local offsets = {
        util.vector3(0, distance, 0),
        util.vector3(distance, 0, 0),
        util.vector3(-distance, 0, 0),
        util.vector3(distance * 0.7, -distance * 0.7, 0),
        util.vector3(-distance * 0.7, -distance * 0.7, 0),
    }

    local candidates = {}
    if toTarget then
        candidates[#candidates + 1] = actor.position + toTarget * distance
        local right = util.vector3(toTarget.y, -toTarget.x, 0)
        candidates[#candidates + 1] = actor.position + right * distance
        candidates[#candidates + 1] = actor.position - right * distance
    end
    for _, offset in ipairs(offsets) do
        candidates[#candidates + 1] = actorTransform * offset
    end
    return candidates
end

local BLOCKER_REACH = 220
local BLOCKER_LANE = 90
local BLOCKER_CLEARANCE = 110
local BLOCKER_NEAREST = 80
local BLOCKER_AHEAD = 20
local BLOCKER_FREE = 70
local ANIMAL_FREE = 130
local FORWARD_LEAST = 96

local STUCK_RADIUS = 120

local function solidRayClear(fromPos, toPos)
    local mask = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.Door + nearby.COLLISION_TYPE.HeightMap
    local result = nearby.castRay(fromPos, toPos, { collisionType = mask })
    return not (result and result.hit)
end

local function distanceToSegment(point, a, b)
    local ab = b - a
    local lengthSq = ab:dot(ab)
    local t = lengthSq > 0 and math.max(0, math.min(1, (point - a):dot(ab) / lengthSq)) or 0
    return (point - (a + ab * t)):length(), t
end


local function isTaken(actor, point)
    local isAnimal = types.Creature.objectIsInstance(actor)
    for _, other in ipairs(nearby.actors) do
        if other.id ~= actor.id and not types.Actor.isDead(other) then
            local free = (isAnimal or types.Creature.objectIsInstance(other)) and ANIMAL_FREE or BLOCKER_FREE
            if safeLength(other.position - point) < free then return true end
        end
    end
    return false
end


local function pointPast(actor, path, goal)
    local walked = 0
    for i = 1, #path - 1 do
        local segment = (path[i + 1] - path[i]):length()
        if walked + segment >= goal then
            local point = snapToNavmesh(actor, path[i] + (path[i + 1] - path[i]) * ((goal - walked) / segment))
            if isTaken(actor, point) then return nil end
            local lift = util.vector3(0, 0, 60)
            if hasGround(point, actor) and solidRayClear(actor.position + lift, point + lift) then
                return point
            end
            return nil
        end
        walked = walked + segment
    end
    return nil
end



local function findBlockerBypass(actor, target, extra)
    local bounds = types.Actor.getPathfindingAgentBounds(actor)
    local status, path = nearby.findPath(actor.position, target, bounds and { agentBounds = bounds } or {})
    if status ~= nearby.FIND_PATH_STATUS.Success or not path or #path < 2 then return nil end

    local others = {}
    for _, other in ipairs(nearby.actors) do
        if other.id ~= actor.id and not types.Actor.isDead(other)
            and safeLength(other.position - actor.position) <= BLOCKER_REACH then
            others[#others + 1] = other.position
        end
    end
    if #others == 0 then return nil end

    local blockers = {}
    local travelled = 0
    for i = 1, #path - 1 do
        local segment = (path[i + 1] - path[i]):length()
        for _, position in ipairs(others) do
            local lane, t = distanceToSegment(position, path[i], path[i + 1])
            local along = travelled + segment * t
            if lane <= BLOCKER_LANE and along >= BLOCKER_AHEAD then blockers[#blockers + 1] = along end
        end
        travelled = travelled + segment
        if travelled > BLOCKER_REACH + BLOCKER_CLEARANCE then break end
    end
    table.sort(blockers)

    for _, blockedAt in ipairs(blockers) do
        for _, past in ipairs({ BLOCKER_CLEARANCE + extra, BLOCKER_CLEARANCE, BLOCKER_NEAREST }) do
            local point = pointPast(actor, path, blockedAt + past)
            if point then return point end
        end
    end
    return nil
end

local function onNavmesh(actor, pos)
    local navPos = NavPath.nearest(actor, pos, util.vector3(40, 40, 80))
    if not navPos then return false end
    local delta = navPos - pos
    return math.sqrt(delta.x * delta.x + delta.y * delta.y) <= 40 and math.abs(delta.z) <= 60
end


local function leafBetween(a, b)
    local lift, mask = util.vector3(0, 0, 60), { collisionType = nearby.COLLISION_TYPE.Door }
    return nearby.castRay(a + lift, b + lift, mask).hit or nearby.castRay(b + lift, a + lift, mask).hit
end



local function findForward(actor, target, distance)
    local status, path = nearby.findPath(actor.position, target, NavPath.options(actor))
    if status ~= nearby.FIND_PATH_STATUS.Success or not path then return nil end
    for i = 1, #path - 1 do
        local segment = (path[i + 1] - path[i]):length()
        local there = segment >= distance
        local point = path[i + 1]
        if there then point = snapToNavmesh(actor, path[i] + (point - path[i]) * (distance / segment)) end
        if leafBetween(path[i], point) then return nil end
        if there then
            return not isTaken(actor, point) and hasGround(point, actor) and point or nil
        end
        distance = distance - segment
    end
    return nil
end



local function findReseatPosition(actor)
    if onNavmesh(actor, actor.position) then return nil end
    local navPos = NavPath.nearest(actor, actor.position, util.vector3(250, 250, 120))
    if navPos and hasGround(navPos, actor) and not isTaken(actor, navPos) then return navPos end
    return nil
end

local function findNudgePosition(actor, target, distance)
    local reseat = findReseatPosition(actor)
    if reseat then return reseat, false end
    local bypass = findBlockerBypass(actor, target, distance)
    if bypass then return bypass, true end
    local forward = findForward(actor, target, math.max(distance, FORWARD_LEAST))
    if forward then return forward, false end
    local fromHead = actor.position + util.vector3(0, 0, 60)
    for _, candidate in ipairs(buildOffsets(actor, target, distance)) do
        local snapped = snapToNavmesh(actor, candidate)
        local toHead = snapped + util.vector3(0, 0, 60)
        if onNavmesh(actor, snapped) and rayClear(fromHead, toHead, actor) and hasGround(snapped, actor)
            and not isTaken(actor, snapped) then
            return snapped, false
        end
    end
    return nil
end

function TargetedTravelUnstuck.create(ctx)
    local actor = ctx.actor
    local ai = ctx.ai
    local dbg = ctx.debug or function() end
    local state = nil

    local function clear()
        state = nil
    end

    local function register(target, opts)
        if cfg("TARGETED_TRAVEL_UNSTUCK_ENABLED", true) == false then return end
        if not target then return end
        opts = opts or {}


        if state and state.label == (opts.label or "travel") and safeLength(state.target - target) < 1 then
            return
        end
        local dist = safeLength(actor.position - target)
        state = {
            target = copyVec(target),
            label = opts.label or "travel",
            stopDist = opts.stopDist or 50,
            retarget = opts.retarget == true,
            retargeted = false,
            sampleTimer = 0,
            stuckTimer = 0,
            notTravelTime = 0,
            nudgeCooldown = 0,
            nudges = 0,
            noGainTime = 0,
            exhausted = false,
            bestDist = dist,
            anchor = copyVec(actor.position),
            pendingRequest = nil,
        }
        dbg("NPC %s targeted travel watchdog armed label=%s target=%s", actor.recordId, state.label,
            tostring(state.target))
    end

    local function restartTravel()
        if not (state and state.target and ai and ai.startPackage) then return end
        local target = state.target
        ai.removePackages("Travel")

        if not state then return end
        ai.startPackage({ type = "Travel", destPosition = target })
        if not state then return end
        NPCCommon.pinHello()
    end

    local function onNudgeResult(data)
        if not (state and data) then return end
        if data.requestId ~= state.pendingRequest then return end
        state.pendingRequest = nil
        state.nudgeCooldown = cfg("TARGETED_TRAVEL_NUDGE_COOLDOWN", 1.5)
        state.sampleTimer = 0
        state.stuckTimer = 0
        state.bestDist = safeLength(actor.position - state.target)
        state.anchor = copyVec(actor.position)
        if data.ok then
            dbg("NPC %s targeted travel nudge applied label=%s", actor.recordId, state.label)
            restartTravel()
        else
            dbg("NPC %s targeted travel nudge failed label=%s reason=%s", actor.recordId, state.label,
                tostring(data.reason))
        end
    end

    local function update(dt)
        if not state then return end
        if cfg("TARGETED_TRAVEL_UNSTUCK_ENABLED", true) == false then
            clear()
            return
        end
        if state.pendingRequest then return end
        if actorIsSwimming(actor) or not actorCanMove(actor) then
            state.stuckTimer = 0
            state.anchor = copyVec(actor.position)
            return
        end
        if not activePackageIsTravel(ai) then






            state.notTravelTime = (state.notTravelTime or 0) + dt
            if state.notTravelTime >= cfg("TARGETED_TRAVEL_PACKAGE_GRACE", 2.0) then
                clear()
            end
            return
        end
        state.notTravelTime = 0

        state.nudgeCooldown = math.max(0, (state.nudgeCooldown or 0) - dt)
        state.sampleTimer = (state.sampleTimer or 0) + dt
        local interval = cfg("STUCK_CHECK_INTERVAL", 0.5)
        if state.sampleTimer < interval then return end
        state.sampleTimer = 0
        if EngineSimulation.isWalkHalted() then
            state.anchor = copyVec(actor.position)
            return
        end

        local dist = safeLength(actor.position - state.target)
        if dist <= (state.stopDist or 50) then







            return
        end

        local progressEpsilon = cfg("STUCK_MOVE_THRESHOLD", 30)
        local improved = (state.bestDist - dist) >= progressEpsilon
        if improved then
            state.bestDist = dist
            state.stuckTimer = 0
            state.keysAsked = false
            state.nudges = 0
            state.noGainTime = 0
            state.exhausted = false
            state.anchor = copyVec(actor.position)
        else
            state.noGainTime = state.noGainTime + interval
            if safeLength(actor.position - state.anchor) < STUCK_RADIUS then
                state.stuckTimer = state.stuckTimer + interval
            else
                state.stuckTimer = 0
                state.anchor = copyVec(actor.position)
            end
        end




        if not state.exhausted and state.noGainTime >= cfg("TARGETED_TRAVEL_NO_GAIN_LIMIT", 60.0) then
            state.exhausted = true
            dbg("NPC %s targeted travel exhausted label=%s (no gain %.1fs dist=%.0f)", actor.recordId,
                state.label, state.noGainTime, dist)
        end
        if state.stuckTimer < cfg("STUCK_WINDOW", 5.0) then return end
        if state.nudgeCooldown > 0 then return end

        if not state.keysAsked then
            state.keysAsked = true
            if ctx.requestKeys(state.target) then
                state.stuckTimer = 0
                return
            end
        end
        if state.nudges >= cfg("TARGETED_TRAVEL_MAX_NUDGES", 3) then
            if state.retarget and not state.retargeted then
                state.retargeted = true
                local reachable = NavPath.nearestReachable(actor, state.target)
                if reachable then
                    dbg("NPC %s targeted travel destination unreachable, retargeting label=%s", actor.recordId,
                        state.label)
                    state.target = reachable
                    state.nudges = 0
                    state.noGainTime = 0
                    state.stuckTimer = 0
                    state.bestDist = safeLength(actor.position - reachable)
                    state.anchor = copyVec(actor.position)
                    restartTravel()
                    return
                end
            end
            if not state.exhausted then
                state.exhausted = true
                dbg("NPC %s targeted travel exhausted label=%s (nudges spent dist=%.0f)", actor.recordId,
                    state.label, dist)
            end
            return
        end

        local nudgeDistances = { 32, 64, 128 }
        local nudgeDistance = nudgeDistances[state.nudges + 1] or nudgeDistances[#nudgeDistances]
        local nudgePos, bypassed = findNudgePosition(actor, state.target, nudgeDistance)
        if not nudgePos then


            state.nudges = state.nudges + 1
            state.nudgeCooldown = cfg("TARGETED_TRAVEL_NUDGE_COOLDOWN", 1.5)
            state.stuckTimer = 0
            return
        end

        state.nudges = state.nudges + 1
        if bypassed then
            dbg("NPC %s targeted travel blocked by actor, hopping past label=%s", actor.recordId, state.label)
        end
        state.pendingRequest = string.format("%s:%d", actor.id, state.nudges)
        core.sendGlobalEvent("PC_TargetedTravelNudge", {
            actor = actor,
            npcId = actor.id,
            requestId = state.pendingRequest,
            position = nudgePos,
            target = state.target,
            label = state.label,
        })
    end

    local function getArmedTarget()
        if not state then return nil end
        return {
            target = state.target,
            label = state.label,
            stopDist = state.stopDist,
            exhausted = state.exhausted,
            retargeted = state.retargeted,
        }
    end

    local function getArmedPosition()
        return state and state.target
    end

    return {
        register = register,
        clear = clear,
        update = update,
        onNudgeResult = onNudgeResult,
        getArmedTarget = getArmedTarget,
        getArmedPosition = getArmedPosition,
    }
end

return TargetedTravelUnstuck
