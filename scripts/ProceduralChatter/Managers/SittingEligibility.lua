

local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local SittingEligibility = {}



local function guardSitAllowed(actor, hour)
    local cell = actor.cell
    if not cell then return false end
    local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
    return ProfileResolver.allowsGuardSitEffective(ProfileResolver.sharedEffective({
        actor = actor,
        actorRecordId = string.lower(tostring(actor.recordId or "")),
        cell = cell,
        cellName = NPCState.currentCellNameForProfile(actor),
        isExterior = cell.isExterior == true,
        gridX = cell.gridX,
        gridY = cell.gridY,
        dayIndex = TimeService.getDayIndex(),
        hour = hour or TimeService.getHour(),
        subsystem = "sit",
    }))
end

function SittingEligibility.isActorBlacklisted(actor, hour, settings)
    if Blacklist.isSitBlacklisted(actor, hour, settings) then
        local reason = Blacklist.getLastRejectionReason() or "blacklisted"
        if reason ~= "tier1:guard_class" or not guardSitAllowed(actor, hour) then
            return true, reason
        end
    end
    if ServicePolicy.isAlwaysBlocked(actor) then return true, "service:blocked_class" end
    return false
end



function SittingEligibility.ambientSitRefused(actor, ctx)
    local blocked, reason = SittingEligibility.isActorBlacklisted(actor, ctx.hour)
    if blocked then return true, reason end
    local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
    if not ProfileResolver.isSubsystemEnabled(ctx) then return true, "profile:sit_off" end
    return false
end

return SittingEligibility
