
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")


































local FurnitureGeometry = require("scripts.ProceduralChatter.Shared.FurnitureGeometry")

local FurnitureRegistry = {}









local registry = {}
local npcIndex = {}




local pendingClaims = {}
local transferSources = {}
local clearPcClaimByRef





local function makeSlots(slotsOrCount)
    local slots = {}
    if type(slotsOrCount) == "number" then
        for i = 1, slotsOrCount do
            slots[i] = {
                npcId = nil,
                pos = nil,
                facing = nil,
                exitPos = nil,
                exitRot = nil,
                ownerKind = nil,
                reservationReason = nil,
                externalActorId = nil,
            }
        end
    elseif type(slotsOrCount) == "table" then
        for i, def in ipairs(slotsOrCount) do
            slots[i] = {
                npcId = nil,
                pos = def.pos,
                facing = def.facing,
                isOverride = def.isOverride,
                exitPos = nil,
                exitRot = nil,
                profileId = def.profileId,
                slotId = def.slotId,
                interactionType = def.interactionType,
                approachPos = def.approachPos,
                approachFacing = def.approachFacing,
                accessScore = def.accessScore,
                accessReason = def.accessReason,
                flags = def.flags,
                source = def.source,
                ownerKind = nil,
                reservationReason = nil,
                externalActorId = nil,
            }
        end
    end
    return slots
end

local function objId(obj)
    if not obj then return nil end
    return tostring(obj.id)
end








function FurnitureRegistry.register(obj, slotsOrCount)
    local id = objId(obj)
    if not id then return end
    registry[id] = {
        obj   = obj,
        slots = makeSlots(slotsOrCount or 1),
    }
end


function FurnitureRegistry.isRegistered(obj)
    local id = objId(obj)
    return id ~= nil and registry[id] ~= nil
end







function FurnitureRegistry.claimSlot(obj, npcId)
    if Block.isBlocked(npcId) then return nil end
    local id = objId(obj)
    if not id then return nil end
    local entry = registry[id]
    if not entry then return nil end


    FurnitureRegistry.releaseSlot(obj, npcId)

    local pending = pendingClaims[id]
    for i, slot in ipairs(entry.slots) do
        if not slot.npcId and slot.ownerKind == nil and not (pending and pending[i]) then


            local ref = npcIndex[npcId]
            if ref and not clearPcClaimByRef(ref, npcId, false) then return nil end
            slot.npcId = npcId
            slot.ownerKind = "pc"
            npcIndex[npcId] = { objId = id, slotIndex = i }
            return {
                npcId = npcId,
                pos = slot.pos,
                facing = slot.facing,
                index = i,
                isOverride = slot.isOverride,
                profileId = slot.profileId,
                slotId = slot.slotId,
                interactionType = slot.interactionType,
                approachPos = slot.approachPos,
                approachFacing = slot.approachFacing,
                accessScore = slot.accessScore,
                accessReason = slot.accessReason,
                flags = slot.flags,
                source = slot.source,
                ownerKind = "pc",
            }
        end
    end
    return nil
end



function FurnitureRegistry.claimSlotIndex(obj, npcId, slotIndex)
    if Block.isBlocked(npcId) then return nil end
    local id = objId(obj)
    local index = tonumber(slotIndex)
    if not id or not index then return nil end
    local entry = registry[id]
    if not entry then return nil end

    local pending = pendingClaims[id]
    if pending and pending[index] and pending[index] ~= npcId then return nil end

    local slot = entry.slots[index]
    if not slot then return nil end
    if slot.npcId ~= npcId and (slot.npcId or slot.ownerKind ~= nil) then return nil end


    local ref = npcIndex[npcId]
    if ref and (ref.objId ~= id or ref.slotIndex ~= index) then
        if not clearPcClaimByRef(ref, npcId, false) then return nil end
    end
    if slot.npcId == npcId then

        slot.heldKind = nil
        slot.heldUntil = nil
    end
    slot.npcId = npcId
    slot.ownerKind = "pc"
    npcIndex[npcId] = { objId = id, slotIndex = index }
    return {
        npcId = npcId,
        pos = slot.pos,
        facing = slot.facing,
        index = index,
        isOverride = slot.isOverride,
        profileId = slot.profileId,
        slotId = slot.slotId,
        interactionType = slot.interactionType,
        approachPos = slot.approachPos,
        approachFacing = slot.approachFacing,
        accessScore = slot.accessScore,
        accessReason = slot.accessReason,
        flags = slot.flags,
        source = slot.source,
        ownerKind = "pc",
    }
