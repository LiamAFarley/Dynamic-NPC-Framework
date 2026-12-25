

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')

local QueueRelocationOperator = mc.class("QueueRelocationOperator", IOperator)

function QueueRelocationOperator:Start(ctx)



    local outcome = ctx and ctx.scheduleDoorOutcome or nil
    ctx.scheduleDoorOutcome = nil
    if outcome then
        core.sendGlobalEvent("PC_DepartureReachedDoor", {
            npc = ctx.npc,
            operationId = outcome.operationId,
            reached = outcome.reached == true,
            forceRequested = outcome.forceRequested == true,
            reason = outcome.reason,
            distance = outcome.distance,
            routeUnavailable = outcome.routeUnavailable,
        })
        return ETaskStatus.Success
    end



    local dep = ctx and ctx.intent and ctx.intent.scheduleDeparture or nil
    core.sendGlobalEvent("PC_DepartureReachedDoor", {
        npc = ctx.npc,
        operationId = dep and dep.operationId or nil,
        reached = true,
        forceRequested = false,
        reason = "reached",
    })
    return ETaskStatus.Success
end

function QueueRelocationOperator:Update(ctx)
    return ETaskStatus.Success
end

function QueueRelocationOperator:Stop(ctx)
end

function QueueRelocationOperator:Abort(ctx)
end

return QueueRelocationOperator
