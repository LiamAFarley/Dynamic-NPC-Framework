

local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ConversationManager = require("scripts.ProceduralChatter.Managers.ConversationManager")
local ActivityManager = require("scripts.ProceduralChatter.Managers.ActivityManager")
local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SleepManager = require("scripts.ProceduralChatter.Managers.SleepManager")
local PostArrivalCoordinator = require("scripts.ProceduralChatter.Schedule.PostArrivalCoordinator")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")

local JourneyStore = require("scripts.ProceduralChatter.Schedule.Journeys.JourneyStore")

local HostilityHandler = {}





local function journeyFight(actor, targets)
    require("scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector").onFight(actor, targets)
end


local function onAnimal(ev, hostile)
    if hostile then
        PCIntentStore.set(ev.npcId, "hostile", true)
        NPCState.set(ev.npcId, "hostile")
        journeyFight(ev.actor, ev.targets)
    else
        PCIntentStore.clearKey(ev.npcId, "hostile")
        NPCState.clear(ev.npcId)
        require('scripts.ProceduralChatter.Chooser.Endings').ended(ev.npcId, "hostility_cleared")
    end
    ev.actor:sendEvent("PC_HTNIntentDirty", {})
end

function HostilityHandler.onHostilityStarted(ev)
    if not ev then return end
    if ev.animal then return onAnimal(ev, true) end
    local actor = ev.actor
    local npcId = ev.npcId or (actor and actor.id)
    if not npcId then return end
    actor = Utils.resolveActorHandle(actor, npcId) or actor

    Utils.log("[global] onHostilityStarted npc=%s id=%s",
        tostring(actor and actor.recordId), tostring(npcId))





    PCIntentStore.set(npcId, "hostile", true)
    NPCState.set(npcId, "hostile")

    require("scripts.ProceduralChatter.Managers.LeanGlobal").onHostility(npcId, ev.leanExitToken)


    require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(npcId, "hostility")

    require("scripts.ProceduralChatter.Managers.SittingGlobal").cancelSeatQuestion(npcId)



    SequenceManager.cancelForNpc(npcId, "hostility")

    ConversationManager.abortHostile(actor, npcId)

    ActivityManager.clearForNpc(actor or npcId, "hostility")



    local standExitPos
    if actor then
        local snapshot = PCIntentStore.getKey(npcId, "assignedSeat")
        standExitPos = snapshot and snapshot.entryAnchor or nil
    end
    if actor then
        SittingGlobal.onCancelSittingForNpc({ npc = actor, reason = "hostility", standExitPos = standExitPos })
    end
    SittingGlobal.forceRelease(npcId, true)

    SleepManager.forceWake(npcId)



    NPCState.set(npcId, "hostile")
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_HTNIntentDirty", {})
    end
    if actor then journeyFight(actor, ev.targets) end
end

function HostilityHandler.onHostilityCleared(ev)
    if not ev then return end
    if ev.animal then return onAnimal(ev, false) end
    local actor = ev.actor
    local npcId = ev.npcId or (actor and actor.id)
    if not npcId then return end
    actor = Utils.resolveActorHandle(actor, npcId) or actor

    Utils.log("[global] onHostilityCleared npc=%s id=%s",
        tostring(actor and actor.recordId), tostring(npcId))


    if NPCState.get(npcId) == "hostile" then
        NPCState.clear(npcId)
    end
    PCIntentStore.clearKey(npcId, "hostile")
    require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, "hostility_cleared")
    if actor and Utils.isObjValid(actor) then
        actor:sendEvent("PC_HTNIntentDirty", {})
    end


    if actor and not JourneyStore.owns(npcId) then
        PostArrivalCoordinator.evaluate(actor, "hostility_cleared")
    end
end

return HostilityHandler
