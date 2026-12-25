





local ServicePolicy = {}

local types = require("openmw.types")
local core = require("openmw.core")
local Config = require("scripts.ProceduralChatter.Data.Config.ServicePolicyConfig")
local PublicanRule = require("scripts.ProceduralChatter.Shared.PublicanRule")

local Blacklist = nil
local function getBlacklist()
    if not Blacklist then
        Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
    end
    return Blacklist
end


local function venueKeeper(actor)
    local cellName = require("scripts.ProceduralChatter.State.NPCState").currentCellNameForProfile(actor)
    return require("scripts.ProceduralChatter.Profiles.ProfileResolver").venueKeeper(cellName)
end

local function keepsVenue(actor)
    return venueKeeper(actor) == string.lower(actor.recordId)
end

local function getRecord(actor)
    if not actor then return nil end
    return types.NPC.record(actor)
end

local function isFactionLeader(actor)
    local factions = types.NPC.getFactions(actor)
    if not factions then return false end
    for _, factionId in ipairs(factions) do
        local factionRec = core.factions.records[factionId] or core.factions.records[string.lower(factionId)]
        if factionRec and factionRec.ranks then
            local maxRank = #factionRec.ranks
            local rank = types.NPC.getFactionRank(actor, factionId)
            if rank == maxRank and rank > 0 then
                return true
            end
        end
    end
    return false
end


function ServicePolicy.isServiceNpc(actor)
    local rec = getRecord(actor)
    if not rec then return false end

    local cls = string.lower(rec.class or "")
    if PublicanRule.isPublican(rec) or keepsVenue(actor) then return true end
    if cls:find("trader") then return true end
    if cls == "trainer" then return true end

    return getBlacklist().hasService(rec, "offersBarter", "offersTraining", "offersTravel",
        "offersEnchanting", "offersSpellmaking", "offersRepair") or isFactionLeader(actor)
end




function ServicePolicy.getServiceRole(actor)
    local rec = getRecord(actor)
    if not rec then return nil end

    local cls = string.lower(rec.class or "")
    local keeper = venueKeeper(actor)
    if keeper == string.lower(actor.recordId) or (keeper == nil and PublicanRule.isPublican(rec)) then
        return "publican"
    end
    if cls:find("trader") then return "trader" end
    if cls == "trainer" then return "trainer" end


    local offered = rec.servicesOffered
    if offered then
        if offered.Barter then return "trader" end
        if offered.Training then return "trainer" end
        if offered.Travel then return "trader" end
        if offered.Enchanting or offered.Spellmaking or offered.Repair then return "trader" end
    end
    local services = rec.services
    if services then
        if services.offersBarter then return "trader" end
        if services.offersTraining then return "trainer" end
        if services.offersTravel then return "trader" end
        if services.offersEnchanting or services.offersSpellmaking or services.offersRepair then return "trader" end
    end

    if isFactionLeader(actor) then return "faction_leader" end

    return nil
end



function ServicePolicy.barred(excludeService, actor)
    if excludeService == true then return ServicePolicy.isServiceNpc(actor) end
    if excludeService == nil or excludeService == false then return false end
    local role = ServicePolicy.getServiceRole(actor)
    if not role then return false end
    for _, name in ipairs(type(excludeService) == "table" and excludeService or { excludeService }) do
        if string.lower(tostring(name)) == role then return true end
    end
    return false
end


local function transitRecord(rec)
    if not rec then return false end
    if Config.transitClasses[string.lower(rec.class or "")] then return true end
    local destinations = rec.travelDestinations
    if destinations and #destinations > 0 then return true end
    return getBlacklist().hasService(rec, "offersTravel")
end

function ServicePolicy.isTransit(actor)
    return transitRecord(getRecord(actor))
end


function ServicePolicy.isAlwaysBlocked(actor)
    local rec = getRecord(actor)
    if not rec then return false end
    if Config.blockedClasses[string.lower(rec.class or "")] or PublicanRule.isPublican(rec) then return true end
    return transitRecord(rec)
end



function ServicePolicy.isExteriorMerchant(actor)
    local cell = actor.cell
    if not (cell and cell.isExterior) then return false end
    local rec = getRecord(actor)
    if not rec then return false end
    return getBlacklist().hasService(rec, "offersBarter")
end

local allowModMerchants = false
local settingsRevision = 0


function ServicePolicy.applyAllowModMerchants(value)
    if allowModMerchants ~= (value == true) then settingsRevision = settingsRevision + 1 end
    allowModMerchants = value == true
end


function ServicePolicy.settingsRevision()
    return settingsRevision
end



function ServicePolicy.isBlockedModMerchant(actor)
    if allowModMerchants then return false end
    local contentFile = actor.contentFile
    if contentFile == nil or Config.authoredContentFiles[contentFile] then return false end
    local rec = getRecord(actor)
    if not rec then return false end
    return getBlacklist().hasService(rec, "offersBarter")
end



function ServicePolicy.isActivityBlocked(actor)
    if ServicePolicy.isAlwaysBlocked(actor) or ServicePolicy.isBlockedModMerchant(actor) then return true end
    if not ServicePolicy.isExteriorMerchant(actor) then return false end
    local compiled = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader").getCompiledNpc(string.lower(tostring(actor.recordId)))
    return not (compiled and compiled.worksOutdoors)
end

return ServicePolicy
