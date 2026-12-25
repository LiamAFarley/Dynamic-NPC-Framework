


local BedPreference = require('scripts.ProceduralChatter.Sleep.BedPreference')
local BedPool = require('scripts.ProceduralChatter.Sleep.BedPool')
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local util              = require('openmw.util')
local core              = require('openmw.core')
local world             = require('openmw.world')
local SleepState        = require("scripts.ProceduralChatter.Sleep.State")
local BedRegistry       = require("scripts.ProceduralChatter.Sleep.BedRegistry")
local BedExitStore      = require("scripts.ProceduralChatter.Sleep.BedExitStore")
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils             = require("scripts.ProceduralChatter.Shared.Utils")
local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local Blacklist         = require("scripts.ProceduralChatter.Managers.Blacklist")
local PCLog             = require("scripts.ProceduralChatter.Shared.PCLog")
local SpatialIdentity   = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialBakeStore  = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialCounters   = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local SequenceRunQuery  = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")

return function(BedAssignment)
    local BakedBedClaims = {}



    local BED_PARITY_POSITION_TOLERANCE = 0.01
    local BED_PARITY_YAW_TOLERANCE = 0.001






    local BedPose = require("scripts.ProceduralChatter.Sleep.BedPose")

    function BakedBedClaims.buildBakedBedIntent(bedId, bedRecordId, slotIndex, data)
        data = data or {}
        local intent = {
            bedId = bedId,
            bedRecordId = bedRecordId,
            slotIndex = slotIndex,
            seatedPos = data.seatedPos,
            exitPos = data.exitPos,
            preActivityPos = data.preActivityPos,
            wakeToWander = data.wakeToWander,
            teleport = data.teleport,



            placementKey = data.placementKey,
            candidateId = data.candidateId,
            exitIndex = data.exitIndex,


            gameTime = core.getGameTime(),
        }
        BedPose.apply(intent, data.bed, data.npc, slotIndex, data.exits)
        return intent
    end






    function BakedBedClaims.checkBakedBedConflicts(npcId, objectId, slotIndex, opts)
        opts = opts or {}
        local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
        local durable = SittingSeatUtils.findDurableFurnitureConflict(
            npcId, objectId, tonumber(slotIndex), opts.roster)
        if durable then return "durable_conflict:" .. durable end
        local liveOwner, liveReason = SittingSeatUtils.findLiveFurnitureOwner(
            objectId, npcId, tonumber(slotIndex))
        if liveOwner then return "live_conflict:" .. liveOwner end
        if liveReason then return liveReason end
        return nil
    end


























    function BakedBedClaims.claimBakedBedForBackground(npcId, placementKey, opts)
        if Block.isBlocked(npcId) then return false, "foreign_control" end
        if SleepState.pendingStandClaims[npcId] then return false, "stand_in_flight" end
        opts = opts or {}
        if not npcId then return false, "bad_request" end
        if opts.purpose ~= nil and opts.purpose ~= "bed" then return false, "bad_purpose" end
        if opts.guaranteed ~= true then return false, "not_guaranteed" end
        if not ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE and not opts.trackBinding then
            return false, "background_furniture_disabled"
        end
        if not ScheduleConfig.SLEEP_MANAGER_ENABLED then return false, "sleep_disabled" end
        local candidateId = opts.candidateId
        if type(candidateId) ~= "string" or candidateId == "" then return false, "bad_candidate" end



        local row, status, reason = SpatialBakeStore.getRow("bed", candidateId)
        if not row then return false, "row_" .. tostring(reason or status) end
        local expectedKey = SpatialIdentity.entryKey(row.kind or "bed", row.identity)
        if placementKey ~= nil and tostring(placementKey) ~= expectedKey then
            return false, "placement_key_mismatch"
        end
        if opts.cellKey ~= nil
            and SpatialIdentity.normalizeCellKey(opts.cellKey) ~= row.cellKey then
            return false, "cell_mismatch"
        end
        local placement, decodeReason = FurnitureBakeCodec.decodeBed(row)
        if not placement then return false, "decode:" .. tostring(decodeReason) end
        if not placement.slotId or placement.slotId == "" or not placement.profileId
            or placement.profileId == "" or placement.profileId == "fallback_sleeping" then
            return false, "missing_authored_slot"
        end
        local objectId = tostring(placement.object and placement.object.objectId or "")
        if objectId == "" then return false, "missing_object" end
        local liveBed = world.getObjectByFormId("FormId:" .. objectId)
        if Utils.isObjValid(liveBed) and not BedRegistry.isBedObject(liveBed) then
            return false, "not_sleep_furniture"
        end
        local slotIndex = tonumber(placement.slotIndex) or 1
        if Utils.isObjValid(liveBed) then
            local slots = FurnitureProfiles.getSlots(liveBed, 'sleep')
            local slot = slots and slots[slotIndex]
            if not slot or slot.slotId ~= placement.slotId or slot.profileId ~= placement.profileId then
                return false, "authored_slot_mismatch"
            end
        end
        if BedPool.name(npcId) then
            if Utils.isObjValid(opts.actor) and Utils.isObjValid(liveBed)
                and not BedPool.allows(opts.actor, liveBed) then
                return false, 'bed_pool_mismatch'
            end
        else
            local preference = BedPreference.get(npcId, row.cellKey)
            if preference and (preference.objectId ~= objectId or tonumber(preference.slotIndex) ~= slotIndex) then
                return false, 'sticky_bed_mismatch'
            end
        end




        if NPCState.isHostile(npcId) then return false, "hostile" end
        if PCIntentStore.hasKey(npcId, 'wakeRequest') or NPCState.get(npcId) == 'waking'
            or SleepState.wakingNpcs[npcId] then return false, 'wake_in_flight' end
        local f7 = Blacklist.backgroundFurnitureDurableVeto(row.cellKey, "bed")
        if f7 then return false, "F7:" .. f7 end
        if SequenceRunQuery.playsIn(npcId) and not NPCState.hasRunOwnedLean(npcId) then
            return false, "sequence_run"
        end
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



        local winner = placement.winner
        local exitPos = winner and winner.position or nil
        if not exitPos and type(placement.exits) == "table" and placement.exits[1] then
            exitPos = placement.exits[1].position
        end
        if ScheduleConfig.SPATIAL_OBSERVATION_ENABLED == true and type(row.evidence) == "table" then
            local objectPos = placement.object and placement.object.position
            if objectPos then
                local ObservationCandidates = require("scripts.ProceduralChatter.Shared.ObservationCandidates")
                local promoted = ObservationCandidates.promotedBedExits(row.evidence, objectPos, nil)
                if promoted[1] then
                    exitPos = promoted[1].position
                    PCLog.debug("[BakedBedClaims] promoted observation bed exit %s npc=%s bed=%s slot=%s",
                        tostring(promoted[1].id), tostring(npcId), objectId, tostring(slotIndex))
                end
            end
        end
        if not (exitPos and exitPos.x and exitPos.y and exitPos.z) then
            return false, "missing_exit"
        end
        local finalPos = placement.final and placement.final.position or nil
        if not (finalPos and finalPos.x and finalPos.y and finalPos.z) then
            return false, "missing_pose"
        end



        local conflict = BedAssignment.checkBakedBedConflicts(npcId, objectId, slotIndex, opts)
        if conflict then return false, conflict end

        local actor = opts.actor
        if not Utils.isObjValid(actor) then actor = Utils.resolveActorHandle(nil, npcId) end
        if Utils.isObjValid(actor) then



            local bed = world.getObjectByFormId("FormId:" .. objectId)
            local sameCell = false
            if bed and bed:isValid() and bed.cell and actor.cell then
                local bedKey = SpatialIdentity.normalizeCellKey(bed.cell)
                local actorKey = SpatialIdentity.normalizeCellKey(actor.cell)
                sameCell = bedKey ~= nil and bedKey == actorKey
            end
            if bed and bed:isValid() and sameCell then
                local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
                local wasSitting = SittingGlobal.isSitting(actor) or PCIntentStore.hasKey(npcId, 'assignedSeat')
                if wasSitting and not SittingGlobal.canTransferToBed(npcId, opts.teleport ~= false) then
                    return false, 'stand_in_flight'
                end
                BedRegistry.ensureBedRegistered(bed)
                if not FurnitureRegistry.isRegistered(bed) then
                    return false, "bed_not_registerable"
                end



                    local reservedSlot
                    local pendingOwner = FurnitureRegistry.pendingClaimOwner(bed, slotIndex)
                    if not pendingOwner then
                        local reserved, reservationReason = FurnitureRegistry.reservePendingClaim(bed, npcId, slotIndex)
                        if not reserved then return false, reservationReason end
                        pendingOwner = FurnitureRegistry.pendingClaimOwner(bed, slotIndex)
                    end
                    if not pendingOwner or tostring(pendingOwner) ~= tostring(npcId) then
                        return false, "claim_race"
                    end
                    local committed, commitReason = FurnitureRegistry.commitPendingClaim(bed, npcId, slotIndex,
                        wasSitting and opts.teleport == false, not wasSitting)
                    if not committed then return false, commitReason or "claim_race" end
                    reservedSlot = { npcId = npcId, index = slotIndex }
                if wasSitting then
                    if opts.teleport ~= false then
                        SittingGlobal.finishFurnitureTransferToBed(npcId)
                        SleepState.pendingStandClaims[npcId] = nil
                    else


                        SleepState.queueStandClaim(npcId)
                        SittingGlobal.standTeardownForBedTransfer(npcId, SleepState.standReporter(npcId))
                    end
                else
                    SittingGlobal.releaseSeatHold(npcId, "bed_claimed")
                end
            end
        end

        local seatedYaw = placement.final and placement.final.yaw
        local preActivityPos = opts.preActivityPos
        if not (type(preActivityPos) == "table" and tonumber(preActivityPos.x) ~= nil) then
            preActivityPos = { x = exitPos.x, y = exitPos.y, z = exitPos.z }
        end
        local wakeToWander = opts.wakeToWander
        if type(wakeToWander) ~= "boolean" then wakeToWander = true end


        if actor and not opts.preActivityPos then
            local returnPos = BedExitStore.resolveWakeReturnTarget(actor)
            if returnPos then
                preActivityPos = { x = returnPos.x, y = returnPos.y, z = returnPos.z }
                wakeToWander = false
            end
        end

        local intent = BedAssignment.buildBakedBedIntent(objectId,
            (placement.object and placement.object.recordId) or "", slotIndex, {
                bed = placement.object, npc = actor, exits = placement.exits,
                seatedPos = { x = finalPos.x, y = finalPos.y, z = finalPos.z, yaw = seatedYaw or 0 },
                exitPos = { x = exitPos.x, y = exitPos.y, z = exitPos.z },
                preActivityPos = {
                    x = preActivityPos.x, y = preActivityPos.y, z = preActivityPos.z,
                },
                wakeToWander = wakeToWander,


                teleport = opts.teleport ~= false,
                placementKey = expectedKey,
                candidateId = row.identity,
                exitIndex = winner and winner.exitIndex or nil,
            })
            PCIntentStore.set(npcId, "assignedBed", intent)
            BedPreference.rememberId(npcId, row.cellKey, objectId, slotIndex)
            if Utils.isObjValid(actor) and BedAssignment.isEntitledToSleepInCell(actor, row.cellKey, false) then

                SpatialBakeStore.putBinding('npc', npcId, row.cellKey, 'bed', {
                    mode = 'hard', stable = true, fallback = 'ordinary_assignment',
                    pointed = { kind = 'bed', objectId = objectId, interaction = 'sleep',
                        profileId = placement.profileId, slotIndex = slotIndex, targetHash = placement.targetHash },
                })
            end








            if not SleepState.pendingStandClaims[npcId] then
                NPCState.set(npcId, "pending_sleep")
            end
            if Utils.isObjValid(actor) then
                actor:sendEvent("PC_HTNIntentDirty", { version = PCIntentStore.getVersion(npcId) })
            end
        if SpatialCounters.isEnabled() then SpatialCounters.add("bed.bg.claim.ok", 1) end
        PCLog.info("[SleepManager] BACKGROUND_BED_CLAIMED npc=%s bed=%s slot=%s key=%s",
            tostring(npcId), objectId, tostring(slotIndex), tostring(expectedKey))
        return true
    end






    function BakedBedClaims.validateBakedBedForRecovery(bed, assignedBed)
        if not bed or not assignedBed then return false, "bad_request" end
        if not BedRegistry.isBedObject(bed) then return false, "not_sleep_furniture" end
        local candidateId = assignedBed.candidateId
        if type(candidateId) ~= "string" or candidateId == "" then return false, "missing_candidate" end
        local row, status, reason = SpatialBakeStore.getRow("bed", candidateId)
        if not row then return false, "row_" .. tostring(reason or status) end
        local expectedKey = SpatialIdentity.entryKey(row.kind or "bed", row.identity)
        if assignedBed.placementKey ~= nil
            and tostring(assignedBed.placementKey) ~= expectedKey then
            return false, "placement_key_mismatch"
        end
        local placement, decodeReason = FurnitureBakeCodec.decodeBed(row)
        if not placement then return false, "decode:" .. tostring(decodeReason) end
        local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
        local slots = FurnitureProfiles.getSlots(bed, 'sleep')
        local slot = slots and slots[tonumber(placement.slotIndex) or 1]
        if not slot or slot.slotId ~= placement.slotId or slot.profileId ~= placement.profileId then
            return false, "authored_slot_mismatch"
        end
        local liveFacts = SpatialPlacementResolver.liveBedFacts(bed, "sleep",
            placement.profileId, tonumber(placement.slotIndex) or 1)
        local matchOk, matchReason = FurnitureBakeCodec.matchesLiveBed(row.canonical, liveFacts)
        if not matchOk then return false, tostring(matchReason) end
        local finalPos = placement.final and placement.final.position
        local seatPos = assignedBed.seatedPos
        if not (finalPos and seatPos) then return false, "pose_mismatch" end

        local dx, dy, dz = finalPos.x - seatPos.x, finalPos.y - seatPos.y, finalPos.z - (assignedBed.profileZ or seatPos.z)
        if math.sqrt(dx * dx + dy * dy + dz * dz) > BED_PARITY_POSITION_TOLERANCE then
            return false, "pose_mismatch"
        end
        local yawDelta = math.abs(util.normalizeAngle(
            (placement.final.yaw or 0) - (seatPos.yaw or 0)))
        if yawDelta > BED_PARITY_YAW_TOLERANCE then return false, "yaw_mismatch" end
        return true
    end


    return BakedBedClaims
end
