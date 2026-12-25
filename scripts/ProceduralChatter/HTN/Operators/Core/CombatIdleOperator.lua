

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local PoseHold = require("scripts.ProceduralChatter.Local.PoseHold")

local CombatIdleOperator = mc.class("CombatIdleOperator", IOperator)

function CombatIdleOperator:Start(ctx)
    PoseHold.releaseAll()
    ai.removePackages("Travel")
    ai.removePackages("Wander")
    return ETaskStatus.Continue
end

function CombatIdleOperator:Update(ctx)
    return ETaskStatus.Continue
end

function CombatIdleOperator:Stop(ctx)
end

function CombatIdleOperator:Abort(ctx)
end

return CombatIdleOperator
