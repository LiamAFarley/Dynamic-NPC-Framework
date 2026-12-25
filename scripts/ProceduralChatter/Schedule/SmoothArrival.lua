



local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleUtils  = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Materializer   = require('scripts.ProceduralChatter.Schedule.Materializer')
local NPCState       = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore  = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local PCLog            = require('scripts.ProceduralChatter.Shared.PCLog')
local DistanceArrivalGate = require('scripts.ProceduralChatter.Schedule.DistanceArrivalGate')
local DoorChain         = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain')

local SmoothArrival  = {}



local function replacedSince(ev)
    local intent = PCIntentStore.getKey(ev.npc.id, "pendingArrivalWalk")
    return ev.arrivalCreatedAt ~= nil and intent ~= nil and intent.createdAt ~= ev.arrivalCreatedAt
end

function SmoothArrival.onArrivalComplete(ev)
    if not ev or not ev.npc then
        PCLog.debug("[Relocator] onArrivalComplete ABORT no npc")
        return
    end
    local npcId = ev.npc.id
    if replacedSince(ev) then
        PCLog.debug("[Relocator] onArrivalComplete IGNORE replaced walk npc=%s", tostring(npcId))
        return
    end
    local arrivalOpts = {
        startWander = true,
        wanderPackage = ev.wanderPackage,
        static = ev.static,
    }
    if NPCState.isHostile(npcId) then
        PCLog.debug("[Relocator] onArrivalComplete ABORT hostile npc=%s", tostring(npcId))
        RelocatorState.arrivingNpcs[npcId] = nil
        PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
        return
    end
    local arrival = RelocatorState.arrivingNpcs[npcId]
    if arrival then
        arrivalOpts.wanderPackage = arrivalOpts.wanderPackage or arrival.wanderPackage
        arrivalOpts.static = arrivalOpts.static or arrival.static
    end

    if not arrival then
        PCLog.debug("[Relocator] onArrivalComplete stale completion npc=%s", tostring(npcId))



        local storedIntent = PCIntentStore.getKey(npcId, "pendingArrivalWalk")
        local authoredFinalPos = storedIntent and storedIntent.source == "schedule_final_pos"
        if authoredFinalPos then
            local Scheduler = ScheduleUtils.getScheduler()
            Materializer.finishScheduleArrival(npcId, ev.npc, {})
            Scheduler.onArrivedDoor({
                npc = ev.npc,
                moduleName = storedIntent.moduleName,
                skipProfileArrival = true,
            })
        else
            Materializer.finishScheduleArrival(npcId, ev.npc, arrivalOpts)
        end
        return
    end

    PCLog.debug("[Relocator] onArrivalComplete npc=%s module=%s", tostring(npcId), tostring(arrival.moduleName))
    Materializer.consumeArrivalQueue(npcId, arrival)
    RelocatorState.arrivingNpcs[npcId] = nil
    PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
    local skipProfileArrival = arrival.targetSource == "schedule_final_pos"

    local Scheduler = ScheduleUtils.getScheduler()
    local assignment = Scheduler.getAssignment(npcId)
    if arrival.moduleName == "return_to_origin" then
        Materializer.finishScheduleArrival(npcId, ev.npc, arrivalOpts)
    elseif assignment then
        Materializer.finishScheduleArrival(npcId, ev.npc, {})
        Scheduler.onArrivedDoor({
            npc = ev.npc,
            moduleName = arrival.moduleName,
            skipProfileArrival = skipProfileArrival,
        })
    else





        Materializer.finishScheduleArrival(npcId, ev.npc, arrivalOpts)
    end
end

