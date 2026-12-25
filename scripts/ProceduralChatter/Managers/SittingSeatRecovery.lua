

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local core = require('openmw.core')
local util = require('openmw.util')
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")

local SittingSeatRecovery = {}

local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")

local PHYSICAL_SITTER_H_RADIUS = SittingSeatUtils.RELOAD_SITTER_H_RADIUS
local PHYSICAL_SITTER_V_RADIUS = SittingSeatUtils.RELOAD_SITTER_V_RADIUS

local function seatRecoveryDisposition(npcId, intent)
    local state = NPCState.get(npcId)
    if intent and intent.seatedSequence ~= nil then
        return "recover", state
    end
    if state == "sitting" then return "recover", state end
    if (state == "conversation" or state == "pending_conversation")
        and intent and intent.convPartner then
        return "recover", state
    end
    if state == "traveling_to_seat" then


        return "defer", state
    end


    local seat = intent and intent.assignedSeat
    if seat and seat.setup then return "defer", state end
    if seat and seat.sequenceRunId and SequenceRunQuery.isRunActive(seat.sequenceRunId) then
        return "defer", state
    end
    return "stale", state
end







local function isBackgroundSeatClaim(seat)
    return seat ~= nil and seat.skipWalk == true and seat.placementKey ~= nil
end

local function clearOrphanMarker(npcId)
    if npcId then
        SittingState.orphanSeatCandidates[npcId] = nil
    end
end

