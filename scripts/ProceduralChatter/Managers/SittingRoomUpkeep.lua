



local core = require('openmw.core')
local types = require('openmw.types')
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local SittingEligibility = require("scripts.ProceduralChatter.Managers.SittingEligibility")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingExternalTakeover = require("scripts.ProceduralChatter.Managers.SittingExternalTakeover")
local SittingSeatRecovery = require("scripts.ProceduralChatter.Managers.SittingSeatRecovery")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local CellSnapshot = require("scripts.ProceduralChatter.Shared.CellSnapshot")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SittingEviction = require("scripts.ProceduralChatter.Managers.SittingEviction")

local SittingRoomUpkeep = {}
local lastWindowCheck = {}

local function trackSeatPool(npcId)
    local row = TrackPolicy.goal(npcId)
    local posture = row and row.segment and row.segment.posture
    return posture and posture.seatPool or nil
end

local function isNpcPhysicallyNearAnyStool(npc, stools)
    for _, obj in ipairs(stools or {}) do
        local dp = npc.position - obj.position
        local horiz = math.sqrt(dp.x * dp.x + dp.y * dp.y)
        local vert = math.abs(dp.z)
        if horiz < SittingSeatUtils.EXTERNAL_SITTER_H_RADIUS and vert < SittingSeatUtils.EXTERNAL_SITTER_V_RADIUS then
            return true
        end
    end
    return false
end


local ORPHAN_GRACE_SECONDS = 30

local function processDeferredOrphanCleanup(snap, cellId)
    local npcs = snap and snap.npcs or {}
    local seats = snap and snap.seats or {}
    for _, npc in ipairs(npcs) do
        local npcId = npc.id
        if SittingState.assignedNpcs[npcId] then
            SittingSeatRecovery.clearOrphanMarker(npcId)
        else
            if not PCIntentStore.hasKey(npcId, "assignedSeat") then
                SittingSeatRecovery.clearOrphanMarker(npcId)
            elseif isNpcPhysicallyNearAnyStool(npc, seats) then
                SittingSeatRecovery.clearOrphanMarker(npcId)
            else
                local marker = SittingState.orphanSeatCandidates[npcId]
                local now = core.getSimulationTime()
                if marker
                    and marker.cellId == cellId
                    and marker.generation == SittingState.recoveryGeneration then
                    if now - marker.since >= ORPHAN_GRACE_SECONDS then
                        SittingExternalTakeover.clearOrphanSeatIntent(npc)
                        SittingState.orphanSeatCandidates[npcId] = nil
                        SittingLog.info("[SittingGlobal] ORPHAN_CLEARED npc=%s cell=%s gen=%d after=%.0f",
                            tostring(npc.recordId), tostring(cellId), SittingState.recoveryGeneration or 0,
                            now - marker.since)
                    end
                else
                    SittingState.orphanSeatCandidates[npcId] = {
                        cellId = cellId,
                        generation = SittingState.recoveryGeneration or 0,
                        since = now,
                    }
                    SittingLog.info("[SittingGlobal] ORPHAN_MARKED npc=%s cell=%s gen=%d",
                        tostring(npc.recordId), tostring(cellId), SittingState.recoveryGeneration or 0)
                end
            end
        end
    end
end

local function windowFor(ctx)
    return { day = ctx.dayIndex, from = ctx.hour, untilHour = ctx.nextChangeHour, quest = ctx.questDependent,
        generation = ProfileDataLoader.getGeneration(), policy = ProfileResolver.policyRevision,
        blacklist = Blacklist.actorRevision, record = ctx.actorRecordId,
        generated = ctx.actor and ProfileResolver.generatedProfileFor(ctx.actorRecordId) }
end

local function windowDue(window, day, hour)
    return not window or day ~= window.day or hour < window.from or hour >= window.untilHour
        or window.policy ~= ProfileResolver.policyRevision or window.blacklist ~= Blacklist.actorRevision
        or window.generation ~= ProfileDataLoader.getGeneration()
        or (window.record and window.record ~= "" and window.generated ~= ProfileResolver.generatedProfileFor(window.record))