end




function FurnitureRegistry.reassignPcSlot(obj, npcId, previousNpcId, slotIndex)
    if Block.isBlocked(npcId) then return nil end
    local id = objId(obj)
    local index = tonumber(slotIndex)
    local entry = id and registry[id]
    local slot = entry and entry.slots[index]
    local pending = id and pendingClaims[id]
    if not slot or slot.ownerKind ~= "pc" or slot.npcId ~= previousNpcId
        or slot.heldKind or (pending and pending[index] and pending[index] ~= npcId) then return nil end
    local ref = npcIndex[npcId]
    if ref and not clearPcClaimByRef(ref, npcId, false) then return nil end
    npcIndex[previousNpcId] = nil
    slot.npcId = npcId
    npcIndex[npcId] = { objId = id, slotIndex = index }

    return FurnitureRegistry.claimSlotIndex(obj, npcId, index)
end





function FurnitureRegistry.reservePendingClaim(obj, npcId, slotIndex)
    if Block.isBlocked(npcId) then return false, "foreign_control" end
    local id = objId(obj)
    local index = tonumber(slotIndex)
    if not id or not npcId or not index or index < 1 or index % 1 ~= 0 then
        return false, "invalid_request"
    end
    local entry = registry[id]
    local slot = entry and entry.slots[index]
    if not slot then return false, "slot_unresolved" end
    if (slot.npcId and slot.npcId ~= npcId)
        or (slot.ownerKind ~= nil and not (slot.ownerKind == "pc" and slot.npcId == npcId)) then
        return false, "slot_occupied"
    end
    local bySlot = pendingClaims[id]
    if not bySlot then
        bySlot = {}
        pendingClaims[id] = bySlot
    end
    local owner = bySlot[index]
    if owner and owner ~= npcId then return false, "slot_pending" end
    bySlot[index] = npcId
    return true
end

function FurnitureRegistry.pendingClaimOwner(obj, slotIndex)
    local id = objId(obj)
    local index = tonumber(slotIndex)
    if not id or not index then return nil end
    local bySlot = pendingClaims[id]
    return bySlot and bySlot[index] or nil
end

function FurnitureRegistry.releasePendingClaimById(id, npcId, slotIndex)
    local index = tonumber(slotIndex)
    if not id or not index then return end
    local bySlot = pendingClaims[tostring(id)]
    if not bySlot or bySlot[index] ~= npcId then return end
    bySlot[index] = nil
    if next(bySlot) == nil then pendingClaims[tostring(id)] = nil end
end

function FurnitureRegistry.releasePendingClaim(obj, npcId, slotIndex)
    FurnitureRegistry.releasePendingClaimById(objId(obj), npcId, slotIndex)
end




