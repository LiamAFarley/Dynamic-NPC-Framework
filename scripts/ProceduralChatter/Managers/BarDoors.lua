


local async = require('openmw.async')
local core = require('openmw.core')
local util = require('openmw.util')
local world = require('openmw.world')

local BarDoors = {}

local CLEAR = 75
local HOLD_SECONDS = 1.5
local lifted = {}
local ticking = false

local function swing(door)
    local variables = world.mwscript.getLocalScript(door).variables
    variables.timer = 0
    variables.on = 1
    core.sound.playSound3d('Door Creaky Open', door)
end

local function someoneAt(middle)
    for _, actor in ipairs(world.activeActors) do
        if util.vector2(actor.position.x - middle.x, actor.position.y - middle.y):length() <= CLEAR then
            return true
        end
    end
    return false
end

local function tick()
    ticking = false
    local now = core.getSimulationTime()
    for id, held in pairs(lifted) do
        local door = held.door
        if not door:isValid() or door.cell.id ~= world.players[1].cell.id then
            lifted[id] = nil
        elseif now >= held.holdUntil then
            local variables = world.mwscript.getLocalScript(door).variables
            if variables.open == 0 and variables.on == 0 then
                lifted[id] = nil
            elseif variables.on == 0 and not someoneAt(held.middle) then
                swing(door)
                lifted[id] = nil
            end
        end
    end
    if next(lifted) then BarDoors.watch() end
end

function BarDoors.watch()
    if ticking then return end
    ticking = true
    async:newUnsavableSimulationTimer(0.5, tick)
end



function BarDoors.onPass(ev)
    local door = ev.door
    if not door:isValid() then return end
    local variables = world.mwscript.getLocalScript(door).variables
    if variables.open == 0 and variables.on == 0 then swing(door) end
    lifted[door.id] = { door = door, middle = ev.middle, holdUntil = core.getSimulationTime() + HOLD_SECONDS }
    BarDoors.watch()
end

function BarDoors.resetRuntimeState()
    lifted, ticking = {}, false
end

return BarDoors
