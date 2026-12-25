

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local util = require('openmw.util')
local types = require('openmw.types')
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local Catalog = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfileCatalog")
local FurnitureProfileFallbacks = require("scripts.ProceduralChatter.Shared.FurnitureProfileFallbacks")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SeatPose = require("scripts.ProceduralChatter.HTN.Utils.SeatPose")
local ScalePolicy = require("scripts.ProceduralChatter.Shared.ScalePolicy")
local FurnitureFloorRules = require("scripts.ProceduralChatter.Shared.FurnitureFloorRules")



local world = nil

local SittingSeatUtils = {}


local DEFAULT_SITTING_Z_OFFSET = -36
local DEFAULT_SITTING_FORWARD_OFFSET = -7

SittingSeatUtils.DEFAULT_SITTING_Z_OFFSET = DEFAULT_SITTING_Z_OFFSET
SittingSeatUtils.DEFAULT_SITTING_FORWARD_OFFSET = DEFAULT_SITTING_FORWARD_OFFSET

SittingSeatUtils.EXTERNAL_SITTER_H_RADIUS = 35
SittingSeatUtils.EXTERNAL_SITTER_V_RADIUS = 30
SittingSeatUtils.RELOAD_SITTER_H_RADIUS = 120
SittingSeatUtils.RELOAD_SITTER_V_RADIUS = 100




local function getSittingOffsets(stool)
    if not stool then
        return DEFAULT_SITTING_Z_OFFSET, DEFAULT_SITTING_FORWARD_OFFSET
    end
    local rid = stool.recordId or ""
    local profile = FurnitureProfiles.getChairOffsets(rid)
    if profile then
        return profile.zOffset or DEFAULT_SITTING_Z_OFFSET,
            profile.forwardOffset or DEFAULT_SITTING_FORWARD_OFFSET
    end
    local cell = stool.cell
    local fallback = FurnitureProfileFallbacks.getSittingFallback("stool")


    if fallback then
        local catalogProfile = FurnitureProfiles.getProfileForObject(stool, "sit", nil, cell)
        if catalogProfile then
            return fallback.finalZOffset or DEFAULT_SITTING_Z_OFFSET,
                fallback.finalForwardOffset or DEFAULT_SITTING_FORWARD_OFFSET
        end
    end
    return DEFAULT_SITTING_Z_OFFSET, DEFAULT_SITTING_FORWARD_OFFSET
end

local function angleToForward(angle)
    return util.vector3(math.sin(angle), math.cos(angle), 0)
end

local function applySeatedPoseOffsets(anchor, baseAngle, zOffset, fwdOffset, animationOffset, rotationAngle, scale)
    return SeatPose.applySeatedPoseOffsets(
        anchor, baseAngle, zOffset, fwdOffset, animationOffset, rotationAngle, scale
    )
end

local function vec3ToTable(v)
    if not v then return nil end
    local x, y, z = v.x, v.y, v.z
    if x ~= nil and y ~= nil and z ~= nil then
        return { x = x, y = y, z = z }
    end
    return v
end

local function tableToVec3(v)
    if not v then return nil end
    local x, y, z = v.x, v.y, v.z
    if x ~= nil and y ~= nil and z ~= nil then
        return util.vector3(x, y, z)
    end
    return nil
end

local function yawFromVecOrNum(v)
    if type(v) == "number" then return v end
    if not v then return 0 end
    local x, y = v.x, v.y
    if x ~= nil and y ~= nil then return math.atan2(x, y) end
    return 0
end

local function inferSeatType(stool, data)
    if data and data.seatType then return data.seatType end
    if stool then
        local cell = stool.cell
        local profile = FurnitureProfiles.getProfileForObject(stool, "sit", nil, cell)
        if profile and profile.seatType then return profile.seatType end
        local rid = string.lower(tostring(stool.recordId or ""))
        return SittingSeatUtils.inferSeatTypeFromRecordId(rid)
    end
    return "stool"
end

local function isSingleSeatObject(obj)
    local rid = string.lower(tostring(obj.recordId or ""))
    local seatType = SittingSeatUtils.inferSeatTypeFromRecordId(rid)
    return seatType == "stool"
        or seatType == "barstool"
        or seatType == "backed_chair"
        or seatType == "table_task_chair"
        or rid:find("chair", 1, true) ~= nil
end




