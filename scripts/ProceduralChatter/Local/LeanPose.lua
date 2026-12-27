






local core = require('openmw.core')
local selfActor = require('openmw.self')
local nearby = require('openmw.nearby')
local util = require('openmw.util')
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local anim = BehaviorControl.animation
local I = BehaviorControl.interfaces
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")

local LeanPose = {}

local WHOLE_BODY = 15
local COMBAT_EXIT_SECONDS = 0.25

local applied = nil
local pendingAck, finalSeq = nil, 0
local exit = nil

function LeanPose.groups(height)
    local base = "pcleanc" .. tostring(height)
    return base .. "_in", base .. "_hold", base .. "_out"
end

function LeanPose.isApplied(token)
    return applied ~= nil and (token == nil or applied.token == token)
end

function LeanPose.atFeet(hold)
    local LeanShape = require("scripts.ProceduralChatter.Shared.LeanShape")
    return SpatialIdentity.normalizeCellKey(selfActor.cell) == hold.cellKey
        and LeanShape.atFeet(selfActor.position, hold.feet)
end

function LeanPose.counterValid(hold, object)
    local obj = object or nearby.getObjectByFormId("FormId:" .. tostring(hold.objectId))
    if not (obj and obj:isValid() and obj.enabled)
        or SpatialIdentity.normalizeCellKey(obj.cell) ~= hold.cellKey then return false end
    local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
    local valid = FurnitureBakeCodec.workSpotObjectMatchesLive({ recordId = hold.recordId, position = hold.objectPos,
        yaw = hold.objectYaw, scale = hold.objectScale },
        { recordId = obj.recordId, position = obj.position, yaw = obj.rotation:getYaw(), scale = obj.scale })
    if not valid then return false end
    local WorkSpots = require("scripts.ProceduralChatter.Shared.WorkSpots")
    for _, row in ipairs(WorkSpots.objects(selfActor.cell) or {}) do
        if row.objectId == hold.objectId then
            local spot = row.spots[hold.spotIndex]

            local epsilon = 1e-7
            return spot ~= nil and math.abs(spot.x - hold.edge.x) < epsilon
                and math.abs(spot.y - hold.edge.y) < epsilon and math.abs(spot.yaw - hold.yaw) < epsilon
                and math.abs(spot.top - hold.top) < epsilon and math.abs(spot.floor - hold.floor) < epsilon, obj
        end
    end
    return false
end

function LeanPose.current()
    return applied
end

function LeanPose.set(record)
    applied = record
    applied.stage = applied.stage or "hold"
    local feet = record.feet
    require("scripts.ProceduralChatter.Local.PoseHold").acquire({ owner = "lean", mode = "stand",
        position = util.vector3(feet.x, feet.y, feet.z), yaw = record.yaw })
end

function LeanPose.setStage(stage)
    if applied then applied.stage = stage end
end


local outro

function LeanPose.setOutro(handler)
    outro = handler
    if handler then LeanPose.setStage("outro") end
end


function LeanPose.cutOutro()
    if not outro then return end
    local handler = outro
    outro = nil
    handler:_cutOutro()
end

function LeanPose.playOnce(group)
    I.AnimationController.playBlendedAnimation(group, {
        loops = 0, priority = anim.PRIORITY.Scripted, blendMask = WHOLE_BODY, autoDisable = false,
    })
end


function LeanPose.playHold()
    if not applied then return end
    local _, hold = LeanPose.groups(applied.height)
    if anim.isPlaying(selfActor, hold) then return end
    I.AnimationController.playBlendedAnimation(hold, {
        loops = 999, forceLoop = true, priority = anim.PRIORITY.Scripted, blendMask = WHOLE_BODY,
    })
end


function LeanPose.keepHold()
    if applied and applied.stage == "hold" then LeanPose.playHold() end
end


function LeanPose.cancelClips(height)
    height = height or (applied and applied.height)
    if not height then return end
    local into, hold, out = LeanPose.groups(height)
    anim.cancel(selfActor, into)
    anim.cancel(selfActor, hold)
    anim.cancel(selfActor, out)
