


local types                = require('openmw.types')
local util                 = require('openmw.util')
local TimeService          = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState             = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore        = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils                = require("scripts.ProceduralChatter.Shared.Utils")
local PCLog                = require("scripts.ProceduralChatter.Shared.PCLog")
local ProfileResolver      = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local Blacklist            = require("scripts.ProceduralChatter.Managers.Blacklist")
local FurnitureRegistry    = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local BedRegistry          = require("scripts.ProceduralChatter.Sleep.BedRegistry")
local Eligibility          = require("scripts.ProceduralChatter.Sleep.Eligibility")
local BedAssignment        = require("scripts.ProceduralChatter.Sleep.BedAssignment")
local BedExitStore         = require("scripts.ProceduralChatter.Sleep.BedExitStore")
local SleepState           = require("scripts.ProceduralChatter.Sleep.State")
local SpatialCounters      = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity      = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")

local BedRecovery = {}

local function tableToVec3(pos)
    if not pos then return nil end
    return util.vector3(pos.x, pos.y, pos.z)
end

local function clearStaleBedRecovery(npcId, actor, bed, reason)
    PCLog.info("[SleepManager] Clearing stale bed recovery npc=%s reason=%s",
        tostring(npcId), tostring(reason))
    if bed then
        FurnitureRegistry.releaseSlot(bed, npcId)
    end
    SleepState.bedNpcs[npcId] = nil
    PCIntentStore.clearKey(npcId, "assignedBed")
    local state = NPCState.get(npcId)
    if state == "sleeping" or state == "pending_sleep" then
        NPCState.clear(npcId)
    end
    local npc = Utils.resolveActorHandle(actor, npcId)
    if npc then
        npc:sendEvent("PC_RestoreHello", {})
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
end

local function resolveBedFromIntent(npc, assignedBed)
    if not npc or not assignedBed or not npc.cell then return nil end
    local wantedId = tostring(assignedBed.bedId or "")
    local wantedRecordId = tostring(assignedBed.bedRecordId or "")
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(npc.cell)
    if not view then return nil end
    if wantedId ~= "" then
        local facts = RoomView.byId(view, wantedId)
        return facts and RoomView.resolve(view, facts) or nil
    end
    if wantedRecordId == "" then return nil end

    local live = nil
    for _, facts in ipairs(RoomView.byRecord(view, wantedRecordId)) do
        local obj = RoomView.resolve(view, facts)
        if obj then
            if live then return nil end
            live = obj
        end
    end
    return live
end