local function buildRecoveryContext(snap)
    local ctx = {
        seatsById = {},
        seatsByRecordId = {},
        seats = {},
        npcs = {},
    }
    if not snap then return ctx end
    for _, seat in ipairs(snap.seats or {}) do
        if SittingSeatUtils.isSeatObject(seat) then
            ctx.seats[#ctx.seats + 1] = seat
            local sid = tostring(seat.id or "")
            local rid = tostring(seat.recordId or "")
            if sid ~= "" then
                ctx.seatsById[sid] = seat
            end
            if rid ~= "" then
                local list = ctx.seatsByRecordId[rid]
                if not list then
                    list = {}
                    ctx.seatsByRecordId[rid] = list
                end
                list[#list + 1] = seat
            end
        end
    end
    for _, npc in ipairs(snap.npcs or {}) do
        ctx.npcs[#ctx.npcs + 1] = npc
    end
    return ctx
end

local function resolveStoolInCell(seat, cell, ctx)
    if not seat then return nil end
    local wantedId = tostring(seat.stoolId or "")
    local wantedRecordId = tostring(seat.stoolRecordId or "")
    if wantedId == "" and wantedRecordId == "" then return nil end

    if ctx then
        if wantedId ~= "" then
            local exact = ctx.seatsById[wantedId]
            if Utils.isObjValid(exact) and (not cell or CellIdentity.same(exact.cell, cell)) then
                return exact
            end


            return nil
        end
        if wantedRecordId ~= "" then
            local matches = ctx.seatsByRecordId[wantedRecordId] or {}
            if #matches == 1 then
                local only = matches[1]
                if Utils.isObjValid(only) and (not cell or CellIdentity.same(only.cell, cell)) then
                    return only
                end
            end
        end
        return nil
    end

    if not cell then return nil end
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell)
    if not view then return nil end

    if wantedId ~= "" then
        local facts = RoomView.byId(view, wantedId)
        local exact = facts and RoomView.resolve(view, facts)
        if not exact then
            SittingLog.warn("[SittingGlobal] Seat object id not found; refusing record-id fallback npcSeatId=%s record=%s",
                tostring(wantedId), tostring(wantedRecordId))
        end
        return exact
    end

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

local function computeSeatedPose(npc, seat, stool)
    local hitPos = SittingSeatUtils.tableToVec3(seat.hitPos)
    if not hitPos and stool then
        hitPos = util.vector3(stool.position.x, stool.position.y, stool.position.z)
    elseif not hitPos and npc then
        hitPos = util.vector3(npc.position.x, npc.position.y, npc.position.z)
    end
    local finalPos = SittingSeatUtils.tableToVec3(seat.finalPos)
    local stoolPos = stool and stool.position

    local exitPos = SittingSeatUtils.tableToVec3(seat.exitPos)
    if not exitPos then
        SittingLog.error("[SittingGlobal] seat claim saved without an exit npc=%s stool=%s",
            tostring(npc and npc.recordId), tostring(stool and stool.recordId))
    end
    local approachPos = SittingSeatUtils.tableToVec3(seat.approachPos)
    if not approachPos or (stoolPos and (approachPos - stoolPos):length() < 20) then
        approachPos = exitPos
    end
    local facingYaw = seat.facingYaw or 0
    local facingDir = SittingSeatUtils.angleToForward(facingYaw)
    local seatedPos, visualYaw


    local authoredYaw = tonumber(seat.finalYaw)
    if authoredYaw == nil then
        authoredYaw = SittingSeatUtils.getVisualBaseYaw({
            facingYaw = facingYaw,
            animationOffset = seat.animationOffset,
        })
    end
    if finalPos then
        seatedPos = finalPos
        visualYaw = authoredYaw
    else
        seatedPos, visualYaw = SittingSeatUtils.applySeatedPoseOffsets(
            hitPos,
            facingYaw,
            seat.zOffset,
            seat.fwdOffset,
            seat.animationOffset,
            nil,
            seat.scale
        )
    end
    return seatedPos, visualYaw, hitPos, exitPos, approachPos, facingYaw, facingDir
end

local function bodyDistanceToFinalPos(npc, seat)
    local finalPos = SittingSeatUtils.tableToVec3(seat.finalPos)
    if not finalPos or not npc then return math.huge end
    local dp = npc.position - finalPos
    return math.sqrt(dp.x * dp.x + dp.y * dp.y + dp.z * dp.z)
end

local function horizontalVerticalDistance(a, b)
    local dp = a - b
    local horiz = math.sqrt(dp.x * dp.x + dp.y * dp.y)
    local vert = math.abs(dp.z)
    return horiz, vert
end

local function isNpcOnSeat(npc, stool, seat)
    if not npc or not stool then return false end

    local finalPos = seat and SittingSeatUtils.tableToVec3(seat.finalPos)
    if finalPos then
        local horiz, vert = horizontalVerticalDistance(npc.position, finalPos)
        if horiz <= PHYSICAL_SITTER_H_RADIUS and vert <= PHYSICAL_SITTER_V_RADIUS then
            return true
        end
    end

    local hitPos = seat and SittingSeatUtils.tableToVec3(seat.hitPos)
    if hitPos then
        local horiz, vert = horizontalVerticalDistance(npc.position, hitPos)
        if horiz <= PHYSICAL_SITTER_H_RADIUS and vert <= PHYSICAL_SITTER_V_RADIUS then
            return true
        end
    end

    local horiz, vert = horizontalVerticalDistance(npc.position, stool.position)
    return horiz <= PHYSICAL_SITTER_H_RADIUS and vert <= PHYSICAL_SITTER_V_RADIUS
end

local function stoolMatchesIntent(stool, seat)
    if not stool or not seat then return false end
    local stoolId = tostring(stool.id or "")
    local stoolRecordId = tostring(stool.recordId or "")

    local wantedId = tostring(seat.stoolId or "")
    local wantedRecordId = tostring(seat.stoolRecordId or "")

    if wantedId ~= "" then
        return wantedId == stoolId or wantedId == tostring(stool)
    end
    if wantedRecordId ~= "" and wantedRecordId == stoolRecordId then
        return true
    end
    return false
end

local function findPhysicalStoolForIntent(npc, seat, cell, ctx)
    if not npc or not seat then return nil end
    local bestStool = nil
    local bestDist = math.huge
    local seats = (ctx and ctx.seats) or nil
    if seats then
        for _, obj in ipairs(seats) do
            if stoolMatchesIntent(obj, seat) and isNpcOnSeat(npc, obj, seat) then
                local dp = npc.position - obj.position
                local dist = dp.x * dp.x + dp.y * dp.y + dp.z * dp.z
                if dist < bestDist then
                    bestDist = dist
                    bestStool = obj
                end
            end
        end
        return bestStool
    end
    if not cell then return nil end
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell)
    if not view then return nil end
    for _, obj in ipairs(RoomView.list(view, "seats")) do
        if stoolMatchesIntent(obj, seat) and isNpcOnSeat(npc, obj, seat) then
            local dp = npc.position - obj.position
            local dist = dp.x * dp.x + dp.y * dp.y + dp.z * dp.z
            if dist < bestDist then
                bestDist = dist
                bestStool = obj
            end
        end
    end
    return bestStool
end

local function isSavedPosePlausible(seat, stool)
    local finalPos = SittingSeatUtils.tableToVec3(seat.finalPos)
    if not finalPos or not stool then return true end
    local dp = finalPos - stool.position
    local horiz = math.sqrt(dp.x * dp.x + dp.y * dp.y)
    local vert = math.abs(dp.z)
    return horiz <= 300 and vert <= 180
end




function SittingSeatRecovery.validateStandExit(stool, candidate, refFloorZ, requireClearance)
    return SittingSeatUtils.validateStandExit(stool, candidate, refFloorZ, requireClearance)
end

local function clearConflictLoser(npcId, reason)
    local seat = PCIntentStore.getKey(npcId, "assignedSeat")
    require("scripts.ProceduralChatter.Managers.SittingGlobal").forceRelease(npcId)
    local npc = Utils.resolveActorHandle(nil, npcId)
    if Utils.isObjValid(npc) then
        npc:sendEvent("PC_SittingDisabled", { reason = reason or "conflict_loser_cleared",
            animationId = seat and seat.animationId, resetHTN = true })
        npc:sendEvent("PC_HTNIntentDirty", { reason = reason or "conflict_loser_cleared" })
    end
    SittingLog.info("[SittingGlobal] CONFLICT_LOSER_CLEARED npc=%s reason=%s",
        tostring(npcId), tostring(reason))
end

local function getSlotOwnerId(stool, slotIndex)
    local slots = FurnitureRegistry.getSlotStates(stool)
    if not slots then return nil end
    local slot = slots[slotIndex]
    if slot and slot.npcId and slot.ownerKind == "pc" then
        return slot.npcId
    end
    return nil
end

local function getFirstPcSlotOwnerId(stool)
    local slots = FurnitureRegistry.getSlotStates(stool)
    if not slots then return nil end
    for _, slot in ipairs(slots) do
        if slot and slot.npcId and slot.ownerKind == "pc" then
            return slot.npcId
        end
    end
    return nil
end

local function tryClaimSlot(npc, stool, slotIndex)
    if not SittingSeatUtils.ensureSeatRegistered(stool) then return nil end
    if slotIndex then
        return FurnitureRegistry.claimSlotIndex(stool, npc.id, slotIndex)
    end
    return FurnitureRegistry.claimSlot(stool, npc.id)
end

local function resolveSlotConflict(npc, stool, seat, existingOwnerId, cell)
    if not npc or not stool or not existingOwnerId or existingOwnerId == npc.id then
        return false
    end
    if not SittingState.assignedNpcs[existingOwnerId] then
        return false
    end

    local ownerIntent = PCIntentStore.get(existingOwnerId)
    local ownerSeat = ownerIntent and ownerIntent.assignedSeat
    local npcIntent = PCIntentStore.get(npc.id)
    local npcVersion = npcIntent and npcIntent.version or 0
    local ownerVersion = ownerIntent and ownerIntent.version or 0

    local npcDist = bodyDistanceToFinalPos(npc, seat)
    local ownerDist = ownerSeat and bodyDistanceToFinalPos(
        SittingState.assignedNpcs[existingOwnerId].npc, ownerSeat) or math.huge

    local npcWins = false
    if npcDist < ownerDist - 1.0 then
        npcWins = true
    elseif ownerDist < npcDist - 1.0 then
        npcWins = false
    elseif npcVersion > ownerVersion then
        npcWins = true
    elseif ownerVersion > npcVersion then
        npcWins = false
    else
        npcWins = npcDist <= ownerDist
    end

    if npcWins then
        return true
    end
    return false
end

local function claimSlotWithConflictResolution(npc, stool, seat, cell)
    local slotIndex = tonumber(seat.slotIndex)
    local reservedSlot = tryClaimSlot(npc, stool, slotIndex)
    if reservedSlot then return reservedSlot end

    if slotIndex then
        local ownerId = getSlotOwnerId(stool, slotIndex)
        if ownerId and resolveSlotConflict(npc, stool, seat, ownerId, cell) then
            reservedSlot = FurnitureRegistry.reassignPcSlot(stool, npc.id, ownerId, slotIndex)
            if reservedSlot then
                clearConflictLoser(ownerId, "seat_recovery_conflict")
                return reservedSlot
            end
        elseif ownerId then
            clearConflictLoser(npc.id, "seat_recovery_conflict")
            return nil
        end
    else
        local ownerId = getFirstPcSlotOwnerId(stool)
        if ownerId and resolveSlotConflict(npc, stool, seat, ownerId, cell) then
            local states = FurnitureRegistry.getSlotStates(stool)
            for index, slot in ipairs(states or {}) do
                if slot.npcId == ownerId then
                    reservedSlot = FurnitureRegistry.reassignPcSlot(stool, npc.id, ownerId, index)
                    break
                end
            end
            if reservedSlot then
                clearConflictLoser(ownerId, "seat_recovery_conflict")
                return reservedSlot
            end
        elseif ownerId then
            clearConflictLoser(npc.id, "seat_recovery_conflict")
            return nil
        end
    end

    SittingLog.info("[SittingGlobal] RECOVERY_SLOT_CLAIM_FAILED npc=%s stool=%s slot=%s",
        tostring(npc.recordId),
        tostring(seat.stoolRecordId or seat.stoolId),
        tostring(seat.slotIndex))
    return nil
end

local function populateAssignedNpc(npc, stool, seat, reservedSlot, seatedPos, visualYaw,
    hitPos, exitPos, approachPos, facingYaw, facingDir, seatType, alreadyPlaced)
    local rid = stool.recordId or ""

    SittingState.assignedNpcs[npc.id] = {
        npc = npc,
        stool = stool,
        stoolRecordId = rid,
        seatType = seatType,
        zOffset = seat.zOffset,
        fwdOffset = seat.fwdOffset,
        animationId = seat.animationId,
        animationOffset = seat.animationOffset,
        position = seatedPos,
        exitPos = exitPos,
        approachPos = approachPos,
        facingDirection = facingDir,
        facingYaw = facingYaw,
        currentFacing = facingDir,
        targetFacing = facingDir,
        rotationLerpTime = 1.0,
        sentSitDownPlease = true,
        settleFrames = 999,
        walkTimer = 0,
        npcStandingPos = exitPos,
        npcStandingRot = npc.rotation,
        slotIndex = reservedSlot.index,
        seatedLocked = true,
        visualAngle = visualYaw or facingYaw,


        sequenceRunId = seat.sequenceRunId,
        sequenceRoleId = seat.sequenceRoleId,
        sequenceStageId = seat.sequenceStageId,
        sequenceDispatchGeneration = seat.sequenceDispatchGeneration,
        setup = seat.setup,

        placementKey = seat.placementKey,
        candidateId = seat.candidateId,
    }

    SittingState.pendingStandTeleports[npc.id] = nil
    FurnitureRegistry.fillSlot(stool, npc.id, seatedPos, facingDir)
    FurnitureRegistry.recordExitPos(stool, npc.id, exitPos, npc.rotation)
    NPCState.set(npc.id, "sitting")
    if not alreadyPlaced then
        require('scripts.ProceduralChatter.Shared.TeleportRollover').place(npc, npc.cell, seatedPos, {
            rotation = util.transform.rotateZ(visualYaw or facingYaw),
        }, { label = 'seatRecovery' })
    end

    local intent = PCIntentStore.get(npc.id)
    local seatIntent = intent and intent.assignedSeat
    if seatIntent then



        local cp = intent.convPartner
        local partner = cp and cp.partnerId and Utils.resolveActorHandle(nil, cp.partnerId) or nil
        local partnerHere = partner and Utils.isObjValid(partner)
            and NPCState.currentCellNameForProfile(partner) == NPCState.currentCellNameForProfile(npc)
        if not partnerHere then
            seatIntent.conversationAngle = nil
            seatIntent.conversationSessionId = nil
        end
        seatIntent.skipWalk = true
        seatIntent.slotIndex = reservedSlot.index
        seatIntent.seatType = seatIntent.seatType or seatType
        seatIntent.rotationMode = seatIntent.rotationMode or seat.rotationMode
        seatIntent.scale = seatIntent.scale or seat.scale or 1.0



        local stoolPos = stool and stool.position
        local floorRefZ = SittingSeatUtils.floorReferenceZ(stool, exitPos,
            seatIntent.entryAnchor, seatIntent.exitPos)
        local rebound = SittingSeatUtils.validateStandExit(stool, exitPos, floorRefZ, false) and exitPos or nil
        local function needsRebind(existing)
            if not existing then return true end
            local ok = SittingSeatUtils.validateStandExit(stool, existing, floorRefZ, false)
            if not ok then return true end
            if stoolPos and (SittingSeatUtils.tableToVec3(existing) - stoolPos):length() < 20 then
                return true
            end
            return false
        end
        if rebound and needsRebind(seatIntent.entryAnchor) then
            seatIntent.entryAnchor = SittingSeatUtils.vec3ToTable(rebound)
        end
        if rebound and needsRebind(seatIntent.exitPos) then
            seatIntent.exitPos = SittingSeatUtils.vec3ToTable(rebound)
        end


        seatIntent.placementKey = seatIntent.placementKey or seat.placementKey
        seatIntent.candidateId = seatIntent.candidateId or seat.candidateId
        PCIntentStore.set(npc.id, "assignedSeat", seatIntent)
    else
        SittingSeatUtils.writeAssignedSeatIntent(npc, stool, reservedSlot.index, {
            hitPos = seatedPos,
            finalPos = seatedPos,
            finalYaw = visualYaw or facingYaw,
            approachPos = exitPos,
            exitPos = exitPos,
            entryAnchor = exitPos,
            facingDirection = facingDir,
            facingYaw = facingYaw,
            zOffset = seat.zOffset,
            fwdOffset = seat.fwdOffset,
            animationId = seat.animationId,
            animationOffset = seat.animationOffset,
            seatType = seatType,
            attendanceWindowId = seat.attendanceWindowId,
            sequenceRunId = seat.sequenceRunId,
            sequenceRoleId = seat.sequenceRoleId,
            sequenceStageId = seat.sequenceStageId,
            sequenceDispatchGeneration = seat.sequenceDispatchGeneration,
            placementKey = seat.placementKey,
            candidateId = seat.candidateId,
        }, { takeover = true, skipWalk = true })
    end

    clearOrphanMarker(npc.id)
    npc:sendEvent("PC_HTNIntentDirty", { reason = "reload_seat_rebound" })
end


local function announceSeatRetired(npcId)
    require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, "seat_released")
