

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")

local ActivityCleanupOperator = mc.class("ActivityCleanupOperator", IOperator)

function ActivityCleanupOperator:Start(ctx)
    local intent = ctx.intent
    local npc = ctx.npc


    local conversationReturn = intent.convReturn ~= nil or intent.convPartner ~= nil
    if not conversationReturn then
        HTNActivityBridge.clearPreActivityPos()
        ai.removePackages("Travel")
        ai.removePackages("Wander")
    end



    local clearKeys = {}
    if intent.pendingArrivalWalk then
        clearKeys[#clearKeys + 1] = "pendingArrivalWalk"
    end
    if intent.pendingTransitionWalk then
        clearKeys[#clearKeys + 1] = "pendingTransitionWalk"
    end
    if intent.pendingExteriorTravel then
        clearKeys[#clearKeys + 1] = "pendingExteriorTravel"
    end
    core.sendGlobalEvent("PC_HTNActivityCleanupRequest", {
        npcId = npc.id,
        npc = npc,
        clearKeys = clearKeys,
        restoreWander = not conversationReturn,
        waitToken = require('scripts.ProceduralChatter.Shared.WaitRuntime').token(),
        expectedWrapUp = intent.waitWrapUp,
        expectedKeys = intent,
    })

    return ETaskStatus.Success
end

function ActivityCleanupOperator:Update(ctx)
    return ETaskStatus.Success
end

function ActivityCleanupOperator:Stop(ctx)
end

function ActivityCleanupOperator:Abort(ctx)
end

return ActivityCleanupOperator
