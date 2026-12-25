




local core = require('openmw.core')
local world = require('openmw.world')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local ScheduleLifecycleHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleLifecycleHelper')
local ScheduleRelocationHelper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')

local ScheduleConversationRelocate = {}

local function dbg(fmt, ...)
    PCLog.debug("[ScheduleConversationRelocate] " .. fmt, ...)
end

local function warn(fmt, ...)
    PCLog.warn("[ScheduleConversationRelocate] " .. fmt, ...)
end

local PENDING_RELOCATION_TIMEOUT = 45.0
local relocationRequestSeq = 0
local pendingRelocationAfterConversation = {}



function ScheduleConversationRelocate.cancelForNpc(npcId)
    for requestId, plan in pairs(pendingRelocationAfterConversation) do
        if plan.npcId == npcId then pendingRelocationAfterConversation[requestId] = nil end
    end
end

local function getSimulationTime()
    return core.getSimulationTime()
end


local function isObjValid(npc)
    return Utils.isObjValid(npc)
end

local function registerPending(requestId, npc, npcId, plan)
    plan.npcId = npcId
    plan.npc = npc
    plan.deadline = getSimulationTime() + PENDING_RELOCATION_TIMEOUT
    pendingRelocationAfterConversation[requestId] = plan
end



function ScheduleConversationRelocate.deferRelocationForConversation(ctx, npc, npcId, plan)
    relocationRequestSeq = relocationRequestSeq + 1
    local requestId = string.format("reloc:%s:%d", tostring(npcId), relocationRequestSeq)
    registerPending(requestId, npc, npcId, plan)



    local player = world.players[1]
    if player then
        player:sendEvent("PC_ScheduleInterruptConversation", {
            npcId = npcId,
            requestId = requestId,
        })
        dbg("deferred relocation npc=%s (%s) request=%s (player event)",
            tostring(npcId), tostring(plan.recordId or "?"), requestId)
        return requestId
    end

    warn("deferred relocation FALLBACK immediate npc=%s request=%s", tostring(npcId), requestId)
    ctx.onScheduleInterruptComplete({
        requestId = requestId,
        npcId = npcId,
        immediate = true,
    })
    return requestId
end


function ScheduleConversationRelocate.tickPendingRelocations(ctx, _dt)
    if next(pendingRelocationAfterConversation) == nil then return end
    local now = getSimulationTime()
    local toFlush = {}
    for requestId, plan in pairs(pendingRelocationAfterConversation) do
        if plan.deadline and now >= plan.deadline then
            toFlush[#toFlush + 1] = { requestId = requestId, npcId = plan.npcId }
        end
    end
    for _, entry in ipairs(toFlush) do
        warn("pending relocation TIMEOUT request=%s npc=%s",
            tostring(entry.requestId), tostring(entry.npcId))
        ctx.onScheduleInterruptComplete({
            requestId = entry.requestId,
            npcId = entry.npcId,
            timedOut = true,
        })
    end
end







function ScheduleConversationRelocate.interruptForTrack(npc, token)
    local npcId = npc.id
    local intents = PCIntentStore.get(npcId)
    local hadReturn, inSession = intents.convReturn ~= nil, intents.convPartner ~= nil
    if hadReturn then
        PCIntentStore.clearKey(npcId, "convReturn")
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
    if not inSession then return hadReturn end
    local player = world.players[1]
    if player then
        local requestId = string.format("track:%s:%s", tostring(npcId), tostring(token))
        registerPending(requestId, npc, npcId, { kind = "track" })
        player:sendEvent("PC_ScheduleInterruptConversation", {
            npcId = npcId,
            requestId = requestId,
        })
    end
    return true
end

function ScheduleConversationRelocate.onScheduleInterruptComplete(ctx, ev)
    if not ev or not ev.requestId then return end
    local plan = pendingRelocationAfterConversation[ev.requestId]
    if not plan then return end
    pendingRelocationAfterConversation[ev.requestId] = nil

    local npcId = plan.npcId
    local npc = plan.npc
    if not isObjValid(npc) then
        npc = ctx.knownNpcs[npcId]
    end
    if not isObjValid(npc) then
        warn("schedule interrupt complete: npc invalid %s", tostring(npcId))
        return
    end

    dbg("schedule interrupt complete npc=%s request=%s kind=%s",
        tostring(npcId), tostring(ev.requestId), tostring(plan.kind))




    if ev.immediate and PCIntentStore.hasKey(npcId, "convPartner") then
        require('scripts.ProceduralChatter.Managers.StaleStateCleanup')
            .dropOrphanedConversation(npc, npcId, NPCState.get(npcId), true)
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
    if plan.kind == "track" then return end

    ScheduleLifecycleHelper.clearNpcMovementForSchedule(npc, "schedule_goodbye_complete")

    if plan.kind == "interior_evict" then
        ScheduleRelocationHelper.executeInteriorEvictDispatch(npc, npcId, plan.dest, plan.allowSmooth)
    end
end



function ScheduleConversationRelocate.resetRuntimeState()
    pendingRelocationAfterConversation = {}
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register(
    'ScheduleConversationRelocate.resetRuntimeState', ScheduleConversationRelocate.resetRuntimeState)

return ScheduleConversationRelocate
