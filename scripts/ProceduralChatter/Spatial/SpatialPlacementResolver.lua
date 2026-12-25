






































local util  = require("openmw.util")
local world = require("openmw.world")
local types = require("openmw.types")

local SpatialBakeStore  = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialIdentity   = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local ScheduleUtils     = require("scripts.ProceduralChatter.Shared.ScheduleUtils")
local ScalePolicy       = require("scripts.ProceduralChatter.Shared.ScalePolicy")




local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceRunQuery  = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SittingSeatUtils  = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local ObservationCandidates = require("scripts.ProceduralChatter.Shared.ObservationCandidates")
local SpatialCounters   = require("scripts.ProceduralChatter.Spatial.SpatialCounters")

local SpatialPlacementResolver = {}










local POSITION_TOLERANCE = 0.01
local YAW_TOLERANCE = 0.001





local YAW_ONLY_FORWARD_TOLERANCE = 0.0523
local YAW_ONLY_UP_TOLERANCE = 0.9986


local LIST_LIMIT = 32
local ANY_SOURCE_SCAN_LIMIT = 64

SpatialPlacementResolver.POSITION_TOLERANCE = POSITION_TOLERANCE
SpatialPlacementResolver.YAW_TOLERANCE = YAW_TOLERANCE
SpatialPlacementResolver.YAW_ONLY_FORWARD_TOLERANCE = YAW_ONLY_FORWARD_TOLERANCE
SpatialPlacementResolver.YAW_ONLY_UP_TOLERANCE = YAW_ONLY_UP_TOLERANCE





