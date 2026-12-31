

local vfs = require("openmw.vfs")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local json = require("scripts.ProceduralChatter.lib.json")
local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")
local PlacedIds = require("scripts.ProceduralChatter.Shared.PlacedIds")
local TimeMatcher = require("scripts.ProceduralChatter.Profiles.TimeMatcher")
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")

local ProfileDataLoader = {}

local PREFIX = "scripts/ProceduralChatter/Data/Profiles/"




local VALID_TOP = { locations = true, npcs = true, pools = true, presets = true, tags = true, visitors = true }
local VALID_SYSTEMS = { activity = true, sit = true, sleep = true, conversation = true, schedule = true, sequence = true }




local VALID_BINDING_OWNER_TYPES = {
    npc = true, role = true, sequence = true, routine = true, sermon = true,
    gathering = true, idle = true,
}
local VALID_BINDING_PURPOSES = {
    seat = true, bed = true, target = true, arrival = true, idle = true,
}
local VALID_BINDING_MODES = { hard = true, preferred = true }
local VALID_BINDING_FALLBACKS = {
    live = true, ordinary_assignment = true, fail_step = true, door = true,
}





local BINDING_SOURCE_FIELDS = {
    "owner", "purpose", "mode", "fallback", "stable", "selector", "area",
    "recordId", "model", "yaw", "yawTolerance", "slot", "postPackage",
}

local loaded = false
local data = nil
local diagnostics = nil
local generation = 0





local hydratedFromCache = false
local importedGeneration = nil




local isGlobalContext = Context.isGlobal





local isActorContext = not isGlobalContext
local scope = "full"
local forceFullScope = false


local compiledWhen = nil
local compiledLocations = nil
local compiledNpcs = nil
local compiledBindingNames = nil
local compiledBindingPurposes = nil
local compiledNamedObjects = nil

local function normalize(s)
    return s and string.lower(tostring(s)) or ""
end



local function cellRowKey(name)
    local key = normalize(name)
    local gx, gy = key:match("^%s*exterior:%s*(%-?%d+)%s*,%s*(%-?%d+)%s*$")
    if not gx then gx, gy = key:match("^ext_(%-?%d+)_(%-?%d+)$") end
    if gx then return string.format("exterior: %d, %d", tonumber(gx), tonumber(gy)) end
    return key
end

local function basename(path)
    return tostring(path or ""):match("([^/\\]+)$") or tostring(path or "")
end

local function warn(path, message)
    diagnostics.warnings[#diagnostics.warnings + 1] = {
        path = path,
        message = message,
    }
end