function SittingSeatUtils.ensureSeatRegistered(obj)
    if FurnitureProfiles.isFurnitureObjectBlacklisted(obj) then return false end
    if FurnitureRegistry.isRegistered(obj) then return true end

    local cell = obj.cell
    local slots, profile = FurnitureProfiles.getSlots(obj, "sit", cell)
    if slots and #slots > 0 then
        if #slots > 1 and profile.geometryProvider ~= 'authored' and isSingleSeatObject(obj) then
            slots = { slots[1] }
        end
        FurnitureRegistry.register(obj, slots)
        return true
    end
    return false
end

function SittingSeatUtils.isSeatObject(obj)
    if not obj then return false end

    if not (types.Static.objectIsInstance(obj) or types.Activator.objectIsInstance(obj)) then
        return false
    end
    if FurnitureProfiles.isFurnitureObjectBlacklisted(obj) then return false end
    local cell = obj.cell
    return FurnitureProfiles.getProfileForObject(obj, "sit", nil, cell) ~= nil
end








function SittingSeatUtils.resolveSeatEntrancePos(stool, slotIndex, fallbackFacing)
    if not stool or not stool.position then return nil end


    local regSlots = FurnitureRegistry.getSlotStates(stool)
    if regSlots then
        local idx = tonumber(slotIndex) or 1
        local regSlot = regSlots[idx] or regSlots[1]
        if regSlot and regSlot.approachPos then
            local v = SittingSeatUtils.tableToVec3(regSlot.approachPos)
            if v and (v - stool.position):length() >= 20 then
                return v
            end
        end
    end


    local cell = stool.cell
    local slots, profile = FurnitureProfiles.getSlots(stool, "sit", cell)
    if slots and #slots > 0 then
        local idx = tonumber(slotIndex) or 1
        local s = slots[idx] or slots[1]
        if s and s.approachPos then
            local v = SittingSeatUtils.tableToVec3(s.approachPos)
            if v and (v - stool.position):length() >= 20 then
                return v
            end
        end
    end


    if profile and profile.approachOffsets then
        local offset = profile.approachOffsets.front
            or profile.approachOffsets.back
            or profile.approachOffsets.left
            or profile.approachOffsets.right
        if offset then
            local v = Catalog.localOffsetToWorld(stool, offset)
            if v and (v - stool.position):length() >= 20 then
                return v
            end
        end
    end


    local dir = fallbackFacing
    if not dir or (dir.x == 0 and dir.y == 0) then
        local fwd = stool.rotation * util.vector3(0, 1, 0)
        dir = util.vector3(fwd.x, fwd.y, 0)
    end
    if dir:length() > 0.01 then
        dir = dir:normalize()
    else
        dir = util.vector3(0, 1, 0)
    end

    return stool.position + dir * 45
end




function SittingSeatUtils.getObjId(obj)
    return obj and tostring(obj.id) or nil
end

function SittingSeatUtils.isConversationActive(npc)
    if not npc or not npc.id then return false end
    local state = NPCState.get(npc.id)
    if state == "conversation" or state == "pending_conversation" then
        return true
    end
    return PCIntentStore.hasKey(npc.id, "convPartner")
        or PCIntentStore.hasKey(npc.id, "convReturn")
end

function SittingSeatUtils.hasAssignedSeatIntent(npcId)
    return PCIntentStore.hasKey(npcId, "assignedSeat")
end












function SittingSeatUtils.findDurableFurnitureConflict(npcId, objectId, slotIndex, roster)
    local wantedObject = tostring(objectId or "")
    if wantedObject == "" then return nil end
    local wantedSlot = tonumber(slotIndex)
    if type(roster) ~= "table" or #roster == 0 then
        roster = { npcId }
    end
    for i = 1, #roster do
        local otherId = roster[i]
        if otherId ~= nil and tostring(otherId) ~= tostring(npcId) then
            local seat = PCIntentStore.getKey(otherId, "assignedSeat")
            if seat and tostring(seat.stoolId or "") == wantedObject
                and (wantedSlot == nil or tonumber(seat.slotIndex) == wantedSlot) then
                return tostring(otherId)
            end
            local bed = PCIntentStore.getKey(otherId, "assignedBed")
            if bed and tostring(bed.bedId or "") == wantedObject
                and (wantedSlot == nil or tonumber(bed.slotIndex) == wantedSlot) then
                return tostring(otherId)
            end
        end
    end
    return nil
end






