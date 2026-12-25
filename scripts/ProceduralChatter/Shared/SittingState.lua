



local SittingState = {}

SittingState.assignedNpcs = {}

SittingState.keptSeats = {}
SittingState.conversationOverrides = {}
SittingState.pendingStandTeleports = {}


SittingState.clipExits = {}


SittingState.recoverySuppressedUntil = {}
SittingState.orphanSeatCandidates = {}
SittingState.recoveryGeneration = 0

SittingState.cellIdentityInitialized = false
SittingState.cellIsExterior = false
SittingState.cellInteriorName = ""
SittingState.cellGridX = 0
SittingState.cellGridY = 0
SittingState.sittingTime = 0
SittingState.dialogueSeatVerifyTimer = 0
SittingState.dialogueMenuWasPaused = false
SittingState.reservationTimer = 0

function SittingState.clearAll()
    for k in pairs(SittingState.keptSeats) do SittingState.keptSeats[k] = nil end
    for k in pairs(SittingState.assignedNpcs) do SittingState.assignedNpcs[k] = nil end
    for k in pairs(SittingState.conversationOverrides) do SittingState.conversationOverrides[k] = nil end
    for k in pairs(SittingState.pendingStandTeleports) do SittingState.pendingStandTeleports[k] = nil end
    for k in pairs(SittingState.recoverySuppressedUntil) do SittingState.recoverySuppressedUntil[k] = nil end
    for k in pairs(SittingState.orphanSeatCandidates) do SittingState.orphanSeatCandidates[k] = nil end

    SittingState.recoveryGeneration = (SittingState.recoveryGeneration or 0) + 1
    SittingState.cellIdentityInitialized = false
    SittingState.cellIsExterior = false
    SittingState.cellInteriorName = ""
    SittingState.cellGridX = 0
    SittingState.cellGridY = 0
    SittingState.sittingTime = 0
    SittingState.dialogueSeatVerifyTimer = 0
    SittingState.dialogueMenuWasPaused = false
    SittingState.reservationTimer = 0
end

return SittingState