function SmoothArrival.onArrivalFailed(ev)
    if not ev or not ev.npc then
        PCLog.debug("[Relocator] onArrivalFailed ABORT no npc")
        return
    end
    local npcId = ev.npc.id
    if replacedSince(ev) then
        PCLog.debug("[Relocator] onArrivalFailed IGNORE replaced walk npc=%s", tostring(npcId))
        return
    end
    if NPCState.isHostile(npcId) then
        PCLog.debug("[Relocator] onArrivalFailed ABORT hostile npc=%s", tostring(npcId))
        RelocatorState.arrivingNpcs[npcId] = nil
        PCIntentStore.clearKey(npcId, "pendingArrivalWalk")
        return
    end
    local arrival = RelocatorState.arrivingNpcs[npcId]
    local arrivalOpts = {
        startWander = true,
        wanderPackage = ev.wanderPackage or (arrival and arrival.wanderPackage) or nil,
        static = ev.static or (arrival and arrival.static) or nil,
    }
    local yaw = (arrival and arrival.yaw) or ev.yaw
    local targetPos = (arrival and arrival.targetPos) or (ev and ev.targetPos) or nil

    PCLog.debug("[Relocator] onArrivalFailed npc=%s targetPos=%s", tostring(npcId), tostring(targetPos))
    RelocatorState.arrivingNpcs[npcId] = nil

    if ScheduleUtils.isValidNpc(ev.npc) and targetPos then
        ScheduleUtils.safeSetEnabled(ev.npc, true)
        local currentCell = (arrival and arrival.cellKey) or NPCState.currentCellNameForProfile(ev.npc)
        local rotation = yaw ~= nil and require('scripts.ProceduralChatter.Spatial.SpatialPlacementResolver').yawRotation(yaw) or nil
        local tpOk = ScheduleUtils.safeTeleport(ev.npc, currentCell, targetPos, { rotation = rotation })
        local refreshed = tpOk and ScheduleUtils.findNpcById(npcId) or (not tpOk and ev.npc or nil)

        if tpOk and yaw ~= nil and not (arrival and arrival.placed) and ScheduleUtils.findActiveNpcById(npcId) then
            local slotPos = ScheduleUtils.positionToTable(targetPos)
            if slotPos then
                local createdAt = ScheduleUtils.nowSeconds()
                RelocatorState.arrivingNpcs[npcId] = {
                    moduleName = (arrival and arrival.moduleName) or ev.moduleName,
                    targetPos = targetPos,
                    yaw = yaw,
                    createdAt = createdAt,
                    placed = true,
                    targetSource = (arrival and arrival.targetSource) or ev.source,
                    wanderPackage = arrivalOpts.wanderPackage,
                    static = arrivalOpts.static,
                }
                PCIntentStore.set(npcId, "pendingArrivalWalk", {
                    slotPos = slotPos,
                    yaw = yaw,
                    createdAt = createdAt,
                    source = (arrival and arrival.targetSource) or ev.source,
                    moduleName = (arrival and arrival.moduleName) or ev.moduleName,
                    wanderPackage = arrivalOpts.wanderPackage,
                    static = arrivalOpts.static,
                })
                if ScheduleUtils.isValidNpc(refreshed) then
                    refreshed:sendEvent("PC_HTNIntentDirty", { key = "pendingArrivalWalk" })
                end
                PCLog.debug("[Relocator] onArrivalFailed queued post-teleport completion npc=%s",
                    tostring(npcId))
            end
            return
        end
        Materializer.finishScheduleArrival(npcId, refreshed, arrivalOpts)
        PCLog.debug("[Relocator] onArrivalFailed teleport+wander npc=%s cell='%s'", tostring(npcId),
            tostring(currentCell))
    else
        Materializer.finishScheduleArrival(npcId, ev.npc, arrivalOpts)
        PCLog.debug("[Relocator] onArrivalFailed finish only npc=%s", tostring(npcId))
    end
end



local function clearTransitionIntent(npcId, operationId)
    local stored = PCIntentStore.getKey(npcId, "pendingTransitionWalk")
    if not stored or (operationId ~= nil and stored.operationId ~= operationId) then return false end
    PCIntentStore.clearKey(npcId, "pendingTransitionWalk")
    return true
end

