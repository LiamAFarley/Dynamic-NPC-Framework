




local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")

local SeatPolicy = {}

function SeatPolicy.identity(profileId, recordId, model)
    return {
        profileId = string.lower(tostring(profileId or "")),
        recordId = string.lower(tostring(recordId or "")),
        model = string.lower(tostring(model or "")),
    }
end

function SeatPolicy.tagMatches(policyTags, ident)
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
        if SeatPolicy.tagMatches(policy.allowedTags, ident) then return true end
    end
    return not hasAllowed
end


function SeatPolicy.allowed(policy, ident, formId)
    if not policy then return true end
    if policy.deniedProfiles and policy.deniedProfiles[ident.profileId] then return false end
    if policy.deniedRecordIds and policy.deniedRecordIds[ident.recordId] then return false end
    if policy.deniedFormIds and policy.deniedFormIds[string.lower(tostring(formId))] then return false end
    if policy.deniedModels and policy.deniedModels[ident.model] then return false end
    if SeatPolicy.tagMatches(policy.deniedTags, ident) then return false end
    return matchesAnyAllowed(policy, ident)
end


function SeatPolicy.score(policy, ident, baseScore)
    if not policy then return baseScore end
    local score = baseScore
    if SeatPolicy.tagMatches(policy.preferredTags, ident) then score = score * 0.75 end
    if policy.weights then
        local w = policy.weights[ident.recordId] or policy.weights[ident.profileId] or policy.weights[ident.model]
        if tonumber(w) and tonumber(w) > 0 then score = score * tonumber(w) end
    end
    return score
end

return SeatPolicy
