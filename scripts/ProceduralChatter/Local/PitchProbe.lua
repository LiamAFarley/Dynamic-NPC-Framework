


local core = require('openmw.core')
local nearby = require('openmw.nearby')
local self = require('openmw.self')
local util = require('openmw.util')
local NavPath = require('scripts.ProceduralChatter.Local.NavPath')

local PitchProbe = {}

local BODY = util.vector3(40, 40, 150)
local FLOOR = util.vector3(150, 150, 600)

local REACH = 16

local ROUND_FACTOR, ROUND_UNITS = 2, 400

local STEP, FARTHEST, BESIDE, CLEAR = 150, 1800, { 260, 360, 500 }, 130
local TURNS = { 0, math.pi / 2, math.pi, -math.pi / 2 }

local HEAD, ROOF, WALL, WALLS = util.vector3(0, 0, 100), util.vector3(0, 0, 2000), 700, 7
local SOLID = { collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.Door }

local function vec(p)
    return util.vector3(p.x, p.y, p.z)
end

local function flat(v)
    return util.vector2(v.x, v.y)
end

local function joined(from, to, options)

    local straight = nearby.castNavigationRay(from, to, options)
    if straight and (flat(straight) - flat(to)):length() <= REACH then return true end
    local status, path = nearby.findPath(from, to, options)
    if status ~= nearby.FIND_PATH_STATUS.Success or #path < 2 then return false end
    local length = 0
    for i = 1, #path - 1 do length = length + (path[i + 1] - path[i]):length() end
    return length <= (to - from):length() * ROUND_FACTOR + ROUND_UNITS
end



local function isIndoors(p)
    local eye, walls = p + HEAD, 0
    if not nearby.castRay(eye, eye + ROOF, SOLID).hit then return false end
    for i = 0, 7 do
        local angle = i * math.pi / 4
        if nearby.castRay(eye, eye + util.vector3(math.cos(angle), math.sin(angle), 0) * WALL, SOLID).hit then walls = walls + 1 end
    end
    return walls >= WALLS
end

local function isGood(road, spots, options)
    for _, p in ipairs(spots) do
        local at = NavPath.nearest(self, vec(p), BODY)
        if not at or isIndoors(at) or not joined(road, at, options) then return false end
    end
    return true
end


local function roadEnd(way)
    for i = #way, 1, -1 do
        local at = NavPath.nearest(self, vec(way[i]), FLOOR)
        if at and not isIndoors(at) then return at end
    end
    return nil
end

local function clearOfRoad(p, way)
    for i = 2, #way do
        local a, b, q = flat(way[i - 1]), flat(way[i]), flat(p)
        local along = b - a
        local t = along:length2() > 0 and util.clamp((q - a):dot(along) / along:length2(), 0, 1) or 0
        if (q - (a + along * t)):length() < CLEAR then return false end
    end
    return true
end


local function placed(center, spots, turn, way, options)
    local out, turned = {}, util.transform.rotateZ(turn)
    for i, p in ipairs(spots) do
        local wanted = center + turned * (vec(p) - vec(spots[1]))
        local at = i == 1 and center or nearby.castNavigationRay(center, util.vector3(wanted.x, wanted.y, center.z), options)
        if not at or (flat(at) - flat(wanted)):length() > REACH or not clearOfRoad(at, way) or isIndoors(at) then return nil end
        out[i] = { x = at.x, y = at.y, z = at.z }
    end
    return out
end

local function findRoom(road, spots, way, options)
    local walked, due = 0, 0
    for i = #way, 2, -1 do
        local a, b = vec(way[i]), vec(way[i - 1])
        local stretch, ahead = (b - a):length(), flat(b - a):normalize()
        while due <= walked + stretch do
            if due > FARTHEST then return nil end
            local on = a + (b - a) * (stretch > 0 and (due - walked) / stretch or 0)
            for _, beside in ipairs(BESIDE) do
                for _, side in ipairs({ beside, -beside }) do
                    local center = NavPath.nearest(self, on + util.vector3(-ahead.y * side, ahead.x * side, 0), FLOOR)
                    if center and joined(road, center, options) then
                        for _, turn in ipairs(TURNS) do
                            local found = placed(center, spots, turn, way, options)
                            if found then return found, turn end
                        end
                    end
                end
            end
            due = due + STEP
        end
        walked = walked + stretch
    end
    return nil
end



function PitchProbe.onRequest(data)
    local options = NavPath.options(self)
    local road = roadEnd(data.way)
    local answer = { token = data.token }
    if road then
        answer.good = isGood(road, data.spots, options)
        if not answer.good and data.search then answer.spots, answer.turn = findRoom(road, data.spots, data.way, options) end
    end
    core.sendGlobalEvent('PC_PitchProbed', answer)
end

return PitchProbe
