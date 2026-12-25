

local core = require('openmw.core')
local util = require('openmw.util')

local SeatPose = {}



local function seatedPoseXYZ(hx, hy, hz, facingYaw, zOffset, fwdOffset, animationOffset, rotationYaw, scale)
    scale = scale or 1.0
    local zOff = (zOffset or -36) * scale
    local fwdOff = (fwdOffset or -7) * scale
    local fx, fy = math.sin(facingYaw), math.cos(facingYaw)
    local x, y, z = hx + fx * fwdOff, hy + fy * fwdOff, hz + zOff

    if animationOffset then
        local rightOffset = (animationOffset.finalRightOffset or animationOffset.rightOffset or 0) * scale
        local forwardOffset = (animationOffset.finalForwardOffset or animationOffset.forwardOffset or 0) * scale
        local finalZOffset = (animationOffset.finalZOffset or animationOffset.zOffset or 0) * scale

        x, y = x + fy * rightOffset, y - fx * rightOffset
        x, y = x + fx * forwardOffset, y + fy * forwardOffset
        z = z + finalZOffset
    end



    local finalYaw
    if rotationYaw ~= nil then
        finalYaw = rotationYaw
    else
        finalYaw = facingYaw
        if animationOffset and animationOffset.yawOffset then
            finalYaw = finalYaw + (animationOffset.yawOffset * math.pi / 180)
        end
    end

    return x, y, z, finalYaw
end


function SeatPose.resolveSeatedPoseXYZ(seatData, visualAngle)
    if not seatData then return nil end
    local finalPos = seatData.finalPos
    if finalPos then
        return finalPos.x, finalPos.y, finalPos.z,
            visualAngle or seatData.finalYaw or seatData.facingYaw or 0
    end
    local hitPos = seatData.hitPos
    if not hitPos then return nil end



    local angle = visualAngle or SeatPose.getVisualBaseYaw(seatData)
    local x, y, z, yaw = seatedPoseXYZ(hitPos.x, hitPos.y, hitPos.z, seatData.facingYaw or 0,
        seatData.zOffset, seatData.fwdOffset, seatData.animationOffset, angle, seatData.scale)
    return x, y, z, yaw or visualAngle or 0
end

function SeatPose.resolveSeatedPose(seatData, visualAngle)
    local x, y, z, yaw = SeatPose.resolveSeatedPoseXYZ(seatData, visualAngle)
    if x == nil then return nil, nil end
    return util.vector3(x, y, z), yaw
end



local posePayload = {}



local HANDOFF_SECONDS = 1.0
local lastSent = {}

function SeatPose.continuingAngle(npcId, seatData)
    local sent = lastSent[npcId]
    local age = sent and core.getSimulationTime() - sent.at
    if sent and seatData and sent.stoolId == seatData.stoolId and sent.slotIndex == seatData.slotIndex
        and sent.track == seatData.authoredTrackToken
        and age >= 0 and age <= HANDOFF_SECONDS then
        return sent.angle
    end
    return SeatPose.getVisualBaseYaw(seatData)
end




local OFFSET_RATE = 8
local OFFSET_HOLD = 1.0
local OFFSET_STALE = 2.0
local offsets = {}

local function seatKey(seatData)
    return tostring(seatData.stoolId) .. ":" .. tostring(seatData.slotIndex)
end

function SeatPose.holdSeatOffset(npcId, seatData, lift, forward)
    local now = core.getSimulationTime()
    local key = seatKey(seatData)
    local o = offsets[npcId]
    if not o or o.seat ~= key or now - o.at > OFFSET_STALE then
        o = { seat = key, lift = 0, forward = 0, at = now }
        offsets[npcId] = o
    end
    o.toLift, o.toForward, o.heldAt = lift, forward, now
end


function SeatPose.seatOffset(npcId)
    local o = offsets[npcId]
    if not o then return 0, 0 end
    return o.lift, o.forward
end

local function stepOffset(npcId, seatData, now)
    local o = offsets[npcId]
    if not o then return 0, 0 end
    if o.seat ~= seatKey(seatData) or now - o.at > OFFSET_STALE then
        offsets[npcId] = nil
        return 0, 0
    end
    local toLift, toForward = 0, 0
    if o.heldAt and now - o.heldAt <= OFFSET_HOLD then toLift, toForward = o.toLift, o.toForward end
    local dl, df = toLift - o.lift, toForward - o.forward
    local dist = math.sqrt(dl * dl + df * df)
    local step = OFFSET_RATE * (now - o.at)
    if dist <= step then
        o.lift, o.forward = toLift, toForward
    elseif step > 0 then
        o.lift, o.forward = o.lift + dl * step / dist, o.forward + df * step / dist
    end
    o.at = now
    if o.lift == 0 and o.forward == 0 and toLift == 0 and toForward == 0 then offsets[npcId] = nil end
    return o.lift, o.forward
