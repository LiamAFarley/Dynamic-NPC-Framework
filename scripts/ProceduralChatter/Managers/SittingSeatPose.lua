

local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local core = require('openmw.core')
local util = require('openmw.util')
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local SittingSeatRecovery = require("scripts.ProceduralChatter.Managers.SittingSeatRecovery")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")

return function(SittingGlobal, runtime)
    local heldSeats = runtime.heldSeats
    local seatPoseRetryAt = runtime.seatPoseRetryAt
    local chairMotion = runtime.chairMotion
    local clipExits = runtime.clipExits
    local assignedNpcs = SittingState.assignedNpcs
    local pendingStandTeleports = SittingState.pendingStandTeleports
    local SEAT_POSE_RETRY_COOLDOWN = 0.5

    local seatTeleportOpts = { onGround = false }
    local lockReasons = {
        lerp_final = true,
        idle = true,
        conversation = true,
        seated_activity_overlay = true,
        seated_sequence = true,
        drift_recovery = true,
        recovery = true,
        initial = true,
    }


    local sittingStateReasons = {
        lerp_final = true,
        idle = true,
        drift_recovery = true,
        recovery = true,
        initial = true,
    }

    function SittingGlobal.onHTNSeatPose(ev)
        if ev and Block.isBlocked(ev.npcId) then return end
        if not ev or not ev.npcId then return end

        local px, py, pz = ev.x, ev.y, ev.z
        local nested = ev.position
        if px == nil and nested then px, py, pz = nested.x, nested.y, nested.z end
        if px == nil then return end


        local exiting = clipExits[ev.npcId]
        if exiting then
            local exitReason = exiting.authored and "exit_lerp" or "exit_clip"
            if ev.reason ~= exitReason or ev.token ~= exiting.token then return end
            if not Utils.isGameObjectValid(exiting.npc) then return end
            if exiting.authored and (NPCState.currentCellNameForProfile(exiting.npc) ~= exiting.cellKey
                or assignedNpcs[ev.npcId] ~= exiting.data) then return end
            seatTeleportOpts.rotation = util.transform.rotateZ(ev.yaw)
            if Utils.tryTeleport(exiting.npc, exiting.npc.cell, util.vector3(px, py, pz), seatTeleportOpts)
                and (ev.chairX or ev.chairHome) then
                chairMotion.onSeatPose(ev, exiting.data.stool)
            end
            return
        end
        if ev.reason == "exit_clip" or ev.reason == "exit_lerp" then return end



        if ScheduleConfig.SITTING_GLOBAL_ENABLED == false then return end
        if heldSeats[ev.npcId] or pendingStandTeleports[ev.npcId] then
            return
        end






        if PCIntentStore.hasKey(ev.npcId, "convReturn") then return end
        local inDialogue = PCIntentStore.hasKey(ev.npcId, "convPartner")
        local data = assignedNpcs[ev.npcId]
        if data and data.authoredTrackToken and ev.reason ~= "exit_lerp" then
            local exiting = PCIntentStore.getKey(ev.npcId, "assignedSeat")
            if exiting and exiting.exitRequested then return end
        end
        if not data then
            local seatIntent = PCIntentStore.getKey(ev.npcId, "assignedSeat")
            if not seatIntent then
                return
            end


            if inDialogue then return end







            if seatIntent.authoredTrackToken then
                local npc = Utils.resolveActorHandle(nil, ev.npcId)
                if not (npc and Utils.isObjValid(npc)) then return end
                data = { npc = npc, position = util.vector3(
                    seatIntent.finalPos.x, seatIntent.finalPos.y, seatIntent.finalPos.z),
                    visualAngle = seatIntent.finalYaw, animationId = seatIntent.animationId,
                    authoredTrackToken = seatIntent.authoredTrackToken }
                assignedNpcs[ev.npcId] = data
            else
                data = SittingSeatRecovery.rebindAssignedSeatIntentByNpcId(ev.npcId)
            end
        end
        if not data or not Utils.isGameObjectValid(data.npc) then return end
        if (data.setup or ev.setup)
            and not require("scripts.ProceduralChatter.Managers.PoseSetup").matches(data.setup, ev.setup) then return end


        local pos = data.posePosition
        if not pos or data.poseX ~= px or data.poseY ~= py or data.poseZ ~= pz then
            pos = util.vector3(px, py, pz)
            data.posePosition, data.poseX, data.poseY, data.poseZ = pos, px, py, pz
        end
        local yaw = ev.yaw or data.visualAngle or data.facingYaw or 0
        local reason = ev.reason or "htn"


        if lockReasons[reason] then
            data.seatedLocked = true
        end

        local currentState = NPCState.get(ev.npcId)
        local postureStateOwnedElsewhere = currentState == "conversation"
            or currentState == "pending_conversation"
            or currentState == "sequence"
        if sittingStateReasons[reason] and currentState ~= "sitting"
            and not postureStateOwnedElsewhere then
            NPCState.set(ev.npcId, "sitting")
            require('scripts.ProceduralChatter.Chooser.Endings').ended(ev.npcId, "sat_down")
        end

        local now = core.getSimulationTime()
        if data.poseRotationYaw ~= yaw then
            data.poseRotation = util.transform.rotateZ(yaw)
            data.poseRotationYaw = yaw
        end
        seatTeleportOpts.rotation = data.poseRotation
        local ok, err = Utils.tryTeleport(data.npc, data.npc.cell, pos, seatTeleportOpts)
        if not ok then
            local retryAt = seatPoseRetryAt[ev.npcId] or 0
            if now < retryAt then return end



            seatPoseRetryAt[ev.npcId] = now + SEAT_POSE_RETRY_COOLDOWN
            if Utils.isTeleportInFlight(err) then


                return
            end
            SittingLog.warn("[SittingGlobal] HTN seat pose failed npc=%s reason=%s err=%s",
                tostring(data.npc.recordId), tostring(ev.reason), tostring(err))
            return
        end
        seatPoseRetryAt[ev.npcId] = nil
        if ev.chairX or ev.chairHome then chairMotion.onSeatPose(ev, data.stool) end

        data.position = pos
        data.visualAngle = yaw
        data.lastSeatPoseAt = SittingState.sittingTime
        if reason == "idle" and not data.idleAt then data.idleAt = now end





        if reason == "idle" and data.sequenceRunId
            and tostring(data.sequenceOccupiedGeneration) ~= tostring(data.sequenceDispatchGeneration) then
            data.sequenceOccupiedGeneration = data.sequenceDispatchGeneration
            core.sendGlobalEvent("PC_SequenceSeatOccupied", {
                runId = data.sequenceRunId,
                roleId = data.sequenceRoleId,
                actionId = data.sequenceStageId,
                dispatchGeneration = data.sequenceDispatchGeneration,
                npcId = ev.npcId,


                stoolId = data.stool and tostring(data.stool.id) or nil,
                slotIndex = data.slotIndex,
            })
        end
        local setup = data.setup
        if reason == "idle" and setup and data.setupReported ~= setup.generation then
            data.setupReported = setup.generation
            core.sendGlobalEvent("PC_PoseSetupSeated", {
                runId = setup.runId, roleId = setup.roleId,
                generation = setup.generation, npcId = ev.npcId,
                stoolId = data.stool and tostring(data.stool.id) or nil, slotIndex = data.slotIndex,
            })
        end
    end


    return {}
end