end

local restoreWalkerClaim

local function rebindAssignedSeatIntent(npc, stool, cell, logTag)
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false end
    if not npc or not npc.id or not stool then return false end
    local intent = PCIntentStore.get(npc.id)
    local seat = intent and intent.assignedSeat
    if not seat then return false end

    if not stoolMatchesIntent(stool, seat) then
        return false
    end

    if seatRecoveryDisposition(npc.id, intent) == "defer" then
        return restoreWalkerClaim(npc, seat, cell, stool)
    end

    if not isSavedPosePlausible(seat, stool) then
        PCIntentStore.clearKey(npc.id, "assignedSeat")
        FurnitureRegistry.releaseByNpc(npc.id)
        local state = NPCState.get(npc.id)
        if state == "traveling_to_seat" or state == "sitting" then
            NPCState.clear(npc.id)
        end
        SittingLog.warn("[SittingGlobal] Cleared implausible recovered seat pose npc=%s stool=%s",
            tostring(npc.recordId), tostring(stool.recordId))
        npc:sendEvent("PC_HTNIntentDirty", { reason = "implausible_seat_pose_cleared" })
        return false
    end



    if seat.entryAnchor and not isSavedPosePlausible({ finalPos = seat.entryAnchor }, stool) then
        seat.entryAnchor = nil
        SittingLog.info("[SittingGlobal] Cleared stale entryAnchor npc=%s stool=%s",
            tostring(npc.recordId), tostring(stool.recordId))

        PCIntentStore.set(npc.id, "assignedSeat", seat)
    end

    if not isNpcOnSeat(npc, stool, seat) then
        PCIntentStore.clearKey(npc.id, "assignedSeat")
        FurnitureRegistry.releaseByNpc(npc.id)
        local state = NPCState.get(npc.id)
        if state == "traveling_to_seat" or state == "sitting" then
            NPCState.clear(npc.id)
        end
        SittingLog.warn("[SittingGlobal] Cleared stale assignedSeat; npc not physically on seat npc=%s stool=%s state=%s",
            tostring(npc.recordId), tostring(stool.recordId), tostring(state))
        npc:sendEvent("PC_HTNIntentDirty", { reason = "stale_seat_intent_cleared" })
        announceSeatRetired(npc.id)
        return false
    end

    local reservedSlot = claimSlotWithConflictResolution(npc, stool, seat, cell)
    if not reservedSlot then return false end

    local seatedPos, visualYaw, hitPos, exitPos, approachPos, facingYaw, facingDir =
        computeSeatedPose(npc, seat, stool)
    local seatType = seat.seatType or SittingSeatUtils.inferSeatType(stool, seat)

    populateAssignedNpc(npc, stool, seat, reservedSlot, seatedPos, visualYaw,
        hitPos, exitPos, approachPos, facingYaw, facingDir, seatType)

    SittingLog.info("[SittingGlobal] %s npc=%s stool=%s",
        logTag or "RECOVERED_FROM_INTENT",
        tostring(npc.recordId),
        tostring(stool.recordId))

    require('scripts.ProceduralChatter.Chooser.Endings').ended(npc.id, "sat_down")
    return true
