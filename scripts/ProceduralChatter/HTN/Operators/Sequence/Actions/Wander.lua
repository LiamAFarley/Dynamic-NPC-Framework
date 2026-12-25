




local core = require('openmw.core')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")

local DEFAULT_DISTANCE = 200

local Wander = {}
Wander.__index = Wander

function Wander.new()
    return setmetatable({ finished = false }, Wander)
end

function Wander:start(ctx, payload)
    local seconds = tonumber(payload.seconds)
    if not seconds or seconds <= 0 then return nil, "invalid_duration" end
    local distance = payload.distance == nil and DEFAULT_DISTANCE or tonumber(payload.distance)
    if not distance or distance <= 0 then return nil, "invalid_distance" end
    if Posture.isSeated(ctx) then return nil, "wander_while_seated" end

    self.deadline = core.getSimulationTime() + seconds
    ai.startPackage({ type = "Wander", distance = distance, duration = seconds, isRepeat = false })
    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)
    self.started = true
    return true
end

function Wander:update(now)
    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)
    if now < self.deadline then return "running" end
    self.finished = true
    ai.removePackages("Wander")
    return "done"
end

function Wander:stop()
    if self.started and not self.finished then
        ai.removePackages("Wander")
    end
end

return Wander
