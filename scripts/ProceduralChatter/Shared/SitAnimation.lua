

local FurnitureSolveKernel = require("scripts.ProceduralChatter.Shared.FurnitureSolveKernel")

local SitAnimation = {}

SitAnimation.SIT_ANIMATION_ID = "pcdbssit5"

function SitAnimation.applyActorSpaceOffset(sitPosition, facingDirection, actorOffset)
    return FurnitureSolveKernel.applyActorSpaceOffset(sitPosition, facingDirection, actorOffset)
end

function SitAnimation.chooseSitAnimation()
    return SitAnimation.SIT_ANIMATION_ID
end

return SitAnimation
