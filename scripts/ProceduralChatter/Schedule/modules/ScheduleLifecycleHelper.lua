




local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local ScheduleLifecycleHelper = {}


local function isObjValid(npc)
    return Utils.isObjValid(npc)
end

local function dbg(fmt, ...)
    PCLog.debug("[ScheduleLifecycleHelper] " .. fmt, ...)
end



function ScheduleLifecycleHelper.dropConversationReturn(npcId)
    if not PCIntentStore.hasKey(npcId, "convReturn") then return end
    PCIntentStore.clearKey(npcId, "convReturn")
    PCIntentStore.clearKey(npcId, "preActivityPos")
    require('scripts.ProceduralChatter.Managers.WaitCleanup').dropReturn(npcId)
end



function ScheduleLifecycleHelper.clearMovementIntents(npcId)
    PCIntentStore.clearScheduleMovementKeys(npcId)
    if PCIntentStore.hasKey(npcId, "sequenceReturn") then
        require('scripts.ProceduralChatter.Managers.SequenceManager').releaseHoldForReturnIntent(npcId,
            "schedule_movement_clear")
        PCIntentStore.clearKey(npcId, "sequenceReturn")
    end
end

function ScheduleLifecycleHelper.clearNpcMovementForSchedule(npc, reason, opts)
    if not isObjValid(npc) then return end
    opts = opts or {}
    dbg("Clearing movement for npc=%s (%s)", tostring(npc.id), tostring(reason))
    local npcId = npc.id
    local stale = NPCState.get(npcId)



    if NPCState.isSleeping(npcId) or stale == "waking"
        or PCIntentStore.hasKey(npcId, "assignedBed")
        or PCIntentStore.hasKey(npcId, "wakeRequest") then
        require('scripts.ProceduralChatter.Managers.SleepManager').clearForScheduleRelocation(npcId, npc, {
            cancelWake = true,
        })
    end
    if stale == "returning" or stale == "walking" then
        NPCState.set(npcId, "idle")
    end
    if opts.preserveSchedule ~= true then ScheduleLifecycleHelper.clearMovementIntents(npcId) end
    npc:sendEvent("PC_ClearMovementState", {
        resetHTN = true,
        reason = "schedule_clear",
        preserveSchedule = opts.preserveSchedule == true,
        preserveAiPackages = opts.preserveAiPackages == true,
    })

    PCIntentStore.clearKey(npcId, "assignedSeat")
    PCIntentStore.clearKey(npcId, "assignedBed")
    PCIntentStore.clearKey(npcId, "wakeRequest")
    ScheduleLifecycleHelper.dropConversationReturn(npcId)
    npc:sendEvent("PC_HTNIntentDirty", {})
end



function ScheduleLifecycleHelper.preemptNpcForSchedule(npc, reason, opts)
    if not isObjValid(npc) then return end
    local npcId = npc.id
    if opts and opts.windDown
        and require('scripts.ProceduralChatter.Managers.SequenceManager').windDown(npcId, reason, "schedule") then
        return true
    end
    dbg("Preempting npc=%s for schedule (%s)", tostring(npc.id), tostring(reason))



    local player = require('openmw.world').players[1]
    if player then
        player:sendEvent("PC_SequenceEndConversation", { npcIds = { npcId }, reason = "schedule_eviction" })
    end







    local SittingGlobal = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    local seat = PCIntentStore.getKey(npcId, "assignedSeat")
    if (seat and not seat.authoredTrackToken) or (not seat and SittingGlobal.isAssigned(npcId)) then
        SittingGlobal.onCancelSittingForNpc({ npc = npc, reason = "relocation", force = true,
            standExitPos = seat and (seat.entryAnchor or seat.exitPos or seat.approachPos) })
    end
    local SequenceManager = require('scripts.ProceduralChatter.Managers.SequenceManager')
    SequenceManager.cancelForNpc(npcId, "schedule_preempt")
    SequenceManager.releaseHoldForReturnIntent(npcId, "schedule_preempt")
    PCIntentStore.clearKey(npcId, "sequenceReturn")
    PCIntentStore.clearKey(npcId, "convPartner")
    PCIntentStore.clearKey(npcId, "convReturn")
    PCIntentStore.clearKey(npcId, "preActivityPos")
    require('scripts.ProceduralChatter.Managers.WaitCleanup').dropReturn(npcId)
    ScheduleLifecycleHelper.clearNpcMovementForSchedule(npc, reason, opts)
end

return ScheduleLifecycleHelper