end

local function rebindAssignedSeatIntentByNpcId(npcId, snap)
    local intent = PCIntentStore.get(npcId)
    local seat = intent and intent.assignedSeat
    if not seat then return nil end

    local npc = Utils.resolveActorHandle(nil, npcId)
    if not Utils.isObjValid(npc) then return nil end

    local cell = npc.cell
    local ctx = nil
    if snap then
        ctx = buildRecoveryContext(snap)
    else
        local CellSnapshot = require("scripts.ProceduralChatter.Shared.CellSnapshot")
        local fresh = CellSnapshot.build(cell, "SittingSeatRecovery.rebindAssignedSeatIntentByNpcId",
            { npcs = true, seats = true })
        if fresh then
            ctx = buildRecoveryContext(fresh)
        end
    end

    local stool = resolveStoolInCell(seat, cell, ctx)
    if not seat.setup
        and (not stool or (seatRecoveryDisposition(npcId, intent) ~= "defer" and not isNpcOnSeat(npc, stool, seat))) then
        stool = findPhysicalStoolForIntent(npc, seat, cell, ctx)
    end
    if not stool then return nil end

    if rebindAssignedSeatIntent(npc, stool, cell, "RECOVERED_FROM_INTENT") then
        return SittingState.assignedNpcs[npc.id]
    end
    return nil
