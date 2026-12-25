


local SleepPoseGuard = require('scripts.ProceduralChatter.Sleep.SleepPoseGuard')
local core = require('openmw.core')
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local util                 = require('openmw.util')
local NPCState             = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore        = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils                = require("scripts.ProceduralChatter.Shared.Utils")
local PCLog                = require("scripts.ProceduralChatter.Shared.PCLog")
local FurnitureRegistry    = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local BedRegistry          = require("scripts.ProceduralChatter.Sleep.BedRegistry")
local SleepState           = require("scripts.ProceduralChatter.Sleep.State")

return function(SleepManager)
    local SleepPoseBridge = {}

    local BedRecovery = require('scripts.ProceduralChatter.Sleep.BedRecovery')



    local function claimIntentSlot(bed, npcId)
        local claim = PCIntentStore.getKey(npcId, "assignedBed")
        local slotIndex = claim and tonumber(claim.slotIndex)
        if slotIndex then return FurnitureRegistry.claimSlotIndex(bed, npcId, slotIndex) end
        return FurnitureRegistry.transferPcClaim(bed, npcId)
    end

    function SleepPoseBridge.onHTNBedPose(ev)
        if ev and Block.isBlocked(ev.npcId) then return end
        if not ev or not ev.npcId or not ev.position then return end
        if SleepPoseGuard.movementOwns(ev.npcId) then return end

        if SleepState.pendingStandClaims[ev.npcId] then return end


        if SleepState.wakingNpcs[ev.npcId] or NPCState.get(ev.npcId) == "waking" then
            return
        end






        if PCIntentStore.hasKey(ev.npcId, "convReturn") then return end
        local inDialogue = PCIntentStore.hasKey(ev.npcId, "convPartner")
        local data = SleepState.bedNpcs[ev.npcId]
        if not data then



            if inDialogue then return end





            local freshNpc, freshBed = BedRecovery.acceptPoseRefresh(ev.npcId, ev.actor, nil)
                if freshNpc and freshBed then
                    BedRegistry.ensureBedRegistered(freshBed)
                    if not claimIntentSlot(freshBed, ev.npcId) then return end


                    local claim = PCIntentStore.getKey(ev.npcId, "assignedBed") or {}
                    local function vec(t) return t and util.vector3(t.x, t.y, t.z) or nil end
                    data = {
                        npc = freshNpc,
                        bed = freshBed,
                        preSleepPos = vec(claim.exitPos),
                        preSleepRot = claim.exitPos and util.transform.rotateZ(claim.exitPos.yaw or 0),
                        preActivityPosition = vec(claim.preActivityPos),
                        wakeToWander = claim.wakeToWander,
                    }
                    SleepState.bedNpcs[ev.npcId] = data
                else
                    return
                end
            else






            if ev.reason ~= "lerp" and ev.reason ~= "teleport" then
                local claim = FurnitureRegistry.findByNpc(ev.npcId)
                local bed = data.bed and Utils.isObjValid(data.bed) and data.bed or nil
                local intent = PCIntentStore.getKey(ev.npcId, "assignedBed")
                local wantedSlot = intent and tonumber(intent.slotIndex)
                if not claim or not bed or claim.obj ~= bed
                    or (wantedSlot and claim.slotIndex ~= wantedSlot) then





                    local freshNpc, freshBed = BedRecovery.acceptPoseRefresh(ev.npcId, ev.actor, data)
                    if freshNpc and freshBed then
                        data.npc = freshNpc
                        data.bed = freshBed


                        BedRegistry.ensureBedRegistered(freshBed)
                        if not claimIntentSlot(freshBed, ev.npcId) then



                            SleepState.bedPoseNoClaimLogged = SleepState.bedPoseNoClaimLogged or {}
                            if not SleepState.bedPoseNoClaimLogged[ev.npcId] then
                                SleepState.bedPoseNoClaimLogged[ev.npcId] = true
                                PCLog.debug("[SleepManager] HTN bed pose refresh without claim npcId=%s reason=%s",
                                    tostring(ev.npcId), tostring(ev.reason))
                            end
                        else
                            if SleepState.bedPoseNoClaimLogged then
                                SleepState.bedPoseNoClaimLogged[ev.npcId] = nil
                            end
                        end
                    else




                        return
                    end
                end
            end
        end

        local npc = Utils.resolveActorHandle(ev.actor or data.npc, ev.npcId)
        if not npc then
            PCLog.warn("[SleepManager] HTN bed pose ignored npcId=%s reason=%s (actor unavailable)",
                tostring(ev.npcId), tostring(ev.reason))
            return
        end
        data.npc = npc

        local pos = util.vector3(ev.position.x, ev.position.y, ev.position.z)
        local yaw = ev.yaw or 0




        local ok, err = Utils.tryTeleport(npc, npc.cell, pos, {
            rotation = util.transform.rotateZ(yaw),
            onGround = false,
        })
        if not ok then
            if Utils.isTeleportInFlight(err) then
                data.pendingPose = { position = pos, yaw = yaw, reason = ev.reason }
                return
            end
            PCLog.warn("[SleepManager] HTN bed pose failed npc=%s reason=%s pos=%s err=%s",
                tostring(npc.recordId), tostring(ev.reason), tostring(pos), tostring(err))
            return
        end

        local routineBedReasons = { idle = true, settle = true, lerp = true }
        if not routineBedReasons[ev.reason] then
            PCLog.debug("[SleepManager] HTN bed pose applied npc=%s reason=%s pos=%s yaw=%.3f",
                tostring(npc.recordId), tostring(ev.reason), tostring(pos), yaw)
        end

        data.currentPosition = pos
        data.currentRotation = util.transform.rotateZ(yaw)
        if ev.reason == "lerp_final" or ev.reason == "idle" or ev.reason == "teleport"
            or ev.reason == "drift_recovery" or ev.reason == "recovery" or ev.reason == "initial" then
            data.seatedPosition = pos
            data.seatedRotation = data.currentRotation
        end









        local settledBedReasons = {
            lerp_final = true,
            idle = true,
            drift_recovery = true,
            recovery = true,
            initial = true,
        }
        if settledBedReasons[ev.reason] then
            local s = NPCState.get(ev.npcId)
            local postureOwnedElsewhere = s == "conversation" or s == "pending_conversation"
                or s == "sequence"
                or s == "hostile" or s == "combat"
            if s ~= "sleeping" and not postureOwnedElsewhere then
                NPCState.set(ev.npcId, "sleeping")
            end
        end
    end

    function SleepPoseBridge.onHTNWakePose(ev)
        if not ev or not ev.npcId or not ev.position then return end
        local npc = Utils.resolveActorHandle(ev.actor, ev.npcId)
        if not npc then
            PCLog.warn("[SleepManager] HTN wake pose ignored npcId=%s reason=%s (actor unavailable)",
                tostring(ev.npcId), tostring(ev.reason))
            return
        end

        if not SleepPoseGuard.wake(npc, ev, false) then return end
        SleepState.pendingWakePoses[ev.npcId] = nil
        local pos = util.vector3(ev.position.x, ev.position.y, ev.position.z)
        local opts = nil
        if ev.yaw ~= nil then
            opts = { rotation = util.transform.rotateZ(ev.yaw) }
        end
        local ok, err = Utils.tryTeleport(npc, npc.cell, pos, opts)
        if not ok then
            if Utils.isTeleportInFlight(err) then
                SleepState.pendingWakePoses = SleepState.pendingWakePoses or {}
                SleepState.pendingWakePoses[ev.npcId] = {
                    actor = ev.actor,
                    position = pos,
                    yaw = ev.yaw,
                    reason = ev.reason,
                    cellKey = ev.cellKey,
                    wakeToken = ev.wakeToken,
                    bedId = ev.bedId,
                    claimGameTime = ev.claimGameTime,
                    deadline = core.getSimulationTime() + 1.0,
                }
                return
            end
            PCLog.warn("[SleepManager] HTN wake pose failed npc=%s reason=%s pos=%s err=%s",
                tostring(npc.recordId), tostring(ev.reason), tostring(pos), tostring(err))
            return
        end

        if ev.reason ~= "wake_lerp" then
            PCLog.debug("[SleepManager] HTN wake pose applied npc=%s reason=%s pos=%s",
                tostring(npc.recordId), tostring(ev.reason), tostring(pos))
        end
    end


    return SleepPoseBridge
end