end



local function seatExempt(npcId)
    if trackSeatPool(npcId) or TrackPolicy.sleeping(npcId) then return true end
    local seat = PCIntentStore.getKey(npcId, "assignedSeat")
    if seat and (seat.authoredTrackToken or seat.attendanceWindowId) then return true end
    return SequenceRunQuery.runSource(seat and seat.sequenceRunId) == "schedule"
        or SequenceRunQuery.runSource(SequenceRunQuery.owningRunIdForNpc(npcId)) == "schedule"
end

local function sitVerdict(npc, cell, cellName, day, hour)
    local ctx = { actor = npc, actorRecordId = string.lower(tostring(npc.recordId or "")),
        cell = cell, cellName = cellName, isExterior = cell.isExterior,
        gridX = cell.gridX, gridY = cell.gridY, dayIndex = day, hour = hour,
        subsystem = "sit", nextChangeHour = 24 }
    local refused, reason = SittingEligibility.ambientSitRefused(npc, ctx)

    if reason == "tier0:foreign_control" then refused = false end
    return refused, reason, ctx
end


function SittingRoomUpkeep.sitRefused(npc, cell)
    if seatExempt(npc.id) then return false end
    local refused, reason = sitVerdict(npc, cell, CellSnapshot.cellKey(cell), TimeService.getDayIndex(),
        TimeService.getHour())
    return refused, reason
end

local function checkHolder(npc, data, cell, cellName, day, hour)
    if SittingSeatUtils.isConversationActive(npc) or seatExempt(npc.id) then return end
    local refused, reason, ctx = sitVerdict(npc, cell, cellName, day, hour)
    if data and not refused then data.sitWindow = windowFor(ctx) end
    if not refused then return end
    if reason == "tier0:dead" then
        require("scripts.ProceduralChatter.Managers.SittingGlobal").onCancelSittingForNpc({ npc = npc, reason = "died" })
        return
    end
    SittingLog.info("[SittingGlobal] Evicting %s: sitting refused (%s)", tostring(npc.recordId), tostring(reason))
    SittingEviction.evict(npc, "sit_policy_off")
end



function SittingRoomUpkeep.recheckAfterConversation(npcId)

    if SittingState.clipExits[npcId] or SittingState.pendingStandTeleports[npcId] then return true end
    if not (ScheduleConfig.SITTING_GLOBAL_ENABLED and SittingState.assignedNpcs[npcId]) then return false end
    local npc = Utils.resolveActorHandle(nil, npcId)
    if not (Utils.isObjValid(npc) and npc.enabled) or types.Actor.isDead(npc) then return false end
    if not SittingRoomUpkeep.sitRefused(npc, npc.cell) then return false end
    SittingLog.info("[SittingGlobal] Evicting %s after its conversation: sitting refused", tostring(npc.recordId))
    SittingEviction.evict(npc, "sit_policy_off")
    return true
end




