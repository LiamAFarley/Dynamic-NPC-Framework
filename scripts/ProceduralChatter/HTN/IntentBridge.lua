

local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local IntentBridge = {}

function IntentBridge.onHTNIntentWrite(ev)
    if not ev or not ev.npcId or not ev.key then return end




    local existingSnapshot
    if ev.key == "assignedSeat" and ev.value ~= nil then


        existingSnapshot = PCIntentStore.getSnapshot(ev.npcId)
        local seat = existingSnapshot and existingSnapshot.assignedSeat
        if not seat or seat.stoolId ~= ev.value.stoolId or seat.slotIndex ~= ev.value.slotIndex
            or not require("scripts.ProceduralChatter.Managers.PoseSetup").matches(seat.setup, ev.value.setup) then
            PCLog.debug("[IntentBridge] retired seat update rejected npc=%s", tostring(ev.npcId))
            return
        end
    end
    if (ev.key == "sequenceAction" or ev.key == "seatedSequence") and type(ev.value) == "table" and ev.value.runId then


        if not require("scripts.ProceduralChatter.Sequences.SequenceRunStore").acceptsAction(ev.value.runId) then
            PCLog.info("[IntentBridge] %s write for ended run %s dropped npc=%s", tostring(ev.key),
                tostring(ev.value.runId), tostring(ev.npcId))
            return
        end
    end
    if ev.key == "convPartner" and ev.merge then
        existingSnapshot = PCIntentStore.getSnapshot(ev.npcId)
        local existing = existingSnapshot and existingSnapshot.convPartner
        local expectedSession = ev.value and ev.value.sessionId
        local storedSession = existing and existing.sessionId
        if expectedSession == nil or storedSession == nil or expectedSession ~= storedSession then
            PCLog.warn(
                "[IntentBridge] convPartner merge rejected npc=%s expectedSession=%s storedSession=%s",
                tostring(ev.npcId), tostring(expectedSession), tostring(storedSession))
            return
        end
    end

    local changed = false

    if ev.silent and not ev.merge then
        changed = PCIntentStore.setSilent(ev.npcId, ev.key, ev.value)
    elseif ev.merge then
        local existing = existingSnapshot or PCIntentStore.getSnapshot(ev.npcId)
        local merged = Utils.mergeTable(existing and existing[ev.key], ev.value)
        changed = PCIntentStore.set(ev.npcId, ev.key, merged)
    elseif ev.value == nil then
        changed = PCIntentStore.clearKey(ev.npcId, ev.key)
    else
        changed = PCIntentStore.set(ev.npcId, ev.key, ev.value)
    end

    if ev.key == "convPartner" then
        local stored = PCIntentStore.getKey(ev.npcId, "convPartner")
        local expectedSession = ev.value and ev.value.sessionId
        local storedSession = stored and stored.sessionId
        local committed = (ev.value == nil and stored == nil)
            or (expectedSession ~= nil and storedSession == expectedSession)
        if committed then
            PCLog.info(
                "[IntentBridge] convPartner committed npc=%s session=%s changed=%s",
                tostring(ev.npcId), tostring(expectedSession), tostring(changed))
        else
            PCLog.warn(
                "[IntentBridge] convPartner commit failed npc=%s expectedSession=%s storedSession=%s",
                tostring(ev.npcId), tostring(expectedSession), tostring(storedSession))
            return
        end
    end

    if ev.silent or not changed then return end

    local actor = Utils.resolveActorHandle(ev.npc, ev.npcId)
    if actor then
        actor:sendEvent("PC_HTNIntentDirty", { key = ev.key })
    end
end

return IntentBridge
