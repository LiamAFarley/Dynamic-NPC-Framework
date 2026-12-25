


local types             = require('openmw.types')
local core              = require('openmw.core')
local SleepState        = require("scripts.ProceduralChatter.Sleep.State")
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils             = require("scripts.ProceduralChatter.Shared.Utils")
local PCLog             = require("scripts.ProceduralChatter.Shared.PCLog")

local TrackPolicy        = require("scripts.ProceduralChatter.Shared.TrackPolicy")


local SEAT_WAKE_SECONDS, SEAT_DOZE_SECONDS, SEAT_UNANSWERED_SECONDS = 1.6, 4.0, 5.0

local RETURN_SECONDS = 20

return function(WakeController)
    local WakeDialogue = {}

    local sleeperActivationInstalled = false




    function WakeDialogue.installSleeperActivationGuard()
        if sleeperActivationInstalled then return end
        local Activation = require('openmw.interfaces').Activation
        sleeperActivationInstalled = true
        Activation.addHandlerForType(types.NPC, function(object, actor)
            if not object or not object.id then return end
            local npcId = object.id
            if SleepState.allowDialogueActivation[npcId] then
                SleepState.allowDialogueActivation[npcId] = nil
                return nil
            end
            if SleepState.dialogueQueue[npcId] then
                return false
            end
            local seatWake = SleepState.seatWakes[npcId]
            if seatWake then
                if seatWake.opened then return nil end
                return false
            end
            if TrackPolicy.sleepsSeated(npcId)
                and (NPCState.get(npcId) == "sitting" or PCIntentStore.hasKey(npcId, "floorSleep")) then

                SleepState.seatWakes[npcId] = { npc = object, activator = actor,
                    openAt = core.getSimulationTime() + SEAT_WAKE_SECONDS }
                object:sendEvent("PC_SeatSleepAwake", { awake = true })
                return false
            end
            local state = NPCState.get(npcId)
            local inBed = state == "sleeping" or NPCState.isSleeping(npcId)
                or SleepState.bedNpcs[npcId] ~= nil
            if not inBed then return nil end
            local queued = SleepState.dialogueQueue[npcId]
            require("scripts.ProceduralChatter.Managers.SleepManager").onWakeForDialogue({
                npc = object,
                activator = actor,
            })
            if SleepState.dialogueQueue[npcId] or queued then
                return false
            end
            return nil
        end)
    end

    function WakeDialogue.setDialogueMenuActive(active)
        SleepState.dialogueMenuActive = active
    end






    local function armDeferredReturn(npcId)
        SleepState.deferredReturnNpcs[npcId] = nil
        if not PCIntentStore.hasKey(npcId, "assignedBed") then return end
        if PCIntentStore.hasKey(npcId, "wakeRequest") then return end
        if NPCState.isHostile(npcId) then return end
        local s = NPCState.get(npcId)
        local idleish = s == nil or s == "" or s == "idle"
            or s == "at_destination" or s == "at_home"
        if not idleish then


            return
        end

        local bed = PCIntentStore.getKey(npcId, "assignedBed")
        bed.returnUntil = core.getSimulationTime() + RETURN_SECONDS
        PCIntentStore.setSilent(npcId, "assignedBed", bed)
        NPCState.set(npcId, "pending_sleep")
        local npc = Utils.resolveActorHandle(nil, npcId)
        if npc then
            npc:sendEvent("PC_HTNIntentDirty", {})
        end
        PCLog.debug("[SleepManager] dialogue-close return armed npc=%s", tostring(npcId))
    end







    function WakeDialogue.onDialogueWindowClose()
        local now = core.getSimulationTime()
        for npcId, m in pairs(SleepState.deferredReturnNpcs) do
            if type(m) == "table" then
                m.armAfter = now + 1.5
            end
        end
        for _, wake in pairs(SleepState.seatWakes) do
            if wake.opened then wake.sleepAt = now + SEAT_DOZE_SECONDS end
        end
    end






    function WakeDialogue.sweepDeferredReturns(now)
        if SleepState.dialogueMenuActive then return end
        for npcId, wake in pairs(SleepState.seatWakes) do
            local npc = Utils.resolveActorHandle(wake.npc, npcId)
            if not npc then
                SleepState.seatWakes[npcId] = nil
            elseif not wake.opened then
                if now >= wake.openAt then
                    wake.opened, wake.sleepAt = true, now + SEAT_UNANSWERED_SECONDS
                    SleepState.allowDialogueActivation[npcId] = true
                    npc:sendEvent("PC_ActivateBy", { activator = wake.activator })
                end
            elseif now >= wake.sleepAt then
                SleepState.seatWakes[npcId] = nil
                npc:sendEvent("PC_SeatSleepAwake", { awake = false })
            end
        end
        for npcId, m in pairs(SleepState.deferredReturnNpcs) do
            local markedAt = type(m) == "table" and m.t or m
            local due = (type(m) == "table" and m.armAfter) or (markedAt + 5.0)
            if now >= due then
                armDeferredReturn(npcId)
            end
        end
    end


    return WakeDialogue
end