function FurnitureRegistry.commitPendingClaim(obj, npcId, slotIndex, keepSource, replaceHeld)
    if Block.isBlocked(npcId) then return false, "foreign_control" end
    local id = objId(obj)
    local index = tonumber(slotIndex)
    if not id or not npcId or not index then return false, "invalid_request" end
    local bySlot = pendingClaims[id]
    if not bySlot or bySlot[index] ~= npcId then return false, "no_pending" end
    local entry = registry[id]
    local destination = entry and entry.slots[index]
    if not destination then return false, "slot_unresolved" end
    if (destination.npcId and destination.npcId ~= npcId)
        or (destination.ownerKind ~= nil and not (destination.ownerKind == "pc" and destination.npcId == npcId)) then
        return false, "slot_occupied"
    end
    local ref = npcIndex[npcId]
    if ref and ref.objId == id and ref.slotIndex == index then
        bySlot[index] = nil
        if next(bySlot) == nil then pendingClaims[id] = nil end
        return true
    end
    if ref then
        local oldEntry = registry[ref.objId]
        local oldSlot = oldEntry and oldEntry.slots[ref.slotIndex]
        if oldSlot and oldSlot.heldKind and not replaceHeld then return false, "source_held" end
        if not clearPcClaimByRef(ref, npcId, true, keepSource) then return false, "source_held" end
    end
    destination.npcId = npcId
    destination.ownerKind = "pc"
    npcIndex[npcId] = { objId = id, slotIndex = index }
    bySlot[index] = nil
    if next(bySlot) == nil then pendingClaims[id] = nil end
    return true
end




function FurnitureRegistry.recordExitPos(obj, npcId, pos, rot)
    local id = objId(obj)
    if not id then return end
    local entry = registry[id]
    if not entry then return end
    local ref = npcIndex[npcId]
    if not ref or ref.objId ~= id then return end
    local slot = entry.slots[ref.slotIndex]
    if slot then
        slot.exitPos = pos
        slot.exitRot = rot
    end
end


function FurnitureRegistry.getExitPos(obj, npcId)
    local id = objId(obj)
    if not id then return nil, nil end
    local entry = registry[id]
    if not entry then return nil, nil end
    local ref = npcIndex[npcId]
    if not ref or ref.objId ~= id then return nil, nil end
    local slot = entry.slots[ref.slotIndex]
    if not slot then return nil, nil end
    return slot.exitPos, slot.exitRot
end



function FurnitureRegistry.fillSlot(obj, npcId, pos, facing)
    local id = objId(obj)
    if not id then return end
    local entry = registry[id]
    if not entry then return end
    local ref = npcIndex[npcId]
    if not ref or ref.objId ~= id then return end
    local slot = entry.slots[ref.slotIndex]
    if slot then
        slot.pos    = pos
        slot.facing = facing
    end
end




function FurnitureRegistry.finishPcTransfer(npcId)
    local source = transferSources[npcId]
    if not source then return end
    transferSources[npcId] = nil
    FurnitureRegistry.releasePendingClaim(source.obj, npcId, source.index)
end

clearPcClaimByRef = function(ref, npcId, force, keepSource)
    local entry = registry[ref.objId]
    if entry then
        local slot = entry.slots[ref.slotIndex]
        if slot and slot.heldKind and not force then


            return false
        end
        if slot then
            FurnitureRegistry.finishPcTransfer(npcId)

            if keepSource and FurnitureRegistry.reservePendingClaim(entry.obj, npcId, ref.slotIndex) then
                transferSources[npcId] = { obj = entry.obj, index = ref.slotIndex, pos = slot.pos, facing = slot.facing }
            end
            slot.npcId = nil
            slot.ownerKind = nil
            slot.reservationReason = nil
            slot.externalActorId = nil
            slot.heldKind = nil
            slot.heldUntil = nil


            if not slot.isOverride then
                slot.pos    = nil
                slot.facing = nil
            end


        end
    end
    npcIndex[npcId] = nil
    return true
end


function FurnitureRegistry.releaseSlot(obj, npcId, force)
    local id = objId(obj)
    if not id then return end
    local ref = npcIndex[npcId]
    if not ref or ref.objId ~= id then return end
    local source = transferSources[npcId]
    if clearPcClaimByRef(ref, npcId, force) and source and not force
        and FurnitureRegistry.claimSlotIndex(source.obj, npcId, source.index) then
        FurnitureRegistry.fillSlot(source.obj, npcId, source.pos, source.facing)
    end
end