end


function LeanPose.clear()
    LeanPose.cutOutro()
    LeanPose.cancelClips()
    if applied then LeanPose.releaseControls() end
    applied = nil
end

function LeanPose.releaseControls()
    require("scripts.ProceduralChatter.Local.PoseHold").release("lean")
end

local function yawOf(actor)
    local fwd = actor.rotation * require('openmw.util').vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

local function sendPose(token, operation, requestToken, x, y, z, yaw, final)
    if final then
        finalSeq = finalSeq + 1
        pendingAck = { token = token, operation = operation, requestToken = requestToken, finalId = finalSeq }
    end
    core.sendGlobalEvent("PC_LeanPoseApply", { npc = selfActor.object, npcId = selfActor.id, token = token,
        operation = operation, requestToken = requestToken, finalId = final and finalSeq or nil,
        position = { x = x, y = y, z = z }, yaw = yaw, final = final })
end



function LeanPose.combatExit()
    if not applied or exit then return end
    local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
    local hold = PCIntentStore.getKey(selfActor.id, "leanHold")
    local record = applied
    LeanPose.cutOutro()
    LeanPose.cancelClips()
    applied = nil
    if not hold or hold.token ~= record.token or not LeanPose.atFeet(record) then return end
    local to = record.entry or record.feet
    local from = selfActor.position
    local fromYaw = yawOf(selfActor)
    exit = { token = record.token, from = from, to = to, fromYaw = fromYaw, toYaw = record.yaw,
        walk = WalkLerp.begin(from, fromYaw, to, record.yaw, { maxRise = 64 }),
        startedAt = core.getSimulationTime() }
    return record.token
end

function LeanPose.onIntentDirty()
    if not (applied or exit) then return end
    local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
    local hold = PCIntentStore.getKey(selfActor.id, "leanHold")
    if applied and (not hold or hold.token ~= applied.token) then LeanPose.clear() end
    if exit and (not hold or hold.token ~= exit.token) then exit = nil end
end

function LeanPose.update(_dt)
    if outro then outro:_updateOutro(core.getSimulationTime()) end
    if not exit then return end
    if exit.sentAt then
        local ack = LeanPose.consumeAck(exit.token, "combat")
        if ack == nil and core.getSimulationTime() - exit.sentAt < 2 then return end
        core.sendGlobalEvent("PC_HTNIntentCompleted", { npcId = selfActor.id, key = "leanHold", token = exit.token,
            operation = "combat", reason = "left" })
        exit = nil
        return
    end
    local u = math.min(1, (core.getSimulationTime() - exit.startedAt) / COMBAT_EXIT_SECONDS)
    local x, y, z, yaw
    if exit.walk then
        x, y, z, yaw = WalkLerp.sample(exit.walk, u * exit.walk.duration)
    else
        local from, to = exit.from, exit.to
        x, y, z = from.x + (to.x - from.x) * u, from.y + (to.y - from.y) * u, from.z + (to.z - from.z) * u
        yaw = exit.fromYaw
    end
    local final = u >= 1
    sendPose(exit.token, "combat", nil, x, y, z, yaw, final)
    if final then exit.sentAt = core.getSimulationTime() end
end


function LeanPose.onPoseApplied(ev)
    local ack = pendingAck
    if ev and ack and ack.token == ev.token and ack.operation == ev.operation
        and ack.requestToken == ev.requestToken and ack.finalId == ev.finalId then
        ack.ok = ev.ok == true
    end
end


function LeanPose.consumeAck(token, operation, requestToken)
    local ack = pendingAck
    if not (ack and ack.token == token and ack.operation == operation and ack.requestToken == requestToken) then
        return nil
    end
    local ok = ack.ok
    if ok ~= nil then pendingAck = nil end
    return ok
end

LeanPose.sendPose = sendPose
LeanPose.yawOf = yawOf

function LeanPose.resetRuntimeState()
    applied, exit, pendingAck, outro = nil, nil, nil, nil
end

return LeanPose
