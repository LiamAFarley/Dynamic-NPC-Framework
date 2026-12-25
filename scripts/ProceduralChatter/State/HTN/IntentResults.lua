

local world                    = require("openmw.world")
local SittingGlobal            = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SleepManager             = require("scripts.ProceduralChatter.Managers.SleepManager")
local NPCState                 = require("scripts.ProceduralChatter.State.NPCState")
local Relocator                = require("scripts.ProceduralChatter.Schedule.Relocator")
local SequenceManager          = require("scripts.ProceduralChatter.Managers.SequenceManager")
local Utils                    = require("scripts.ProceduralChatter.Shared.Utils")
local PCIntentStore            = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PostArrivalCoordinator = require("scripts.ProceduralChatter.Schedule.PostArrivalCoordinator")
local Endings                  = require("scripts.ProceduralChatter.Chooser.Endings")

local IntentResults = {}

local function seatResultMatches(ev)
    local seat = PCIntentStore.getKey(ev.npcId, "assignedSeat")
    return require("scripts.ProceduralChatter.Managers.PoseSetup").matches(seat and seat.setup, ev.setup)
end

local function forwardToPlayer(eventName, ev)
    local player = world.players[1]
    if player then
        player:sendEvent(eventName, ev or {})
    end
end








local function correlatedScheduleClear(npcId, key, evOperationId)
    if evOperationId == nil then return nil end
    local intent = PCIntentStore.get(npcId)
    local stored = intent and intent[key]
    if stored and stored.operationId == evOperationId then
        PCIntentStore.clearKey(npcId, key)
        return "cleared"
    end
    Utils.log("[global] stale correlated intent event npcId=%s key=%s evOp=%s; ignored",
        tostring(npcId), tostring(key), tostring(evOperationId))
    return "stale"
end