end

function SeatPose.sendSeatedPose(npcId, seatData, visualAngle, reason)
    local x, y, z, yaw = SeatPose.resolveSeatedPoseXYZ(seatData, visualAngle)
    if x == nil then return end
    local lift, forward = stepOffset(npcId, seatData, core.getSimulationTime())
    if lift ~= 0 or forward ~= 0 then
        local facing = seatData.facingYaw or SeatPose.getVisualBaseYaw(seatData)
        x, y, z = x + math.sin(facing) * forward, y + math.cos(facing) * forward, z + lift
    end
    if visualAngle ~= nil then
        local sent = lastSent[npcId]
        if not sent then sent = {}; lastSent[npcId] = sent end
        sent.angle, sent.at = visualAngle, core.getSimulationTime()
        sent.stoolId, sent.slotIndex, sent.track = seatData.stoolId, seatData.slotIndex, seatData.authoredTrackToken
    end
    posePayload.x, posePayload.y, posePayload.z = x, y, z
    posePayload.npcId = npcId
    posePayload.yaw = yaw
    posePayload.reason = reason or "idle"
    posePayload.setup = seatData.setup
    core.sendGlobalEvent("PC_HTNSeatPose", posePayload)
end

function SeatPose.applySeatedPoseOffsets(hitPos, facingYaw, zOffset, fwdOffset, animationOffset, rotationYaw, scale)
    local x, y, z, finalYaw = seatedPoseXYZ(hitPos.x, hitPos.y, hitPos.z, facingYaw,
        zOffset, fwdOffset, animationOffset, rotationYaw, scale)
    return util.vector3(x, y, z), finalYaw
end

function SeatPose.getVisualBaseYaw(seatData)
    if not seatData then return 0 end
    if seatData.finalYaw ~= nil then return seatData.finalYaw end
    local base = seatData.facingYaw or 0
    local animOffset = seatData.animationOffset
    if animOffset and animOffset.yawOffset then
        base = base + (animOffset.yawOffset * math.pi / 180)
    end
    return base
end

function SeatPose.lerpAngle(a, b, t)
    return a + SeatPose.angleDelta(a, b) * t
end

function SeatPose.angleDelta(fromAngle, toAngle)
    local diff = (toAngle or 0) - (fromAngle or 0)
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end

function SeatPose.angleNear(a, b, epsilon)
    return math.abs(SeatPose.angleDelta(a, b)) <= (epsilon or 0.08)
end

function SeatPose.clampAngleDelta(delta, maxAbs)
    while delta > math.pi do delta = delta - 2 * math.pi end
    while delta < -math.pi do delta = delta + 2 * math.pi end
    if delta > maxAbs then return maxAbs end
    if delta < -maxAbs then return -maxAbs end
    return delta
end

function SeatPose.computeCappedConversationAngle(baseAngle, partnerAngle, rotationMode)
    local angleDelta = SeatPose.angleDelta(baseAngle, partnerAngle)

    if rotationMode == "free" then
        return partnerAngle
    elseif rotationMode == "cap35" then
        return baseAngle + SeatPose.clampAngleDelta(angleDelta, math.rad(35))
    elseif rotationMode == "cap10" then
        return baseAngle + SeatPose.clampAngleDelta(angleDelta, math.rad(10))
    end
    return partnerAngle
end



function SeatPose.capSequenceAngle(seatData, targetYaw)
    local mode = seatData.rotationMode
    if mode ~= 'free' and mode ~= 'cap35' and mode ~= 'cap10' then
        local seatType = seatData.seatType
        local recordId = string.lower(tostring(seatData.stoolRecordId or ''))
        mode = (seatType == 'stool' or seatType == 'barstool'
            or (not seatType and recordId:find('stool', 1, true))) and 'free' or 'cap10'
    end
    return SeatPose.computeCappedConversationAngle(
        SeatPose.getVisualBaseYaw(seatData), targetYaw, mode)
end



function SeatPose.capConversationAngle(seatData, targetYaw, requestedMode)
    local seatType = seatData.seatType
    local recordId = string.lower(tostring(seatData.stoolRecordId or ''))
    local backed = seatType == 'backed_chair' or seatType == 'single_seat_bench'
        or seatType == 'bench' or (not seatType and recordId:find('chair', 1, true))
    local mode = requestedMode
    if backed and mode ~= 'cap10' and mode ~= 'cap35' then mode = 'cap10' end
    if mode ~= 'free' and mode ~= 'cap10' and mode ~= 'cap35' then
        return SeatPose.capSequenceAngle(seatData, targetYaw)
    end
    return SeatPose.computeCappedConversationAngle(SeatPose.getVisualBaseYaw(seatData), targetYaw, mode)
end

return SeatPose
