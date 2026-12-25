






local util = require('openmw.util')

local HTNActivityBridge = {}


local preActivityPos = nil
local preActivityRot = nil
local preActivitySource = nil
local returnAnchorRegistrar = nil
local suppressHelloFn = nil
local restoreHelloFn = nil
local pinHelloFn = nil
local maintainHelloFn = nil
local armTargetedTravelFn = nil
local clearTargetedTravelFn = nil
local targetedTravelStatusFn = nil
local restorePostActivityWanderFn = nil

local function toVec3(t)
    if not t then return nil end
    if t.x and t.y and t.z then
        return util.vector3(t.x, t.y, t.z)
    end
    return t
end

function HTNActivityBridge.getPreActivityPos()
    return preActivityPos
end

function HTNActivityBridge.setPreActivityPos(pos, rot, source)
    preActivityPos = toVec3(pos)
    preActivityRot = rot
    preActivitySource = source
end

function HTNActivityBridge.clearPreActivityPos()
    preActivityPos = nil
    preActivityRot = nil
    preActivitySource = nil
end





function HTNActivityBridge.resolveReturnAnchor(npc, intent)
    if preActivityPos then return preActivityPos, preActivityRot, preActivitySource or "capture" end
    local stored = intent and intent.preActivityPos
    if stored and (stored.cellKey == nil
            or require("scripts.ProceduralChatter.State.NPCState").nativeOriginMatchesCurrent(stored.cellKey, npc)) then
        return toVec3(stored), tonumber(stored.yaw), stored.source or "capture"
    end
    return require("scripts.ProceduralChatter.Shared.ReturnAnchor").resolve(npc)
end

function HTNActivityBridge.setReturnAnchorRegistrar(fn)
    returnAnchorRegistrar = fn
end


function HTNActivityBridge.captureReturnAnchor()
    if returnAnchorRegistrar then
        returnAnchorRegistrar()
        return preActivityPos ~= nil
    end
    return false
end

function HTNActivityBridge.setHelloRegistrars(suppressFn, restoreFn, pinFn, maintainFn)
    suppressHelloFn = suppressFn
    restoreHelloFn = restoreFn
    pinHelloFn = pinFn
    maintainHelloFn = maintainFn
end

function HTNActivityBridge.suppressHello()
    if suppressHelloFn then suppressHelloFn() end
end

function HTNActivityBridge.restoreHello()
    if restoreHelloFn then restoreHelloFn() end
end



function HTNActivityBridge.pinHello()
    if pinHelloFn then
        return pinHelloFn() == true
    end
    if suppressHelloFn then
        suppressHelloFn()
        return true
    end
    return false
end

function HTNActivityBridge.maintainHello(latch)
    if maintainHelloFn then
        return maintainHelloFn(latch)
    end
    return latch
end

function HTNActivityBridge.setTargetedTravelRegistrars(armFn, clearFn, statusFn)
    armTargetedTravelFn = armFn
    clearTargetedTravelFn = clearFn
    targetedTravelStatusFn = statusFn
end

function HTNActivityBridge.setPostActivityWanderRestorer(fn)
    restorePostActivityWanderFn = fn
end



function HTNActivityBridge.armTargetedTravel(target, label, stopDist, opts)
    if armTargetedTravelFn and target then
        armTargetedTravelFn(target, label, stopDist, opts)
    end
end

function HTNActivityBridge.clearTargetedTravel()
    if clearTargetedTravelFn then clearTargetedTravelFn() end
end



function HTNActivityBridge.getTargetedTravelStatus()
    return targetedTravelStatusFn and targetedTravelStatusFn() or nil
end

function HTNActivityBridge.restorePostActivityWander()
    if restorePostActivityWanderFn then restorePostActivityWanderFn() end
end

return HTNActivityBridge