function IntentResults.onCompleted(ev)
    if not ev or not ev.npcId then return end
    if ev.key == "leanHold" then
        require("scripts.ProceduralChatter.Managers.LeanGlobal").onCompleted(ev)
        return
    end
    if ev.key == 'journeyWalk' then
        require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onResult(ev, true)
        return
    end
    Utils.log("[global] HTN intent completed npcId=%s key=%s reason=%s",
        tostring(ev.npcId), tostring(ev.key), tostring(ev.reason))
    if ev.key == "assignedSeat" then
        if not seatResultMatches(ev) then return end
        if not PCIntentStore.hasKey(ev.npcId, "assignedSeat") and PCIntentStore.hasKey(ev.npcId, "assignedBed") then
            return
        end
        PCIntentStore.clearKey(ev.npcId, ev.key)


        if ev.reason == "stood_up" and SittingGlobal.hasSeatHold(ev.npcId) then return end
        SittingGlobal.forceRelease(ev.npcId)




        local routineActor = Utils.resolveActorHandle(nil, ev.npcId)
        if routineActor then
            Utils.log("[global] seat released for npc=%s: retrying routine claim now", tostring(ev.npcId))
            PostArrivalCoordinator.tryScheduleRoutine(routineActor, { subsystem = "seat_released" })
        end
    elseif ev.key == "floorSleep" then
        PCIntentStore.clearKey(ev.npcId, ev.key)
        Endings.ended(ev.npcId, "woke")
    elseif ev.key == "attend" then


        require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(ev.npcId,
            ev.reason or "completed")
    elseif ev.key == "assignedBed" then













        local retainedByWake = ev.clearAssignedBed == false
            and not NPCState.isHostile(ev.npcId)
        local keepFreshBed = ev.reason == "wake"
            and (SleepManager.isInBed(ev.npcId) or retainedByWake)
            and PCIntentStore.getKey(ev.npcId, "assignedBed") ~= nil
            and not NPCState.isHostile(ev.npcId)
        SleepManager.clearResolvedIntent(ev.npcId, ev.reason, ev)
        if not keepFreshBed then
            PCIntentStore.clearKey(ev.npcId, ev.key)
        end
    elseif ev.key == "scheduleDeparture" then




        local corr = correlatedScheduleClear(ev.npcId, ev.key, ev.operationId)
        if corr == "stale" then return end
        if corr == nil then
            PCIntentStore.clearKey(ev.npcId, ev.key)
        end

    elseif ev.key == "pendingExteriorTravel" then
        local corr = correlatedScheduleClear(ev.npcId, ev.key, ev.operationId)
        if corr == "stale" then return end
        if corr == nil then
            PCIntentStore.clearKey(ev.npcId, ev.key)
        end

    elseif ev.key == "pendingTransitionWalk" then
        local corr = correlatedScheduleClear(ev.npcId, ev.key, ev.operationId)
        if corr == "stale" then return end
        if corr == nil then
            PCIntentStore.clearKey(ev.npcId, ev.key)
        end

    elseif ev.key == "convPartner" then
        local current = PCIntentStore.getKey(ev.npcId, "convPartner")
        if ev.sessionId and (not current or current.sessionId ~= ev.sessionId) then return end
        forwardToPlayer("PC_HTNIntentCompleted", ev)
        PCIntentStore.clearKey(ev.npcId, "convPartner")
    elseif ev.key == "convReturn" then
        local currentReturn = PCIntentStore.getKey(ev.npcId, "convReturn")
        if ev.sessionId ~= nil and (not currentReturn or currentReturn.sessionId ~= ev.sessionId
            or currentReturn.timestamp ~= ev.returnTimestamp) then return end
        require('scripts.ProceduralChatter.Managers.WaitCleanup').deferReturn(ev, currentReturn)
        PCIntentStore.clearKey(ev.npcId, "convReturn")
        PCIntentStore.clearKey(ev.npcId, "preActivityPos")
        Endings.ended(ev.npcId, "walk_home")
    elseif ev.key == "pendingArrivalWalk" and ev.reason == "arrival_complete" then
        Endings.ended(ev.npcId, "arrival_walk")





    else
        if ev.key == "sequenceReturn" then
            local currentReturn = PCIntentStore.getKey(ev.npcId, 'sequenceReturn')
            if ev.runId and (not currentReturn or ev.runId ~= currentReturn.runId
                or (ev.returnCreatedAt ~= nil and ev.returnCreatedAt ~= currentReturn.createdAt)) then return end
            require('scripts.ProceduralChatter.Managers.WaitCleanup').deferReturn(ev, currentReturn)



            SequenceManager.releaseHoldForReturnIntent(ev.npcId, "intent_completed")
            Endings.ended(ev.npcId, "walk_home")
        end
        PCIntentStore.clearKey(ev.npcId, ev.key)
    end
    local actor = Utils.resolveActorHandle(ev.actor, ev.npcId)
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_HTNIntentDirty", {
            key = ev.key,
            returnCompleted = ev.key == "convReturn" and ev.restoreWander == true,
        })
    end
end

