



local core = require('openmw.core')
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SeatRoutes = require("scripts.ProceduralChatter.Managers.SeatRoutes")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local SeatTargets = require("scripts.ProceduralChatter.Shared.SeatTargets")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")

local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")

return function(SittingGlobal, runtime)

    local function candidateOf(row)
        local placement, why = FurnitureBakeCodec.decodeSeat(row)
        if not placement then return nil, "decode:" .. tostring(why) end
        if not placement.exit then return nil, "no_exit" end
        local intent = SittingSeatUtils.bakedSeatIntent(row, placement)
        return { candidateId = row.identity, approach = intent.approachPos, objectId = intent.stoolId,
            slotIndex = intent.slotIndex }
    end



    function SittingGlobal.transferOccupiedSeat(npc, stool, ev)
        local data = SittingState.assignedNpcs[npc.id]
        local seat = PCIntentStore.getKey(npc.id, "assignedSeat")

        if not (data and seat and data.lastSeatPoseAt and data.stool and data.stool:isValid()
            and tostring(data.stool.id) == tostring(stool.id) and tostring(seat.stoolId) == tostring(stool.id)) then
            return false
        end
        if seat.sequenceRunId or data.sequenceRunId then return false end
        data.sequenceRunId = ev.runId
        data.sequenceRoleId = ev.roleId
        data.sequenceStageId = ev.actionId
        data.sequenceDispatchGeneration = ev.dispatchGeneration
        local intent = {}
        for k, v in pairs(seat) do intent[k] = v end
        intent.sequenceRunId = ev.runId
        intent.sequenceRoleId = ev.roleId
        intent.sequenceStageId = ev.actionId
        intent.sequenceDispatchGeneration = ev.dispatchGeneration
        PCIntentStore.setSilent(npc.id, "assignedSeat", intent)
        SittingLog.info("[SittingGlobal] sequence seat transferred in place run=%s npc=%s stool=%s slot=%s",
            tostring(ev.runId), tostring(npc.recordId), tostring(stool.recordId), tostring(seat.slotIndex))
        core.sendGlobalEvent("PC_SequenceSeatClaimed", {
            runId = ev.runId, roleId = ev.roleId, actionId = ev.actionId,
            dispatchGeneration = ev.dispatchGeneration, npcId = npc.id,
            stoolId = SittingSeatUtils.getObjId(stool), slotIndex = seat.slotIndex,
        })
        return true
    end

    local function stageFailed(ev, reason)
        SittingLog.info("[SittingGlobal] sequence seat refused run=%s npc=%s object=%s reason=%s", tostring(ev.runId),
            tostring(ev.npcId), tostring(ev.objectId), tostring(reason))
        core.sendGlobalEvent("PC_SequenceSeatFailed", {
            runId = ev.runId, roleId = ev.roleId, actionId = ev.actionId,
            dispatchGeneration = ev.dispatchGeneration, npcId = ev.npcId, reason = reason,
        })
    end



    local function returnToSeat(ev)
        local npc = Utils.resolveActorHandle(nil, ev.npcId)
        local cellOk = npc and Utils.isObjValid(npc)
            and (ev.cellKey == nil or NPCState.currentCellNameForProfile(npc) == ev.cellKey)
        local ok, why = false, "actor_missing"
        if cellOk then
            ok, why = SittingGlobal.promoteHeldSeat({ npcId = npc.id, objectId = ev.objectId,
                slotIndex = ev.slotIndex, returning = true })
        end
        if ok then return end
        SittingLog.info("[SittingGlobal] sequence return seat refused npc=%s stool=%s slot=%s reason=%s",
            tostring(ev.npcId), tostring(ev.objectId), tostring(ev.slotIndex), tostring(why))
        SittingGlobal.releaseSeatHold(ev.npcId, "sequence_return_invalid")
    end


    local function clearNamedSeat(npcId, stool, slotIndex)
        for index, slot in ipairs(FurnitureRegistry.getSlotStates(stool) or {}) do
            if slot.npcId and tostring(slot.npcId) ~= tostring(npcId) and (not slotIndex or index == slotIndex) then
                SittingGlobal.evictAmbientSitter(slot.npcId, npcId, stool, "sequence_eviction")
            end
        end
    end

    local function askStage(ev, npc)
        local rows, none = SpatialBakeStore.findRowsForObject("seat", npc.cell, ev.objectId,
            { slotIndex = tonumber(ev.slotIndex) })
        local seats, why = {}, "no_seat_row:" .. tostring(none)
        for _, row in ipairs(rows or {}) do
            if not SeatTargets.facingOf(row.canonical.targetHash) then
                local seat, bad = candidateOf(row)
                if seat and SittingGlobal.seatSlotFree(seat.objectId, seat.slotIndex, npc.id) then
                    seats[#seats + 1] = seat
                else
                    why = bad or "seat_taken"
                end
            end
        end
        if #seats == 0 then return stageFailed(ev, why) end
        SeatRoutes.ask(npc, seats, function(ranked)
            if not SequenceRunQuery.isRunActive(ev.runId) then return end
            local reason = ranked and "seat_unreachable" or "no_route_answer"
            for _, candidateId in ipairs(ranked or {}) do
                local ok
                ok, reason = SittingGlobal.claimBakedSeatWalked(npc.id, candidateId, { runId = ev.runId,
                    roleId = ev.roleId, actionId = ev.actionId, dispatchGeneration = ev.dispatchGeneration,
                    overlay = ev.overlay, placed = ev.placed }, true)
                if ok then return end
            end
            stageFailed(ev, reason)
        end, ev.runId)
    end



    function SittingGlobal.requestSequenceSeat(ev)
        if not (ev and ev.npcId and ev.objectId) then return end
        local returning = ev.mode == "sequenceReturn"
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then
            if returning then return SittingGlobal.releaseSeatHold(ev.npcId, "sitting_disabled") end
            return stageFailed(ev, "sitting_disabled")
        end
        if returning then return returnToSeat(ev) end
        if ev.held then
            local ok, why = SittingGlobal.promoteHeldSeat(ev)
            if not ok then stageFailed(ev, why) end
            return
        end
        local npc = Utils.resolveActorHandle(nil, ev.npcId)
        if not (npc and Utils.isObjValid(npc)) then return stageFailed(ev, "actor_missing") end
        local stool = require('openmw.world').getObjectByFormId("FormId:" .. tostring(ev.objectId))
        if not (stool and stool:isValid()) then return stageFailed(ev, "seat_object_missing") end
        if NPCState.isHostile(npc.id) then return stageFailed(ev, "hostile") end
        if PCIntentStore.hasKey(npc.id, "assignedBed") then return stageFailed(ev, "bed_claim_live") end
        if SittingGlobal.transferOccupiedSeat(npc, stool, ev) then return end
        if ev.evict then clearNamedSeat(npc.id, stool, tonumber(ev.slotIndex)) end
        if not PCIntentStore.hasKey(npc.id, "assignedSeat") then return askStage(ev, npc) end

        local accepted, why = SittingGlobal.requestStand(npc, { reason = "sequence_seat_change", force = true,
            onResult = function(ok, reason)
                if not SequenceRunQuery.isRunActive(ev.runId) then return end
                if ok then askStage(ev, npc) else stageFailed(ev, reason) end
            end })
        if not accepted then stageFailed(ev, why) end
    end



    function SittingGlobal.walkToAttendanceSeat(npc, binding, audienceKey, onResult)
        local row = SpatialBakeStore.getRow("seat", binding.candidateId)
        local seat, why
        if row then seat, why = candidateOf(row) end
        if not seat then return false, why or "no_seat_row" end
        SeatRoutes.ask(npc, { seat }, function(ranked)
            if not (ranked and ranked[1]) then
                return onResult(false, ranked and "seat_unreachable" or "no_route_answer")
            end
            onResult(SittingGlobal.claimBakedSeatWalked(npc.id, seat.candidateId, {

                attendanceWindowId = require("scripts.ProceduralChatter.Managers.SermonAudience")
                    .currentAudienceKey(audienceKey) }, true))
        end)
        return true
    end



    function SittingGlobal.cancelSeatQuestion(npcId, runId)
        SeatRoutes.cancel(npcId, runId)
    end


    function SittingGlobal.releaseSequenceSeat(ev)
        if not (ev and ev.npcId) then return end
        local function reply(ok, reason)
            core.sendGlobalEvent("PC_SequenceSeatReleased", {
                runId = ev.runId, roleId = ev.roleId, actionId = ev.actionId,
                dispatchGeneration = ev.dispatchGeneration, npcId = ev.npcId, ok = ok, reason = reason,
            })
        end
        local npc = Utils.resolveActorHandle(nil, ev.npcId)
        if not (npc and Utils.isObjValid(npc)) then return reply(false, "invalid_actor") end
        local snapshot = PCIntentStore.getKey(ev.npcId, "assignedSeat")
        local assigned = SittingState.assignedNpcs[ev.npcId]
        local owner = (snapshot and snapshot.sequenceRunId) or (assigned and assigned.sequenceRunId)
        if owner and tostring(owner) ~= tostring(ev.runId) then
            return reply(false, "seat_owned")
        end
        SeatRoutes.cancel(ev.npcId, ev.runId)
        local accepted, why = SittingGlobal.requestStand(npc, { reason = "sequence_stand", force = true,
            standExitPos = snapshot and (snapshot.entryAnchor or snapshot.exitPos or snapshot.approachPos),
            holdSeat = ev.holdSeat == true, holdKind = "sequence", runId = ev.runId,
            onResult = reply })
        if not accepted then reply(false, why) end
    end

    return {}
end
