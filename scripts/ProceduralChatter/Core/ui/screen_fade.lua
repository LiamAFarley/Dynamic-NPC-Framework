





local core = require('openmw.core')
local ui = require('openmw.ui')
local util = require('openmw.util')

local ScreenFade = {}

local BLACK_TEXTURE = 'textures/ProceduralChatter/black.png'

local element
local alpha = 0
local ramp
local lastSim = 0


local LOAD_FRAMES, LOAD_FADE_SECONDS = 3, 0.3

local framesLeft = LOAD_FRAMES

local forDoor = false

local moved, lastCell = false, nil

local function ensureElement()
    if element then return end
    element = ui.create {
        layer = 'Popup',
        type = ui.TYPE.Image,
        props = {
            resource = ui.texture { path = BLACK_TEXTURE },
            relativePosition = util.vector2(0, 0),
            relativeSize = util.vector2(1, 1),
            alpha = alpha,
        },
    }
end

local function applyAlpha()
    element.layout.props.alpha = alpha
    element:update()
end

local function startRamp(to, seconds)
    ramp = { from = alpha, to = to, seconds = seconds, elapsed = 0 }
    lastSim = core.getSimulationTime()
end

function ScreenFade.fadeOut(seconds)
    ensureElement()
    startRamp(1, seconds)
end

function ScreenFade.fadeIn(seconds)
    if not element then return end
    startRamp(0, seconds)
end

local function comingBack()
    return ramp ~= nil and ramp.to == 0
end



function ScreenFade.beforeDoor()
    if element and not comingBack() then return end
    forDoor = true
    if element then
        element:update()
    else
        alpha = 0
        ensureElement()
    end
end



function ScreenFade.teleported()
    if forDoor then
        framesLeft = LOAD_FRAMES
        element.layout.props.alpha = 1
    else
        moved = true
    end
end


local function afterLoad()
    if element and not framesLeft and not comingBack() then return end
    framesLeft = LOAD_FRAMES
end

local function holdAfterLoad()
    if framesLeft == LOAD_FRAMES then
        alpha, ramp = 1, nil
        if element then applyAlpha() else ensureElement() end
    end
    framesLeft = framesLeft - 1
    if framesLeft == 0 then
        framesLeft = nil
        ScreenFade.fadeIn(LOAD_FADE_SECONDS)
    end
end

function ScreenFade.onUpdate(cell)
    if moved and cell ~= lastCell then afterLoad() end
    moved, lastCell = false, cell
    local unusedDoor = forDoor
    forDoor = false
    if framesLeft then return holdAfterLoad() end
    if unusedDoor and not ramp then
        element:destroy()
        element = nil
        return
    end
    if not ramp then return end
    local now = core.getSimulationTime()
    ramp.elapsed = ramp.elapsed + (now - lastSim)
    lastSim = now
    local t = ramp.seconds > 0 and math.min(1, ramp.elapsed / ramp.seconds) or 1
    alpha = ramp.from + (ramp.to - ramp.from) * t
    if t < 1 then
        applyAlpha()
        return
    end
    ramp = nil
    if alpha <= 0 then
        element:destroy()
        element = nil
        alpha = 0
    else
        applyAlpha()
    end
end

return ScreenFade