end




restoreWalkerClaim = function(npc, seat, cell, stool)
    local reservedSlot
    if stool then
        if seat.setup then
            if tostring(stool.id) == tostring(seat.stoolId) and isSavedPosePlausible(seat, stool) then
                reservedSlot = tryClaimSlot(npc, stool, tonumber(seat.slotIndex))
            end
        else
            reservedSlot = claimSlotWithConflictResolution(npc, stool, seat, cell)
        end
    end
    if not reservedSlot then
        if PCIntentStore.hasKey(npc.id, "assignedSeat") then
            PCIntentStore.clearKey(npc.id, "assignedSeat")
            if NPCState.get(npc.id) == "traveling_to_seat" then NPCState.clear(npc.id) end
            clearOrphanMarker(npc.id)
            npc:sendEvent("PC_HTNIntentDirty", { reason = "stale_seat_intent_cleared" })
            announceSeatRetired(npc.id)
        end
        if seat.sequenceRunId and SequenceRunQuery.isRunActive(seat.sequenceRunId) then
            core.sendGlobalEvent("PC_SequenceSeatFailed", {
                runId = seat.sequenceRunId, roleId = seat.sequenceRoleId, actionId = seat.sequenceStageId,
                dispatchGeneration = seat.sequenceDispatchGeneration, npcId = npc.id,
                reason = stool and "claim_race" or "seat_object_missing",
            })
        end
        SittingLog.warn("[SittingGlobal] Could not restore seat walk npc=%s seat=%s",
            tostring(npc.recordId), tostring(seat.stoolId or seat.stoolRecordId))
        return false
    end
    local finalPos, visualYaw, _, exitPos, approachPos, facingYaw, facingDir = computeSeatedPose(npc, seat, stool)
    SittingState.assignedNpcs[npc.id] = {
        npc = npc,
        stool = stool,
        since = core.getSimulationTime(),
        stoolRecordId = stool.recordId or "",
        seatType = seat.seatType or SittingSeatUtils.inferSeatType(stool, seat),
        zOffset = seat.zOffset,
        fwdOffset = seat.fwdOffset,
        animationId = seat.animationId,
        animationOffset = seat.animationOffset,
        position = finalPos,
        visualAngle = visualYaw,
        exitPos = exitPos,
        approachPos = approachPos,
        facingDirection = facingDir,
        facingYaw = facingYaw,
        slotIndex = reservedSlot.index,
        npcStandingPos = exitPos,
        npcStandingRot = npc.rotation,
        sequenceRunId = seat.sequenceRunId,
        sequenceRoleId = seat.sequenceRoleId,
        sequenceStageId = seat.sequenceStageId,
        sequenceDispatchGeneration = seat.sequenceDispatchGeneration,
        setup = seat.setup,
        placementKey = seat.placementKey,
        candidateId = seat.candidateId,
    }
    FurnitureRegistry.fillSlot(stool, npc.id, finalPos, facingDir)
    FurnitureRegistry.recordExitPos(stool, npc.id, exitPos, npc.rotation)
    clearOrphanMarker(npc.id)
    SittingLog.info("[SittingGlobal] seat walk claim restored npc=%s stool=%s slot=%s",
        tostring(npc.recordId), tostring(stool.recordId), tostring(reservedSlot.index))
    return true
