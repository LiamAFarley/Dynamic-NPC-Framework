


local core = require('openmw.core')
local util = require('openmw.util')
local selfActor = require('openmw.self')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local Bridge = require('scripts.ProceduralChatter.State.HTN.HTNActivityBridge')
local Store = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local EngineSimulation = require('scripts.ProceduralChatter.Local.EngineSimulation')

local ArrivalTurn = {}
local owners = {
    'journeyWalk',
    'hostile', 'waitWrapUp', 'wakeRequest', 'assignedBed', 'assignedSeat',
    'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk',
    'pendingExteriorTravel', 'convPartner', 'convReturn',
    'sequenceAction', 'seatedSequence', 'sequenceReturn',
}

local function copy(value)
    if type(value) ~= 'table' then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end

local function same(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= 'table' then return a == b end
    for key, value in pairs(a) do if not same(value, b[key]) then return false end end
    for key in pairs(b) do if a[key] == nil then return false end end
    return true
end

function ArrivalTurn.captureOwner(ctx, key)
    return { key = key, value = copy(ctx.intent[key]) }
end



function ArrivalTurn.sameOwner(owner)
    return owner ~= nil and owner.value ~= nil
        and same(owner.value, Store.getKey(selfActor.id, owner.key))
end

function ArrivalTurn.hasConflict(ownKey)
    local intent = Store.get(selfActor.id)
    for _, key in ipairs(owners) do
        if key ~= ownKey and intent[key] ~= nil then return true, key end
    end
    local state = NPCState.get(selfActor.id)
    return state == 'hostile' or state == 'sleeping' or state == 'pending_sleep'
        or (state == 'waking' and ownKey ~= 'wakeRequest'), state
end

function ArrivalTurn.owns(ctx, owner)
    return ArrivalTurn.sameOwner(owner) and not ArrivalTurn.hasConflict(owner.key)
end



local function yawError(yaw)
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local diff = yaw - math.atan2(fwd.x, fwd.y)
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end

function ArrivalTurn.begin(yaw)
    ai.removePackages('Travel')
    ai.removePackages('Wander')
    Bridge.clearTargetedTravel()
    ArrivalTurn.stop()
    return { yaw = tonumber(yaw), startedAt = core.getSimulationTime() }
end


function ArrivalTurn.update(turn)
    if not selfActor:isValid() then return false end
    if turn.yaw == nil then
        turn.orientationSkipped = true
        ArrivalTurn.stop()
        return true
    end
    local residual = yawError(turn.yaw)
    turn.yawResidualDeg = math.deg(residual)
    if math.abs(residual) <= math.rad(10) then
        ArrivalTurn.stop()
        return true
    end
    if EngineSimulation.isFrozen() then
        EngineSimulation.snapYaw(turn.yaw)
        turn.snapped = true
        ArrivalTurn.stop()
        return true
    end
    if core.getSimulationTime() - turn.startedAt >= 5 then
        turn.orientationTimedOut = true
        ArrivalTurn.stop()
        return true
    end
    return false
end

function ArrivalTurn.visuals(ctx, owner, turn, dt)
    if not turn or not ArrivalTurn.owns(ctx, owner) or not selfActor:isValid() then
        ArrivalTurn.stop()
        return
    end
    if turn.yaw == nil then
        ArrivalTurn.stop()
        return
    end
    local maxDelta = 5.0 * (tonumber(dt) or 0)
    selfActor.controls.yawChange = util.clamp(yawError(turn.yaw), -maxDelta, maxDelta)
end

function ArrivalTurn.stop()
    selfActor.controls.yawChange = 0
end

return ArrivalTurn