function FurnitureRegistry.releaseByNpc(npcId, force)
    local ref = npcIndex[npcId]
    if not ref then return end
    clearPcClaimByRef(ref, npcId, force)
end




function FurnitureRegistry.markHeldByNpc(npcId, expiresAt, kind)
    local ref = npcIndex[npcId]
    if not ref then return false end
    local entry = registry[ref.objId]
    local slot = entry and entry.slots[ref.slotIndex]
    if not slot then return false end
    slot.heldKind = kind or "hold"
    slot.heldUntil = tonumber(expiresAt)
    return true
end


function FurnitureRegistry.getHeldSlot(npcId)
    local ref = npcIndex[npcId]
    if not ref then return nil end
    local entry = registry[ref.objId]
    local slot = entry and entry.slots[ref.slotIndex]
    if not slot or not slot.heldKind then return nil end
    return {
        objId = ref.objId,
        slotIndex = ref.slotIndex,
        pos = slot.pos,
        facing = slot.facing,
        approachPos = slot.approachPos,
        approachFacing = slot.approachFacing,
        slotId = slot.slotId,
        kind = slot.heldKind,
        until_ = slot.heldUntil,
    }
end









function FurnitureRegistry.transferPcClaim(obj, npcId, keepSource)
    if Block.isBlocked(npcId) then return nil end
    local id = objId(obj)
    if not id then return nil end
    local entry = registry[id]
    if not entry then return nil end


    local ref = npcIndex[npcId]
    if ref and ref.objId == id then
        local held = entry.slots[ref.slotIndex]
        if held and held.npcId == npcId and held.ownerKind == "pc" then
            return {
                npcId = npcId,
                pos = held.pos,
                facing = held.facing,
                index = ref.slotIndex,
                isOverride = held.isOverride,
                profileId = held.profileId,
                slotId = held.slotId,
                interactionType = held.interactionType,
                approachPos = held.approachPos,
                approachFacing = held.approachFacing,
                accessScore = held.accessScore,
                accessReason = held.accessReason,
                flags = held.flags,
                source = held.source,
                ownerKind = "pc",
            }
        end
    end



    local freeIndex = nil
    local pending = pendingClaims[id]
    for i, slot in ipairs(entry.slots) do
        if not slot.npcId and slot.ownerKind == nil and not (pending and pending[i]) then
            freeIndex = i
            break
        end
    end
    if not freeIndex then return nil end

    if ref and not clearPcClaimByRef(ref, npcId, false, keepSource) then return nil end
    local slot = entry.slots[freeIndex]
    slot.npcId = npcId
    slot.ownerKind = "pc"
    npcIndex[npcId] = { objId = id, slotIndex = freeIndex }
    return {
        npcId = npcId,
        pos = slot.pos,
        facing = slot.facing,
        index = freeIndex,
        isOverride = slot.isOverride,
        profileId = slot.profileId,
        slotId = slot.slotId,
        interactionType = slot.interactionType,
        approachPos = slot.approachPos,
        approachFacing = slot.approachFacing,
        accessScore = slot.accessScore,
        accessReason = slot.accessReason,
        flags = slot.flags,
        source = slot.source,
        ownerKind = "pc",
    }
end



function FurnitureRegistry.slotOwnerById(objectId, slotIndex)
    local id = tostring(objectId)
    local entry = registry[id]
    if not entry then return nil end
    local index = tonumber(slotIndex) or 1
    for _, slot in ipairs(entry.slots) do
        if slot.ownerKind == "external" then return slot.externalActorId, "external" end
    end
    local slot = entry.slots[index]
    if slot and slot.npcId then return slot.npcId, "pc" end
    local pending = pendingClaims[id]
    if pending and pending[index] then return pending[index], "pending" end
    return nil
end


function FurnitureRegistry.setSlotApproach(obj, npcId, approachPos)
    local id = objId(obj)
    local ref = id and npcIndex[npcId]
    if not ref or ref.objId ~= id then return end
    local slot = registry[id].slots[ref.slotIndex]
    if slot then slot.approachPos = approachPos end
