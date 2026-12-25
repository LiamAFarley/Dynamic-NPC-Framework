

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')

local CompleteArrivalOperator = mc.class("CompleteArrivalOperator", IOperator)

function CompleteArrivalOperator:Start(ctx)
    local arr = ctx.intent and ctx.intent.pendingArrivalWalk or nil
    ctx.npc:sendEvent("PC_SetScheduleControlled", { value = false })
    core.sendGlobalEvent("PC_ArrivalComplete", {
        npc = ctx.npc,
        arrivalCreatedAt = arr and arr.createdAt,
        wanderPackage = arr and arr.wanderPackage or nil,
        static = arr and arr.static or nil,
    })



    if arr then
        core.sendGlobalEvent("PC_HTNIntentCompleted", {
            npcId = ctx.npc.id,
            key = "pendingArrivalWalk",
            reason = "arrival_complete",
        })
    end
    return ETaskStatus.Success
end

function CompleteArrivalOperator:Update(ctx)
    return ETaskStatus.Success
end

function CompleteArrivalOperator:Stop(ctx)
end

function CompleteArrivalOperator:Abort(ctx)
end

return CompleteArrivalOperator