local function isFiniteNumber(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end


local function plainVector(value)
    if value == nil then return nil end
    local valueType = type(value)
    if valueType ~= "table" and valueType ~= "userdata" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if not (isFiniteNumber(x) and isFiniteNumber(y) and isFiniteNumber(z)) then return nil end
    return { x = x, y = y, z = z }
end

local function isZeroOrigin(position)
    return type(position) == "table"
        and position.x == 0 and position.y == 0 and position.z == 0
end



local function mapStatus(status)
    if status == "rejected" then return "unsupported" end
    if status == "hit" or status == "stale" or status == "miss" or status == "unsupported" then
        return status
    end
    return "miss"
end



local function teleportCellFor(destinationCellKey)
    if destinationCellKey == nil then return nil end
    if SpatialIdentity.cellKeyIsExterior(destinationCellKey) then return "" end
    return destinationCellKey
end







function SpatialPlacementResolver.rotationBasis(rotation)
    if rotation == nil then return nil, "missing_rotation" end

    local fwd = rotation * util.vector3(0, 1, 0)
    local up  = rotation * util.vector3(0, 0, 1)
    local fLen = fwd:length()
    local uLen = up:length()
    if not (fLen > 0) or not (uLen > 0) then return nil, "degenerate_rotation" end



    local yaw = math.atan2(fwd.x, fwd.y)
    if not isFiniteNumber(yaw) then return nil, "missing_yaw" end

    local fz = fwd.z / fLen
    local uz = up.z / uLen
    local yawOnly = math.abs(fz) <= YAW_ONLY_FORWARD_TOLERANCE
        and uz >= YAW_ONLY_UP_TOLERANCE

    return {
        yaw = yaw,
        forward = { x = fwd.x / fLen, y = fwd.y / fLen, z = fz },
        up = { x = up.x / uLen, y = up.y / uLen, z = uz },
        yawOnly = yawOnly,
    }
end


function SpatialPlacementResolver.yawRotation(yaw)
    local value = tonumber(yaw)
    if not isFiniteNumber(value) then return nil end
    return util.transform.rotateZ(value)
end


function SpatialPlacementResolver.currentEpoch()
    return SpatialBakeStore.getMeta().activeEpoch
end





local function entryKeyFor(row)
    if type(row) ~= "table" or row.identity == nil then return nil end
    return SpatialIdentity.entryKey(row.kind or "door", row.identity)
end


local function doorHitFromRow(row, variant, slotIndex)
    local canonical = row.canonical
    if type(canonical) ~= "table" then return nil, "corrupt", "canonical_not_table" end

    local rotation = canonical.destinationRotation
    if type(rotation) ~= "table" then return nil, "stale", "missing_rotation" end
    if rotation.yawOnly ~= true then


        return nil, "unsupported", "unsupported_rotation"
    end
    local yaw = tonumber(rotation.yaw)
    if not isFiniteNumber(yaw) then return nil, "stale", "missing_yaw" end

    local isSolo = (variant == "door" or variant == nil)
    local slot
    local usedSlotIndex
    if isSolo then
        slot = canonical.solo
        usedSlotIndex = 0
    else
        local index = tonumber(slotIndex) or 1
        if index < 1 then return nil, "miss", "bad_slot_index" end
        slot = canonical.spread and canonical.spread.slots and canonical.spread.slots[index]
        usedSlotIndex = index
    end
    if type(slot) ~= "table" then return nil, "miss", "variant_missing" end

    local position = plainVector(slot.position)
    if not position or isZeroOrigin(position) then return nil, "corrupt", "invalid_slot_position" end
    local slotYaw = tonumber(slot.yaw)
    if not isFiniteNumber(slotYaw) then return nil, "stale", "missing_yaw" end

    local door = canonical.door or {}
    local destinationCellKey = canonical.destinationCellKey
    if type(destinationCellKey) ~= "string" or destinationCellKey == "" then
        return nil, "corrupt", "missing_destination_cell"
    end

    local sourcePosition = plainVector(door.sourcePosition)
    return {
        status = "hit",

        cellKey = destinationCellKey,
        cell = teleportCellFor(destinationCellKey),
        position = position,
        yaw = slotYaw,
        source = isSolo and "cached_door" or "cached_spread",
        placementKey = entryKeyFor(row),
        candidateId = row.identity,
        variant = isSolo and "door" or "spread",
        slotIndex = usedSlotIndex,


        discoverySeq = tonumber(row.evidence and row.evidence.discoverySeq),

        sourceCellKey = row.cellKey,
        destinationCellKey = destinationCellKey,
        destinationCellName = destinationCellKey,
        sourcePosition = sourcePosition,
        door = {
            objectId = door.objectId and tostring(door.objectId) or nil,
            recordId = door.recordId,
            contentFile = door.contentFile,
            sourcePosition = sourcePosition,
            destinationPosition = plainVector(door.destinationPosition),
        },
    }
end





function SpatialPlacementResolver.resolveDoorRoute(sourceCellKey, destinationCellKey,
                                                   sourceDoorId, variant, slotIndex)
    local sourceKey = SpatialIdentity.normalizeCellKey(sourceCellKey)
    local destKey = SpatialIdentity.normalizeCellKey(destinationCellKey)
    if not sourceKey or not destKey then return nil, "miss", "invalid_cell_key" end
    if sourceDoorId == nil or tostring(sourceDoorId) == "" then
        return nil, "miss", "missing_source_door_id"
    end

    local row, status, reason = SpatialBakeStore.getDoor(sourceKey, destKey, tostring(sourceDoorId))
    if not row then return nil, mapStatus(status), reason end
    return doorHitFromRow(row, variant, slotIndex)
end










function SpatialPlacementResolver.resolveDoorRouteForDestination(sourceCellKey, destinationCellKey, opts)
    opts = opts or {}
    local sourceKey = SpatialIdentity.normalizeCellKey(sourceCellKey)
    local destKey = SpatialIdentity.normalizeCellKey(destinationCellKey)
    if not sourceKey or not destKey then return nil, "miss", "invalid_cell_key" end

    local listed = SpatialBakeStore.listRows("door", sourceKey, tonumber(opts.limit) or LIST_LIMIT)
    local rows = listed and listed.rows or {}
    local candidates = {}
    local lastStatus, lastReason
    for i = 1, #rows do
        local candidate = rows[i]
        local canonical = candidate and candidate.canonical
        if type(canonical) == "table"
            and ScheduleUtils.sameCellIdentity(canonical.destinationCellKey, destKey) then


            local row, status, reason = SpatialBakeStore.getRow("door", candidate.identity)
            if row then
                candidates[#candidates + 1] = row
            else
                lastStatus, lastReason = status, reason
            end
        end
    end

    if #candidates == 0 then
        return nil, mapStatus(lastStatus or "miss"), lastReason or "no_row"
    end
    if #candidates == 1 then
        return doorHitFromRow(candidates[1], opts.variant, opts.slotIndex)
    end
    local best, bestSeq
    for i = 1, #candidates do
        local seq = candidates[i].evidence and tonumber(candidates[i].evidence.discoverySeq)
        if not seq then

            return nil, "miss", "ambiguous_route"
        end
        if not bestSeq or seq < bestSeq then
            best, bestSeq = candidates[i], seq
        end
    end
    return doorHitFromRow(best, opts.variant, opts.slotIndex)
end










function SpatialPlacementResolver.resolveDoorRouteAnySource(destinationCellKey, opts)
    opts = opts or {}
    local destKey = SpatialIdentity.normalizeCellKey(destinationCellKey)
    if not destKey then return nil, "miss", "invalid_cell_key" end

    local listed = SpatialBakeStore.listDoorsTo(destKey, tonumber(opts.limit) or ANY_SOURCE_SCAN_LIMIT)
    local rows = listed and listed.rows or {}
    local candidate
    local lastStatus, lastReason
    for i = 1, #rows do
        local row = rows[i]
        local canonical = row and row.canonical
        if type(canonical) == "table"
            and ScheduleUtils.sameCellIdentity(canonical.destinationCellKey, destKey) then
            local sourceKey = SpatialIdentity.normalizeCellKey(row.cellKey)
            if sourceKey then
                local valid, status, reason = SpatialBakeStore.getRow("door", row.identity)
                if valid then
                    if candidate then
                        return nil, "miss", "ambiguous_route"
                    end
                    candidate = valid
                else
                    lastStatus, lastReason = status, reason
                end
            end
        end
    end

    if not candidate then
        return nil, mapStatus(lastStatus or "miss"), lastReason or "no_row"
    end
    return doorHitFromRow(candidate, opts.variant, opts.slotIndex)
end

local function discoveryOrder(row)
    return tonumber(row.evidence and row.evidence.discoverySeq) or math.huge
end






function SpatialPlacementResolver.resolveDoorRowInto(destinationCellKey, preferredSources)
    local destKey = SpatialIdentity.normalizeCellKey(destinationCellKey)
    if not destKey then return nil, "miss", "invalid_cell_key" end
    if not SpatialBakeStore.doorSourcesTo(destKey) then return nil, "miss", "no_row" end
    local listed = SpatialBakeStore.listDoorsTo(destKey, ANY_SOURCE_SCAN_LIMIT)
    local rows = listed and listed.rows or {}
    local served = {}
    local lastStatus, lastReason
    for i = 1, #rows do
        local row = rows[i]
        local canonical = row and row.canonical
        if type(canonical) == "table"
            and ScheduleUtils.sameCellIdentity(canonical.destinationCellKey, destKey) then
            local valid, status, reason = SpatialBakeStore.getRow("door", row.identity)
            if valid then
                served[#served + 1] = valid
            else
                lastStatus, lastReason = status, reason
            end
        end
    end
    if #served == 0 then return nil, mapStatus(lastStatus or "miss"), lastReason or "no_row" end
    local function best(filter)
        local pick
        for i = 1, #served do
            local row = served[i]
            if not filter or filter(row) then
                if not pick or discoveryOrder(row) < discoveryOrder(pick)
                    or (discoveryOrder(row) == discoveryOrder(pick) and tostring(row.cellKey) < tostring(pick.cellKey)) then
                    pick = row
                end
            end
        end
        return pick
    end
    for _, source in ipairs(preferredSources or {}) do
        local pick = source and source ~= "" and best(function(row)
            return ScheduleUtils.sameCellIdentity(row.cellKey, source)
        end)
        if pick then return pick end
    end
    return best(nil)
end


function SpatialPlacementResolver.doorHit(row, variant, slotIndex)
    return doorHitFromRow(row, variant, slotIndex)
end








local function liveObjectFacts(obj, interaction, profileId, slotIndex)
    local model = ""
    local rec = obj.type.record(obj)
    if rec and rec.model then model = rec.model end
    local position = obj.position
    local yaw = nil
    if obj.rotation then yaw = obj.rotation:getYaw() end
    return {
        objectId = tostring(obj.id),
        recordId = obj.recordId,
        model = model,
        position = position and { x = position.x, y = position.y, z = position.z } or nil,
        yaw = yaw,
        scale = ScalePolicy.placementScale(obj),
        interaction = interaction,
        profileId = profileId,
        slotIndex = slotIndex,
    }
end
SpatialPlacementResolver.liveObjectFacts = liveObjectFacts
SpatialPlacementResolver.liveBedFacts = liveObjectFacts

















function SpatialPlacementResolver.resolveFurnitureSlot(cellKey, objectId, interaction, profileId, slotIndex, targetHash, live, origin)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    if objectId == nil or tostring(objectId) == "" then return nil, "miss", "missing_object_id" end
    local isSeat = interaction == "sit"
    if interaction ~= "sleep" and not isSeat then return nil, "miss", "not_implemented" end

    local liveObj = live
    if liveObj == nil then
        liveObj = world.getObjectByFormId("FormId:" .. tostring(objectId))
        if liveObj == nil then return nil, "miss", "object_not_loaded" end
        if not liveObj:isValid() then return nil, "miss", "object_not_loaded" end
    end
    if tostring(liveObj.id) ~= tostring(objectId) then
        return nil, "miss", "object_id_mismatch"
    end

    local row, status, reason
    if isSeat then
        row, status, reason = SpatialBakeStore.getSeat(key, tostring(objectId), interaction,
            profileId, slotIndex, targetHash)
    else
        row, status, reason = SpatialBakeStore.getBed(key, tostring(objectId), interaction,
            profileId, slotIndex, targetHash)
    end
    if not row then return nil, mapStatus(status), reason end

    local liveFacts = liveObjectFacts(liveObj, interaction, profileId, slotIndex)
    local matchOk, matchReason
    if isSeat then
        matchOk, matchReason = FurnitureBakeCodec.matchesLiveSeat(row.canonical, liveFacts)
    else
        matchOk, matchReason = FurnitureBakeCodec.matchesLiveBed(row.canonical, liveFacts)
    end
    if not matchOk then return nil, "stale", matchReason end

    local decoded, decodeReason
    if isSeat then
        decoded, decodeReason = FurnitureBakeCodec.decodeSeat(row)
    else
        decoded, decodeReason = FurnitureBakeCodec.decodeBed(row)
    end
    if not decoded then return nil, "corrupt", decodeReason end





    local promotedCandidates = {}
    local fan = decoded.fan
    local exits = decoded.exits
    if ScheduleConfig.SPATIAL_OBSERVATION_ENABLED == true and origin ~= nil
        and type(row.evidence) == "table" then
        local objectPos = decoded.object and decoded.object.position or nil
        if objectPos then
            if isSeat then
                promotedCandidates = ObservationCandidates.promotedSeatMembers(
                    row.evidence, objectPos, origin)
                if #promotedCandidates > 0 then
                    fan = {}
                    for i = 1, #(decoded.fan or {}) do fan[i] = decoded.fan[i] end
                    for i = 1, #promotedCandidates do fan[#fan + 1] = promotedCandidates[i] end
                end
            else
                promotedCandidates = ObservationCandidates.promotedBedExits(
                    row.evidence, objectPos, origin)
                if #promotedCandidates > 0 then
                    exits = {}
                    for i = 1, #(decoded.exits or {}) do exits[i] = decoded.exits[i] end
                    for i = 1, #promotedCandidates do exits[#exits + 1] = promotedCandidates[i] end
                end
            end
        end
    end

    return {
        status = "hit",
        kind = isSeat and "seat" or "bed",
        cellKey = row.cellKey,
        objectId = tostring(objectId),
        interaction = interaction,
        slotIndex = decoded.slotIndex,
        slotId = decoded.slotId,
        profileId = decoded.profileId,
        placementKey = entryKeyFor(row),
        candidateId = row.identity,
        position = decoded.final.position,
        yaw = decoded.final.yaw,
        source = isSeat and "cached_seat" or "cached_bed",
        surface = decoded.surface,
        hitPos = decoded.hitPos,
        facing = decoded.facing,
        exit = decoded.exit,
        final = decoded.final,
        fan = fan,
        fanCount = decoded.fanCount,
        winner = decoded.winner,

        exits = exits,
        ring = decoded.ring,

        promotedCandidates = promotedCandidates,

        evidence = row.evidence,
    }
end









local function resolvePointedPlacement(row, opts)
    opts = opts or {}
    local canonical = row.canonical
    local pointed = canonical.pointed
    if type(pointed) ~= "table" then return nil, "corrupt", "missing_pointed" end
    local kind = pointed.kind
    if kind == "seat" or kind == "bed" then
        local objectId = pointed.objectId ~= nil and tostring(pointed.objectId) or ""
        if objectId == "" then return nil, "corrupt", "missing_object_id" end
        local interaction = pointed.interaction or (kind == "seat" and "sit" or "sleep")
        local liveObj = opts.live
        if liveObj == nil and not opts.durableOnly then
            liveObj = world.getObjectByFormId("FormId:" .. objectId)
            if liveObj == nil then return nil, "miss", "object_not_loaded" end
            if not liveObj:isValid() then return nil, "miss", "object_not_loaded" end
        end
        if liveObj ~= nil and tostring(liveObj.id) ~= objectId then
            return nil, "miss", "object_id_mismatch"
        end

        local slotIndex = tonumber(pointed.slotIndex) or 1
        local pointedRow, status, reason
        if kind == "seat" then
            pointedRow, status, reason = SpatialBakeStore.getSeat(row.cellKey, objectId, interaction,
                pointed.profileId, slotIndex, pointed.targetHash)
        else
            pointedRow, status, reason = SpatialBakeStore.getBed(row.cellKey, objectId, interaction,
                pointed.profileId, slotIndex, pointed.targetHash)
        end
        if not pointedRow then return nil, mapStatus(status), reason end


        if tostring(pointedRow.identity) ~= tostring(canonical.candidateId) then
            return nil, "stale", "binding_source_changed"
        end

        local liveValidated = false
        if liveObj ~= nil then
            local liveFacts = liveObjectFacts(liveObj, interaction, pointed.profileId, slotIndex)
            local matchOk, matchReason
            if kind == "seat" then
                matchOk, matchReason = FurnitureBakeCodec.matchesLiveSeat(pointedRow.canonical, liveFacts)
            else
                matchOk, matchReason = FurnitureBakeCodec.matchesLiveBed(pointedRow.canonical, liveFacts)
            end
            if not matchOk then return nil, "stale", matchReason end
            liveValidated = true
        end

        local decoded, decodeReason
        if kind == "seat" then
            decoded, decodeReason = FurnitureBakeCodec.decodeSeat(pointedRow)
        else
            decoded, decodeReason = FurnitureBakeCodec.decodeBed(pointedRow)
        end
        if not decoded then return nil, "corrupt", decodeReason end

        return {
            status = "hit",
            kind = kind,
            cellKey = pointedRow.cellKey,
            cell = teleportCellFor(pointedRow.cellKey),
            objectId = objectId,
            interaction = interaction,
            slotIndex = decoded.slotIndex,
            slotId = decoded.slotId,
            profileId = decoded.profileId,
            placementKey = entryKeyFor(pointedRow),
            candidateId = pointedRow.identity,
            position = decoded.final.position,
            yaw = decoded.final.yaw,
            source = kind == "seat" and "cached_seat" or "cached_bed",
            surface = decoded.surface,
            hitPos = decoded.hitPos,
            facing = decoded.facing,
            exit = decoded.exit,
            final = decoded.final,
            fan = decoded.fan,
            fanCount = decoded.fanCount,
            winner = decoded.winner,
            exits = decoded.exits,
            ring = decoded.ring,
            evidence = pointedRow.evidence,



            placement = decoded,
            liveValidated = liveValidated,
            bound = {
                owner = canonical.owner,
                purpose = canonical.purpose,
                mode = canonical.mode,
                stable = canonical.stable,
                fallback = canonical.fallback,
                sourceName = canonical.sourceName,
                sourceFingerprint = canonical.sourceFingerprint,
            },
        }
    end

    if kind == "sequenceTarget" or kind == "pointSet" then
        if type(pointed.identity) ~= "string" or pointed.identity == "" then
            return nil, "corrupt", "pointed_identity"
        end
        local target, status, reason = SpatialBakeStore.getRow(kind, pointed.identity)
        if not target then return nil, mapStatus(status), reason end
        local position = plainVector(target.canonical and target.canonical.position)
        local yaw = tonumber(target.canonical and target.canonical.yaw)
        if not position or isZeroOrigin(position) then return nil, "corrupt", "invalid_position" end
        if not isFiniteNumber(yaw) then return nil, "stale", "missing_yaw" end
        return {
            status = "hit",
            kind = kind,
            cellKey = target.cellKey,
            cell = teleportCellFor(target.cellKey),
            position = position,
            yaw = yaw,
            source = "cached_target",
            placementKey = entryKeyFor(target),
            candidateId = target.identity,
            pointee = target.canonical,
            bound = {
                owner = canonical.owner,
                purpose = canonical.purpose,
                mode = canonical.mode,
                stable = canonical.stable,
                fallback = canonical.fallback,
                sourceName = canonical.sourceName,
                sourceFingerprint = canonical.sourceFingerprint,
            },
        }
    end
    return nil, "corrupt", "pointed_kind"
end
SpatialPlacementResolver.resolvePointedPlacement = resolvePointedPlacement













function SpatialPlacementResolver.resolveBinding(ownerType, ownerId, cellKey, purpose, opts)
    opts = opts or {}
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    if purpose == "idle" then return nil, "unsupported", "idle_binding_owned_by_idle_lane" end
    local row, status, reason = SpatialBakeStore.getBinding(ownerType, ownerId, key, purpose)
    if not row then return nil, mapStatus(status), reason end

    local canonical = row.canonical
    if opts.sourceFingerprint ~= nil and canonical.sourceFingerprint ~= nil
        and tostring(opts.sourceFingerprint) ~= tostring(canonical.sourceFingerprint) then
        SpatialBakeStore.deleteEntry("binding", row.identity)
        return nil, "stale", "binding_source_changed"
    end

    local result, resultStatus, resultReason = resolvePointedPlacement(row, opts)
    if not result and resultStatus == "stale" and resultReason == "binding_source_changed" then
        SpatialBakeStore.deleteEntry("binding", row.identity)
    end
    return result, resultStatus, resultReason
end

































function SpatialPlacementResolver.resolveHardFurniture(opts)
    opts = opts or {}
    local function veto(reason)
        if SpatialCounters.isEnabled() then
            SpatialCounters.add("hardFurniture.veto:" .. tostring(reason), 1)
        end
        return nil, "miss", reason
    end

    if not ScheduleConfig.SPATIAL_BACKGROUND_FURNITURE then
        return nil, "unsupported", "background_furniture_disabled"
    end
    local npcId = opts.npcId
    local key = SpatialIdentity.normalizeCellKey(opts.cellKey)
    local purpose = opts.purpose
    if npcId == nil or not key or (purpose ~= "seat" and purpose ~= "bed") then
        return veto("F9:bad_request")
    end


    if opts.ambient == true then return veto("F9:ambient_request") end




    if opts.guaranteed ~= true then return veto("F1:not_guaranteed") end
    local ownerType, ownerId = opts.ownerType, opts.ownerId
    if ownerType == nil or ownerId == nil or tostring(ownerId) == "" then
        return veto("F1:no_owner")
    end



    if type(opts.activeSet) == "table" and opts.activeSet[tostring(npcId)] then
        return veto("F3:active_actor")
    end
    if opts.actor ~= nil and opts.actor ~= false then
        local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")
        if Relocator.isPlayerObservingNpc(opts.actor) then
            return veto("F3:observed")
        end
    end



    local row, status, reason = SpatialBakeStore.getBinding(ownerType, ownerId, key, purpose)
    if not row then return nil, mapStatus(status), "F1:" .. tostring(reason or status) end
    local canonical = row.canonical
    if canonical.purpose ~= purpose then
        return nil, "corrupt", "F2:binding_purpose_mismatch"
    end
    if canonical.mode ~= "hard" then return veto("F9:preferred_binding") end
    if opts.sourceFingerprint ~= nil and canonical.sourceFingerprint ~= nil
        and tostring(opts.sourceFingerprint) ~= tostring(canonical.sourceFingerprint) then
        SpatialBakeStore.deleteEntry("binding", row.identity)
        return nil, "stale", "F2:binding_source_changed"
    end





    if NPCState.isHostile(npcId) then return veto("F7:hostile") end
    local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
    local f7 = Blacklist.backgroundFurnitureDurableVeto(key, purpose)
    if f7 then return veto("F7:" .. f7) end
    if SequenceRunQuery.playsIn(npcId) then return veto("F6:sequence_run") end
    if SequenceRoutineHold.isHeld(npcId) then return veto("F6:routine_hold") end
    if opts.allowInstant == false then return veto("F6:allow_instant_false") end
    local movementKeys = {
        "sequenceReturn", "convReturn", "journeyWalk", "scheduleDeparture",
        "pendingArrivalWalk", "pendingTransitionWalk", "pendingExteriorTravel",
    }
    for i = 1, #movementKeys do
        if PCIntentStore.hasKey(npcId, movementKeys[i]) then
            return veto("F6:movement_intent:" .. movementKeys[i])
        end
    end



    local pointed = type(canonical.pointed) == "table" and canonical.pointed or nil
    if not pointed then return nil, "corrupt", "F2:missing_pointed" end
    local objectId = pointed.objectId ~= nil and tostring(pointed.objectId) or nil
    if not objectId or objectId == "" then return nil, "corrupt", "F2:missing_object_id" end
    local slotIndex = tonumber(pointed.slotIndex) or 1
    local conflict = SittingSeatUtils.findDurableFurnitureConflict(
        npcId, objectId, slotIndex, opts.roster)
    if conflict then return veto("F4:durable_conflict:" .. conflict) end


    local liveOwner, liveReason = SittingSeatUtils.findLiveFurnitureOwner(
        objectId, npcId, slotIndex)
    if liveOwner then return veto("F5:live_conflict:" .. liveOwner) end
    if liveReason then return veto("F5:" .. tostring(liveReason)) end


    local liveObj = opts.live
    if liveObj == nil then
        local found = world.getObjectByFormId("FormId:" .. objectId)
        if found ~= nil and (not found.isValid or found:isValid()) then
            liveObj = found
        end
    end
    if liveObj == nil and opts.requireLive == true then
        return veto("F8:object_not_loaded")
    end
    local result, resultStatus, resultReason = resolvePointedPlacement(row, {
        live = liveObj,
        durableOnly = liveObj == nil,
    })
    if not result then
        local prefix = resultStatus == "stale" and "F8:" or "F2:"
        return nil, mapStatus(resultStatus), prefix .. tostring(resultReason)
    end

    result.source = purpose == "seat" and "cached_hard_seat" or "cached_hard_bed"
    result.hard = true
    result.purpose = purpose
    if SpatialCounters.isEnabled() then
        SpatialCounters.add("hardFurniture.hit." .. purpose, 1)
    end
    return result, "hit"
end











function SpatialPlacementResolver.resolveForAssignment(opts)
    if type(opts) ~= "table" then return nil, "miss", "bad_request" end

    local kind = opts.kind
    if kind == nil then
        if opts.door ~= nil or opts.sourceCellKey ~= nil or opts.destinationCellKey ~= nil then
            kind = "door"
        elseif opts.furniture ~= nil or (opts.objectId ~= nil and opts.interaction ~= nil) then
            kind = "furniture"
        elseif opts.hardFurniture ~= nil or opts.guaranteed ~= nil then
            kind = "hardFurniture"
        elseif opts.binding ~= nil then
            kind = "binding"
        elseif opts.npcId ~= nil then
            kind = "idle"
        end
    end

    if kind == "hardFurniture" or kind == "backgroundFurniture" then
        local hard = opts.hardFurniture or opts
        return SpatialPlacementResolver.resolveHardFurniture(hard)
    end

    if kind == "door" then
        local door = opts.door or opts
        return SpatialPlacementResolver.resolveDoorRoute(
            door.sourceCellKey, door.destinationCellKey, door.sourceDoorId,
            door.variant, door.slotIndex)
    end

    if kind == "idle" then
        if opts.npcId == nil or opts.cellKey == nil then return nil, "miss", "bad_request" end


        local IdlePlacement = require("scripts.ProceduralChatter.Spatial.Idle.IdlePlacement")
        local result, reason = IdlePlacement.resolveForIdle(
            opts.npcId, SpatialIdentity.normalizeCellKey(opts.cellKey), opts.ctx)
        if result then return result, "hit" end
        return nil, "miss", reason
    end

    if kind == "furniture" then
        local furniture = opts.furniture or opts
        return SpatialPlacementResolver.resolveFurnitureSlot(
            furniture.cellKey, furniture.objectId, furniture.interaction,
            furniture.profileId, furniture.slotIndex, furniture.targetHash, furniture.live,
            furniture.origin)
    end

    if kind == "binding" then
        local binding = opts.binding or opts
        return SpatialPlacementResolver.resolveBinding(
            binding.ownerType, binding.ownerId, binding.cellKey, binding.purpose,
            { live = binding.live, sourceFingerprint = binding.sourceFingerprint })
    end

    return nil, "miss", "unknown_kind"
end







local function liveDoorSlot(doorId, variant, slotIndex)
    if doorId == nil or tostring(doorId) == "" then return nil, "missing_door_id" end
    local door = world.getObjectByFormId("FormId:" .. tostring(doorId))
    if not door then return nil, "door_not_loaded" end
    if not types.Door.objectIsInstance(door) then return nil, "not_a_door" end

    local insidePos = types.Door.destPosition(door)
    local insideRot = types.Door.destRotation(door) or door.rotation
    if not insidePos or not insideRot then return nil, "no_destination" end

    local basis, basisErr = SpatialPlacementResolver.rotationBasis(insideRot)
    if not basis then return nil, basisErr end



    local OccupancyTracker = require("scripts.ProceduralChatter.Schedule.OccupancyTracker")
    local Config = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
    local isSolo = (variant == "door" or variant == nil)
    local index = isSolo and 1 or math.max(1, tonumber(slotIndex) or 1)
    local pos = OccupancyTracker.getGridSlot("", insidePos, insideRot, index,
        Config.DOOR_ARRIVAL_SPACING,
        isSolo and Config.DOOR_ARRIVAL_FORWARD or nil)
    return {
        position = { x = pos.x, y = pos.y, z = pos.z },
        yaw = basis.yaw,
        yawOnly = basis.yawOnly,
    }
end





function SpatialPlacementResolver.compareDoorRoute(opts)
    opts = opts or {}
    local sourceKey = opts.sourceCellKey or opts.source or opts.cell
    local destKey = opts.destinationCellKey or opts.destination or opts.dest
    local doorId = opts.doorId or opts.sourceDoorId or opts.objectId
    local variant = opts.variant
    local slotIndex = tonumber(opts.slot)
    if variant == nil then
        variant = slotIndex == nil and "door" or "spread"
    end
    if variant == "door" or variant == nil then
        slotIndex = 0
    else
        slotIndex = math.max(1, slotIndex or 1)
    end

    local cached, status, reason = SpatialPlacementResolver.resolveDoorRoute(
        sourceKey, destKey, doorId, variant, slotIndex)
    local out = {
        kind = "door",
        status = cached and "hit" or mapStatus(status),
        reason = reason,
        variant = variant,
        slotIndex = slotIndex,
        cached = cached,
    }
    if not cached then return out end

    local live, liveErr = liveDoorSlot(doorId, variant, slotIndex)
    out.live = live
    if not live then
        out.error = liveErr
        out.withinTolerance = false
        return out
    end

    local cp, lp = cached.position, live.position
    local dx, dy, dz = cp.x - lp.x, cp.y - lp.y, cp.z - lp.z
    local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
    local yawDelta = math.abs(util.normalizeAngle(tonumber(cached.yaw) - tonumber(live.yaw)))
    out.diff = { position = distance, yaw = yawDelta }
    out.tolerances = { position = POSITION_TOLERANCE, yaw = YAW_TOLERANCE }
    out.withinTolerance = distance <= POSITION_TOLERANCE and yawDelta <= YAW_TOLERANCE
    return out
end







function SpatialPlacementResolver.compareBedRoute(opts)
    opts = opts or {}
    local cellKey = opts.cellKey or opts.cell
    local objectId = opts.objectId or opts.bedId
    local slotIndex = tonumber(opts.slot) or 1
    local result, status, reason = SpatialPlacementResolver.resolveFurnitureSlot(
        cellKey, objectId, "sleep", opts.profileId, slotIndex, opts.targetHash, opts.live, opts.origin)

    local out = {
        kind = "bed",
        status = result and "hit" or mapStatus(status),
        reason = reason,
        slotIndex = slotIndex,
        cached = result,
    }
    if not result then return out end

    local parity = result.evidence and result.evidence.parity or nil
    if parity then
        out.live = {
            poseDistance = tonumber(parity.poseDistance),
            yawDelta = tonumber(parity.yawDelta),
            exitDistance = tonumber(parity.exitDistance),
            winnerSource = parity.winnerSource,
            livePose = result.evidence.livePose,
            liveYaw = result.evidence.liveYaw,
            liveExit = result.evidence.liveExit,
        }
        out.diff = {
            position = out.live.poseDistance,
            yaw = out.live.yawDelta,
            exit = out.live.exitDistance,
        }
        out.tolerances = { position = POSITION_TOLERANCE, yaw = YAW_TOLERANCE }
        out.withinTolerance = parity.ok == true
        out.paritySource = "write_time_live_path"
    else
        out.withinTolerance = nil
        out.paritySource = "unavailable"
    end
    return out
end








function SpatialPlacementResolver.compareSeatRoute(opts)
    opts = opts or {}
    local cellKey = opts.cellKey or opts.cell
    local objectId = opts.objectId or opts.seatId
    local slotIndex = tonumber(opts.slot) or 1
    local result, status, reason = SpatialPlacementResolver.resolveFurnitureSlot(
        cellKey, objectId, "sit", opts.profileId, slotIndex, opts.targetHash, opts.live, opts.origin)

    local out = {
        kind = "seat",
        status = result and "hit" or mapStatus(status),
        reason = reason,
        slotIndex = slotIndex,
        cached = result,
    }
    if not result then return out end

    local parity = result.evidence and result.evidence.parity or nil
    if parity then
        out.live = {
            poseDistance = tonumber(parity.poseDistance),
            yawDelta = tonumber(parity.yawDelta),
            winnerDistance = tonumber(parity.winnerDistance),
            winnerSource = parity.winnerSource,
            candidateId = parity.candidateId,
            livePose = result.evidence.livePose,
            liveYaw = result.evidence.liveYaw,
            liveApproach = result.evidence.liveApproach,
        }
        out.diff = {
            position = out.live.poseDistance,
            yaw = out.live.yawDelta,
            winner = out.live.winnerDistance,
        }
        out.tolerances = { position = POSITION_TOLERANCE, yaw = YAW_TOLERANCE }
        out.withinTolerance = parity.ok == true
        out.paritySource = "write_time_live_path"
    else
        out.withinTolerance = nil
        out.paritySource = "unavailable"
    end
    return out
end




function SpatialPlacementResolver.compareSpatialCache(opts)
    opts = opts or {}
    local kind = opts.kind
    if kind == nil or kind == "door" then
        return SpatialPlacementResolver.compareDoorRoute(opts)
    end
    if kind == "bed" then
        return SpatialPlacementResolver.compareBedRoute(opts)
    end
    if kind == "seat" or kind == "sit" then
        return SpatialPlacementResolver.compareSeatRoute(opts)
    end
    return {
        kind = kind,
        status = "unsupported",
        reason = "compare_not_implemented",
    }
end


SpatialPlacementResolver.mapStatus = mapStatus

return SpatialPlacementResolver