function SittingSeatUtils.findLiveFurnitureOwner(objectId, npcId, slotIndex)
    local id = tostring(objectId or "")
    if id == "" then return nil end
    if not world then world = require('openmw.world') end
    local obj = world.getObjectByFormId("FormId:" .. id)
    if not obj or not obj:isValid() then return nil end
    if FurnitureRegistry.isReservedForExternal(obj) then
        return nil, "external_reserved"
    end
    local states = FurnitureRegistry.getSlotStates(obj)
    if not states then return nil end
    local wantedSlot = tonumber(slotIndex)
    if wantedSlot ~= nil then
        local slot = states[wantedSlot]
        if slot and slot.npcId and tostring(slot.npcId) ~= tostring(npcId or "") then
            return tostring(slot.npcId), "slot_owner"
        end
        return nil
    end
    for _, slot in ipairs(states) do
        if slot and slot.npcId and tostring(slot.npcId) ~= tostring(npcId or "") then
            return tostring(slot.npcId), "slot_owner"
        end
    end
    return nil
end




















function SittingSeatUtils.validateStandExit(stool, candidate, refFloorZ, requireClearance)
    return FurnitureFloorRules.validateStandExit(stool, candidate, refFloorZ, requireClearance)
end




function SittingSeatUtils.floorReferenceZ(stool, ...)
    return FurnitureFloorRules.floorReferenceZ(stool, ...)
end












function SittingSeatUtils.buildBakedSeatIntent(stoolId, stoolRecordId, slotIndex, data)
    data = data or {}
    return {
        stoolId = stoolId,
        stoolRecordId = stoolRecordId,
        slotIndex = slotIndex,
        seatType = data.seatType,
        hitPos = data.hitPos,
        finalPos = data.finalPos,
        finalYaw = data.finalYaw,
        approachPos = data.approachPos,
        exitPos = data.exitPos,
        facingYaw = data.facingYaw,

        exitYaw = data.exitYaw,
        conversationAngle = data.conversationAngle,
        entryAnchor = data.entryAnchor,
        zOffset = data.zOffset,
        fwdOffset = data.fwdOffset,
        animationId = data.animationId,
        animationOffset = data.animationOffset,
        surfaceMode = data.surfaceMode,
        rotationMode = data.rotationMode,
        scale = data.scale,
        skipWalk = data.skipWalk,


        teleport = data.teleport,
        takeover = data.takeover,


        attendanceWindowId = data.attendanceWindowId,
        sequenceRunId = data.sequenceRunId,
        sequenceRoleId = data.sequenceRoleId,
        sequenceStageId = data.sequenceStageId,
        sequenceDispatchGeneration = data.sequenceDispatchGeneration,



        placementKey = data.placementKey,
        candidateId = data.candidateId,


        fanSides = data.fanSides,
        entry = data.entry,

        tableId = data.tableId,

        tableTop = data.tableTop,

        tableEdge = data.tableEdge,
        tableReachNear = data.tableReachNear,
        tableReachFar = data.tableReachFar,

        serveAt = data.serveAt,

        entryOverlay = data.entryOverlay,

        setup = data.setup,

        trackToken = data.trackToken,
        sleep = data.sleep,
    }
end