end



function SittingSeatRecovery.reseatFromHold(npc, seat)
    local stool = resolveStoolInCell(seat, npc.cell, nil)
    if not stool then return false end
    local slotIndex = tonumber(seat.slotIndex)
    if not slotIndex or not seat.exitPos then return false end
    local reservedSlot = tryClaimSlot(npc, stool, slotIndex)
    if not reservedSlot then return false end
    local intent = {}
    for key, value in pairs(seat) do intent[key] = value end
    intent.sequenceRunId, intent.sequenceRoleId = nil, nil
    intent.sequenceStageId, intent.sequenceDispatchGeneration = nil, nil
    intent.attendanceWindowId = nil
    local seatedPos, visualYaw, hitPos, exitPos, approachPos, facingYaw, facingDir =
        computeSeatedPose(npc, intent, stool)
    local result = require('scripts.ProceduralChatter.Shared.TeleportRollover').place(npc, npc.cell, seatedPos, {
        rotation = util.transform.rotateZ(visualYaw or facingYaw),
    }, { label = 'waitSeatHold' })
    if result == "failed" then
        FurnitureRegistry.releaseByNpc(npc.id)
        return false
    end
    PCIntentStore.set(npc.id, "assignedSeat", intent)
    populateAssignedNpc(npc, stool, intent, reservedSlot, seatedPos, visualYaw,
        hitPos, exitPos, approachPos, facingYaw, facingDir,
        intent.seatType or SittingSeatUtils.inferSeatType(stool, intent), true)
    SittingLog.info("[SittingGlobal] reseated from hold npc=%s stool=%s", tostring(npc.recordId),
        tostring(stool.recordId))
    return true
