

local core = require('openmw.core')
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local storage = require("openmw.storage")
local seatHoldSection = storage.globalSection("PC_SeatHolds")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local FurnitureClaimIndex = require("scripts.ProceduralChatter.Shared.FurnitureClaimIndex")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local SeatRoutes = require("scripts.ProceduralChatter.Managers.SeatRoutes")
local world

return function(SittingGlobal, runtime)
    local heldSeats = runtime.heldSeats
    local HOLD_RECONCILE_SECONDS = 90

    local function vec3ToPlain(v)
        if not v then return nil end
        local x, y, z = v.x, v.y, v.z
        if tonumber(x) and tonumber(y) and tonumber(z) then
            return { x = x, y = y, z = z }
        end
        return nil
    end

    local function publishSeatHold(npcId, hold)
        local slot = FurnitureRegistry.getHeldSlot(npcId)
        if not slot then
            seatHoldSection:set(tostring(npcId), nil)
            FurnitureClaimIndex.noteHold(npcId, nil)
            return
        end



        local exitPos = nil
        local reg = FurnitureRegistry.findByNpc(npcId)
        local obj = reg and reg.obj
        if obj and Utils.isObjValid(obj) then
            exitPos = vec3ToPlain(FurnitureRegistry.getExitPos(obj, npcId))
        end
        local row = {
            objectId = slot.objId,
            slotIndex = slot.slotIndex,
            pos = vec3ToPlain(slot.pos),
            approachPos = vec3ToPlain(slot.approachPos),
            exitPos = exitPos,
            kind = (hold and hold.kind) or slot.kind or "sequence",
            expiresAt = (hold and hold.expiresAt) or slot.until_,
            runId = hold and hold.runId or nil,


            cellKey = hold and hold.cellKey or nil,
            seat = hold and hold.seat or nil,

            baked = hold and hold.baked or nil,
        }
        seatHoldSection:set(tostring(npcId), row)
        FurnitureClaimIndex.noteHold(npcId, row)
    end

    local function clearPublishedSeatHold(npcId)
        seatHoldSection:set(tostring(npcId), nil)
        FurnitureClaimIndex.noteHold(npcId, nil)
    end

    local hydrateSeatHoldRow
    local hydratePublishedSeatHolds
    local function invalidateHold(npcId, hold, reason)
        SittingGlobal.releaseSeatHold(npcId, reason, hold and hold.runId)
        if hold and hold.baked and hold.runId and SequenceRunQuery.playsIn(npcId)
            and SequenceRunQuery.owningRunIdForNpc(npcId) == tostring(hold.runId) then
            require("scripts.ProceduralChatter.Managers.SequenceManager").cancelRun(hold.runId, reason)
        end
    end




    hydrateSeatHoldRow = function(npc, npcId, row)
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return nil end
        if not (npc and row and row.objectId and row.slotIndex) then return nil end
        if row.cellKey and NPCState.currentCellNameForProfile(npc) ~= row.cellKey then return nil end
        if not world then world = require('openmw.world') end
        local stool = world.getObjectByFormId("FormId:" .. tostring(row.objectId))
        if not stool or not stool:isValid() then return nil end
        if NPCState.currentCellNameForProfile(stool) ~= NPCState.currentCellNameForProfile(npc) then return nil end
        if not SittingSeatUtils.ensureSeatRegistered(stool) then return nil end
        if FurnitureRegistry.claimSlotIndex(stool, npc.id, tonumber(row.slotIndex)) == nil then
            return nil
        end
        local hold = {
            expiresAt = tonumber(row.expiresAt),
            runId = row.runId,
            kind = row.kind or "sequence",
            createdAt = core.getSimulationTime(),
            cellKey = row.cellKey,
            seat = row.seat,
            baked = row.baked,
        }
        heldSeats[npc.id] = hold
        FurnitureRegistry.markHeldByNpc(npc.id, row.expiresAt, row.kind or "sequence")

        local seat = type(row.seat) == "table" and row.seat or nil
        if row.baked and seat and seat.finalPos then
            FurnitureRegistry.fillSlot(stool, npc.id, SittingSeatUtils.tableToVec3(seat.finalPos),
                SittingSeatUtils.angleToForward(seat.facingYaw or 0))
            FurnitureRegistry.setSlotApproach(stool, npc.id, row.approachPos)
            FurnitureRegistry.recordExitPos(stool, npc.id, SittingSeatUtils.tableToVec3(seat.exitPos), nil)
        end
        publishSeatHold(npc.id, hold)
        return hold
    end







    hydratePublishedSeatHolds = function()
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return end
        if not world then world = require('openmw.world') end
        local now = core.getSimulationTime()
        for npcId, row in pairs(seatHoldSection:asTable()) do
            if type(row) ~= "table" then
                SittingGlobal.releaseSeatHold(npcId, "expired_or_invalid_row")
            elseif now >= (tonumber(row.expiresAt) or 0) then
                invalidateHold(npcId, row, "seat_hold_expired")
            else
                local npc = Utils.resolveActorHandle(nil, npcId)
                if npc and Utils.isObjValid(npc)
                    and (not row.cellKey or NPCState.currentCellNameForProfile(npc) == row.cellKey) then
                    local slot = FurnitureRegistry.getHeldSlot(npc.id)
                    if heldSeats[npc.id] and slot
                        and tostring(slot.objId) == tostring(row.objectId)
                        and tonumber(slot.slotIndex) == tonumber(row.slotIndex) then

                    elseif not hydrateSeatHoldRow(npc, npcId, row) then
                        invalidateHold(npc.id, row, "hold_recovery_conflict")
                    end
                end
            end
        end
    end




    function SittingGlobal.releaseSeatHold(npcId, reason, runId)
        if not npcId then return end
        local inFlight = runtime.clipExits[npcId] or SittingState.pendingStandTeleports[npcId]
        if runId ~= nil then
            local live = heldSeats[npcId]
            local row = seatHoldSection:getCopy(tostring(npcId))
            local holdRun = (live and live.runId) or (type(row) == "table" and row.runId) or nil
            local pendingRun = inFlight and inFlight.ev and inFlight.ev.holdSeat and inFlight.ev.runId or nil
            local owner = holdRun or pendingRun
            if owner ~= nil and tostring(owner) ~= tostring(runId) then
                SittingLog.info("[SittingGlobal] seat hold kept npc=%s reason=%s run=%s holder=%s", tostring(npcId),
                    tostring(reason), tostring(runId), tostring(owner))
                return
            end
        end



        clearPublishedSeatHold(npcId)

        if inFlight and inFlight.ev then inFlight.ev.holdSeat = nil end
        local registryHold = FurnitureRegistry.getHeldSlot(npcId)
        local hadHold = heldSeats[npcId] ~= nil or registryHold ~= nil
        heldSeats[npcId] = nil
        if not hadHold then return end
        if registryHold then FurnitureRegistry.releaseByNpc(npcId, true) end
        SittingLog.info("[SittingGlobal] seat hold released npc=%s reason=%s", tostring(npcId), tostring(reason))
    end



    function SittingGlobal.reseatHeld(npcId, runId)
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false end
        local hold = heldSeats[npcId]
        local row = hold or seatHoldSection:getCopy(tostring(npcId))
        if not (type(row) == "table" and type(row.seat) == "table" and tostring(row.runId) == tostring(runId)
            and core.getSimulationTime() < (tonumber(row.expiresAt) or 0)) then
            return false
        end
        local npc = Utils.resolveActorHandle(nil, npcId)
        if not (npc and Utils.isObjValid(npc)) or NPCState.currentCellNameForProfile(npc) ~= row.cellKey then
            return false
        end
        hold = hold or hydrateSeatHoldRow(npc, npcId, row)
        if not hold then return false end
        local SittingSeatRecovery = require("scripts.ProceduralChatter.Managers.SittingSeatRecovery")
        if not SittingSeatRecovery.reseatFromHold(npc, hold.seat) then return false end
        heldSeats[npcId] = nil
        clearPublishedSeatHold(npcId)
        SittingLog.info("[SittingGlobal] seat hold reseated npc=%s", tostring(npcId))
        return true
    end


    function SittingGlobal.getHeldSeat(npcId)
        return FurnitureRegistry.getHeldSlot(npcId)
    end


    function SittingGlobal.hasSeatHold(npcId)
        return heldSeats[npcId] ~= nil
    end


    local function expireSeatHolds()
        local now = core.getSimulationTime()


        if now >= (SittingState.seatHoldSweepAt or 0) then
            SittingState.seatHoldSweepAt = now + 5.0
            hydratePublishedSeatHolds()
        end
        for npcId, hold in pairs(heldSeats) do
            if now >= (hold.expiresAt or 0) then
                invalidateHold(npcId, hold, "seat_hold_expired")
            else




                local sr = PCIntentStore.getKey(npcId, "sequenceReturn")
                local returnOwns = type(sr) == "table" and type(sr.seatReturn) == "table"
                if not returnOwns and not SequenceRunQuery.isNpcActive(npcId)
                    and now >= ((hold.createdAt or 0) + HOLD_RECONCILE_SECONDS) then




                    heldSeats[npcId] = nil
                    clearPublishedSeatHold(npcId)
                    FurnitureRegistry.releaseByNpc(npcId, true)
                    SittingLog.info("[SittingGlobal] seat hold reconcile-released npc=%s (no active run)", tostring(npcId))
                end
            end
        end
    end





    function SittingGlobal.seatSlotFree(objectId, slotIndex, npcId, attending)
        local id, index = tostring(objectId), tonumber(slotIndex) or 1
        local self = tostring(npcId)
        local liveOwner, kind = FurnitureRegistry.slotOwnerById(id, index)
        if liveOwner and (kind == "external" or tostring(liveOwner) ~= self) then return false, "registry_" .. kind end
        if FurnitureClaimIndex.owner(id, index, self) then return false, "claimed" end
        local kept = SittingState.keptSeats[id]
        if kept and kept.npcId ~= self and core.getSimulationTime() < kept.expiresAt then return false, "kept" end
        if not attending
            and require("scripts.ProceduralChatter.Managers.SermonAudience").isSlotReserved(id, index) then
            return false, "attendance"
        end
        return true
    end

    local function ownerMatches(hold, owner)
        if owner.claimToken then return hold.claimToken == owner.claimToken end
        return hold.runId ~= nil and tostring(hold.runId) == tostring(owner.runId)
    end










    function SittingGlobal.holdBakedSeat(npcId, candidateId, owner, seconds, supersedeReturn, granted)
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return nil, "sitting_disabled" end
        if Block.isBlocked(npcId) then return nil, "foreign_control" end
        local t = FrameTiming.mark()
        local function fail(part, reason)
            FrameTiming.part(part, t)
            return nil, reason
        end
        if not granted and not NPCState.canTakeActivitySeat(npcId) then return fail("hold.check", "may_not_sit") end
        if PCIntentStore.getKey(npcId, "assignedSeat") then return fail("hold.check", "already_holds_seat") end
        local oldRow = heldSeats[npcId] or seatHoldSection:getCopy(tostring(npcId))
        local heldBack = require("scripts.ProceduralChatter.Chooser.Returns").held(npcId)
        if oldRow ~= nil and not (supersedeReturn and heldBack and heldBack.seat) then
            return fail("hold.check", "already_holds_seat")
        end
        t = FrameTiming.part("hold.check", t)
        local row, status, reason = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore").getRow("seat",
            candidateId)
        if not row then return fail("hold.row", "row_" .. tostring(reason or status)) end
        local placement, why = FurnitureBakeCodec.decodeSeat(row)
        if not placement then return fail("hold.row", "decode:" .. tostring(why)) end
        if not placement.exit then return fail("hold.row", "no_exit") end
        t = FrameTiming.part("hold.row", t)
        local objectId = tostring(placement.object.objectId)
        local slotIndex = tonumber(placement.slotIndex) or 1
        local npc = Utils.resolveActorHandle(nil, npcId)
        if not (npc and Utils.isObjValid(npc)) then return fail("hold.object", "actor_missing") end
        if not world then world = require('openmw.world') end
        local stool = world.getObjectByFormId("FormId:" .. objectId)
        if not (stool and stool:isValid() and stool.enabled) then return fail("hold.object", "seat_missing") end
        local cellKey = NPCState.currentCellNameForProfile(npc)
        if NPCState.currentCellNameForProfile(stool) ~= cellKey then return fail("hold.object", "seat_other_cell") end
        local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
        local matched, mismatch = FurnitureBakeCodec.matchesLiveSeat(row.canonical,
            SpatialPlacementResolver.liveObjectFacts(stool, "sit", placement.profileId, slotIndex))
        if not matched then return fail("hold.object", tostring(mismatch)) end
        t = FrameTiming.part("hold.object", t)
        local free, taken = SittingGlobal.seatSlotFree(objectId, slotIndex, npcId, owner.attendanceWindowId)
        if not free then return fail("hold.slot", taken) end
        if not SittingSeatUtils.ensureSeatRegistered(stool) then return fail("hold.slot", "seat_not_registerable") end
        local superseded = nil
        if oldRow ~= nil then
            superseded = seatHoldSection:getCopy(tostring(npcId))
            SittingGlobal.releaseSeatHold(npcId, "superseded_by_start", oldRow.runId)
        end
        if FurnitureRegistry.findByNpc(npcId) or not FurnitureRegistry.claimSlotIndex(stool, npcId, slotIndex) then
            SittingGlobal.restoreSupersededHold(npcId, superseded)
            return fail("hold.slot", "claim_race")
        end
        t = FrameTiming.part("hold.slot", t)
        local intent, approachPos, exitPos = SittingSeatUtils.bakedSeatIntent(row, placement, {
            placementKey = require("scripts.ProceduralChatter.Spatial.SpatialIdentity").entryKey("seat", row.identity),
        })
        FurnitureRegistry.fillSlot(stool, npcId, SittingSeatUtils.tableToVec3(intent.finalPos),
            SittingSeatUtils.angleToForward(intent.facingYaw or 0))
        FurnitureRegistry.setSlotApproach(stool, npcId, approachPos or exitPos)
        FurnitureRegistry.recordExitPos(stool, npcId, SittingSeatUtils.tableToVec3(exitPos), nil)
        local expiresAt = core.getSimulationTime() + (tonumber(seconds) or 600)
        local kind = "sequence"
        FurnitureRegistry.markHeldByNpc(npcId, expiresAt, kind)
        local hold = {
            expiresAt = expiresAt,
            runId = owner.runId,
            claimToken = owner.claimToken,
            kind = kind,
            createdAt = core.getSimulationTime(),
            cellKey = cellKey,
            seat = intent,
            baked = true,
        }
        heldSeats[npcId] = hold
        t = FrameTiming.part("hold.build", t)
        publishSeatHold(npcId, hold)
        FrameTiming.part("hold.publish", t)
        SittingLog.info("[SittingGlobal] baked seat held npc=%s stool=%s slot=%s owner=%s", tostring(npcId),
            objectId, tostring(slotIndex), tostring(owner.runId or owner.claimToken))
        return hold, superseded
    end



    function SittingGlobal.rankHeldSeat(npcId, owner, seats, seconds, onDone)
        local npc = Utils.resolveActorHandle(nil, npcId)
        if not (npc and Utils.isObjValid(npc)) then return false, "actor_missing" end
        SeatRoutes.ask(npc, seats, function(ranked)
            if not ranked then return onDone(false, "no_route_answer") end
            local hold = heldSeats[npcId]
            if not (hold and hold.baked and ownerMatches(hold, owner)) then return onDone(false, "hold_missing") end
            local keeps = hold.seat.candidateId
            local why = "seat_unreachable"
            for _, candidateId in ipairs(ranked) do
                if candidateId == keeps then return onDone(true, "ranked") end
                if keeps then
                    local row = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore").getRow("seat", candidateId)
                    local seat = row and row.canonical
                    if seat and SittingGlobal.seatSlotFree(seat.object.objectId, seat.slotIndex, npcId) then
                        SittingGlobal.releaseSeatHold(npcId, "nearer_seat")
                        keeps = nil
                    end
                end
                if not keeps then
                    local taken
                    taken, why = SittingGlobal.holdBakedSeat(npcId, candidateId, owner, seconds, false, true)
                    if taken then return onDone(true, "ranked") end
                end
            end
            onDone(false, why)
        end, owner.runId)
        return true
    end

    local claimSeq = 0




    function SittingGlobal.claimBakedSeatWalked(npcId, candidateId, tags, granted)
        claimSeq = claimSeq + 1
        local owner = { claimToken = "claim:" .. claimSeq, attendanceWindowId = tags.attendanceWindowId }
        local hold, why = SittingGlobal.holdBakedSeat(npcId, candidateId, owner, 30, false, granted)
        if not hold then return false, why end
        local ev = { npcId = npcId, claimToken = owner.claimToken }
        for k, v in pairs(tags) do ev[k] = v end
        local ok, refused = SittingGlobal.promoteHeldSeat(ev)
        if not ok then SittingGlobal.releaseSeatHold(npcId, "claim_failed") end
        return ok, refused
    end


    function SittingGlobal.restoreSupersededHold(npcId, row)
        if type(row) ~= "table" then return end
        local npc = Utils.resolveActorHandle(nil, npcId)
        if not (npc and Utils.isObjValid(npc)) or not hydrateSeatHoldRow(npc, npcId, row) then
            SittingLog.info("[SittingGlobal] superseded seat hold not restored npc=%s", tostring(npcId))
        end
    end

    local function liveRow(npc, stool, intent, correlation)
        local facing = SittingSeatUtils.angleToForward(intent.facingYaw or 0)
        local exitVec = SittingSeatUtils.tableToVec3(intent.exitPos)
        local row = {
            npc = npc,
            stool = stool,
            since = core.getSimulationTime(),
            stoolRecordId = stool.recordId or "",
            seatType = intent.seatType,
            zOffset = intent.zOffset,
            fwdOffset = intent.fwdOffset,
            animationId = intent.animationId,
            animationOffset = intent.animationOffset,
            position = SittingSeatUtils.tableToVec3(intent.finalPos),
            visualAngle = intent.finalYaw or intent.facingYaw or 0,
            exitPos = exitVec,
            approachPos = SittingSeatUtils.tableToVec3(intent.approachPos) or exitVec,
            facingDirection = facing,
            facingYaw = intent.facingYaw,
            slotIndex = intent.slotIndex,
            npcStandingPos = exitVec,
            npcStandingRot = npc.rotation,
            placementKey = intent.placementKey,
            candidateId = intent.candidateId,
            setup = intent.setup,
            trackToken = intent.trackToken,
        }
        for k, v in pairs(correlation or {}) do row[k] = v end
        return row
    end







    function SittingGlobal.promoteHeldSeat(ev)
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false, "sitting_disabled" end
        local npcId = ev.npcId
        local t = FrameTiming.mark()
        local function fail(part, reason)
            FrameTiming.part(part, t)
            return false, reason
        end
        if ev.setup and not require("scripts.ProceduralChatter.Managers.PoseSetup").isWaitingForSeat(npcId, ev.setup) then
            return fail("promote.check", "stale_setup")
        end
        if Block.isBlocked(npcId) then return fail("promote.check", "foreign_control") end
        local npc = Utils.resolveActorHandle(nil, npcId)
        if not (npc and Utils.isObjValid(npc)) then return fail("promote.check", "actor_missing") end
        local hold = heldSeats[npcId]
        local now = core.getSimulationTime()
        if not hold then
            local row = seatHoldSection:getCopy(tostring(npcId))
            if type(row) == "table" and now < (tonumber(row.expiresAt) or 0) then
                hold = hydrateSeatHoldRow(npc, npcId, row)
            end
        end
        if not (hold and type(hold.seat) == "table") then return fail("promote.check", "hold_missing") end
        if not ev.returning and not ownerMatches(hold, ev.setup or ev) then return fail("promote.check", "hold_owner_mismatch") end
        if now >= (tonumber(hold.expiresAt) or 0) then return fail("promote.check", "hold_expired") end
        if hold.cellKey and NPCState.currentCellNameForProfile(npc) ~= hold.cellKey then return fail("promote.check", "cell_mismatch") end
        local slot = FurnitureRegistry.getHeldSlot(npcId)
        local seat = hold.seat
        if not (slot and tostring(slot.objId) == tostring(seat.stoolId)
            and tonumber(slot.slotIndex) == tonumber(seat.slotIndex)
            and (ev.objectId == nil or tostring(ev.objectId) == tostring(seat.stoolId))
            and (ev.slotIndex == nil or tonumber(ev.slotIndex) == tonumber(seat.slotIndex))) then
            return fail("promote.check", "hold_slot_mismatch")
        end
        if not world then world = require('openmw.world') end
        local stool = world.getObjectByFormId("FormId:" .. tostring(seat.stoolId))
        if not (stool and stool:isValid() and stool.enabled) then return fail("promote.check", "seat_missing") end
        if NPCState.currentCellNameForProfile(stool) ~= NPCState.currentCellNameForProfile(npc) then
            return fail("promote.check", "seat_other_cell")
        end
        if PCIntentStore.getKey(npcId, "assignedSeat") or PCIntentStore.getKey(npcId, "leanHold") then
            return fail("promote.check", "pose_already_owned")
        end
        t = FrameTiming.part("promote.check", t)
        local free, why = SittingGlobal.seatSlotFree(seat.stoolId, seat.slotIndex, npcId, ev.attendanceWindowId)
        if not free then return fail("promote.claim", why) end
        if not FurnitureRegistry.claimSlotIndex(stool, npcId, seat.slotIndex) then return fail("promote.claim", "claim_race") end
        t = FrameTiming.part("promote.claim", t)
        heldSeats[npcId] = nil
        SittingState.keptSeats[tostring(seat.stoolId)] = nil
        clearPublishedSeatHold(npcId)
        t = FrameTiming.part("promote.clear", t)
        local data = {}
        for k, v in pairs(seat) do data[k] = v end

        data.skipWalk, data.teleport, data.takeover, data.setup = nil, nil, nil, nil
        data.conversationAngle, data.entry, data.entryOverlay = nil, nil, nil
        data.sequenceRunId, data.sequenceRoleId, data.sequenceStageId, data.sequenceDispatchGeneration = nil, nil, nil, nil
        data.trackToken, data.sleep, data.attendanceWindowId = ev.trackToken, ev.sleep, ev.attendanceWindowId
        local correlation = nil
        local staged = ev.runId ~= nil and not ev.setup and not ev.returning
        if ev.setup then
            data.setup = ev.setup
        elseif staged then
            data.sequenceRunId, data.sequenceRoleId = ev.runId, ev.roleId
            data.sequenceStageId, data.sequenceDispatchGeneration = ev.actionId, ev.dispatchGeneration
            data.entryOverlay = ev.overlay
            if ev.placed then data.teleport, data.skipWalk = true, true end
            correlation = { sequenceRunId = ev.runId, sequenceRoleId = ev.roleId, sequenceStageId = ev.actionId,
                sequenceDispatchGeneration = ev.dispatchGeneration }
        end
        local intent = SittingSeatUtils.buildBakedSeatIntent(seat.stoolId, seat.stoolRecordId, seat.slotIndex, data)
        SittingState.assignedNpcs[npcId] = liveRow(npc, stool, intent, correlation)
        SittingState.pendingStandTeleports[npcId] = nil
        t = FrameTiming.part("promote.build", t)
        PCIntentStore.set(npcId, "assignedSeat", intent)

        if not staged and not ev.setup then NPCState.set(npcId, "traveling_to_seat") end
        t = FrameTiming.part("promote.intent", t)
        npc:sendEvent("PC_CaptureNativeWanderIntent", {})
        npc:sendEvent("PC_ClearWander", {})
        npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
        SittingLog.info("[SittingGlobal] held seat promoted npc=%s stool=%s slot=%s", tostring(npcId),
            tostring(seat.stoolId), tostring(seat.slotIndex))
        if ev.attendanceWindowId or ev.trackToken then

            require("scripts.ProceduralChatter.Managers.AudienceFocus").notifySeated(npcId)
        end
        if staged then
            core.sendGlobalEvent("PC_SequenceSeatClaimed", {
                runId = ev.runId, roleId = ev.roleId, actionId = ev.actionId,
                dispatchGeneration = ev.dispatchGeneration, npcId = npcId,
                stoolId = tostring(seat.stoolId), slotIndex = seat.slotIndex,
            })
        end
        FrameTiming.part("promote.events", t)
        return true
    end


    function SittingGlobal.heldSeatIntent(npcId)
        local hold = heldSeats[npcId] or seatHoldSection:getCopy(tostring(npcId))
        return type(hold) == "table" and hold.seat or nil
    end


    function SittingGlobal.isSeatIdle(npcId)
        local data = SittingState.assignedNpcs[npcId]
        return data ~= nil and data.idleAt ~= nil
    end


    function SittingGlobal.releaseSetupSeat(npcId, reason)
        local npc = Utils.resolveActorHandle(nil, npcId)
        if npc and Utils.isObjValid(npc)
            and SittingGlobal.requestStand(npc, { reason = reason or "setup_released", force = true }) then
            return
        end
        SittingState.assignedNpcs[npcId] = nil
        FurnitureRegistry.releaseByNpc(npcId, true)
        PCIntentStore.clearKey(npcId, "assignedSeat")
        if npc and Utils.isObjValid(npc) then npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" }) end
    end


    function SittingGlobal.clearSeatSetup(npcId)
        local data = SittingState.assignedNpcs[npcId]
        if data then data.setup, data.setupReported = nil, nil end
        local seat = PCIntentStore.getKey(npcId, "assignedSeat")
        if seat and seat.setup then
            local copy = {}
            for k, v in pairs(seat) do copy[k] = v end
            copy.setup = nil
            PCIntentStore.setSilent(npcId, "assignedSeat", copy)
        end
    end

    return { publishedRows = function() return seatHoldSection:asTable() end, publishSeatHold = publishSeatHold, clearPublishedSeatHold = clearPublishedSeatHold,
        hydratePublishedSeatHolds = hydratePublishedSeatHolds, hydrateSeatHoldRow = hydrateSeatHoldRow, expireSeatHolds = expireSeatHolds }
end
