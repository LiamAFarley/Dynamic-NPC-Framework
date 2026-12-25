
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local NPCCommon = require("scripts.ProceduralChatter.Local.NPCCommon")



local NativeWanderOperator = mc.class("NativeWanderOperator", IOperator)

function NativeWanderOperator:Start(ctx)
    if ctx.canRestoreNativeWander and not ctx:canRestoreNativeWander() then
        return ETaskStatus.Success
    end

    local active = ai.getActivePackage()
    if active and active.type == "Travel" then
        return ETaskStatus.Success
    end



    local wanderData = ctx.intent.scheduleWander or ctx.intent.nativeWander
    if not wanderData then
        local NPCNativeOrigin = require("scripts.ProceduralChatter.Local.NPCNativeOrigin")
        wanderData = NPCNativeOrigin.resolveNativeWanderPackage()
    end
    if not wanderData then
        if active and active.type == "Wander" then


            return ETaskStatus.Success
        end
    end

    ai.removePackages("Wander")

    if wanderData then
        if ctx.intent.scheduleWander then


            ai.startPackage(NPCCommon.copyWanderPackage(wanderData))
        else
            ai.startPackage(WanderPackage.toAiPackage(wanderData))
        end
    else
        ai.startPackage({ type = "Wander", distance = 0, isRepeat = false })
    end

    return ETaskStatus.Success
end

function NativeWanderOperator:Update(ctx)
    return ETaskStatus.Success
end

function NativeWanderOperator:Stop(ctx)




end

function NativeWanderOperator:Abort(ctx)
    self:Stop(ctx)
end

return NativeWanderOperator