function IntentResults.onFailed(ev)
    if ev and ev.key == 'journeyWalk' then
        require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onResult(ev, false)
        return
    end
    if not ev or not ev.npcId then return end
    if ev.key == "assignedSeat" and not seatResultMatches(ev) then return end
    if ev.key == "leanHold" then
        require("scripts.ProceduralChatter.Managers.LeanGlobal").onFailed(ev)
        return
    end
    if ev.key == 'assignedBed' and ev.bedId ~= nil then
        local current = PCIntentStore.getKey(ev.npcId, 'assignedBed')
        if not current or tostring(current.bedId) ~= tostring(ev.bedId)
            or current.gameTime ~= ev.claimGameTime then return end
    end
    if ev.key == "pendingArrivalWalk" then
        local current = PCIntentStore.getKey(ev.npcId, ev.key)
        if current and current.createdAt ~= ev.arrivalCreatedAt then return end
        if ev.reason == "stale_local_arrival_intent" then
            if not current then return end
            Relocator.clearArrivalWalkLedger(ev.npcId, ev.arrivalCreatedAt)
        end
    end
    if ev.key == "convReturn" and ev.sessionId ~= nil then
        local currentReturn = PCIntentStore.getKey(ev.npcId, "convReturn")
        if not currentReturn or currentReturn.sessionId ~= ev.sessionId
            or currentReturn.timestamp ~= ev.returnTimestamp then return end
    end
    Utils.log("[global] HTN intent failed npcId=%s key=%s reason=%s type=%s dist=%s",
        tostring(ev.npcId), tostring(ev.key), tostring(ev.reason),
        tostring(ev.furnitureType), tostring(ev.dist))




    local scheduleCorrKey = ev.key == "scheduleDeparture" or ev.key == "pendingExteriorTravel"
        or ev.key == "pendingTransitionWalk"
    local corrHandled = false
    if scheduleCorrKey and ev.operationId ~= nil then
        local corr = correlatedScheduleClear(ev.npcId, ev.key, ev.operationId)
        if corr == "stale" then return end
        corrHandled = true
    end
    if ev.key == "convPartner" then
        local current = PCIntentStore.getKey(ev.npcId, "convPartner")
        if ev.sessionId and (not current or current.sessionId ~= ev.sessionId) then return end
        require('scripts.ProceduralChatter.Managers.StaleStateCleanup').dropOrphanedConversation(
            Utils.resolveActorHandle(ev.actor, ev.npcId), ev.npcId, NPCState.get(ev.npcId))
        forwardToPlayer("PC_HTNIntentFailed", ev)
    end
    if not corrHandled then
        if ev.key == "sequenceReturn" then
            local currentReturn = PCIntentStore.getKey(ev.npcId, "sequenceReturn")
            if ev.runId and (not currentReturn or ev.runId ~= currentReturn.runId
                or (ev.returnCreatedAt ~= nil and ev.returnCreatedAt ~= currentReturn.createdAt)) then return end

            SequenceManager.releaseHoldForReturnIntent(ev.npcId, "intent_failed")
            Endings.ended(ev.npcId, "walk_home_failed")
        elseif ev.key == "floorSleep" then
            Endings.ended(ev.npcId, "woke")
        end


        if ev.key ~= "assignedSeat" and ev.key ~= "attend" then PCIntentStore.clearKey(ev.npcId, ev.key) end
    end
    if ev.key == "assignedSeat" then
        local seat = PCIntentStore.getKey(ev.npcId, "assignedSeat")
        SittingGlobal.forceRelease(ev.npcId)
        if seat and ev.unreached then
            require("scripts.ProceduralChatter.Managers.SeatRoutes").block(ev.npcId, seat.candidateId)
        end
        if seat and seat.setup then
            require("scripts.ProceduralChatter.Managers.PoseSetup").reply(seat.setup, ev.npcId, false,
                ev.reason or "seat_walk_failed")
        end
        local actor = Utils.resolveActorHandle(ev.actor, ev.npcId)
        if actor and Utils.isObjValid(actor) then
            actor:sendEvent("PC_SeatWalkFailed", {})
        end
    elseif ev.key == "attend" then
        require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(ev.npcId,
            "intent_failed")
    elseif ev.key == "assignedBed" then
        SleepManager.clearResolvedIntent(ev.npcId)
        Endings.ended(ev.npcId, "bed_walk_failed")





        local bedState = NPCState.get(ev.npcId)
        if bedState == "pending_sleep" or bedState == "sleeping" then
            NPCState.clear(ev.npcId)
        end
    elseif ev.key == "scheduleDeparture" then
        Relocator.clearActiveDeparture(ev.npcId, ev.operationId)
    elseif ev.key == "pendingTransitionWalk" then
        Relocator.clearActiveTransition(ev.npcId, ev.operationId)
    elseif ev.key == "pendingArrivalWalk" then
        local s = NPCState.get(ev.npcId)
        if s == "arriving" or s == "returning" or s == "traveling_home"
            or s == "traveling_to_destination" then
            NPCState.clear(ev.npcId)
        end

        if PCIntentStore.getKey(ev.npcId, "attend") ~= nil then
            require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(ev.npcId,
                "arrival_failed")
        else
            Endings.ended(ev.npcId, "arrival_failed")
        end
    elseif ev.key == "convReturn" then
        NPCState.clear(ev.npcId)
        PCIntentStore.clearKey(ev.npcId, "preActivityPos")
        Endings.ended(ev.npcId, "walk_home_failed")
    end




    local actor = Utils.resolveActorHandle(ev.actor, ev.npcId)
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_HTNIntentDirty", { key = ev.key })
    end
end


return IntentResults
