



local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")

local BedPolicy = {}


function BedPolicy.forNpc(npc, cell)
    return ProfileResolver.getFurniturePolicy({
        actor = npc,
        actorRecordId = string.lower(tostring(npc.recordId or "")),
        cell = cell,
        cellName = cell.name or "",
        isExterior = cell.isExterior,
        gridX = cell.gridX,
        gridY = cell.gridY,
        dayIndex = TimeService.getDayIndex(),
        hour = TimeService.getHour(),
        subsystem = "sleep",
    }, "sleep")
end

local function identityOf(bed, cell)
    local rec = bed.type.record(bed)
    local profile = FurnitureProfiles.getProfileForObject(bed, "sleep", nil, cell)
    return {
        profileId = string.lower(tostring(profile and profile.profileId or "")),
        recordId = string.lower(tostring(bed.recordId or "")),
        model = string.lower(tostring(rec and rec.model or "")),
    }
end

local function tagMatches(policyTags, ident)
    if not policyTags then return false end
    local tags = ProfileDataLoader.getTags()
    for tag in pairs(policyTags) do
        local def = tags[tag]
        if type(def) == "table" then
            for _, id in ipairs(def.profiles or {}) do
                if string.lower(tostring(id)) == ident.profileId then return true end
            end
            for _, id in ipairs(def.recordIds or {}) do
                if string.lower(tostring(id)) == ident.recordId then return true end
            end
            for _, id in ipairs(def.models or {}) do
                if string.lower(tostring(id)) == ident.model then return true end
            end
        end
    end
    return false
end

local function matchesAnyAllowed(policy, ident)
    local hasAllowed = false
    if policy.allowedProfiles then
        hasAllowed = true
        if policy.allowedProfiles[ident.profileId] then return true end
    end
    if policy.allowedRecordIds then
        hasAllowed = true
        if policy.allowedRecordIds[ident.recordId] then return true end
    end
    if policy.allowedModels then
        hasAllowed = true
        if policy.allowedModels[ident.model] then return true end
    end
    if policy.allowedTags then
        hasAllowed = true
        if tagMatches(policy.allowedTags, ident) then return true end
    end
    return not hasAllowed
end


function BedPolicy.allows(policy, bed, cell)
    if not policy then return true end
    local ident = identityOf(bed, cell)
    if policy.deniedProfiles and policy.deniedProfiles[ident.profileId] then return false end
    if policy.deniedRecordIds and policy.deniedRecordIds[ident.recordId] then return false end
    if policy.deniedModels and policy.deniedModels[ident.model] then return false end
    if tagMatches(policy.deniedTags, ident) then return false end
    return matchesAnyAllowed(policy, ident)
end

return BedPolicy