local function recoverAssignedBedIntentByNpcId(npcId, actor)
    if not npcId then return nil end
    if PCIntentStore.getKey(npcId, "wakeRequest") or NPCState.get(npcId) == "waking" then
        SleepState.bedNpcs[npcId] = nil
        return nil
    end
    local assignedBed = PCIntentStore.getKey(npcId, "assignedBed")
    if not assignedBed then return nil end


    if SleepState.deferredReturnNpcs[npcId] or SleepState.pendingStandClaims[npcId]
        or require('scripts.ProceduralChatter.Sleep.SleepPoseGuard').movementOwns(npcId)
        or PCIntentStore.hasKey(npcId, 'convPartner') then return nil end













    local npc = Utils.resolveActorHandle(actor, npcId)
    if not npc then return nil end
    if types.Actor.isDead(npc) then
        clearStaleBedRecovery(npcId, npc, resolveBedFromIntent(npc, assignedBed), "dead")
        return nil
    end








    local backgroundClaim = assignedBed.teleport == true and assignedBed.placementKey ~= nil
    if backgroundClaim
        and SpatialIdentity.backgroundClaimCellMatches(npc.cell, assignedBed) ~= true then
        return nil
    end



    local bed = resolveBedFromIntent(npc, assignedBed)
    if not bed then
        clearStaleBedRecovery(npcId, npc, nil, "bed_unresolved")
        return nil
    end
    if not BedRegistry.isBedObject(bed) then
        clearStaleBedRecovery(npcId, npc, bed, "not_sleep_furniture")
        return nil
    end






    if backgroundClaim then
        local valid, bgReason = BedAssignment.validateBakedBedForRecovery(bed, assignedBed)
        if not valid then
            clearStaleBedRecovery(npcId, npc, bed, "baked_bed_invalid:" .. tostring(bgReason))
            return nil
        end
        if SpatialCounters.isEnabled() then SpatialCounters.add("bed.recover.bg.validated", 1) end
    end

    local SittingGlobal = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    local priorState = NPCState.get(npcId)
    local hasSeat = PCIntentStore.hasKey(npcId, 'assignedSeat')
    local needsStand = assignedBed.teleport ~= true and hasSeat
        and priorState ~= 'pending_sleep' and priorState ~= 'sleeping'
    if needsStand and not SittingGlobal.canTransferToBed(npcId, false) then return nil end




    BedRegistry.ensureBedRegistered(bed)
    local wantedSlot = tonumber(assignedBed.slotIndex)
    local claimed
    if wantedSlot then
        claimed = FurnitureRegistry.reservePendingClaim(bed, npcId, wantedSlot)
            and FurnitureRegistry.commitPendingClaim(bed, npcId, wantedSlot, needsStand)
        FurnitureRegistry.releasePendingClaim(bed, npcId, wantedSlot)
    else
        claimed = FurnitureRegistry.transferPcClaim(bed, npcId, needsStand)
    end
    if not claimed then
        clearStaleBedRecovery(npcId, npc, bed, "claim_failed")
        return nil
    end





    if assignedBed.exitPos then
        local exitVec = tableToVec3(assignedBed.exitPos)
        if exitVec then
            BedExitStore.saveBedExit(bed, exitVec, util.transform.rotateZ(assignedBed.exitPos.yaw or 0))
        end
    end




    local prior = SleepState.bedNpcs[npcId]
    local seatedPos = tableToVec3(assignedBed.seatedPos)
    local seatedRot = util.transform.rotateZ((assignedBed.seatedPos and assignedBed.seatedPos.yaw) or 0)
    local preSleepPos = tableToVec3(assignedBed.exitPos)
    local preActivityPosition = tableToVec3(assignedBed.preActivityPos)

    local data = {
        npc = npc,
        bed = bed,
        seatedPosition = seatedPos,
        seatedRotation = seatedRot,
        currentPosition = seatedPos,
        currentRotation = seatedRot,
        preSleepPos = preSleepPos,
        preSleepRot = (prior and prior.preSleepRot) or util.transform.rotateZ((assignedBed.exitPos and assignedBed.exitPos.yaw) or 0),
        preActivityPosition = preActivityPosition,
        preActivityRotation = prior and prior.preActivityRotation or nil,
        wakeToWander = assignedBed.wakeToWander,
        poseLock = assignedBed.teleport == true,
        recovered = true,
    }
    SleepState.bedNpcs[npcId] = data
    if priorState ~= 'sleeping' then
        if needsStand then
            SleepState.queueStandClaim(npcId)
            SittingGlobal.standTeardownForBedTransfer(npcId, SleepState.standReporter(npcId))
        elseif priorState ~= 'pending_sleep' or hasSeat then
            SittingGlobal.finishFurnitureTransferToBed(npcId)
            NPCState.set(npcId, 'pending_sleep')
        end
        npc:sendEvent('PC_HTNIntentDirty', {})
    end
    PCLog.info("[SleepManager] Recovered assigned bed intent npc=%s bed=%s",
        tostring(npc.recordId), tostring(assignedBed.bedRecordId))
    return data
end











local function acceptBenignBedPoseRefresh(npcId, actor, data)
        local function reject(why)


            return nil
        end





    local label = NPCState.get(npcId)
    if label == "waking" then return reject("state:waking") end
    if PCIntentStore.getKey(npcId, "wakeRequest") then return reject("wake_request") end
    local assignedBed = PCIntentStore.getKey(npcId, "assignedBed")
    if not assignedBed then return reject("no_intent") end
    local npc = Utils.resolveActorHandle(actor or (data and data.npc), npcId)
    if not npc then return reject("no_actor") end
    local freshBed = resolveBedFromIntent(npc, assignedBed)
    if not freshBed then return reject("bed_unresolved") end
        if data and data.bed and Utils.isObjValid(data.bed)
            and tostring(data.bed.id) ~= tostring(freshBed.id) then
            return reject("bed_mismatch")
        end
        return npc, freshBed
end









local function recoverAssignedBedsForCell(cell)
    if not cell then return end
    for _, npc in ipairs(Eligibility.collectCellNpcs(cell)) do
        if not Eligibility.isPlayerActor(npc)
            and PCIntentStore.getKey(npc.id, "assignedBed") then
            recoverAssignedBedIntentByNpcId(npc.id, npc)
        end
    end
end







local function validateBedIntentsForCell(cell)
    if not cell or cell.isExterior then return end
    local cellName = cell.name or ""
    if Blacklist.isCellBlacklisted(cellName, "sleep", cell.isExterior, cell.gridX, cell.gridY) then return end
    if not ProfileResolver.isSubsystemEnabled({
        cell = cell,
        cellName = cellName,
        isExterior = cell.isExterior,
        gridX = cell.gridX,
        gridY = cell.gridY,
        dayIndex = TimeService.getDayIndex(),
        hour = TimeService.getHour(),
        subsystem = "sleep",
    }) then return end
    recoverAssignedBedsForCell(cell)
end


BedRecovery.recoverForCell = recoverAssignedBedsForCell

function BedRecovery.recoverNpc(npc)
    return recoverAssignedBedIntentByNpcId(npc.id, npc)
end
BedRecovery.validateForCell = validateBedIntentsForCell
BedRecovery.acceptPoseRefresh = acceptBenignBedPoseRefresh

return BedRecovery
