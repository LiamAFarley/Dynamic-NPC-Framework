
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")








local core = require('openmw.core')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local interfaces = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local selfActor = require('openmw.self')

local Speak = {}
Speak.__index = Speak

function Speak.new()
    return setmetatable({ finished = false }, Speak)
end

function Speak:start(ctx, payload)

    if payload and payload.skipped then
        self.deadline = core.getSimulationTime()
        self.finished = true
        return true
    end
    local line = payload and payload.line
    if type(line) ~= "table" or not line.audioId then
        return nil, "missing_line"
    end
    self.line = line
    self.duration = tonumber(line.duration) or 2.0
    self.deadline = core.getSimulationTime() + self.duration + 0.05
    self.finished = false
    core.sendGlobalEvent("PC_PlayVoiceLine", {
        actorId = selfActor.id,
        recordId = selfActor.recordId,
        audioId = line.audioId,
        text = line.text,
        duration = line.duration,
        file = line.file,
        voicePathResolved = line.voicePathResolved == true,
        source = "sequence",
        runId = payload.runId,
        roleId = payload.roleId,
        actionId = payload.actionId,
        dispatchGeneration = payload.dispatchGeneration,
    })
    local spec = line.animation
    if type(spec) == "table" and spec.anim then
        self.gesture = spec.anim
        local opts = { loops = 1 }
        if spec.mask then opts.blendMask = tonumber(spec.mask) end
        if spec.speed then opts.speed = tonumber(spec.speed) end
        interfaces.AnimationController.playBlendedAnimation(self.gesture, opts)
    end
    return true
end

function Speak:update(now)
    if now >= self.deadline then
        self.finished = true
        return "done"
    end
    return "running"
end

function Speak:stop()
    if self.gesture then
        anim.cancel(selfActor, self.gesture)
        self.gesture = nil
    end
    if self.finished then return end

    if not Block.isBlocked(selfActor.id) and core.sound.isSayActive(selfActor) then
        core.sound.stopSay(selfActor)
    end
    self.finished = true
end

return Speak
