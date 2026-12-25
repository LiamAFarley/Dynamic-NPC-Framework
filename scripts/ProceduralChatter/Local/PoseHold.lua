



local self = require('openmw.self')
local NPCCommon = require("scripts.ProceduralChatter.Local.NPCCommon")

local PoseHold = {}

local hold = {
    owners = {},
    ownerCount = 0,
    mode = nil,
    position = nil,
    yaw = nil,
    scale = 1.0,
    elapsed = 0,
    stableFrames = 0,
    settled = false,
    lastSyncPos = nil,
    lastSyncYaw = nil,
    allowYawControl = false,
}

local function resetSettle()
    hold.elapsed = 0
    hold.stableFrames = 0
    hold.settled = false
end

function PoseHold.acquire(opts)
    opts = opts or {}
    local owner = opts.owner or "unknown"
    if not hold.owners[owner] then
        hold.owners[owner] = true
        hold.ownerCount = hold.ownerCount + 1
        if hold.ownerCount == 1 then
            NPCCommon.acquirePoseSuppression(opts.mode)
            resetSettle()
        end
    end

    hold.mode = opts.mode or hold.mode
    hold.position = opts.position or hold.position
    hold.yaw = opts.yaw or hold.yaw
    hold.scale = opts.scale or hold.scale or 1.0
    hold.animationId = opts.animationId or hold.animationId
    if opts.allowYawControl ~= nil then
        hold.allowYawControl = opts.allowYawControl == true
    end
    if not hold.lastSyncPos and hold.position then hold.lastSyncPos = hold.position end
    if hold.lastSyncYaw == nil and hold.yaw ~= nil then hold.lastSyncYaw = hold.yaw end
end

function PoseHold.release(owner)
    if owner and hold.owners[owner] then
        hold.owners[owner] = nil
        hold.ownerCount = hold.ownerCount - 1
    end
    if hold.ownerCount <= 0 then
        hold.owners = {}
        hold.ownerCount = 0
        hold.mode = nil
        hold.position = nil
        hold.yaw = nil
        hold.lastSyncPos = nil
        hold.lastSyncYaw = nil
        hold.allowYawControl = false
        resetSettle()
        NPCCommon.releasePoseSuppression()
    end
end

function PoseHold.releaseAll()
    if hold.ownerCount > 0 then
        NPCCommon.releaseAllPoseSuppression()
    end
    hold.owners = {}
    hold.ownerCount = 0
    hold.mode = nil
    hold.position = nil
    hold.yaw = nil
    hold.lastSyncPos = nil
    hold.lastSyncYaw = nil
    hold.allowYawControl = false
    resetSettle()
end


function PoseHold.resetRuntimeState()
    hold.owners, hold.ownerCount = {}, 0
    hold.mode, hold.position, hold.yaw, hold.animationId = nil, nil, nil, nil
    hold.lastSyncPos, hold.lastSyncYaw = nil, nil
    hold.allowYawControl = false
    hold.scale = 1.0
    resetSettle()
end

function PoseHold.isHeld()
    return hold.ownerCount > 0
end

function PoseHold.isSettled()
    return hold.ownerCount > 0 and hold.settled == true
end

function PoseHold.getRefcount()
    return hold.ownerCount
end

function PoseHold.applyControls(_dt)
    if hold.ownerCount <= 0 then return end
    self.controls.movement = 0
    self.controls.sideMovement = 0
    if not hold.allowYawControl then
        self.controls.yawChange = 0
    end
end

function PoseHold.noteSynced(pos, yaw)
    hold.lastSyncPos = pos or hold.lastSyncPos
    hold.lastSyncYaw = yaw or hold.lastSyncYaw
end

return PoseHold
