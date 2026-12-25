


local core = require('openmw.core')
local self = require('openmw.self')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI

local SittingLogic = {}

local SitAnimation = require("scripts.ProceduralChatter.Shared.SitAnimation")


function SittingLogic.onVerifySitState()
    local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
    local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
    ai.removePackages("Travel")
    ai.removePackages("Wander")

    local seat = PCIntentStore.getKey(self.id, "assignedSeat")
    local animationId = (seat and seat.animationId) or SitAnimation.SIT_ANIMATION_ID

    local isPlaying = false
    if anim.isPlaying(self, animationId) then
        isPlaying = true
    end

    if isPlaying then

        return
    end


    if I.AnimationController then
        I.AnimationController.playBlendedAnimation(animationId, {
            loops = 999,
            forceLoop = true,
            priority = anim.PRIORITY.Movement
        })
    end
end

function SittingLogic.stopSittingAnim(animationId)
    if not animationId then
        animationId = SitAnimation.SIT_ANIMATION_ID
        local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
        local seat = PCIntentStore.getKey(self.id, "assignedSeat")
        animationId = (seat and seat.animationId) or animationId
    end

    anim.cancel(self, animationId)
end

function SittingLogic.onDied()
    SittingLogic.stopSittingAnim()
    core.sendGlobalEvent('PC_CancelSittingForNpc', { npc = self.object, reason = "died" })
end

return SittingLogic