local function fanSides(fan)
    local same, other = {}, {}
    for _, member in ipairs(fan or {}) do
        local list = member.group == "fallback" and other or same
        list[#list + 1] = tostring(member.id)
    end
    return table.concat(#same > 0 and same or other, ",")
end



function SittingSeatUtils.bakedSeatIntent(row, placement, flags)
    flags = flags or {}
    local approachPos = nil
    local winner = placement.winner
    if winner and winner.candidateId and type(placement.fan) == "table" then
        for i = 1, #placement.fan do
            local member = placement.fan[i]
            if member.id == winner.candidateId and member.approachPos then
                approachPos = member.approachPos
                break
            end
        end
    end
    local exitPos = placement.exit or approachPos
    local final = placement.final or {}
    local intent = SittingSeatUtils.buildBakedSeatIntent(tostring(placement.object.objectId),
        placement.object.recordId or "", tonumber(placement.slotIndex) or 1, {
            seatType = placement.seatType,
            hitPos = placement.hitPos,
            finalPos = final.position or placement.hitPos,
            finalYaw = final.yaw or 0,
            approachPos = approachPos or exitPos,
            exitPos = exitPos,
            facingYaw = yawFromVecOrNum(placement.facing),


            entryAnchor = exitPos,
            zOffset = placement.zOffset,
            fwdOffset = placement.fwdOffset,
            animationId = final.animationId,
            animationOffset = final.animationOffset,
            surfaceMode = placement.surfaceMode,
            rotationMode = placement.rotationMode,
            scale = placement.scale or 1.0,
            tableTop = placement.tableTop,
            tableEdge = placement.tableEdge,
            tableReachNear = placement.tableReachNear,
            tableReachFar = placement.tableReachFar,
            serveAt = placement.serveAt,
            skipWalk = flags.skipWalk,
            teleport = flags.teleport,
            placementKey = flags.placementKey,
            candidateId = row.identity,
            fanSides = fanSides(placement.fan),
            attendanceWindowId = flags.attendanceWindowId,
            setup = flags.setup,
            trackToken = flags.trackToken,
            sleep = flags.sleep,
        })
    return intent, approachPos, exitPos
end



SittingSeatUtils.canSleepIn = require("scripts.ProceduralChatter.Shared.SleepSeat").canSleepIn

function SittingSeatUtils.writeAssignedSeatIntent(npc, stool, slotIndex, data, opts)
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false end
    if not npc or not npc.id or not stool or not data then return false end
    if Block.isBlocked(npc.id) then return false end
    local rid = stool.recordId or ""
    local zOffset, fwdOffset = getSittingOffsets(stool)
    if data.zOffset ~= nil then zOffset = data.zOffset end
    if data.fwdOffset ~= nil then fwdOffset = data.fwdOffset end

    local finalPos = data.finalPos or data.seatAnchor or data.hitPos
    local finalYaw = data.finalYaw
    if finalYaw == nil and data.facingDirection then
        finalYaw = yawFromVecOrNum(data.facingDirection)
        if data.animationOffset and data.animationOffset.yawOffset then
            finalYaw = finalYaw + (data.animationOffset.yawOffset * math.pi / 180)
        end
    end
    local resolvedScale = data.scale or ScalePolicy.placementScale(stool) or 1.0



    local existingSeatIntent = PCIntentStore.getKey(npc.id, "assignedSeat")
    local existingEntryAnchor = existingSeatIntent and existingSeatIntent.entryAnchor or nil




    local sameStoolAsPrevious = existingSeatIntent ~= nil
        and tostring(existingSeatIntent.stoolId or "") == tostring(stool.id)
    local placementKey = data.placementKey
        or (sameStoolAsPrevious and existingSeatIntent and existingSeatIntent.placementKey) or nil
    local candidateId = data.candidateId
        or (sameStoolAsPrevious and existingSeatIntent and existingSeatIntent.candidateId) or nil
    local fanSides = data.fanSides
        or (sameStoolAsPrevious and existingSeatIntent and existingSeatIntent.fanSides) or nil
    local entry = sameStoolAsPrevious and existingSeatIntent.slotIndex == slotIndex
        and existingSeatIntent.entry or nil
    local tableId = data.tableTarget and tostring(data.tableTarget.id)
        or (sameStoolAsPrevious and existingSeatIntent.tableId) or nil
    if not tableId and not sameStoolAsPrevious then
        local snap = require("scripts.ProceduralChatter.Shared.CellSnapshot").build(stool.cell,
            "SittingSeatUtils.writeAssignedSeatIntent", { bars = true, tables = true })
        local _, nearest = require("scripts.ProceduralChatter.Shared.SeatTargets").resolve(snap, stool)
        tableId = nearest and tostring(nearest.id) or nil
    end
    local tableTop = data.tableTop or (sameStoolAsPrevious and existingSeatIntent.tableTop) or nil
    local tableEdge = data.tableTop and data.tableEdge or (sameStoolAsPrevious and existingSeatIntent.tableEdge) or nil
    local reachSource = data.tableTop and data or (sameStoolAsPrevious and existingSeatIntent) or {}
    local tableReachNear, tableReachFar = reachSource.tableReachNear, reachSource.tableReachFar





    local exitRef = data.exitPos or (existingSeatIntent and existingSeatIntent.exitPos) or nil
    local refFloorZ = SittingSeatUtils.floorReferenceZ(stool, data.exitPos, data.entryAnchor,
        data.approachPos, existingSeatIntent and existingSeatIntent.exitPos,
        existingSeatIntent and existingSeatIntent.entryAnchor)
    local function validatedExitVec(candidate, requireClearance)
        if not candidate then return nil end
        local ok, v = SittingSeatUtils.validateStandExit(stool, candidate, refFloorZ, requireClearance)
        return ok and v or nil
    end
    local exitVec = validatedExitVec(exitRef, true)
    if existingEntryAnchor and not validatedExitVec(existingEntryAnchor, false) then
        existingEntryAnchor = nil
    end
    local resolvedEntryAnchor = existingEntryAnchor
    if not resolvedEntryAnchor then
        local vec = validatedExitVec(data.entryAnchor or data.exitPos or data.approachPos, false)
        if vec then
            resolvedEntryAnchor = vec3ToTable(vec)
        end
    end



    local sequenceRunId = data.sequenceRunId
        or (existingSeatIntent and existingSeatIntent.sequenceRunId) or nil
    local sequenceRoleId = data.sequenceRoleId
        or (existingSeatIntent and existingSeatIntent.sequenceRoleId) or nil
    local sequenceStageId = data.sequenceStageId
        or (existingSeatIntent and existingSeatIntent.sequenceStageId) or nil
    local sequenceDispatchGeneration = data.sequenceDispatchGeneration
        or (existingSeatIntent and existingSeatIntent.sequenceDispatchGeneration) or nil
    if opts and opts.clearSequenceCorrelation then


        sequenceRunId, sequenceRoleId, sequenceStageId, sequenceDispatchGeneration = nil, nil, nil, nil
    end


    local exitYaw = data.exitYaw
        or (existingSeatIntent and existingSeatIntent.exitYaw) or nil

    PCIntentStore.set(npc.id, "assignedSeat",
        SittingSeatUtils.buildBakedSeatIntent(tostring(stool.id), rid, slotIndex, {
            seatType = inferSeatType(stool, data),
            hitPos = vec3ToTable(data.hitPos or data.seatAnchor or data.position),
            finalPos = vec3ToTable(finalPos),
            finalYaw = finalYaw,
            approachPos = vec3ToTable(data.approachPos or exitVec or data.exitPos),
            exitPos = exitVec and vec3ToTable(exitVec) or nil,
            facingYaw = yawFromVecOrNum(data.facingDirection or data.facingYaw),
            exitYaw = exitYaw,
            conversationAngle = data.conversationAngle,
            entryAnchor = resolvedEntryAnchor,
            zOffset = zOffset,
            fwdOffset = fwdOffset,
            animationId = data.animationId,
            animationOffset = data.animationOffset,
            surfaceMode = data.surfaceMode,
            rotationMode = data.rotationMode,
            scale = resolvedScale,
            skipWalk = opts and opts.skipWalk or nil,
            teleport = opts and opts.teleport or nil,
            takeover = opts and opts.takeover or nil,
            attendanceWindowId = data.attendanceWindowId
                or (sameStoolAsPrevious and existingSeatIntent.attendanceWindowId) or nil,
            sequenceRunId = sequenceRunId,
            sequenceRoleId = sequenceRoleId,
            sequenceStageId = sequenceStageId,
            sequenceDispatchGeneration = sequenceDispatchGeneration,
            placementKey = placementKey,
            candidateId = candidateId,
            fanSides = fanSides,
            entry = entry,
            tableId = tableId,
            tableTop = tableTop,
            tableEdge = tableEdge,
            tableReachNear = tableReachNear,
            tableReachFar = tableReachFar,
            serveAt = data.serveAt or (sameStoolAsPrevious and existingSeatIntent.serveAt) or nil,
            entryOverlay = data.entryOverlay,
            trackToken = sameStoolAsPrevious and existingSeatIntent.trackToken or nil,
            sleep = sameStoolAsPrevious and existingSeatIntent.sleep or nil,
        }))
    if not PCIntentStore.hasKey(npc.id, "assignedSeat") then return false end



    if not (opts and opts.takeover) and (not sameStoolAsPrevious
        or existingSeatIntent.slotIndex ~= slotIndex) then
        NPCState.set(npc.id, "traveling_to_seat")
    end
    npc:sendEvent("PC_HTNIntentDirty", { version = PCIntentStore.getVersion(npc.id) })
    return true
end




SittingSeatUtils.getSittingOffsets = getSittingOffsets
SittingSeatUtils.angleToForward = angleToForward
SittingSeatUtils.applySeatedPoseOffsets = applySeatedPoseOffsets
SittingSeatUtils.vec3ToTable = vec3ToTable
SittingSeatUtils.tableToVec3 = tableToVec3
SittingSeatUtils.yawFromVecOrNum = yawFromVecOrNum
SittingSeatUtils.inferSeatType = inferSeatType

SittingSeatUtils.inferSeatTypeFromRecordId = FurnitureProfileFallbacks.inferSeatType

function SittingSeatUtils.getVisualBaseYaw(seatData)
    return SeatPose.getVisualBaseYaw(seatData)
end

return SittingSeatUtils
