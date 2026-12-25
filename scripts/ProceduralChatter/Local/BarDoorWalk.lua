



local core = require('openmw.core')
local self = require('openmw.self')
local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')
local ai = require('openmw.interfaces').AI
local NavPath = require('scripts.ProceduralChatter.Local.NavPath')

local BarDoorWalk = {}

local SIDE = 80
local SIDE_SEARCH = util.vector3(48, 48, 96)
local ASK_WITHIN = 150
local ASK_WITHIN_CUT = 260
local PART_ENDS = 72
local ON_THE_WAY = 48
local CHECK_SECONDS = 0.15
local GONE_SECONDS = 1

local flaps, flapsCell = {}, nil

local leg
local sinceCheck = 0

local function horizontal(a, b)
    return util.vector2(a.x - b.x, a.y - b.y):length()
end


local function here()
    local cell = self.cell
    if flapsCell == cell.id then return flaps end
    flaps, flapsCell = {}, cell.id
    if cell.isExterior then return flaps end
    for _, object in ipairs(nearby.activators) do
        if string.lower(types.Activator.record(object).mwscript or '') == 'bardoor' then
            local box = object:getBoundingBox()
            local down = object.startingRotation
            local middle = object.startingPosition + down * (object.rotation:inverse() * (box.center - object.position))

            local across = down * util.vector3(1, 0, 0)
            local sides = {}
            for i, sign in ipairs({ 1, -1 }) do
                sides[i] = NavPath.nearest(self, middle + across * (SIDE * sign), SIDE_SEARCH)
            end
            if sides[1] and sides[2] then
                flaps[#flaps + 1] = { object = object, middle = middle, sides = sides }
            end
        end
    end
    return flaps
end

local function reaches(from, to)
    return nearby.findPath(from, to, NavPath.options(self)) == nearby.FIND_PATH_STATUS.Success
end

local function passes(path, middle)
    for i = 1, #path - 1 do
        local a, b = path[i], path[i + 1]
        local ab = util.vector2(b.x - a.x, b.y - a.y)
        local am = util.vector2(middle.x - a.x, middle.y - a.y)
        local t = ab:length2() > 0 and util.clamp(am:dot(ab) / ab:length2(), 0, 1) or 0
        if (am - ab * t):length() <= ON_THE_WAY then return true end
    end
    return false
end


function BarDoorWalk.find(dest)
    local list = here()
    if #list == 0 then return nil end
    local status, path = nearby.findPath(self.position, dest, NavPath.options(self))
    if status == nearby.FIND_PATH_STATUS.Success then
        for _, flap in ipairs(list) do
            if passes(path, flap.middle) then return flap end
        end
        return nil
    end
    for _, flap in ipairs(list) do
        for i = 1, 2 do
            local near, far = flap.sides[i], flap.sides[3 - i]
            if reaches(self.position, near) and reaches(far, dest) then return flap, near end
        end
    end
    return nil
end


function BarDoorWalk.begin(options)
    local dest = options.destPosition
    if not (leg and (leg.options.destPosition - dest):length() <= 1) then
        local flap, near = BarDoorWalk.find(dest)
        leg = flap and { flap = flap, near = near, before = near, options = options, askedAt = -math.huge, gone = 0 } or nil
    end
    if leg and leg.near and horizontal(self.position, leg.near) <= PART_ENDS then leg.near = nil end
    if not (leg and leg.near) then return options end
    return { type = 'Travel', destPosition = leg.near, isRepeat = false }
end


local function stillBefore()
    if not leg.before then return false end
    local sides = leg.flap.sides
    local beyond = sides[1] == leg.before and sides[2] or sides[1]
    return horizontal(self.position, leg.before) < horizontal(self.position, beyond)
end


function BarDoorWalk.isPart(point)
    return leg ~= nil and leg.near ~= nil and (leg.near - point):length() <= 1
end

function BarDoorWalk.clear()
    leg = nil
end



function BarDoorWalk.update(dt, start)
    if not leg then return end
    sinceCheck = sinceCheck + dt
    if sinceCheck < CHECK_SECONDS then return end
    local active = ai.getActivePackage()
    leg.gone = active and active.type == 'Travel' and 0 or leg.gone + sinceCheck
    sinceCheck = 0
    if flapsCell ~= self.cell.id or leg.gone >= GONE_SECONDS then
        leg = nil
        return
    end
    local away = horizontal(self.position, leg.flap.middle)
    if away > (stillBefore() and ASK_WITHIN_CUT or ASK_WITHIN) then
        if leg.reached then leg = nil end
        return
    end
    leg.reached = true
    local now = core.getSimulationTime()
    if now - leg.askedAt >= 0.5 then
        leg.askedAt = now
        core.sendGlobalEvent('PC_BarDoorPass', { door = leg.flap.object, middle = leg.flap.middle })
    end
    if leg.near and leg.gone == 0 and (horizontal(self.position, leg.near) <= PART_ENDS
            or reaches(self.position, leg.options.destPosition)) then
        leg.near = nil
        start(leg.options)
    end
end

return BarDoorWalk
