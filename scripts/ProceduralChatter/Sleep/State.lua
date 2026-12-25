






local core = require('openmw.core')
local STAND_SETTLE_LIMIT_SECONDS = 15

local SleepState = {
    bedNpcs                = {},
    wakingNpcs             = {},
    dialogueQueue          = {},


    allowDialogueActivation = {},
    prevHour               = nil,
    lastCell               = nil,
    lastNightReconcileHour = nil,
    dialogueMenuActive     = false,






    deferredReturnNpcs     = {},

    seatWakes              = {},



    pendingStandClaims     = {},
    pendingWakePoses       = {},
}





function SleepState.queueStandClaim(npcId, claim)
    if SleepState.pendingStandClaims[npcId] then return end
    SleepState.pendingStandClaims[npcId] = claim or {}
    SleepState.standClaimTail = (SleepState.standClaimTail or 0) + 1
    SleepState.standClaimQueue = SleepState.standClaimQueue or {}
    SleepState.standClaimQueue[SleepState.standClaimTail] = npcId
end


function SleepState.standReporter(npcId)
    local claim = SleepState.pendingStandClaims[npcId]
    return function(ok, reason)
        claim.reported = true
        if ok then
            claim.settleBy = core.getSimulationTime() + STAND_SETTLE_LIMIT_SECONDS
        else
            claim.failed = reason or "failed"
        end
    end
end

function SleepState.clearStandClaims()
    SleepState.pendingStandClaims = {}
    SleepState.standClaimQueue = {}
    SleepState.standClaimHead = 1
    SleepState.standClaimTail = 0
end

function SleepState.resetRuntimeState()
    SleepState.bedNpcs = {}
    SleepState.wakingNpcs = {}
    SleepState.dialogueQueue = {}
    SleepState.allowDialogueActivation = {}
    SleepState.prevHour = nil
    SleepState.lastCell = nil
    SleepState.lastNightReconcileHour = nil
    SleepState.dialogueMenuActive = false
    SleepState.deferredReturnNpcs = {}
    SleepState.seatWakes = {}
    SleepState.clearStandClaims()
    SleepState.pendingWakePoses = {}
    SleepState.nextWakePruneAt = nil
    SleepState.bedPoseNoClaimLogged = {}
end

return SleepState