function SittingRoomUpkeep.checkWindows(cell, heldSeats)
    local quarter = math.floor(core.getGameTime() / 900)
    local last = lastWindowCheck
    if last.quarter == quarter and last.policy == ProfileResolver.policyRevision
        and last.blacklist == Blacklist.actorRevision and last.generation == ProfileDataLoader.getGeneration() then
        return
    end
    last.quarter, last.policy = quarter, ProfileResolver.policyRevision
    last.blacklist, last.generation = Blacklist.actorRevision, ProfileDataLoader.getGeneration()
    local hour, day = TimeService.getHour(), TimeService.getDayIndex()
    local key = CellSnapshot.cellKey(cell)
    for id, data in pairs(SittingState.assignedNpcs) do
        local window = data.sitWindow
        if not SittingState.clipExits[id] and not SittingState.pendingStandTeleports[id]
            and windowDue(window, day, hour) then
            local npc = Utils.resolveActorHandle(nil, id)
            if Utils.isObjValid(npc) and npc.enabled and CellSnapshot.cellKey(npc.cell) == key
                and PCIntentStore.hasKey(id, "assignedSeat") then
                checkHolder(npc, data, cell, key, day, hour)
            end
        end
    end

    local away = {}
    for id, hold in pairs(heldSeats) do
        if hold.runId ~= nil and not SittingState.assignedNpcs[id] then away[#away + 1] = id end
    end
    for _, id in ipairs(away) do
        local npc = Utils.resolveActorHandle(nil, id)
        if Utils.isObjValid(npc) and npc.enabled and not types.Actor.isDead(npc)
            and CellSnapshot.cellKey(npc.cell) == key and SittingRoomUpkeep.sitRefused(npc, cell) then
            SittingEviction.giveUpHeldSeat(npc, "sit_policy_off")
        end
    end
end




function SittingRoomUpkeep.run(cell)
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED or cell.isExterior then return end
    local key = CellSnapshot.cellKey(cell)
    if Blacklist.isCellBlacklisted(key, "sit", false, cell.gridX, cell.gridY) then return end
    local loose = false
    for _, npc in ipairs(cell:getAll(types.NPC)) do
        local id = npc.id
        if SittingState.assignedNpcs[id] then
            if SittingState.orphanSeatCandidates[id] then SittingSeatRecovery.clearOrphanMarker(id) end
        elseif PCIntentStore.hasKey(id, "assignedSeat") or NPCState.get(id) == "sitting"
            or SittingState.orphanSeatCandidates[id] then
            loose = true
        end
    end
    if not loose then return end
    local snap = CellSnapshot.build(cell, "SittingRoomUpkeep.run", { npcs = true, seats = true })
    local seats = {}
    for _, seat in ipairs(snap.seats) do
        SittingSeatUtils.ensureSeatRegistered(seat)
        if not FurnitureRegistry.isOccupied(seat) then seats[#seats + 1] = seat end
    end
    for _, npc in ipairs(snap.npcs) do
        if not SittingState.assignedNpcs[npc.id] then
            if npc.enabled and PCIntentStore.hasKey(npc.id, "assignedSeat") then
                for _, seat in ipairs(seats) do
                    local dp = npc.position - seat.position
                    if dp.x * dp.x + dp.y * dp.y < SittingSeatUtils.RELOAD_SITTER_H_RADIUS ^ 2
                        and math.abs(dp.z) < SittingSeatUtils.RELOAD_SITTER_V_RADIUS
                        and SittingExternalTakeover.recoverPhysicallySeatedNpc(npc, seat, cell) then
                        break
                    end
                end
            elseif NPCState.get(npc.id) == "sitting" and not isNpcPhysicallyNearAnyStool(npc, snap.seats) then
                SittingLog.info("[SittingGlobal] Clearing stale sitting state for %s (not near any stool)", npc.recordId)
                NPCState.clear(npc.id)
            end
        end
    end
    processDeferredOrphanCleanup(snap, key)
end



function SittingRoomUpkeep.expireOrphans(cell)
    local now = core.getSimulationTime()
    for _, marker in pairs(SittingState.orphanSeatCandidates) do
        if now - marker.since >= ORPHAN_GRACE_SECONDS then
            local snap = CellSnapshot.build(cell, "SittingRoomUpkeep.expireOrphans", { npcs = true, seats = true })
            processDeferredOrphanCleanup(snap, snap and snap.cellKey)
            for npcId, left in pairs(SittingState.orphanSeatCandidates) do
                if now - left.since >= ORPHAN_GRACE_SECONDS then SittingState.orphanSeatCandidates[npcId] = nil end
            end
            return
        end
    end
end

function SittingRoomUpkeep.reset()
    lastWindowCheck = {}
end

return SittingRoomUpkeep
