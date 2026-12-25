

local BedAssignment = {}

local BakedBedClaims = require('scripts.ProceduralChatter.Sleep.BakedBedClaims')(BedAssignment)
BedAssignment.buildBakedBedIntent = BakedBedClaims.buildBakedBedIntent
BedAssignment.checkBakedBedConflicts = BakedBedClaims.checkBakedBedConflicts
BedAssignment.claimBakedBedForBackground = BakedBedClaims.claimBakedBedForBackground
BedAssignment.validateBakedBedForRecovery = BakedBedClaims.validateBakedBedForRecovery

local BedBindings = require('scripts.ProceduralChatter.Sleep.BedBindings')(BedAssignment)
BedAssignment.assignedHomeCell = BedBindings.assignedHomeCell
BedAssignment.scheduledSleepCell = BedBindings.scheduledSleepCell
BedAssignment.isEntitledToSleepInCell = BedBindings.isEntitledToSleepInCell
BedAssignment.reserveTrackBinding = BedBindings.reserveTrackBinding
BedAssignment.resolveTrackBinding = BedBindings.resolveTrackBinding
BedAssignment.cancelPendingTrackBinding = BedBindings.cancelPendingTrackBinding
BedAssignment.serveTrackBinding = BedBindings.serveTrackBinding

return BedAssignment
