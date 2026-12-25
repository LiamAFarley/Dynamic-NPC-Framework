




local core = require('openmw.core')
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local SeatRoutes = require("scripts.ProceduralChatter.Managers.SeatRoutes")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local SittingEligibility = require("scripts.ProceduralChatter.Managers.SittingEligibility")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SeatPolicy = require("scripts.ProceduralChatter.Shared.SeatPolicy")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local world

return function(SittingGlobal, runtime)
    local heldSeats = runtime.heldSeats

    local KEEP_SECONDS = 60

    local PASSING = { foreign_control = true, sequence_run = true, routine_hold = true, allow_instant_false = true,
        seat_not_registerable = true }

    local function passing(reason)
        return PASSING[reason] == true or tostring(reason):find("^movement_intent:") ~= nil
    end

    local function seatObject(objectId)
        if not world then world = require('openmw.world') end
        local obj = world.getObjectByFormId("FormId:" .. tostring(objectId))
        return Utils.isObjValid(obj) and obj or nil
    end



    local function refusal(npc, effective, ambient)
        local npcId = npc.id
        local hour = TimeService.getHour()
        local cell = npc.cell
        if Blacklist.isCellBlacklisted(cell.name, "sit", cell.isExterior, cell.gridX, cell.gridY) then
            return "cell_blacklisted", false
        end
        if ambient and not ProfileResolver.isSubsystemEnabledEffective(effective, "sit") then
            return "profile_sit_off", false
        end
        local blacklisted, why = SittingEligibility.isActorBlacklisted(npc, hour)
        if blacklisted then return "blacklisted:" .. tostring(why), false end
        if ServicePolicy.isBlockedModMerchant(npc) then return "mod_merchant", false end
        if SittingSeatUtils.isConversationActive(npc) then return "talking", true end
        if heldSeats[npcId] or FurnitureRegistry.getHeldSlot(npcId) then return "seat_held", true end

        if ambient and (SittingState.recoverySuppressedUntil[npcId] or 0) > core.getSimulationTime() then
            return "just_stood", true
        end
        if not NPCState.canSit(npcId) then return "busy", true end
        return nil
    end



    local function makeRoom(npc, seats)
        for _, seat in ipairs(seats) do
            local obj = seatObject(seat.objectId)
            local slots = obj and FurnitureRegistry.getSlotStates(obj)
            local slot = slots and slots[seat.slotIndex]
            local holderId = slot and slot.ownerKind == "pc" and slot.npcId
            local row = holderId and TrackPolicy.goal(holderId)
            local posture = row and row.segment and row.segment.posture
            if holderId and holderId ~= npc.id and not (posture and posture.seatPool)
                and not FurnitureRegistry.getHeldSlot(holderId)
                and not require("scripts.ProceduralChatter.Managers.SermonAudience").isSlotReserved(seat.objectId, seat.slotIndex)
                and (SittingGlobal.isStandingUp(holderId)
                    or SittingGlobal.evictAmbientSitter(holderId, npc.id, obj, "seat_pool_eviction")) then
                SittingState.keptSeats[seat.objectId] = { npcId = npc.id,
                    expiresAt = core.getSimulationTime() + KEEP_SECONDS }
                return true
            end
        end
        return false
    end






    function SittingGlobal.serveTrackSeat(npc, row, opts)
        if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return false, "sitting_disabled", false end
        local npcId, cell = npc.id, npc.cell
        if cell.isExterior then return false, "exterior", false end
        if SeatRoutes.isPending(npcId) then return "pending" end
        local ambient = not opts.pool and not opts.sleep
        local effective = ProfileResolver.sharedEffective({ actor = npc,
            actorRecordId = string.lower(tostring(npc.recordId or "")), cell = cell,
            cellName = NPCState.currentCellNameForProfile(npc), isExterior = false, gridX = cell.gridX,
            gridY = cell.gridY, dayIndex = TimeService.getDayIndex(), hour = TimeService.getHour(),
            subsystem = "sit" })
        local why, passes = refusal(npc, effective, ambient)
        if why then return false, why, passes end

        local policy = ProfileResolver.getFurniturePolicyFromEffective(effective, "sit")
        local radius = ambient and (tonumber(effective.sittingRadius) or ScheduleConfig.SIT_SCAN_DISTANCE) or math.huge
        local Resolver = opts.pool and require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")
        local from = npc.position
        local wanted, free = {}, {}
        for _, seat in ipairs(require("scripts.ProceduralChatter.Chooser.CellAccess").view(cell).seats) do
            local fits
            if opts.pool then
                local obj = seatObject(seat.objectId)
                fits = obj ~= nil and Resolver.matchesPool(npc, obj, opts.pool)
            else
                fits = SeatPolicy.allowed(policy, seat.ident, seat.objectId)
                    and (not opts.sleep or SittingSeatUtils.canSleepIn(seat.snapshot))
            end
            if fits then
                local p = seat.position
                local dx, dy, dz = p.x - from.x, p.y - from.y, p.z - from.z
                local flat = dx * dx + dy * dy
                local score = SeatPolicy.score(policy, seat.ident, math.sqrt(flat)
                    + dz * dz * ScheduleConfig.SIT_Z_SQUARE_SCALE)
                if flat + dz * dz < radius * radius then
                    wanted[#wanted + 1] = { candidateId = seat.candidateId, objectId = seat.objectId,
                        slotIndex = seat.slotIndex, score = score, approach = seat.snapshot.approachPos }
                end
            end
        end
        table.sort(wanted, function(a, b)
            if a.score ~= b.score then return a.score < b.score end
            return a.candidateId < b.candidateId
        end)
        for _, seat in ipairs(wanted) do
            if SittingGlobal.seatSlotFree(seat.objectId, seat.slotIndex, npcId) then free[#free + 1] = seat end
        end
        if opts.ranked and #opts.ranked == 0 then return false, "seat_unreachable", false end
        if #free == 0 then
            local BakeQueue = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")
            if BakeQueue.depth() > 0 or BakeQueue.hasInFlight() then return false, "not_baked", true end
            if opts.pool and makeRoom(npc, wanted) then return false, "seat_freeing", true end
            return false, "no_free_seat", false
        end

        local function place(candidateId)
            local ok, reason = SittingGlobal.claimBakedSeatForBackground(npcId, nil, { guaranteed = true,
                purpose = "seat", candidateId = candidateId, cellKey = SpatialIdentity.normalizeCellKey(cell),
                actor = npc, trackToken = row.token, sleep = opts.sleep })
            if ok then require("scripts.ProceduralChatter.Managers.AudienceFocus").notifySeated(npcId) end
            return ok, reason
        end
        if opts.instant and opts.pool then
            local reason
            for _, seat in ipairs(free) do
                local ok
                ok, reason = place(seat.candidateId)
                if ok then return true end
                if passing(reason) then return false, reason, true end
            end
            return false, reason, false
        end

        if opts.ranked then
            local open, reason = {}, "seat_taken"
            for _, seat in ipairs(free) do open[seat.candidateId] = true end
            for _, candidateId in ipairs(opts.ranked) do
                if open[candidateId] then
                    local ok
                    if opts.instant then
                        ok, reason = place(candidateId)
                    else
                        ok, reason = SittingGlobal.claimBakedSeatWalked(npcId, candidateId,
                            { trackToken = row.token, sleep = opts.sleep })
                    end
                    if ok then return true end
                end
            end
            return false, reason, passing(reason)
        end

        for i = #free, ScheduleConfig.SIT_ROUTE_RANK_SIZE + 1, -1 do free[i] = nil end
        local byId = {}
        for _, seat in ipairs(free) do byId[seat.candidateId] = seat end
        SeatRoutes.ask(npc, free, function(ranked)
            local now = TrackPolicy.goal(npcId)
            if not (now and now.token == row.token) then return end
            local reason = ranked and "seat_unreachable" or "no_route_answer"
            local lost = ranked ~= nil and #ranked > 0
            for _, candidateId in ipairs(ranked or {}) do
                local ok
                if opts.instant then
                    ok, reason = place(candidateId)
                else
                    ok, reason = SittingGlobal.claimBakedSeatWalked(npcId, candidateId,
                        { trackToken = row.token, sleep = opts.sleep })
                end
                lost = lost and not SittingGlobal.seatSlotFree(byId[candidateId].objectId, byId[candidateId].slotIndex, npcId)
                if ok then
                    SittingLog.info("[SittingGlobal] track seat npc=%s row=%s seat=%s", tostring(npc.recordId),
                        tostring(row.token), candidateId)
                    return
                end
            end
            SittingLog.info("[SittingGlobal] track seat refused npc=%s row=%s reason=%s", tostring(npc.recordId),
                tostring(row.token), tostring(reason))


            if lost and SittingGlobal.serveTrackSeat(npc, row, opts) then return end

            if opts.onRefused and ranked and not passing(reason) then opts.onRefused(reason) end
        end)
        return "pending"
    end



    function SittingGlobal.sleepInOwnSeat(npc, seat, row)
        if not SittingSeatUtils.canSleepIn(seat) then
            SittingGlobal.onCancelSittingForNpc({ npc = npc, reason = "seated_sleep_seat" })
            return false
        end
        local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
        seat.trackToken, seat.sleep = row.token, true
        PCIntentStore.set(npc.id, "assignedSeat", seat)
        npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
        return true
    end

    return {}
end
