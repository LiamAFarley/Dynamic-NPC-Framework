


require("scripts.ProceduralChatter.Shared.FastIteration").install()
local core = require('openmw.core')
local self = require('openmw.self')
local interfaces = require('openmw.interfaces')
local types = require('openmw.types')
local util = require('openmw.util')
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local Controller = require("scripts.ProceduralChatter.Local.NPCHTNController")
local Hostility = require("scripts.ProceduralChatter.Local.NPCHostility")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Unstuck = require("scripts.ProceduralChatter.Local.TargetedTravelUnstuck")


local FOREIGN = { Combat = true, Pursue = true, Follow = true, Escort = true }
BehaviorControl.setAiObserver(function()
    local active = interfaces.AI.getActivePackage()
    return not (active and FOREIGN[active.type])
end)

local travel = Unstuck.create({
    actor = self,
    ai = BehaviorControl.interfaces.AI,
    debug = function(fmt, ...) PCLog.debug("[PackAnimal] " .. fmt, ...) end,

    requestKeys = function() return false end,
})
Controller.setDomain(require("scripts.ProceduralChatter.State.HTN.PackAnimalDomain"))
Controller.setTargetedTravelRegistrars(function(target, label, stopDist)
    travel.register(util.vector3(target.x, target.y, target.z), { label = label, stopDist = stopDist })
end, travel.clear, travel.getArmedTarget)
Hostility.watchAnimal()

local function reset()
    require("scripts.ProceduralChatter.Shared.RuntimeReset").run()
    Controller.resetRuntimeState()
    travel.clear()
end

return {
    engineHandlers = {
        onInit = function(data)
            reset()
            if data and data.speed then types.Actor.stats.attributes.speed(self).base = data.speed end
        end,
        onLoad = reset,
        onActive = function() Controller.onIntentDirty({}) end,
        onInactive = function()
            Hostility.onInactive()
            core.sendGlobalEvent('PC_ActorInactive', { npc = self.object, animal = true, at = core.getSimulationTime() })
        end,
        onUpdate = function(dt)
            Hostility.update(dt)
            if Block.isBlocked(self.id) then return end
            Controller.tick(dt)
            BehaviorControl.updateWalk(dt)
            travel.update(dt)
        end,
    },
    eventHandlers = {
        PC_HTNIntentDirty = Controller.onIntentDirty,
        PC_ClearMovementState = function(data)
            if data and data.resetHTN then Controller.resetPlan(data.reason or "clear_movement") end
        end,
        PC_TargetedTravelNudgeResult = function(data) travel.onNudgeResult(data) end,

        PC_AnimalRest = function()
            BehaviorControl.interfaces.AI.startPackage({ type = 'Wander', distance = 0, duration = 5 * 3600, isRepeat = true,
                idle = { idle2 = 50, idle3 = 50, idle4 = 20, idle5 = 20, idle6 = 0, idle7 = 0, idle8 = 0, idle9 = 0 } })
        end,
        PC_JourneySpread = function(data)
            require("scripts.ProceduralChatter.Local.JourneySpreadLocal").onRequest(data)
        end,
        Died = function() core.sendGlobalEvent('PC_JourneyDeath', { npcId = self.id }) end,
    },
}