function SmoothArrival.onTransitionComplete(ev)
    if not ev or not ev.npc then
        PCLog.debug("[Relocator] onTransitionComplete ABORT no npc")
        return
    end
    local npcId = ev.npc.id
    if NPCState.isHostile(npcId) then
        PCLog.debug("[Relocator] onTransitionComplete ABORT hostile npc=%s", tostring(npcId))
        RelocatorState.activeTransitions[npcId] = nil
        clearTransitionIntent(npcId, ev.operationId)
        return
    end
    local trans = RelocatorState.activeTransitions[npcId]
    if not trans then
        PCLog.debug("[Relocator] onTransitionComplete SKIP no transition record npc=%s", tostring(npcId))

        if clearTransitionIntent(npcId, ev.operationId) then
            require('scripts.ProceduralChatter.Schedule.Relocator').tripLost(npcId, "no_transition_record")
        end
        return
    end


    if trans.operationId ~= nil and ev.operationId ~= trans.operationId then
        PCLog.debug(
            "[Relocator] onTransitionComplete IGNORE stale operation npc=%s evOp=%s ledgerOp=%s",
            tostring(npcId), tostring(ev.operationId), tostring(trans.operationId))
        return
    end
    DistanceArrivalGate.clear(RelocatorState, npcId, trans.operationId, 'physical_completion')




    local forceRequested = ev.forceRequested == true or ev.forced == true
    if forceRequested then
        local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId,
            ScheduleUtils.canonicalIdentityString(trans.dest and trans.dest.destCellName))
        if not mayForce then

            RelocatorState.activeTransitions[npcId] = nil
            clearTransitionIntent(npcId, ev.operationId)
            if trans.dest and trans.dest.destCellName then
                OccupancyTracker.release(trans.dest.destCellName, npcId)
            end
            local state = NPCState.get(npcId)
            if state == "departing" or state == "transitioning" then
                NPCState.clear(npcId)
            end
            PCLog.debug(
                "[Relocator] transition STALL (no force) npc=%s reason=%s policy=%s dist=%s",
                tostring(npcId), tostring(ev.reason), tostring(forceReason), tostring(ev.distance))
            if ScheduleUtils.isValidNpc(ev.npc) then
                ev.npc:sendEvent("PC_HTNIntentDirty", {})
            end
            require('scripts.ProceduralChatter.Schedule.Relocator').tripLost(npcId, "force_forbidden")
            return
        end
        PCLog.debug("[Relocator] onTransitionComplete FORCE PERMITTED npc=%s reason=%s policy=%s",
            tostring(npcId), tostring(ev.reason), tostring(forceReason))
    end

    PCLog.debug("[Relocator] onTransitionComplete npc=%s", tostring(npcId))

    local anchorNpc = ScheduleUtils.findNpcById(npcId)
    if not ScheduleUtils.isValidNpc(anchorNpc) then
        PCLog.debug("[Relocator] onTransitionComplete DEFER npc=%s (no live handle before anchor)",
            tostring(npcId))
        trans.npc = nil
        RelocatorState.activeTransitions[npcId] = trans
        return
    end
    trans.npc = anchorNpc
    local chain = trans.doorChain
    local legIndex = tonumber(trans.legIndex)

    local enterLeg = tonumber(ev.chainLeg) or (not forceRequested and legIndex)
    if chain and enterLeg and enterLeg < #chain then
        DoorChain.enterNextCell(npcId, anchorNpc, trans, chain, enterLeg)
        return
    end
    local Relocator = require('scripts.ProceduralChatter.Schedule.Relocator')
    if forceRequested and not ScheduleUtils.playerIsInCell(trans.dest.destCellName)
        and not Relocator.isPlayerObservingNpc(anchorNpc) then
        Relocator.finishOutOfSight(npcId, ev.reason)
        return
    end
    if not Relocator.enterDestination(npcId, anchorNpc, trans.dest, chain) then
        Relocator.noWayIn(npcId, anchorNpc, trans.dest)
    end
end

return SmoothArrival