local function readVfsFile(path)

    local stream = vfs.open(path)
    if not stream then return nil end
    local chunks = {}
    for line in stream:lines() do
        chunks[#chunks + 1] = line .. "\n"
    end
    stream:close()
    return table.concat(chunks)
end

local function discoverJsonFiles()
    local files = {}
    for path in vfs.pathsWithPrefix(PREFIX) do
        local name = basename(path)
        if path:lower():match("%.json$") and not name:match("^_") then
            files[#files + 1] = path
        end
    end
    table.sort(files)
    return files
end

local function mergeEntries(dstProfile, srcProfile)
    local entries = srcProfile.entries
    local questConditions = srcProfile.questConditions
    srcProfile.entries = nil
    srcProfile.questConditions = nil
    JsonMergeLoader.deepMerge(dstProfile, srcProfile)
    if entries then
        dstProfile.entries = dstProfile.entries or {}
        JsonMergeLoader.arrayConcat(dstProfile.entries, entries)
    end


    if questConditions then
        dstProfile.questConditions = dstProfile.questConditions or {}
        JsonMergeLoader.arrayConcat(dstProfile.questConditions, questConditions)
    end
end

local function mergeNpcProfile(dstProfile, srcProfile)
    local entries = srcProfile.entries
    local cellEntries = srcProfile.cellEntries
    local questConditions = srcProfile.questConditions
    srcProfile.entries = nil
    srcProfile.cellEntries = nil
    srcProfile.questConditions = nil
    JsonMergeLoader.deepMerge(dstProfile, srcProfile)
    if questConditions then
        dstProfile.questConditions = dstProfile.questConditions or {}
        JsonMergeLoader.arrayConcat(dstProfile.questConditions, questConditions)
    end
    if entries then
        dstProfile.entries = dstProfile.entries or {}
        JsonMergeLoader.arrayConcat(dstProfile.entries, entries)
    end
    if type(cellEntries) == "table" then
        dstProfile.cellEntries = dstProfile.cellEntries or {}
        for cellName, list in pairs(cellEntries) do
            local key = cellRowKey(cellName)
            dstProfile.cellEntries[key] = dstProfile.cellEntries[key] or {}
            if type(list) == "table" then
                JsonMergeLoader.arrayConcat(dstProfile.cellEntries[key], list)
            end
        end
    end
end


local function getKnownActivityIds()
    local Activities = require("scripts.ProceduralChatter.Data.Libraries.ActivityLibrary")
    Activities.ensureLoaded()
    local known = {}
    if type(Activities) == "table" then
        for id, act in pairs(Activities) do
            known[normalize(id)] = true
            if type(act) == "table" and act.id then known[normalize(act.id)] = true end
        end
    end
    return known
end

local function getKnownFurnitureIds()
    local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
    local known = { profiles = {}, recordIds = {}, models = {} }
    local ids = FurnitureProfiles.getKnownIds() or {}
    known.profiles = ids.profiles or {}
    known.recordIds = ids.recordIds or {}
    known.models = ids.models or {}
    return known
end



local function validateCompleteEntries(entries, path)
    if type(entries) ~= "table" then return end
    for id, def in pairs(entries) do
        if type(def) == "table" and def.enabled ~= false and def.sequenceRef == nil then
            warn(path, string.format("activity '%s' starts no sequence (no sequenceRef)", tostring(id)))
        end
    end
end

local function validateActivityBlock(block, path, knownActivities)
    if type(block) ~= "table" then return end
    if string.lower(tostring(block.mode)) == "replace" then validateCompleteEntries(block.pool or block.entries, path) end
    if not knownActivities then return end
    local function checkMap(map)
        if type(map) ~= "table" then return end
        for id, def in pairs(map) do

            local defines = type(def) == "table" and def.sequenceRef ~= nil
            if not defines and not knownActivities[normalize(id)] then
                warn(path, string.format("unknown activity id '%s'", tostring(id)))
            end
        end
    end
    checkMap(block.pool)
    checkMap(block.entries)
    checkMap(block.add)
    checkMap(block.patch)
    if type(block.remove) == "table" then
        for _, id in ipairs(block.remove) do
            if not knownActivities[normalize(id)] then
                warn(path, string.format("unknown activity id '%s'", tostring(id)))
            end
        end
    end
end

local function validateFurniturePolicy(policy, path, knownFurniture, knownTags)
    if type(policy) ~= "table" then return end
    local function checkList(list, knownSet, label)
        if type(list) ~= "table" or not knownSet then return end
        for _, id in ipairs(list) do
            if not knownSet[normalize(id)] then
                warn(path, string.format("unknown %s '%s'", label, tostring(id)))
            end
        end
    end
    if knownFurniture then
        checkList(policy.allowedProfiles, knownFurniture.profiles, "furniture profile")
        checkList(policy.deniedProfiles, knownFurniture.profiles, "furniture profile")
        checkList(policy.allowedRecordIds, knownFurniture.recordIds, "furniture recordId")
        checkList(policy.deniedRecordIds, knownFurniture.recordIds, "furniture recordId")
        checkList(policy.allowedModels, knownFurniture.models, "furniture model")
        checkList(policy.deniedModels, knownFurniture.models, "furniture model")
    end
    if type(policy.preferredTags) == "table" then
        for _, tag in ipairs(policy.preferredTags) do
            if not knownTags[normalize(tag)] then warn(path, string.format("unknown furniture tag '%s'", tostring(tag))) end
        end
    end
    if type(policy.allowedTags) == "table" then
        for _, tag in ipairs(policy.allowedTags) do
            if not knownTags[normalize(tag)] then warn(path, string.format("unknown furniture tag '%s'", tostring(tag))) end
        end
    end
    if type(policy.deniedTags) == "table" then
        for _, tag in ipairs(policy.deniedTags) do
            if not knownTags[normalize(tag)] then warn(path, string.format("unknown furniture tag '%s'", tostring(tag))) end
        end
    end
end
local function validateArrivalPolicy(policy, path)
    if type(policy) ~= "table" then return end
    local function checkNonNegativeNumber(key)
        local value = policy[key]
        if value ~= nil and (tonumber(value) == nil or tonumber(value) < 0) then
            warn(path, string.format("invalid arrivalPolicy.%s", key))
        end
    end
    local function checkPositiveNumber(key)
        local value = policy[key]
        if value ~= nil and (tonumber(value) == nil or tonumber(value) <= 0) then
            warn(path, string.format("invalid arrivalPolicy.%s", key))
        end
    end
    checkNonNegativeNumber("arrivalSearchRadius")
    checkPositiveNumber("arrivalGridWidth")
    checkPositiveNumber("arrivalGridHeight")
    checkPositiveNumber("arrivalGridSpacing")
    checkPositiveNumber("arrivalSampleMaxVertical")
    if policy.arrivalTarget ~= nil and type(policy.arrivalTarget) ~= "table" then
        warn(path, "invalid arrivalPolicy.arrivalTarget")
    end
    if policy.arrivalSampleCenter ~= nil and type(policy.arrivalSampleCenter) ~= "table" then
        warn(path, "invalid arrivalPolicy.arrivalSampleCenter")
    end
    if type(policy.override) == "table" then
        for _, override in pairs(policy.override) do
            validateArrivalPolicy(override, path)
        end
    end
end

local function validateSystems(block, path)
    if type(block) ~= "table" or type(block.systems) ~= "table" then return end
    for name, _ in pairs(block.systems) do
        if not VALID_SYSTEMS[name] then
            warn(path, string.format("unknown subsystem '%s'", tostring(name)))
        end
    end
end





local QUEST_STAGE_BOUNDS = { "stage", "stageMin", "stageMax" }



local validateEntryList


local validateQuestStages
function validateQuestStages(gate, gatePath, scope)
    for _, list in ipairs({ "any", "all" }) do
        if gate[list] ~= nil then
            if type(gate[list]) ~= "table" or #gate[list] == 0 or gate.quest or (gate.any and gate.all) then
                warn(gatePath, string.format("'%s' must be a list of quest gates, standing alone", list))
                return
            end
            for i, part in ipairs(gate[list]) do
                validateQuestStages(part, string.format("%s.%s[%d]", gatePath, list, i), scope)
            end
            return
        end
    end
    if type(gate.quest) ~= "string" or gate.quest == "" then
        warn(gatePath, "quest gate requires a quest id")
    end
    local hasBound = false
    for _, key in ipairs(QUEST_STAGE_BOUNDS) do
        local value = gate[key]
        if value ~= nil then
            if tonumber(value) == nil then
                warn(gatePath, string.format(
                    "stage bound '%s' must be a number", key))
            else
                hasBound = true
            end
        end
    end
    if gate.stageMin and gate.stageMax
        and tonumber(gate.stageMin) and tonumber(gate.stageMax)
        and tonumber(gate.stageMin) > tonumber(gate.stageMax) then
        warn(gatePath, "reversed quest range: stageMin exceeds stageMax")
    end


    if gate.stages ~= nil or gate.excludeStages ~= nil then
        warn(gatePath, "'stages'/'excludeStages' are journeyTransition " ..
            "fields; questConditions accepts only stage, stageMin, stageMax")
    end
    if not hasBound and scope == "location" then


        warn(gatePath, "location quest gate has no stage bound, so it applies " ..
            "to every NPC in the cell at every stage")
    elseif not hasBound then
        warn(gatePath, "quest gate has no stage bound, so it matches every stage")
    end
end

local function validateQuestConditions(gates, path, knownActivities, knownFurniture, knownTags, scope)
    if type(gates) ~= "table" then return end
    scope = scope or "profile"
    for index, gate in ipairs(gates) do
        local gatePath = string.format("%s.questConditions[%d]", path, index)
        if type(gate) ~= "table" then
            warn(gatePath, "quest gate must be an object")
            return
        end
        validateQuestStages(gate, gatePath, scope)




        for _, entry in ipairs(gate.entries or {}) do
            if type(entry) == "table" and (entry.homeCell or entry.schedule) then
                warn(gatePath, "a location quest gate may not set homeCell or schedule " ..
                    "(it would move every NPC in the cell); gate on systems, " ..
                    "activities, furniture or arrivalPolicy instead")
            end
        end
        validateEntryList(gate.entries, gatePath,
            knownActivities, knownFurniture, knownTags)
        if gate.cellEntries ~= nil then
            if scope == "location" then
                warn(gatePath, "cellEntries is an npc quest gate field; a location gate is already cell-scoped")
            elseif type(gate.cellEntries) ~= "table" then
                warn(gatePath, "cellEntries must map cell names to entry lists")
            else
                for _, list in pairs(gate.cellEntries) do
                    validateEntryList(list, gatePath, knownActivities, knownFurniture, knownTags)
                end
            end
        end
    end
end

local function normalizeGateCellKeys(gates)
    if type(gates) ~= "table" then return end
    for _, gate in ipairs(gates) do
        if type(gate) == "table" and type(gate.cellEntries) == "table" then
            local keyed = {}
            for cellName, list in pairs(gate.cellEntries) do
                local key = cellRowKey(cellName)
                keyed[key] = keyed[key] or {}
                if type(list) == "table" then JsonMergeLoader.arrayConcat(keyed[key], list) end
            end
            gate.cellEntries = keyed
        end
    end
end

local function validateWanderPackage(wp, path)
    if type(wp) ~= "table" then return end
    if wp.type and wp.type ~= "wander" and wp.type ~= "static" and wp.type ~= "idle" then
        warn(path, string.format("unknown wanderPackage.type '%s'", tostring(wp.type)))
    end
    if wp.radius ~= nil and (tonumber(wp.radius) == nil or tonumber(wp.radius) < 0) then
        warn(path, "invalid wanderPackage.radius")
    end
end

local function validateExteriorAnchors(anchors, path)
    if type(anchors) ~= "table" then return end
    for key, anchor in pairs(anchors) do
        if type(anchor) ~= "table" then
            warn(path, string.format("invalid exterior anchor '%s'", tostring(key)))
        else
            if type(anchor.position) ~= "table" then
                warn(path, string.format("exterior anchor '%s' missing position", tostring(key)))
            end
            validateWanderPackage(anchor.wanderPackage, path)
        end
    end
end

local function isStringList(value)
    if type(value) == "string" then return value ~= "" end
    if type(value) ~= "table" then return false end
    for _, entry in ipairs(value) do
        if type(entry) ~= "string" or entry == "" then return false end
    end
    return #value > 0
end







local function validateBindingBlock(block, path, ownerHint)
    if block == nil then return end
    if type(block) ~= "table" then
        warn(path, "bindings must be an object")
        return
    end
    for name, binding in pairs(block) do
        local where = string.format("binding '%s'", tostring(name))
        if type(binding) ~= "table" then
            warn(path, where .. " must be an object")
        else
            local owner = binding.owner
            if owner == nil and ownerHint then owner = { type = "npc", id = ownerHint } end
            if owner ~= nil then
                if type(owner) ~= "table"
                    or not VALID_BINDING_OWNER_TYPES[owner.type]
                    or type(owner.id) ~= "string" or owner.id == "" then
                    warn(path, where .. " owner must be { type = npc|role|sequence|routine|sermon|gathering|idle, id = '...' }")
                end
            elseif ownerHint == nil then
                warn(path, where .. " has no owner (location bindings must name one)")
            end
            if not VALID_BINDING_PURPOSES[binding.purpose] then
                warn(path, where .. " purpose must be seat|bed|target|arrival|idle")
            end
            if not VALID_BINDING_MODES[binding.mode] then
                warn(path, where .. " mode must be hard|preferred")
            end
            if binding.fallback ~= nil and not VALID_BINDING_FALLBACKS[binding.fallback] then
                warn(path, where .. " fallback must be live|ordinary_assignment|fail_step|door")
            end
            if binding.stable ~= nil and type(binding.stable) ~= "boolean" then
                warn(path, where .. " stable must be a boolean")
            end
            if binding.selector ~= nil then
                if type(binding.selector) ~= "table" then
                    warn(path, where .. " selector must be an object")
                else
                    local stype = binding.selector.type
                    if stype ~= nil and not isStringList(stype) then
                        warn(path, where .. " selector.type must be a string or non-empty string array")
                    end
                    if binding.selector.maxDistance ~= nil
                        and (tonumber(binding.selector.maxDistance) == nil
                            or tonumber(binding.selector.maxDistance) < 0) then
                        warn(path, where .. " selector.maxDistance must be a non-negative number")
                    end
                end
            end
            if binding.area ~= nil and type(binding.area) ~= "table" then
                warn(path, where .. " area must be an object ({min,max}/{radius,zBand}/position)")
            end
            if binding.recordId ~= nil and not isStringList(binding.recordId) then
                warn(path, where .. " recordId must be a string or non-empty string array")
            end
            if binding.model ~= nil and not isStringList(binding.model) then
                warn(path, where .. " model must be a string or non-empty string array")
            end
            if binding.yaw ~= nil and tonumber(binding.yaw) == nil then
                warn(path, where .. " yaw must be a number")
            end
            if binding.yawTolerance ~= nil
                and (tonumber(binding.yawTolerance) == nil or tonumber(binding.yawTolerance) < 0) then
                warn(path, where .. " yawTolerance must be a non-negative number")
            end
            if binding.slot ~= nil
                and (tonumber(binding.slot) == nil or tonumber(binding.slot) % 1 ~= 0
                    or tonumber(binding.slot) < 1) then
                warn(path, where .. " slot must be an integer >= 1")
            end
            if binding.postPackage ~= nil
                and (type(binding.postPackage) ~= "table"
                    or (binding.postPackage.type ~= nil and type(binding.postPackage.type) ~= "string")) then
                warn(path, where .. " postPackage must be an object with an optional string type")
            end




            local hasIdentity = binding.selector ~= nil
                or binding.recordId ~= nil
                or binding.model ~= nil
                or binding.placementKey ~= nil
            if not hasIdentity then
                warn(path, where .. " needs a selector/recordId/model/placementKey identity source")
            end
        end
    end
end






function ProfileDataLoader.bindingSourceFingerprint(binding)
    if type(binding) ~= "table" then return nil end
    local token = {}
    for _, field in ipairs(BINDING_SOURCE_FIELDS) do
        token[field] = binding[field]
    end
    return SpatialIdentity.hashCanonical(token)
end

function validateEntryList(list, path, knownActivities, knownFurniture, knownTags)
    if type(list) ~= "table" then return end
    for _, entry in ipairs(list) do
        validateSystems(entry, path)
        local wr = tonumber(entry.wanderRadius)
        if entry.wanderRadius ~= nil and (wr == nil or wr < 0) then
            warn(path, "invalid wanderRadius")
        end
        if entry.idleAnchors ~= nil and type(entry.idleAnchors) ~= "boolean" then
            warn(path, "idleAnchors must be true or false")
        end
        local sr = tonumber(entry.sittingRadius)
        if entry.sittingRadius ~= nil and (sr == nil or sr < 0) then
            warn(path, "invalid sittingRadius")
        end
        if entry.post ~= nil then
            local when = entry.when
            if type(entry.post) ~= "table" or entry.post.native ~= true
                or (entry.post.static ~= nil and type(entry.post.static) ~= "boolean") then
                warn(path, "post must be { native = true, static = true|false }")
            elseif not (type(when) == "table" and type(when.hours) == "table" and next(when, next(when)) == nil) then
                warn(path, "post needs a when block with hours only")
            end
        end
        validateActivityBlock(entry.activities, path, knownActivities)
        validateArrivalPolicy(entry.arrivalPolicy, path)
        if type(entry.furniture) == "table" then
            for _, policy in pairs(entry.furniture) do
                validateFurniturePolicy(policy, path, knownFurniture, knownTags)
            end
        end
        if type(entry.nativePositions) == "table" then
            for _, native in pairs(entry.nativePositions) do
                local wp = type(native) == "table" and native.wanderPackage or nil
                validateWanderPackage(wp, path)
            end
        end
        validateBindingBlock(entry.bindings, path)
    end
end


local VISIT_KINDS = { shop = true, evening = true, shelter = true, service = true, any = true }




local function takeVisitors(src, path, knownActivities, knownFurniture, knownTags)
    local visitors = src.visitors
    src.visitors = nil
    if visitors == nil then return nil end
    if type(visitors) ~= "table" then
        warn(path, "visitors must map a visit kind to { entries = [...] }")
        return nil
    end
    local out = {}
    for kind, block in pairs(visitors) do
        if not VISIT_KINDS[kind] then
            warn(path, string.format("unknown visit kind '%s'", tostring(kind)))
        elseif type(block) ~= "table" or type(block.entries) ~= "table" then
            warn(path, string.format("visitors.%s needs an entries list", kind))
        else
            validateEntryList(block.entries, path, knownActivities, knownFurniture, knownTags)
            for _, entry in ipairs(block.entries) do
                if type(entry) == "table" and entry.when ~= nil then
                    warn(path, string.format("visitors.%s entries take their hours from the booked block; drop when", kind))
                end
            end
            out[kind] = block.entries
        end
    end
    return out
end

local function mergeLocation(key, profile, path, order, knownActivities, knownFurniture, knownTags)
    if type(profile) ~= "table" then
        warn(path, string.format("location '%s' must be a table", tostring(key)))
        return
    end
    key = normalize(key)
    diagnostics.locationFiles = diagnostics.locationFiles + 1
    if data.locations[key] then
        diagnostics.duplicates.locations[key] = diagnostics.duplicates.locations[key] or {}
        diagnostics.duplicates.locations[key][#diagnostics.duplicates.locations[key] + 1] = path
    end
    local src = {}
    JsonMergeLoader.deepMerge(src, profile)
    src._key = key
    src._path = path
    src._order = order
    if type(src.match) ~= "table" or next(src.match) == nil then
        warn(path, string.format("location '%s' has empty match block", key))
    end
    if src.order ~= nil and type(src.order) ~= "number" then
        warn(path, string.format("location '%s' order must be a number", key))
    end
    validateEntryList(src.entries, path, knownActivities, knownFurniture, knownTags)
    validateBindingBlock(src.bindings, path)
    validateQuestConditions(src.questConditions, path,
        knownActivities, knownFurniture, knownTags, "location")
    local visitors = takeVisitors(src, path, knownActivities, knownFurniture, knownTags)
    data.locations[key] = data.locations[key] or { _key = key, _order = order, _paths = {} }
    data.locations[key]._paths[#data.locations[key]._paths + 1] = path
    mergeEntries(data.locations[key], src)
    if visitors then
        local merged = data.locations[key]
        merged.visitors = merged.visitors or {}
        for kind, entries in pairs(visitors) do merged.visitors[kind] = entries end
    end
end


local function validateVisitorPools()
    local function check(visitors, path)
        for kind, entries in pairs(visitors) do
            for _, entry in ipairs(entries) do
                local pool = type(entry) == "table" and type(entry.activities) == "table" and entry.activities.pool
                if type(pool) == "string" then
                    local named = data.pools[normalize(pool)]
                    if not (type(named) == "table" and named.type == "activities") then
                        warn(path, string.format("visitors.%s names unknown activity pool '%s'", kind, pool))
                    end
                end
            end
        end
    end
    check(data.visitors, "visitors")
    for key, profile in pairs(data.locations) do check(profile.visitors or {}, profile._paths[1] or key) end
end

local function validateOriginCell(value, path)
    if value == nil then return end
    if type(value) ~= "string" or value == "" then
        warn(path, "originCell must be a non-empty cell name, 'Exterior: gx, gy' token, or 'ExteriorAnchor: id'")
        return
    end
    if value:match("^ExteriorAnchor:") then return end
    if value:match("^Exterior:%s*%-?%d+%s*,%s*%-?%d+%s*$") then return end
    if value:match("^Exterior:%s*") then
        warn(path, string.format("originCell '%s' is not a valid 'Exterior: gx, gy' token", tostring(value)))
    end
end

local function mergeNpc(key, profile, path, order, knownActivities, knownFurniture, knownTags)
    if type(profile) ~= "table" then
        warn(path, string.format("NPC '%s' must be a table", tostring(key)))
        return
    end
    key = normalize(key)
    diagnostics.npcFiles = diagnostics.npcFiles + 1
    if data.npcs[key] then
        diagnostics.duplicates.npcs[key] = diagnostics.duplicates.npcs[key] or {}
        diagnostics.duplicates.npcs[key][#diagnostics.duplicates.npcs[key] + 1] = path
    end
    local src = {}
    JsonMergeLoader.deepMerge(src, profile)
    src._key = key
    src._path = path
    src._order = order
    validateEntryList(src.entries, path, knownActivities, knownFurniture, knownTags)
    validateArrivalPolicy(src.arrivalPolicy, path)
    validateExteriorAnchors(src.exteriorAnchors, path)
    validateBindingBlock(src.bindings, path, key)
    validateOriginCell(src.originCell, path)
    if src.coldLoad ~= nil and type(src.coldLoad) ~= "boolean" then
        warn(path, "coldLoad must be true or false")
    end
    if src.made ~= nil and type(src.made) ~= "boolean" then
        warn(path, "made must be true or false")
    end
    if src.worksOutdoors ~= nil and type(src.worksOutdoors) ~= "boolean" then
        warn(path, "worksOutdoors must be true or false")
    end
    if type(src.cellEntries) == "table" then
        for _, list in pairs(src.cellEntries) do validateEntryList(list, path, knownActivities, knownFurniture, knownTags) end
    end
    validateQuestConditions(src.questConditions, path,
        knownActivities, knownFurniture, knownTags, "npc")
    normalizeGateCellKeys(src.questConditions)
    data.npcs[key] = data.npcs[key] or { _key = key, _order = order, _paths = {} }
    data.npcs[key]._paths[#data.npcs[key]._paths + 1] = path
    mergeNpcProfile(data.npcs[key], src)
end

local function mergeFile(fileData, path, order, knownActivities, knownFurniture, knownTags)
    for key, _ in pairs(fileData) do
        if not VALID_TOP[key] then warn(path, string.format("unknown top-level key '%s'", tostring(key))) end
    end
    for key, profile in pairs(fileData.locations or {}) do
        mergeLocation(key, profile, path, order, knownActivities, knownFurniture, knownTags)
    end
    for kind, entries in pairs(takeVisitors(fileData, path, knownActivities, knownFurniture, knownTags) or {}) do
        data.visitors[kind] = entries
    end
    for key, profile in pairs(fileData.npcs or {}) do
        mergeNpc(key, profile, path, order, knownActivities, knownFurniture, knownTags)
    end
    for key, pool in pairs(fileData.pools or {}) do
        data.pools[normalize(key)] = pool
        if type(pool) == "table" and pool.type == "activities" then validateCompleteEntries(pool.entries, path) end
        diagnostics.poolFiles = diagnostics.poolFiles + 1
    end
    for key, preset in pairs(fileData.presets or {}) do
        data.presets[normalize(key)] = preset
        diagnostics.presetFiles = diagnostics.presetFiles + 1
    end
    for key, tag in pairs(fileData.tags or {}) do
        data.tags[normalize(key)] = tag
        diagnostics.tagFiles = diagnostics.tagFiles + 1
    end
end

local function compileEntryWhen(entry)
    if type(entry) ~= "table" then return end
    compiledWhen[entry] = TimeMatcher.compile(entry.when, data.presets)
end

local function compileEntryListWhen(list)
    if type(list) ~= "table" then return end
    for _, entry in ipairs(list) do
        compileEntryWhen(entry)
    end
end

local function compileNpcEntriesWhen(profile)
    compileEntryListWhen(profile.entries)
    if type(profile.cellEntries) == "table" then
        for _, list in pairs(profile.cellEntries) do
            compileEntryListWhen(list)
        end
    end
    if type(profile.questConditions) == "table" then
        for _, condition in ipairs(profile.questConditions) do
            compileEntryListWhen(condition.entries)
            if type(condition.cellEntries) == "table" then
                for _, list in pairs(condition.cellEntries) do
                    compileEntryListWhen(list)
                end
            end
        end
    end
end


local function compileNamedObjects(profile)
    local function pools(block)
        for _, set in pairs(block.interactionSlots or {}) do
            local wanted = set.selector and (set.selector.formId or set.selector.formIds)
            if type(wanted) == "string" then wanted = { wanted } end
            for _, id in ipairs(wanted or {}) do compiledNamedObjects[tostring(id)] = true end
        end
    end
    local function rows(block)
        for _, entry in ipairs(block.entries or {}) do pools(entry) end
        for _, list in pairs(block.cellEntries or {}) do
            for _, entry in ipairs(list) do pools(entry) end
        end
    end
    pools(profile)
    rows(profile)
    for _, gate in ipairs(profile.questConditions or {}) do rows(gate) end
end


local function compileNpcMaps(recordId, profile)
    local nativePositions = {}
    if type(profile.nativePositions) == "table" then
        for cellKey, native in pairs(profile.nativePositions) do
            nativePositions[cellRowKey(cellKey)] = native
        end
    end
    local arrivalOverrides = {}
    local arrivalPolicy = profile.arrivalPolicy
    if type(arrivalPolicy) == "table" and type(arrivalPolicy.override) == "table" then
        for cellKey, override in pairs(arrivalPolicy.override) do
            arrivalOverrides[cellRowKey(cellKey)] = override
        end
    end
    local exteriorAnchors = {}
    if type(profile.exteriorAnchors) == "table" then
        for anchorId, anchor in pairs(profile.exteriorAnchors) do
            exteriorAnchors[normalize(anchorId)] = anchor
        end
    end
    compiledNpcs[recordId] = {
        nativePositions = nativePositions,
        arrivalOverrides = arrivalOverrides,
        exteriorAnchors = exteriorAnchors,
        originCell = profile.originCell,
        coldLoad = profile.coldLoad == true,
        wardrobe = profile.wardrobe,
        worksOutdoors = profile.worksOutdoors == true,
        place = profile.made and profile._key or nil,
    }
end

local function appendCandidate(bucket, key, item)
    local list = bucket[key]
    if not list then
        list = {}
        bucket[key] = list
    end
    list[#list + 1] = item
end





local function applyNpcProfileTemplates()
    for recordId, profile in pairs(data.npcs or {}) do
        local list = profile.inheritsNpcProfiles
        if type(list) == "table" then
            for _, templateId in ipairs(list) do
                local template = data.npcs[normalize(templateId)]
                if not template then
                    warn("npcs/" .. tostring(recordId),
                        "unknown inheritsNpcProfiles template '" .. tostring(templateId) .. "'")
                elseif template ~= profile then
                    local merged = {}
                    for _, entry in ipairs(template.entries or {}) do
                        merged[#merged + 1] = entry
                    end
                    for _, entry in ipairs(profile.entries or {}) do
                        merged[#merged + 1] = entry
                    end
                    if #merged > 0 then profile.entries = merged end
                    if type(template.cellEntries) == "table" then
                        profile.cellEntries = profile.cellEntries or {}
                        for cellName, cellList in pairs(template.cellEntries) do
                            local key = cellRowKey(cellName)
                            if not profile.cellEntries[key] then
                                profile.cellEntries[key] = cellList
                            end
                        end
                    end
                end
            end
        end
    end
end






local function normalizeBindingBlock(block, ownerType, ownerId)
    if type(block) ~= "table" then return end
    for name, binding in pairs(block) do
        if type(binding) == "table" then
            binding.name = binding.name or tostring(name)
            if binding.owner == nil and ownerId then
                binding.owner = { type = ownerType, id = tostring(ownerId) }
            end
        end
    end
end

local function normalizeProfileBindings(profile, ownerType, ownerId)
    if type(profile) ~= "table" then return end
    normalizeBindingBlock(profile.bindings, ownerType, ownerId)
    if type(profile.entries) == "table" then
        for _, entry in ipairs(profile.entries) do
            if type(entry) == "table" then
                normalizeBindingBlock(entry.bindings, ownerType, ownerId)
            end
        end
    end
end



local function finalizeCompiledProducts(templated)
    if not templated then applyNpcProfileTemplates() end
    compiledBindingNames = {}
    compiledBindingPurposes = {}
    for _, profile in pairs(data.locations or {}) do
        normalizeProfileBindings(profile, "npc", nil)
        local function collect(block)
            if type(block) ~= "table" then return end
            for name, binding in pairs(block) do
                local key = normalize(name)
                compiledBindingNames[key] = true
                if type(binding) == "table" and type(binding.purpose) == "string" then
                    compiledBindingPurposes[key] = binding.purpose
                end
            end
        end
        collect(profile.bindings)
        for _, entry in ipairs(profile.entries or {}) do
            collect(type(entry) == "table" and entry.bindings or nil)
        end
    end
    for key, profile in pairs(data.npcs or {}) do
        normalizeProfileBindings(profile, "npc", key)
        if type(profile.bindings) == "table" then
            for name, binding in pairs(profile.bindings) do
                local normalized = normalize(name)
                compiledBindingNames[normalized] = true
                if type(binding) == "table" and type(binding.purpose) == "string" then
                    compiledBindingPurposes[normalized] = binding.purpose
                end
            end
        end
    end
    compiledWhen = {}
    compiledNamedObjects = {}
    compiledLocations = {
        byExactCell = {},
        byGrid = {},
        byRegion = {},
        prefixRules = {},
    }
    compiledNpcs = {}


    for _, profile in pairs(data.locations or {}) do
        compileNamedObjects(profile)
        compileEntryListWhen(profile.entries)
    end
    for _, profile in pairs(data.npcs or {}) do
        compileNamedObjects(profile)
        compileNpcEntriesWhen(profile)
    end




    local ranked = {}
    for key, profile in pairs(data.locations or {}) do
        ranked[#ranked + 1] = {
            key = key,
            profile = profile,
            layer = tonumber(profile.order) or 0,
            order = profile._order or 0,
        }
    end
    table.sort(ranked, function(a, b)
        if a.layer ~= b.layer then return a.layer < b.layer end
        if a.order ~= b.order then return a.order < b.order end
        return a.key < b.key
    end)

    for rank, item in ipairs(ranked) do
        local candidate = {
            key = item.key,
            profile = item.profile,
            rank = rank,
            order = item.order,
        }
        local match = item.profile.match
        if type(match) == "table" then
            for _, cell in ipairs(match.cells or {}) do
                local cellKey = cellRowKey(cell)
                if cellKey ~= "" then
                    appendCandidate(compiledLocations.byExactCell, cellKey, candidate)
                end
            end
            if type(match.gridCells) == "table" then
                for _, grid in ipairs(match.gridCells) do
                    local gx, gy = tonumber(grid.x), tonumber(grid.y)
                    if gx ~= nil and gy ~= nil then
                        local gridKey = string.format("%d,%d", gx, gy)
                        appendCandidate(compiledLocations.byGrid, gridKey, candidate)
                    end
                end
            end
            for _, region in ipairs(match.regions or {}) do
                local regionKey = normalize(region)
                if regionKey ~= "" then
                    appendCandidate(compiledLocations.byRegion, regionKey, candidate)
                end
            end
            for _, prefix in ipairs(match.cellPrefixes or {}) do
                local p = normalize(prefix)
                if p ~= "" then
                    compiledLocations.prefixRules[#compiledLocations.prefixRules + 1] = {
                        prefix = p,
                        key = candidate.key,
                        profile = candidate.profile,
                        rank = candidate.rank,
                        order = candidate.order,
                    }
                end
            end
        end
    end

    table.sort(compiledLocations.prefixRules, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.key < b.key
    end)

    for recordId, profile in pairs(data.npcs or {}) do
        compileNpcMaps(recordId, profile)
    end
end

local function reset()
    data = { locations = {}, npcs = {}, pools = {}, presets = {}, tags = {}, visitors = {} }
    diagnostics = {
        files = {},
        warnings = {},
        duplicates = { locations = {}, npcs = {} },
        locationFiles = 0,
        npcFiles = 0,
        poolFiles = 0,
        presetFiles = 0,
        tagFiles = 0,
    }
    compiledWhen = nil
    compiledLocations = nil
    compiledNpcs = nil
    compiledBindingNames = nil
    compiledBindingPurposes = nil
    compiledNamedObjects = nil
end

function ProfileDataLoader.ensureLoaded()
    if loaded then
        if hydratedFromCache then



            local gen = SessionDataCache.currentGeneration()
            if gen and importedGeneration and gen > importedGeneration then
                ProfileDataLoader.resetForPublish()
            else
                return
            end
        else
            return
        end
    end



    if isActorContext and not forceFullScope then
        local view, viewMeta = SessionDataCache.getReadonly("profiles")
        local index = view and SessionDataCache.getReadonly("profileLocationIndex")
        if view and ProfileDataLoader.importActorView(view, viewMeta, index) then
            return
        end
    end
    local bundle, cacheMeta = SessionDataCache.getDataset("profiles")
    if bundle and ProfileDataLoader.importFromPublish(bundle, cacheMeta) then
        return
    end

    loaded = true
    generation = generation + 1
    scope = "full"
    reset()
    local files = discoverJsonFiles()


    local decodedRecords = {}
    for order, path in ipairs(files) do
        diagnostics.files[#diagnostics.files + 1] = path
        local text = readVfsFile(path)
        if text and text ~= "" then
            local ok, decoded = json.tryDecode(text)
            if ok and type(decoded) == "table" then
                for key in pairs(VALID_TOP) do
                    local section = decoded[key]
                    if section ~= nil and type(section) ~= "table" then
                        error(string.format("[ProfileDataLoader] %s: '%s' must be an object, got %s",
                            path, key, type(section)), 0)
                    end
                end
                if text:find("ormId", 1, true) then PlacedIds.resolveAll(decoded) end
                decodedRecords[#decodedRecords + 1] = {
                    path = path,
                    order = order,
                    decoded = decoded,
                }
            else
                warn(path, string.format("failed to parse JSON: %s", tostring(decoded)))
            end
        else
            warn(path, "empty or unreadable profile JSON")
        end
    end


    local knownTags = {}
    for _, record in ipairs(decodedRecords) do
        for tag in pairs(record.decoded.tags or {}) do
            knownTags[normalize(tag)] = true
        end
    end


    local knownActivities = nil
    local knownFurniture = nil
    if isGlobalContext then
        knownActivities = getKnownActivityIds()
        knownFurniture = getKnownFurnitureIds()


        for _, record in ipairs(decodedRecords) do
            for _, pool in pairs(record.decoded.pools or {}) do
                for id in pairs(type(pool) == "table" and pool.entries or {}) do
                    knownActivities[normalize(id)] = true
                end
            end
        end
    end


    for _, record in ipairs(decodedRecords) do
        mergeFile(record.decoded, record.path, record.order, knownActivities, knownFurniture, knownTags)
    end
    validateVisitorPools()

    finalizeCompiledProducts()
end

function ProfileDataLoader.invalidate()
    loaded = false
    hydratedFromCache = false
    importedGeneration = nil
    reset()
end





function ProfileDataLoader.exportForPublish()
    ProfileDataLoader.ensureLoaded()
    local published = data or { locations = {}, npcs = {}, pools = {}, presets = {}, tags = {} }

    local locations = {}
    for key, profile in pairs(published.locations or {}) do
        if profile.visitors then
            local copy = {}
            for field, value in pairs(profile) do
                if field ~= "visitors" then copy[field] = value end
            end
            profile = copy
        end
        locations[key] = profile
    end
    return {
        data = { locations = locations, npcs = published.npcs, pools = published.pools,
            presets = published.presets, tags = published.tags },
        diagnostics = diagnostics or {},
        fileCount = diagnostics and #diagnostics.files or 0,
    }
end




local function validateImportShapes(raw)
    local function isTableOrNil(value)
        return value == nil or type(value) == "table"
    end
    for key, profile in pairs(raw.locations or {}) do
        if type(key) ~= "string" then return false end
        if type(profile) ~= "table" then return false end
        local order = profile._order
        if order ~= nil and type(order) ~= "number" then return false end
        local match = profile.match
        if not isTableOrNil(match) then return false end
        if type(match) == "table" then
            if not isTableOrNil(match.cells)
                or not isTableOrNil(match.regions)
                or not isTableOrNil(match.cellPrefixes)
                or not isTableOrNil(match.gridCells) then
                return false
            end
            if type(match.gridCells) == "table" then
                for _, grid in ipairs(match.gridCells) do
                    if type(grid) ~= "table" then return false end
                end
            end
        end
    end




    for _, section in ipairs({ "npcs", "locations" }) do
        for key, profile in pairs(raw[section] or {}) do
            if type(key) ~= "string" then return false end
            if type(profile) ~= "table" then return false end
            local gates = profile.questConditions
            if not isTableOrNil(gates) then return false end
            if type(gates) == "table" then
                for _, condition in ipairs(gates) do
                    if type(condition) ~= "table" then return false end
                end
            end
        end
    end
    for key, profile in pairs(raw.npcs or {}) do
        local order = profile._order
        if order ~= nil and type(order) ~= "number" then return false end
    end
    for _, field in ipairs({ "pools", "presets", "tags" }) do
        for _, value in pairs(raw[field] or {}) do
            if type(value) ~= "table" then return false end
        end
    end
    return true
end






function ProfileDataLoader.importFromPublish(bundle, cacheMeta)
    if type(bundle) ~= "table" or type(bundle.data) ~= "table" then
        return false
    end
    local raw = bundle.data
    for _, key in ipairs({ "locations", "npcs", "pools", "presets", "tags" }) do
        local value = raw[key]
        if value ~= nil and type(value) ~= "table" then
            return false
        end
    end
    if bundle.diagnostics ~= nil and type(bundle.diagnostics) ~= "table" then
        return false
    end
    if type(cacheMeta) ~= "table" or type(cacheMeta.generation) ~= "number" then
        return false
    end
    if not validateImportShapes(raw) then
        return false
    end
    data = raw
    data.locations = data.locations or {}
    data.npcs = data.npcs or {}
    data.pools = data.pools or {}
    data.presets = data.presets or {}
    data.tags = data.tags or {}
    diagnostics = bundle.diagnostics or {
        files = {},
        warnings = {},
        duplicates = { locations = {}, npcs = {} },
        locationFiles = 0,
        npcFiles = 0,
        poolFiles = 0,
        presetFiles = 0,
        tagFiles = 0,
    }
    loaded = true
    generation = generation + 1
    hydratedFromCache = true
    importedGeneration = cacheMeta.generation
    scope = "full"
    finalizeCompiledProducts(true)
    return true
end





local function plainCopy(value)
    local kind = type(value)
    if kind ~= "userdata" and kind ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = plainCopy(v) end
    return out
end

local profileValid = require("scripts.ProceduralChatter.Profiles.ActorProfileShape")




local function lazyMap(source, label, prepare, elsewhere)
    local missing = {}
    return setmetatable({}, { __index = function(t, key)
        if key == nil or missing[key] then return nil end
        local raw = source and source[key]
        if raw == nil and elsewhere then raw = elsewhere(key) end
        if raw == nil then
            missing[key] = true
            return nil
        end
        local value = plainCopy(raw)
        if prepare and not prepare(key, value) then
            warn(label .. "/" .. tostring(key), "malformed published profile; ignored")
            missing[key] = true
            return nil
        end
        rawset(t, key, value)
        return value
    end })
end

local function lazyCandidates(sourceBucket)
    local missing = {}
    return setmetatable({}, { __index = function(t, key)
        if key == nil or missing[key] then return nil end
        local list = sourceBucket and sourceBucket[key]
        if list == nil then
            missing[key] = true
            return nil
        end
        local out = {}
        for _, candidate in ipairs(list) do
            local profile = data.locations[candidate.key]
            if profile then
                out[#out + 1] = { key = candidate.key, rank = candidate.rank, order = candidate.order, profile = profile }
            end
        end
        rawset(t, key, out)
        return out
    end })
end

local prefixRuleMeta = { __index = function(rule, field)
    if field ~= "profile" then return nil end
    local profile = data.locations[rawget(rule, "key")]
    rawset(rule, "profile", profile)
    return profile
end }





function ProfileDataLoader.importActorView(bundle, cacheMeta, index)
    if bundle == nil or index == nil or type(cacheMeta) ~= "table"
        or type(cacheMeta.generation) ~= "number" then
        return false
    end
    local raw = bundle.data
    if raw == nil then return false end
    reset()
    compiledWhen = {}
    compiledNpcs = {}
    data = {
        presets = lazyMap(raw.presets, "presets", function(_, v) return type(v) == "table" end),
        pools = lazyMap(raw.pools, "pools", function(_, v) return type(v) == "table" end),
        tags = lazyMap(raw.tags, "tags", function(_, v) return type(v) == "table" end),
        locations = lazyMap(raw.locations, "locations", function(_, profile)
            if not profileValid(profile) then return false end
            compileEntryListWhen(profile.entries)
            return true
        end),
        npcs = lazyMap(raw.npcs, "npcs", function(recordId, profile)
            if not profileValid(profile) then return false end
            compileNpcEntriesWhen(profile)
            compileNpcMaps(recordId, profile)
            return true
        end, function(recordId)
            return require("scripts.ProceduralChatter.Schedule.Journeys.JourneyStore").placeRow(raw.npcs, recordId)
        end),
    }
    local rules = {}
    for i, rule in ipairs(index.prefixRules or {}) do
        rules[i] = setmetatable({ prefix = rule.prefix, key = rule.key, rank = rule.rank, order = rule.order },
            prefixRuleMeta)
    end
    compiledLocations = {
        byExactCell = lazyCandidates(index.byExactCell),
        byGrid = lazyCandidates(index.byGrid),
        byRegion = lazyCandidates(index.byRegion),
        prefixRules = rules,
    }
    loaded = true
    generation = generation + 1
    hydratedFromCache = true
    importedGeneration = cacheMeta.generation
    scope = "actor"
    return true
end

local gates, gatesGeneration = nil, nil




local function profileGates()
    ProfileDataLoader.ensureLoaded()
    if gates and gatesGeneration == generation then return gates end
    local seen, native, schedule
    local function walk(value)
        seen[value] = true
        for key, child in pairs(value) do
            if key == "nativePosition" or key == "nativePositions" then native = true end
            if type(child) == "table" then
                if key == "systems" and child.schedule ~= nil then schedule = true end
                if not seen[child] then walk(child) end
            end
        end
    end
    local out = { native = { any = false, records = {} }, schedule = { any = false, records = {} } }
    for recordId, profile in pairs(data.npcs or {}) do
        seen, native, schedule = {}, false, false
        walk(profile)
        if native then out.native.records[recordId] = true end
        if schedule then out.schedule.records[recordId] = true end
    end
    for _, group in ipairs({ data.locations or {}, data.pools or {}, data.presets or {}, data.tags or {} }) do
        seen, native, schedule = {}, false, false
        walk(group)
        out.native.any = out.native.any or native
        out.schedule.any = out.schedule.any or schedule
    end
    gates, gatesGeneration = out, generation
    return out
end



function ProfileDataLoader.exportNativePositionGate()
    return profileGates().native
end

local function reaches(gate, recordId)
    return not gate or gate.any or gate.records[recordId] ~= nil
end



function ProfileDataLoader.mayHaveNativePosition(recordId)
    ProfileDataLoader.ensureLoaded()
    if hydratedFromCache then return reaches(SessionDataCache.getReadonly("profileNativeGate"), recordId) end
    return reaches(profileGates().native, recordId)
end


function ProfileDataLoader.maySwitchSchedule(recordId)
    ProfileDataLoader.ensureLoaded()
    return hydratedFromCache or reaches(profileGates().schedule, recordId)
end


function ProfileDataLoader.exportLocationIndex()
    ProfileDataLoader.ensureLoaded()
    local function strip(bucket)
        local out = {}
        for key, list in pairs(bucket or {}) do
            local stripped = {}
            for i, candidate in ipairs(list) do
                stripped[i] = { key = candidate.key, rank = candidate.rank, order = candidate.order }
            end
            out[key] = stripped
        end
        return out
    end
    local rules = {}
    for i, rule in ipairs(compiledLocations.prefixRules or {}) do
        rules[i] = { prefix = rule.prefix, key = rule.key, rank = rule.rank, order = rule.order }
    end
    return {
        byExactCell = strip(compiledLocations.byExactCell),
        byGrid = strip(compiledLocations.byGrid),
        byRegion = strip(compiledLocations.byRegion),
        prefixRules = rules,
    }
end

function ProfileDataLoader.getScope()
    ProfileDataLoader.ensureLoaded()
    return scope
end


local function ensureFullScope()
    ProfileDataLoader.ensureLoaded()
    if scope ~= "actor" then return end
    forceFullScope = true
    ProfileDataLoader.invalidate()
    ProfileDataLoader.ensureLoaded()
end


function ProfileDataLoader.resetForPublish()
    loaded = false
    hydratedFromCache = false
    importedGeneration = nil
    reset()
end

function ProfileDataLoader.isHydratedFromCache()
    return hydratedFromCache
end

function ProfileDataLoader.getGeneration()
    ProfileDataLoader.ensureLoaded()
    return generation
end

function ProfileDataLoader.getLocations()
    ProfileDataLoader.ensureLoaded()
    return data.locations
end

function ProfileDataLoader.getNpcs()
    ProfileDataLoader.ensureLoaded()
    return data.npcs
end

function ProfileDataLoader.getPools()
    ProfileDataLoader.ensureLoaded()
    return data.pools
end


function ProfileDataLoader.getVisitorDefaults()
    ProfileDataLoader.ensureLoaded()
    return data.visitors
end

function ProfileDataLoader.getPresets()
    ProfileDataLoader.ensureLoaded()
    return data.presets
end

function ProfileDataLoader.getTags()
    ProfileDataLoader.ensureLoaded()
    return data.tags
end

function ProfileDataLoader.getDiagnostics()
    ensureFullScope()
    return diagnostics
end



function ProfileDataLoader.getCompiledLocations()
    ProfileDataLoader.ensureLoaded()
    return compiledLocations
end


function ProfileDataLoader.getCompiledWhen(entry)
    ProfileDataLoader.ensureLoaded()
    if type(entry) ~= "table" or not compiledWhen then return nil end
    return compiledWhen[entry]
end


local adopted = {}



function ProfileDataLoader.adopt(recordId, place)
    ProfileDataLoader.ensureLoaded()
    adopted[recordId] = true
    data.npcs[recordId] = data.npcs[place]
    compiledNpcs[recordId] = compiledNpcs[place]
    for _, gate in pairs(gates or {}) do gate.records[recordId] = gate.records[place] end
end


function ProfileDataLoader.disown()
    local records = {}
    for recordId in pairs(adopted) do
        records[#records + 1] = recordId
        data.npcs[recordId], compiledNpcs[recordId] = nil, nil
        for _, gate in pairs(gates or {}) do gate.records[recordId] = nil end
    end
    adopted = {}
    return records
end


function ProfileDataLoader.getCompiledNpc(recordId)
    ProfileDataLoader.ensureLoaded()
    if not recordId or not compiledNpcs then return nil end
    local key = normalize(recordId)
    if scope == "actor" then local _ = data.npcs[key] end
    return compiledNpcs[key]
end


function ProfileDataLoader.namesObject(objectId)
    ensureFullScope()
    return compiledNamedObjects[tostring(objectId)] == true
end


function ProfileDataLoader.getColdLoadRecordIds()
    ensureFullScope()
    local out = {}
    for recordId, profile in pairs(data.npcs or {}) do
        if type(profile) == "table" and profile.coldLoad == true then out[#out + 1] = recordId end
    end
    table.sort(out)
    return out
end





function ProfileDataLoader.getBindingNames()
    ensureFullScope()
    return compiledBindingNames or {}
end






function ProfileDataLoader.getBindingPurposes()
    ensureFullScope()
    return compiledBindingPurposes or {}
end

return ProfileDataLoader
