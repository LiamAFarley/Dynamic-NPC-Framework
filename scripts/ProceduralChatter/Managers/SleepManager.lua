


local world                = require('openmw.world')
local NPCState             = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore        = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local WakeController       = require("scripts.ProceduralChatter.Sleep.WakeController")
local SleepState           = require("scripts.ProceduralChatter.Sleep.State")

local SleepManager = {}
local BedRecovery = require("scripts.ProceduralChatter.Sleep.BedRecovery")

function SleepManager.resetRuntimeState()
    WakeController.resetRuntimeState()
    require('scripts.ProceduralChatter.Sleep.BedExitStore').resetRuntimeState()
    SleepState.resetRuntimeState()
end

local SleepPoseBridge = require('scripts.ProceduralChatter.Sleep.SleepPoseBridge')(SleepManager)
SleepManager.onHTNBedPose = SleepPoseBridge.onHTNBedPose
SleepManager.onHTNWakePose = SleepPoseBridge.onHTNWakePose

local SleepCellLifecycle = require('scripts.ProceduralChatter.Sleep.SleepCellLifecycle')(SleepManager)
SleepManager.reconcileSleepHour = SleepCellLifecycle.reconcileSleepHour
SleepManager.onCellChange = SleepCellLifecycle.onCellChange

local SleepUpdate = require('scripts.ProceduralChatter.Sleep.SleepUpdate')(SleepManager)
SleepManager.onUpdate = SleepUpdate.onUpdate

function SleepManager.clearForScheduleRelocation(npcId, npc, opts)
    WakeController.clearForScheduleRelocation(npcId, npc, opts)
end

function SleepManager.onWakePositionFound(ev)
    WakeController.onWakePositionFound(ev)
end

function SleepManager.onSleepWakeComplete(ev)
    WakeController.onSleepWakeComplete(ev)
end

function SleepManager.onHTNWakeFinished(ev)
    WakeController.onHTNWakeFinished(ev)
    require('scripts.ProceduralChatter.Schedule.modules.Reconcile.EvictionDispatch').onWakeFinished(ev)
end

function SleepManager.forceWake(npcId, immediate, snapToHome, opts)
    WakeController.forceWake(npcId, immediate, snapToHome, opts)
end

function SleepManager.wakeAll(snapToHome)
    WakeController.wakeAll(snapToHome)
end

function SleepManager.isWakeWindow(hour)
    return WakeController.isWakeWindow(hour)
end

function SleepManager.wakeOverdueSleepers(cell, hour, reason)
    WakeController.wakeOverdueSleepers(cell, hour, reason)
end

function SleepManager.isInBed(npcId)
    return WakeController.isInBed(npcId)
end

function SleepManager.clearResolvedIntent(npcId, reason, completion)
    WakeController.clearResolvedIntent(npcId, reason, completion)
end

function SleepManager.setDialogueMenuActive(active)
    WakeController.setDialogueMenuActive(active)
end




function SleepManager.onDialogueWindowClose()
    WakeController.onDialogueWindowClose()
end

function SleepManager.onWaitTimeElapsed(cell)
    WakeController.onWaitTimeElapsed(cell)
    local current = cell
    if not current then
        local player = world.players[1]
        current = player and player.cell
    end


    BedRecovery.validateForCell(current)
end




function SleepManager.onWakeForDialogue(ev)
    if not ev then return end
    local npc = ev.npc
    local activator = ev.activator
    if not npc then return end
    local npcId = npc.id






    if PCIntentStore.getKey(npcId, "wakeRequest") then return end
    local state = NPCState.get(npcId)
    local bedBound = SleepState.bedNpcs[npcId] ~= nil
        or PCIntentStore.getKey(npcId, "assignedBed") ~= nil
        or state == "pending_sleep"
        or state == "sleeping"
    if not bedBound then return end

    print(string.format("[SleepManager] WakeForDialogue: npc=%s", npc.recordId))
    SleepState.dialogueQueue[npcId] = activator
    WakeController.forceWake(npcId, true, false, { dialogue = true, npc = npc })
end




function SleepManager.onCombatStarted(ev)
    if not ev then return end
    local actor = ev.actor
    if not actor then return end
    if SleepState.bedNpcs[actor.id] then
        WakeController.forceWake(actor.id)
    end
end

return SleepManager
