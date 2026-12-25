





local world = require('openmw.world')
local util = require('openmw.util')
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")

local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingCalibration = {}
local testActors = {}

local function guard()
    if not ScheduleConfig.DEBUG_MODE then
        print("[SittingCalibration] DEBUG_MODE is required")
        return false
    end
    return true
end



function SittingCalibration.spawnTestActor(cell, position, recordId)
    if not guard() then return nil end
    if not cell or not position then return nil end
    recordId = recordId or "chargen_test"
    local actor = world.createObject(recordId, 1)
    if actor and cell and position then
        actor:teleport(cell, position)
    end
    if actor then
        testActors[tostring(actor.id)] = true
        local rid = actor.recordId or ""
        print(string.format("[SittingCalibration] Spawned test actor %s at %s", tostring(rid),
            tostring(position)))
    else
        print(string.format("[SittingCalibration] Failed to spawn test actor record=%s", tostring(recordId)))
    end
    return actor
end


function SittingCalibration.forceSit(actor, furniture)
    if not guard() then return false end
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false end
    if not Utils.isObjValid(actor) or not Utils.isObjValid(furniture) then
        print("[SittingCalibration] forceSit requires actor and furniture")
        return false
    end
    local rid = furniture.recordId or ""
    local yaw = furniture.rotation:getYaw()
    local finalPos = util.vector3(furniture.position.x, furniture.position.y, furniture.position.z)
    local approachPos = SittingSeatUtils.tableToVec3(actor.position) or finalPos

    if not SittingSeatUtils.ensureSeatRegistered(furniture) then return false end
    local slot = FurnitureRegistry.claimSlot(furniture, actor.id)
    if not slot then return false end
    local written = SittingSeatUtils.writeAssignedSeatIntent(actor, furniture, slot.index, {
        hitPos = finalPos,
        finalPos = finalPos,
        finalYaw = yaw,
        approachPos = approachPos,
        exitPos = approachPos,
        facingYaw = yaw,
        zOffset = -36,
        fwdOffset = -7,
        animationId = "pcdbssit5",
        seatType = SittingSeatUtils.inferSeatType(furniture, {}),
        rotationMode = "free",
        scale = 1.0,
    })

    if not written then
        FurnitureRegistry.releaseByNpc(actor.id)
        return false
    end
    SittingState.assignedNpcs[actor.id] = { npc = actor, stool = furniture,
        position = finalPos, exitPos = approachPos, approachPos = approachPos,
        slotIndex = slot.index, visualAngle = yaw, animationId = "pcdbssit5",
        npcStandingRot = actor.rotation }
    actor:sendEvent("PC_CaptureNativeWanderIntent", {})
    actor:sendEvent("PC_ClearWander", {})
    actor:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
    print(string.format("[SittingCalibration] Forced sit for %s on %s", tostring(actor.recordId), tostring(rid)))
    return true
end


function SittingCalibration.exportFix(object, offset, yaw)
    if not guard() then return end
    if not Utils.isObjValid(object) then return nil end
    local rid = object.recordId or ""
    local ox = offset and offset.x or 0
    local oy = offset and offset.y or 0
    local oz = offset and offset.z or 0
    local yawDeg = (yaw or 0) * 180 / math.pi
    local header = "ProfileID\tRecordID\tSeatType\tWidthOffset\tDepthOffset\tHeightOffset\tYawOffset\tFinalForwardOffset\tFinalZOffset"
    local row = string.format("calibration_%s\t%s\t%s\t%.2f\t%.2f\t%.2f\t%.2f\t0\t0",
        rid, rid, SittingSeatUtils.inferSeatType(object, {}), ox, oy, oz, yawDeg)
    print(header .. "\n" .. row)
    return header .. "\n" .. row
end


function SittingCalibration.despawnTestActor(actor)
    if not guard() or not Utils.isObjValid(actor) or not testActors[tostring(actor.id)] then return false end
    require("scripts.ProceduralChatter.Managers.SittingGlobal").forceRelease(actor.id)
    testActors[tostring(actor.id)] = nil
    actor:remove()
    return true
end

return SittingCalibration
