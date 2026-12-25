

local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local core = require('openmw.core')
local util = require('openmw.util')
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local world
local SpatialBakeStore = nil
local function seatBakeStore()
    if not SpatialBakeStore then
        SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
    end
    return SpatialBakeStore
end


local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")

return function(SittingGlobal, runtime)
    local assignedNpcs = SittingState.assignedNpcs





    local function populateBackgroundSeatLive(actor, stool, placement, reservedSlot, placementKey, candidateId)
        local final = placement.final or {}
        local finalPos = final.position or placement.hitPos
        if not (finalPos and finalPos.x and finalPos.y and finalPos.z) then return end
        local finalPosVec = util.vector3(finalPos.x, finalPos.y, finalPos.z)
        local facingYaw = SittingSeatUtils.yawFromVecOrNum(placement.facing)
        local facingVec = placement.facing
        if facingVec and facingVec.x then
            facingVec = util.vector3(facingVec.x, facingVec.y, facingVec.z)
        else
            facingVec = SittingSeatUtils.angleToForward(facingYaw or 0)
        end
        local function toVec(t)
            if not t then return nil end
            return util.vector3(t.x, t.y, t.z)
        end
        local approachVec = nil
        if placement.winner and placement.winner.candidateId and type(placement.fan) == "table" then
            for i = 1, #placement.fan do
                local member = placement.fan[i]
                if member.id == placement.winner.candidateId then
                    approachVec = toVec(member.approachPos)
                    break
                end
            end
        end
        local exitVec = toVec(placement.exit)
        approachVec = approachVec or exitVec
        assignedNpcs[actor.id] = {
            npc = actor,
            stool = stool,
            since = core.getSimulationTime(),
            stoolRecordId = placement.object and placement.object.recordId or "",
            seatType = placement.seatType,
            zOffset = placement.zOffset,
            fwdOffset = placement.fwdOffset,
            animationId = final.animationId,
            animationOffset = final.animationOffset,
            position = finalPosVec,
            visualAngle = final.yaw or facingYaw or 0,
            exitPos = exitVec,
            approachPos = approachVec,
            facingDirection = facingVec,
            facingYaw = facingYaw,
            slotIndex = reservedSlot.index,
            npcStandingPos = exitVec,
            npcStandingRot = actor.rotation,
            placementKey = placementKey,
            candidateId = candidateId,
        }
        FurnitureRegistry.fillSlot(stool, actor.id, finalPosVec, facingVec)
        FurnitureRegistry.recordExitPos(stool, actor.id, exitVec or approachVec, actor.rotation)
    end







    function SittingGlobal.checkBakedSeatConflicts(npcId, objectId, slotIndex, opts)
        opts = opts or {}
        local durable = SittingSeatUtils.findDurableFurnitureConflict(
            npcId, objectId, tonumber(slotIndex), opts.roster)
        if durable then return "durable_conflict:" .. durable end
        local liveOwner, liveReason = SittingSeatUtils.findLiveFurnitureOwner(
            objectId, npcId, tonumber(slotIndex))
        if liveOwner then return "live_conflict:" .. liveOwner end
        if liveReason then return liveReason end
        return nil
    end


























    function SittingGlobal.claimBakedSeatForBackground(npcId, placementKey, opts)
        if Block.isBlocked(npcId) then return false, "foreign_control" end
        opts = opts or {}
        if not npcId then return false, "bad_request" end
        if opts.purpose ~= nil and opts.purpose ~= "seat" then return false, "bad_purpose" end


        if opts.guaranteed ~= true then return false, "not_guaranteed" end
        if not ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE then
            return false, "background_furniture_disabled"
        end
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false, "sitting_disabled" end
        local candidateId = opts.candidateId
        if type(candidateId) ~= "string" or candidateId == "" then return false, "bad_candidate" end



        local row, status, reason = seatBakeStore().getRow("seat", candidateId)
        if not row then return false, "row_" .. tostring(reason or status) end
        local expectedKey = SpatialIdentity.entryKey(row.kind or "seat", row.identity)
        if placementKey ~= nil and tostring(placementKey) ~= expectedKey then
            return false, "placement_key_mismatch"
        end
        if opts.cellKey ~= nil
            and SpatialIdentity.normalizeCellKey(opts.cellKey) ~= row.cellKey then
            return false, "cell_mismatch"
        end
        local placement, decodeReason = FurnitureBakeCodec.decodeSeat(row)
        if not placement then return false, "decode:" .. tostring(decodeReason) end
        local objectId = tostring(placement.object and placement.object.objectId or "")
        if objectId == "" then return false, "missing_object" end
        local slotIndex = tonumber(placement.slotIndex) or 1





        if NPCState.isHostile(npcId) then return false, "hostile" end
        local f7 = Blacklist.backgroundFurnitureDurableVeto(row.cellKey, "seat")
        if f7 then return false, "F7:" .. f7 end
        if SequenceRunQuery.playsIn(npcId) then return false, "sequence_run" end
        local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
        if SequenceRoutineHold.isHeld(npcId) then return false, "routine_hold" end
        local movementKeys = {
            "sequenceReturn", "convReturn", "journeyWalk", "scheduleDeparture",
            "pendingArrivalWalk", "pendingTransitionWalk", "pendingExteriorTravel",
        }
        for i = 1, #movementKeys do
            if PCIntentStore.hasKey(npcId, movementKeys[i]) then
                return false, "movement_intent:" .. movementKeys[i]
            end
        end
        local RelocatorState = require("scripts.ProceduralChatter.Schedule.RelocatorState")
        local grace = RelocatorState.getScheduleGrace(npcId)
        if grace and grace.allowInstant == false then return false, "allow_instant_false" end



        local conflict = SittingGlobal.checkBakedSeatConflicts(npcId, objectId, slotIndex, opts)
        if conflict then return false, conflict end

        local actor = opts.actor
        if not Utils.isObjValid(actor) then actor = Utils.resolveActorHandle(nil, npcId) end
        local liveStool = nil
        local liveSlot = nil
        if Utils.isObjValid(actor) then




            if not world then world = require('openmw.world') end
            local stool = world.getObjectByFormId("FormId:" .. objectId)
            local sameCell = false
            if stool and stool:isValid() and stool.cell and actor.cell then
                local stoolKey = SpatialIdentity.normalizeCellKey(stool.cell)
                local actorKey = SpatialIdentity.normalizeCellKey(actor.cell)
                sameCell = stoolKey ~= nil and stoolKey == actorKey
            end
            if stool and stool:isValid() and sameCell then
                if not SittingSeatUtils.ensureSeatRegistered(stool) then
                    return false, "seat_not_registerable"
                end


                local prior = FurnitureRegistry.findByNpc(npcId)
                if prior and prior.obj and tostring(prior.obj.id) ~= objectId then
                    FurnitureRegistry.releaseByNpc(npcId)
                end
                liveSlot = FurnitureRegistry.claimSlotIndex(stool, npcId, slotIndex)
                if not liveSlot then return false, "claim_race" end
                liveStool = stool
            end
        end


        local intent = SittingSeatUtils.bakedSeatIntent(row, placement, {
            skipWalk = true,
            teleport = opts.teleport ~= false,
            placementKey = expectedKey,
            attendanceWindowId = opts.attendanceWindowId,
            trackToken = opts.trackToken,
            sleep = opts.sleep,
        })
        PCIntentStore.set(npcId, "assignedSeat", intent)
        SittingState.keptSeats[objectId] = nil
        if Utils.isObjValid(actor) then
            if liveStool and liveSlot then


                populateBackgroundSeatLive(actor, liveStool, placement, liveSlot,
                    expectedKey, row.identity)
            end
            actor:sendEvent("PC_HTNIntentDirty", { version = PCIntentStore.getVersion(npcId) })
        end
        if SpatialCounters.isEnabled() then SpatialCounters.add("seat.bg.claim.ok", 1) end
        SittingLog.info("[SittingGlobal] BACKGROUND_SEAT_CLAIMED npc=%s stool=%s slot=%s key=%s",
            tostring(npcId), objectId, tostring(slotIndex), tostring(expectedKey))
        return true
    end


    return {}
end
