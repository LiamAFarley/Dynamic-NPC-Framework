

local core = require('openmw.core')
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingSeatRecovery = require("scripts.ProceduralChatter.Managers.SittingSeatRecovery")
local ExternalAnimationDetector = require("scripts.ProceduralChatter.Shared.ExternalAnimationDetector")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")

local SittingExternalTakeover = {}

local function isNpcManagedByUs(npc)
    local id = npc.id
    if SittingState.assignedNpcs[id] or SittingSeatUtils.hasAssignedSeatIntent(id) then return true end
    if NPCState.isSitting(id) or NPCState.isSleeping(id) or NPCState.isPendingSleep(id) then return true end
    local state = NPCState.get(id)
    if state == "waking" then return true end
    return false
end

local function clearStaleAssignedSeatIntent(npc, reason)
    if not npc or not npc.id then return false end
    local npcId = npc.id
    if SittingState.assignedNpcs[npcId] then return false end

    local intent = PCIntentStore.get(npcId)
    if not intent or not intent.assignedSeat then return false end

    PCIntentStore.clearKey(npcId, "assignedSeat")
    FurnitureRegistry.releaseByNpc(npcId)

    local state = NPCState.get(npcId)
    if state == "traveling_to_seat" or state == "sitting" then
        NPCState.clear(npcId)
    end

    npc:sendEvent("PC_HTNIntentDirty", { reason = reason or "stale_assigned_seat_cleared" })
    SittingLog.warn("[SittingGlobal] Cleared stale assignedSeat for %s (state=%s reason=%s)",
        tostring(npc.recordId), tostring(state), tostring(reason))
    require("scripts.ProceduralChatter.Chooser.Endings").ended(npcId, "seat_released")
    return true
end

local function clearOrphanSeatIntent(npc)
    return clearStaleAssignedSeatIntent(npc, "orphan_assigned_seat_cleared")
end

local function isNpcNearStool(npc, stool, hRadius, vRadius)
    local dp = npc.position - stool.position
    local horiz = math.sqrt(dp.x * dp.x + dp.y * dp.y)
    local vert = math.abs(dp.z)
    return horiz < hRadius and vert < vRadius
end

local function shouldAttemptPhysicalRecovery(npc)
    if SittingState.assignedNpcs[npc.id] then return false end
    return SittingSeatUtils.hasAssignedSeatIntent(npc.id)
end



local function recoverPhysicallySeatedNpc(npc, stool, cell)
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then return nil end
    if not SittingSeatUtils.hasAssignedSeatIntent(npc.id) then return nil end
    if require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding(npc.id) then return nil end


    local intent = PCIntentStore.get(npc.id)
    if intent.assignedBed or intent.wakeRequest or intent.waitWrapUp
        or intent.scheduleDeparture or intent.pendingArrivalWalk
        or intent.pendingTransitionWalk or intent.pendingExteriorTravel then return nil end
    if ExternalAnimationDetector.getExternalAnimationCategory(npc) == "seated" then
        return nil
    end
    local suppressUntil = SittingState.recoverySuppressedUntil[npc.id]
    if suppressUntil and core.getSimulationTime() < suppressUntil then
        return nil
    end
    if SittingState.assignedNpcs[npc.id] then
        return true
    end
    if SittingSeatRecovery.rebindAssignedSeatIntent(npc, stool, cell, "RECOVERED_FROM_INTENT") then
        return true
    end
    clearStaleAssignedSeatIntent(npc, "intent_rebind_failed")
    return nil
end


local function recoverPhysicallySeatedNpcs(cell, snap)
    if not cell then return end

    local stools = {}
    for _, obj in ipairs(snap.seats) do
        SittingSeatUtils.ensureSeatRegistered(obj)
        if not FurnitureRegistry.isOccupied(obj) then
            table.insert(stools, obj)
        end
    end

    local npcs = snap.npcs

    for _, stool in ipairs(stools) do
        for _, npc in ipairs(npcs) do
            if npc.enabled and SittingSeatUtils.hasAssignedSeatIntent(npc.id)
                and isNpcNearStool(npc, stool, SittingSeatUtils.RELOAD_SITTER_H_RADIUS,
                    SittingSeatUtils.RELOAD_SITTER_V_RADIUS) then
                recoverPhysicallySeatedNpc(npc, stool, cell)
            end
        end
    end
end

SittingExternalTakeover.isNpcManagedByUs = isNpcManagedByUs
SittingExternalTakeover.clearOrphanSeatIntent = clearOrphanSeatIntent
SittingExternalTakeover.clearStaleAssignedSeatIntent = clearStaleAssignedSeatIntent
SittingExternalTakeover.shouldAttemptPhysicalRecovery = shouldAttemptPhysicalRecovery
SittingExternalTakeover.recoverPhysicallySeatedNpc = recoverPhysicallySeatedNpc
SittingExternalTakeover.recoverPhysicallySeatedNpcs = recoverPhysicallySeatedNpcs

return SittingExternalTakeover
