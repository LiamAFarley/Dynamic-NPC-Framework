



local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleUtils  = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local NPCState       = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore  = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local PCLog          = require('scripts.ProceduralChatter.Shared.PCLog')

local ExteriorReturn = {}


function ExteriorReturn.requestExteriorNativeWalk(npc, targetPos, opts)
    if not npc or not targetPos then return false end
    local npcId = npc.id
    local cellKey = opts and opts.cellKey or ScheduleUtils.cellIdentity(npc.cell)
    if not ScheduleUtils.sameCellIdentity(cellKey, ScheduleUtils.cellIdentity(npc.cell)) then return false end
    local yaw = opts and opts.yaw or nil
    RelocatorState.cancelPendingNavmeshForNpc(npcId)
    RelocatorState.activeDepartures[npcId] = nil
    RelocatorState.activeTransitions[npcId] = nil
    RelocatorState.pendingExteriorReturns[npcId] = nil
    RelocatorState.arrivingNpcs[npcId] = {
        moduleName = "return_to_origin",
        targetPos  = targetPos,
        yaw = yaw,
        cellKey = cellKey,
        createdAt  = ScheduleUtils.nowSeconds(),
        wanderPackage = opts and opts.wanderPackage or nil,
        static = opts and opts.static or nil,
    }
    NPCState.set(npcId, "traveling_home")
    local slotPos = ScheduleUtils.positionToTable(targetPos)
    if slotPos then
        PCIntentStore.set(npcId, "pendingArrivalWalk", {
            slotPos = slotPos,
            yaw = yaw,
            cellKey = cellKey,
            createdAt = ScheduleUtils.nowSeconds(),
            wanderPackage = opts and opts.wanderPackage or nil,
            static = opts and opts.static or nil,
        })
    end
    npc:sendEvent("PC_HTNIntentDirty", {})
    PCLog.debug("[Relocator] requestExteriorNativeWalk npc=%s target=%s",
        tostring(npcId), tostring(targetPos))
    return true
end



function ExteriorReturn.redirectDepartureToExteriorReturn(npc, targetPos)
    if not npc or not targetPos then return false end
    local npcId = npc.id
    local dep = RelocatorState.activeDepartures[npcId]
    local trans = RelocatorState.activeTransitions[npcId]
    if not dep and not trans then return false end

    local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
    if dep and dep.mode == "dispatch" and dep.dest and dep.dest.destCellName then
        OccupancyTracker.release(dep.dest.destCellName, npcId)
    elseif trans and trans.dest and trans.dest.destCellName then
        OccupancyTracker.release(trans.dest.destCellName, npcId)
    end

    RelocatorState.activeDepartures[npcId] = nil
    RelocatorState.activeTransitions[npcId] = nil
    RelocatorState.cancelPendingNavmeshForNpc(npcId)
    PCIntentStore.clearKeys(npcId, {
        "scheduleDeparture",
        "pendingTransitionWalk",
    })

    PCLog.debug("[Relocator] redirectDepartureToExteriorReturn npc=%s target=%s",
        tostring(npcId), tostring(targetPos))
    return ExteriorReturn.requestExteriorNativeWalk(npc, targetPos)
end

return ExteriorReturn