end


function FurnitureRegistry.isOccupied(obj)
    local id = objId(obj)
    if not id then return true end
    local entry = registry[id]
    if not entry then return true end
    local pending = pendingClaims[id]
    for index, slot in ipairs(entry.slots) do
        if not slot.npcId and slot.ownerKind == nil and not (pending and pending[index]) then return false end
    end
    return true
end


function FurnitureRegistry.findByNpc(npcId)
    local ref = npcIndex[npcId]
    if not ref then return nil end
    local entry = registry[ref.objId]
    if not entry then return nil end
    local slot = entry.slots[ref.slotIndex]
    return {
        obj = entry.obj,
        slot = slot,
        slotIndex = ref.slotIndex,
        ownerKind = slot and slot.ownerKind or nil,
        reservationReason = slot and slot.reservationReason or nil,
    }
end






function FurnitureRegistry.claimExternalSlot(obj, externalActorId, reason)
    local id = objId(obj)
    if not id then return nil end
    local entry = registry[id]
    if not entry then return nil end

    FurnitureRegistry.releaseExternalSlot(obj, externalActorId)

    local pending = pendingClaims[id]
    for i, slot in ipairs(entry.slots) do
        if not slot.npcId and slot.ownerKind == nil and not (pending and pending[i]) then
            slot.ownerKind = "external"
            slot.externalActorId = externalActorId
            slot.reservationReason = reason
            npcIndex[externalActorId] = { objId = id, slotIndex = i }
            return {
                index = i,
                pos = slot.pos,
                facing = slot.facing,
                ownerKind = "external",
                reservationReason = reason,
            }
        end
    end
    return nil
end


function FurnitureRegistry.releaseExternalSlot(obj, externalActorId)
    local id = objId(obj)
    if not id then return end
    local entry = registry[id]
    if not entry then return end
    for i, slot in ipairs(entry.slots) do
        if slot.ownerKind == "external" and slot.externalActorId == externalActorId then
            slot.ownerKind = nil
            slot.externalActorId = nil
            slot.reservationReason = nil
            if npcIndex[externalActorId] and npcIndex[externalActorId].objId == id then
                npcIndex[externalActorId] = nil
            end
            return
        end
    end
end


function FurnitureRegistry.isReservedForExternal(obj)
    return FurnitureRegistry.isReservedForExternalId(objId(obj))
end

function FurnitureRegistry.isReservedForExternalId(id)
    if not id then return false end
    local entry = registry[tostring(id)]
    if not entry then return false end
    for _, slot in ipairs(entry.slots) do
        if slot.ownerKind == "external" then return true end
    end
    return false
end

local function copySlotValue(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, entry in pairs(value) do copy[key] = copySlotValue(entry) end
    return copy
end


function FurnitureRegistry.getSlotStates(obj)
    local id = objId(obj)
    local entry = id and registry[id]
    if not entry then return nil end
    local copy = {}
    for i, slot in ipairs(entry.slots) do copy[i] = copySlotValue(slot) end
    return copy
end


















function FurnitureRegistry.getOrientation(obj)
    return FurnitureGeometry.getOrientation(obj)
end







function FurnitureRegistry.getSlotPositions(obj, count)
    return FurnitureGeometry.getSlotPositions(obj, count)
end







function FurnitureRegistry.flush(liveIds)
    for id, entry in pairs(registry) do
        if not liveIds[id] then
            for _, slot in ipairs(entry.slots) do
                if slot.npcId then
                    FurnitureRegistry.finishPcTransfer(slot.npcId)
                    npcIndex[slot.npcId] = nil
                end
            end
            registry[id] = nil
            pendingClaims[id] = nil
        end
    end
end


function FurnitureRegistry.reset()
    registry = {}
    npcIndex = {}
    pendingClaims = {}
    transferSources = {}
end
























































































return FurnitureRegistry