end



local function standOffSeat(npc, seat, cell, ctx)
    local exitPos = SittingSeatUtils.tableToVec3(seat.exitPos)
    if not exitPos or not findPhysicalStoolForIntent(npc, seat, cell, ctx) then return end
    require('scripts.ProceduralChatter.Shared.TeleportRollover').place(npc, npc.cell, exitPos,
        { onGround = true, rotation = npc.rotation }, { label = 'staleSeatExit' })
end





local function recoverAllPersistedSeatSitters(cell, snap)
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false end
    if not cell then return end

    local CellSnapshot = require("scripts.ProceduralChatter.Shared.CellSnapshot")
    if not snap then
        snap = CellSnapshot.build(cell, "SittingSeatRecovery.recoverAllPersistedSeatSitters",
            { npcs = true, seats = true })
    end
    local ctx = buildRecoveryContext(snap)
    local allNpcs = ctx.npcs
    if #allNpcs == 0 then return end

    for _, npc in ipairs(allNpcs) do
        if npc.enabled and not SittingState.assignedNpcs[npc.id] then
            local intent = PCIntentStore.get(npc.id)
            local seat = intent and intent.assignedSeat
            if seat and (seat.stoolId or seat.stoolRecordId) then
                local disposition, state = seatRecoveryDisposition(npc.id, intent)
                if disposition == "defer" then
                    restoreWalkerClaim(npc, seat, cell, resolveStoolInCell(seat, cell, ctx))
                elseif isBackgroundSeatClaim(seat) then





                    if SpatialIdentity.backgroundClaimCellMatches(cell, seat) ~= false then
                        local stool = findPhysicalStoolForIntent(npc, seat, cell, ctx)
                        if stool then
                            rebindAssignedSeatIntent(npc, stool, cell, "RECOVERED_FROM_INTENT")
                        else
                            PCIntentStore.clearKey(npc.id, "assignedSeat")
                            FurnitureRegistry.releaseByNpc(npc.id)
                            clearOrphanMarker(npc.id)
                            SittingLog.warn(
                                "[SittingGlobal] Cleared background seat claim; npc not physically on seat npc=%s state=%s",
                                tostring(npc.recordId), tostring(state))
                            npc:sendEvent("PC_HTNIntentDirty", { reason = "stale_seat_intent_cleared" })
                            announceSeatRetired(npc.id)
                        end
                    end
                elseif disposition == "stale" then
                    standOffSeat(npc, seat, cell, ctx)
                    PCIntentStore.clearKey(npc.id, "assignedSeat")
                    FurnitureRegistry.releaseByNpc(npc.id)
                    clearOrphanMarker(npc.id)
                    SittingLog.warn(
                        "[SittingGlobal] Cleared stale assignedSeat; state does not prove seated posture npc=%s state=%s",
                        tostring(npc.recordId), tostring(state))
                    npc:sendEvent("PC_HTNIntentDirty", { reason = "stale_seat_intent_cleared" })
                    announceSeatRetired(npc.id)
                else
                    local stool = findPhysicalStoolForIntent(npc, seat, cell, ctx)
                    if not stool then
                        PCIntentStore.clearKey(npc.id, "assignedSeat")
                        FurnitureRegistry.releaseByNpc(npc.id)
                        if state == "sitting" then
                            NPCState.clear(npc.id)
                        end
                        clearOrphanMarker(npc.id)
                        SittingLog.warn(
                            "[SittingGlobal] Cleared stale assignedSeat; npc not near saved stool npc=%s state=%s",
                            tostring(npc.recordId), tostring(state))
                        npc:sendEvent("PC_HTNIntentDirty", { reason = "stale_seat_intent_cleared" })
                        announceSeatRetired(npc.id)
                    else
                        rebindAssignedSeatIntent(npc, stool, cell, "RECOVERED_FROM_INTENT")
                    end
                end
            end
        end
    end
end

SittingSeatRecovery.clearOrphanMarker = clearOrphanMarker
SittingSeatRecovery.rebindAssignedSeatIntent = rebindAssignedSeatIntent
SittingSeatRecovery.rebindAssignedSeatIntentByNpcId = rebindAssignedSeatIntentByNpcId
SittingSeatRecovery.recoverAllPersistedSeatSitters = recoverAllPersistedSeatSitters
SittingSeatRecovery.isNpcOnSeat = isNpcOnSeat
SittingSeatRecovery.findPhysicalStoolForIntent = findPhysicalStoolForIntent
SittingSeatRecovery.buildRecoveryContext = buildRecoveryContext
SittingSeatRecovery.isSavedPosePlausible = isSavedPosePlausible

return SittingSeatRecovery
