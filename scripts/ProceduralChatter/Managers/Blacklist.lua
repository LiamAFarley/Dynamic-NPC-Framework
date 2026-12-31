
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")






local Blacklist = { actorRevision = 0 }

local core = require("openmw.core")
local types = require("openmw.types")
local storage = require("openmw.storage")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local BlacklistDataLoader = require("scripts.ProceduralChatter.Data.Loaders.BlacklistDataLoader")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local DefaultHostility = require("scripts.ProceduralChatter.Shared.DefaultHostility")
local ServicePolicyConfig = require("scripts.ProceduralChatter.Data.Config.ServicePolicyConfig")
local BlacklistData = nil
local Compiled = {}
local blacklistDataLoaded = false


local ExternalSittingDetector = nil
local function getExternalSittingDetector()
    if not ExternalSittingDetector then
        ExternalSittingDetector = require("scripts.ProceduralChatter.Shared.ExternalSittingDetector")
    end
    return ExternalSittingDetector
end




local ProfileDataLoader = nil
local function getProfileDataLoader()
    if not ProfileDataLoader then
        ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
    end
    return ProfileDataLoader
end

local function mergeSet(dest, src)
    for key, value in pairs(src or {}) do
        dest[string.lower(tostring(key))] = value == nil and true or value
    end
end







local settingsBlacklist = Context.isPlayer
    and storage.playerSection("05_Settings_Blacklist_Whitelist")
    or { get = function(_) return nil end }


local userLists = {
    npcBlacklist = {},
    furnitureBlacklist = {},
    cellBlacklist = {},
}

local function splitList(raw, sepPattern)
    local out = {}
    if type(raw) ~= "string" then return out end
    for token in string.gmatch(raw, "[^" .. sepPattern .. "]+") do
        token = string.lower(token:match("^%s*(.-)%s*$") or "")
        if token ~= "" then out[token] = true end
    end
    return out
end

local function parseUserLists()
    userLists.npcBlacklist = splitList(settingsBlacklist:get("01_UserNpcBlacklist") or "", ",;|\n")
    userLists.furnitureBlacklist = splitList(settingsBlacklist:get("02_UserFurnitureBlacklist") or "", ",;|\n")

    userLists.cellBlacklist = splitList(settingsBlacklist:get("03_UserCellBlacklist") or "", ";|\n")
end

parseUserLists()





local BANNED_IDS = {}

local function rebuildBannedIds()
    for key in pairs(BANNED_IDS) do
        BANNED_IDS[key] = nil
    end
    mergeSet(BANNED_IDS, Compiled.bannedIds or BlacklistData.bannedIds)
    mergeSet(BANNED_IDS, userLists.npcBlacklist)
end

local CONVERSATION_TRAVEL_BAN_IDS = {}

local SCHEDULE_BANNED_IDS = {}

local DECLARED_COMPANIONS = {}

local SIT_BANNED_IDS = {}

local SLEEP_BANNED_IDS = {}

local ID_PREFIX_BANS = {}

local EXEMPT_PATTERNS = {}

local EXEMPT_MODS = {}

local EXEMPT_CLASSES = {}

local TRAVEL_CLASSES = {}

local ALLOWED_ANIMS = {}

local NAMED_CELL_WHITELIST_LOWER = {}

local SAFE_PLACE_KEYWORDS = {}
local RELIGIOUS_KEYWORDS = {}
local MILITARY_KEYWORDS = {}
local SHOP_KEYWORDS = {}

local QUEST_EXCEPTIONS = {}

local SCRIPT_WHITELIST = {}


local DATA_BLACKLISTED_INTERIORS = {}
local DATA_SAFE_EXACT = {}
local DATA_RELIGIOUS_EXACT = {}
local DATA_TEMPLE_EXACT = {}
local DATA_IMPERIAL_EXACT = {}
local DATA_MILITARY_EXACT = {}
local DATA_SHOP_EXACT = {}
local DATA_OBJECT_BLACKLIST = {}


local ACTOR_BLACKLISTS = {}
local ACTOR_WHITELISTS = {}
local EXCLUSIVE_WHITELISTS = {}
local CELL_BLACKLISTS = {}
local CELL_WHITELISTS = {}
local HAS_EXCLUSIVE = {}
local FURNITURE_WHITELISTS = {}
local VERIFIED_CELL_NAMES = {}
local VERIFIED_GRID_CELL_SET = {}
local GRID_CELL_WHITELIST_SET = {}
local CITY_CELLS = {}
local STREET_CELLS = {}

local function ensureBlacklistDataLoaded()
    if blacklistDataLoaded then return end

    BlacklistData = BlacklistDataLoader.getData()
    Compiled = BlacklistData.compiled or {}

    CONVERSATION_TRAVEL_BAN_IDS = Compiled.conversationTravelBanIds or {}
    SCHEDULE_BANNED_IDS = Compiled.scheduleBannedIds or {}
    DECLARED_COMPANIONS = Compiled.declaredCompanions or {}
    SIT_BANNED_IDS = Compiled.sitBannedIds or {}
    SLEEP_BANNED_IDS = Compiled.sleepBannedIds or {}
    ID_PREFIX_BANS = Compiled.idPrefixBans or {}
    EXEMPT_PATTERNS = Compiled.exemptPatterns or {}
    EXEMPT_MODS = Compiled.exemptMods or {}
    EXEMPT_CLASSES = Compiled.exemptClasses or {}
    TRAVEL_CLASSES = Compiled.travelClasses or {}
    ALLOWED_ANIMS = Compiled.allowedAnimModels or {}
    NAMED_CELL_WHITELIST_LOWER = Compiled.namedCellWhitelistLower or {}
    SAFE_PLACE_KEYWORDS = Compiled.safeShelterKeywords or {}
    RELIGIOUS_KEYWORDS = Compiled.religiousKeywords or {}
    MILITARY_KEYWORDS = Compiled.militaryKeywords or {}
    SHOP_KEYWORDS = Compiled.shopKeywords or {}
    QUEST_EXCEPTIONS = BlacklistData.questExceptions or {}
    SCRIPT_WHITELIST = Compiled.scriptWhitelist or {}
    DATA_BLACKLISTED_INTERIORS = Compiled.blacklistedInteriors or {}
    DATA_SAFE_EXACT = Compiled.safeShelterExactCells or {}
    DATA_RELIGIOUS_EXACT = Compiled.religiousExactCells or {}
    DATA_TEMPLE_EXACT = Compiled.templeExactCells or {}
    DATA_IMPERIAL_EXACT = Compiled.imperialShrineExactCells or {}
    DATA_MILITARY_EXACT = Compiled.militaryExactCells or {}
    DATA_SHOP_EXACT = Compiled.shopExactCells or {}
    DATA_OBJECT_BLACKLIST = Compiled.objectBlacklistIds or {}
    ACTOR_BLACKLISTS = Compiled.actorBlacklists or {}
    ACTOR_WHITELISTS = Compiled.actorWhitelists or {}
    EXCLUSIVE_WHITELISTS = Compiled.exclusiveWhitelists or {}
    CELL_BLACKLISTS = Compiled.cellBlacklists or {}
    CELL_WHITELISTS = Compiled.cellWhitelists or {}
    HAS_EXCLUSIVE = Compiled.hasExclusive or {}
    FURNITURE_WHITELISTS = Compiled.furnitureWhitelists or {}
    VERIFIED_CELL_NAMES = Compiled.verifiedCellNames or {}
    VERIFIED_GRID_CELL_SET = Compiled.verifiedGridCellSet or {}
    GRID_CELL_WHITELIST_SET = Compiled.gridCellWhitelistSet or {}
    CITY_CELLS = Compiled.cityCells or {}
    STREET_CELLS = Compiled.streetCells or {}

    blacklistDataLoaded = true
    rebuildBannedIds()
end

function Blacklist.refreshUserLists()
    Blacklist.actorRevision = Blacklist.actorRevision + 1
    ensureBlacklistDataLoaded()
    parseUserLists()
    rebuildBannedIds()
end






local function sameSet(a, b)
    for k in pairs(a) do
        if not b[k] then return false end
    end
    for k in pairs(b) do
        if not a[k] then return false end
    end
    return true
end



function Blacklist.applyUserListStrings(npcBlacklist, furnitureBlacklist, cellBlacklist)
    ensureBlacklistDataLoaded()
    local changed = false
    local function apply(name, raw, sep)
        if raw == nil then return end
        local list = splitList(raw, sep)
        if not sameSet(list, userLists[name]) then changed = true end
        userLists[name] = list
    end
    apply("npcBlacklist", npcBlacklist, ",;|\n")
    apply("furnitureBlacklist", furnitureBlacklist, ",;|\n")
    apply("cellBlacklist", cellBlacklist, ";|\n")
    rebuildBannedIds()
    if changed then Blacklist.actorRevision = Blacklist.actorRevision + 1 end
    return changed
end




local function getRecord(actor)
    if not actor then return nil end
    return actor.type.record(actor)
end

local SERVICE_NAME_MAP = {
    offersBarter = "Barter",
    offersTraining = "Training",
    offersTravel = "Travel",
    offersEnchanting = "Enchanting",
    offersSpellmaking = "Spellmaking",
    offersRepair = "Repair",
}

function Blacklist.hasService(rec, ...)
    if not rec then return false end
    local services = rec.services
    local offered = rec.servicesOffered
    if not services and not offered then return false end
    for _, svc in ipairs({ ... }) do
        if services and services[svc] then return true end
        if offered then
            local cap = SERVICE_NAME_MAP[svc]
            if cap and offered[cap] then return true end
        end
    end
    return false
end

local function normalizeCellName(cellName)
    return cellName and string.lower(tostring(cellName)) or ""
end

local function hasKeyword(lower, keywords)
    if lower == "" then return false end
    for _, kw in ipairs(keywords or {}) do

        if lower:find(kw, 1, true) then return true end
    end
    return false
end

function Blacklist.isHostileByDefault(actor, rec)
    return DefaultHostility.isHostileByDefault(actor, rec)
end


function Blacklist.isCompanion(actor)
    return actor ~= nil and Block.hasReason(actor.id, "follower_takeover")
end



function Blacklist.isDeclaredCompanion(recordId)
    ensureBlacklistDataLoaded()
    return DECLARED_COMPANIONS[string.lower(tostring(recordId or ""))] == true
end
















function Blacklist.backgroundFurnitureDurableVeto(cellKey, purpose)
    local context = (purpose == "bed") and "sleep" or "sit"
    if type(cellKey) ~= "string" or cellKey == "" then
        return "cell_blacklist_unknown"
    end
    local gx, gy = SpatialIdentity.parseExteriorKey(cellKey)
    local isExterior = false
    if gx ~= nil then
        isExterior = true
    elseif cellKey:match("^%s*Exterior:") then


        return "cell_blacklist_unknown"
    end
    if Blacklist.isCellBlacklisted(cellKey, context, isExterior, gx, gy) then
        return "cell_blacklist"
    end
    return nil
end





local lastReason = nil

function Blacklist.getLastRejectionReason()
    return lastReason
end

local function setReason(reason)
    lastReason = reason
end

local function hasBannedIdPrefix(context, id)
    local prefixes = ID_PREFIX_BANS[context]
    if not prefixes then return false end
    for i = 1, #prefixes do
        if id:sub(1, #prefixes[i]) == prefixes[i] then return true end
    end
    return false
end





local VALID_CONTEXTS = {
    sit = true,
    sleep = true,
    schedule = true,
    activity = true,
    conversation = true,
    conversationWalk = true,
}

local function getContextList(context, listName)
    local root = nil
    if listName == "actorBlacklists" then
        root = ACTOR_BLACKLISTS
    elseif listName == "actorWhitelists" then
        root = ACTOR_WHITELISTS
    elseif listName == "exclusiveWhitelists" then
        root = EXCLUSIVE_WHITELISTS
    elseif listName == "cellBlacklists" then
        root = CELL_BLACKLISTS
    elseif listName == "cellWhitelists" then
        root = CELL_WHITELISTS
    end
    if not root then return nil end
    return root[context]
end

local function matchActorAgainstContextList(actor, rec, list)
    if not list or type(list) ~= "table" then return false, nil end
    rec = rec or getRecord(actor)
    if not rec then return false, nil end
    local id = string.lower(rec.id or "")
    local cls = string.lower(rec.class or "")
    local race = string.lower(rec.race or "")


    if list.ids and list.ids[id] then return true, "actor:id" end
    if list.classes and list.classes[cls] then return true, "actor:class" end
    if list.races and race ~= "" and list.races[race] then return true, "actor:race" end
    if list.factions then
        local factions = types.NPC.getFactions(actor)
        if factions then
            for _, factionId in ipairs(factions) do
                if list.factions[string.lower(tostring(factionId))] then
                    return true, "actor:faction"
                end
            end
        end
    end
    if list.mods then
        local cf = string.lower(actor.contentFile or "")
        if cf ~= "" and list.mods[cf] then
            return true, "actor:mod"
        end
    end
    return false, nil
end

local function hasNpcSource(profile)
    if not profile then return false end


    for _, path in ipairs(profile._paths or {}) do
        if string.lower(tostring(path)):find("/profiles/npcs/", 1, true) then return true end
    end
    return false
end




function Blacklist.hasProfileOverride(actor, rec)
    rec = rec or getRecord(actor)
    if not rec or not rec.id then return false end
    local id = string.lower(rec.id)
    if id == "" then return false end

    if not Context.isGlobal then
        local view = require("scripts.ProceduralChatter.Shared.SessionDataCache").getReadonly("profiles")
        local rows = view and view.data and view.data.npcs
        if rows then
            local row = rows[id]
                or require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').placeRow(rows, id)
            if row == nil then return false end
            if require("scripts.ProceduralChatter.Profiles.ActorProfileShape")(row) then
                return hasNpcSource(row)
            end
        end
    end
    local npcs = getProfileDataLoader().getNpcs()
    return hasNpcSource(npcs and npcs[id])
end



local function isReviewed(actor)
    return ServicePolicyConfig.authoredContentFiles[string.lower(actor.contentFile or "")] == true
end




function Blacklist._checkActorContext(actor, context, opts)
    if actor and Block.isBlocked(actor.id) then return true, "tier0:foreign_control" end
    opts = opts or {}
    if not actor then return true, "tier0:no_actor" end




    if types.Creature.objectIsInstance(actor) then
        return true, "tier0:creature"
    end
    if types.Actor.isDead(actor) then return true, "tier0:dead" end
    local rec = getRecord(actor)
    if not rec then return true, "tier0:no_record" end
    ensureBlacklistDataLoaded()


    if Blacklist.isHostileByDefault(actor, rec) then return true, "tier0:hostile_by_default" end

    if require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').isSpawned(actor.id) then
        return true, 'journey:spawned'
    end
    if context ~= 'schedule'
        and require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').travelling(actor.id) then
        return true, 'journey:travelling'
    end

    if context == 'schedule' and Blacklist.isDeclaredCompanion(rec.id) then return true, "tier0:declared_companion" end



    if Blacklist.hasProfileOverride(actor, rec) then return false, "profile:declared" end

    if rec.isEssential == true and not isReviewed(actor) then return true, "tier0:essential" end
    local id = string.lower(rec.id or "")
    if BANNED_IDS[id] then return true, "tier0:banned_id" end


    if context == "sit" then
        if SIT_BANNED_IDS[id] then return true, "tier1:sit_banned_id" end
        if hasBannedIdPrefix(context, id) then return true, "tier1:id_prefix" end
        if require('scripts.ProceduralChatter.Shared.GuardRule').isGuard(rec) then return true, "tier1:guard_class" end
    elseif context == "sleep" then
        if SLEEP_BANNED_IDS[id] then return true, "tier1:sleep_banned_id" end
        if hasBannedIdPrefix(context, id) then return true, "tier1:id_prefix" end
        if require('scripts.ProceduralChatter.Shared.GuardRule').isGuard(rec) then return true, "tier1:guard_class" end
        if require('scripts.ProceduralChatter.Shared.PublicanRule').isPublican(rec) then return true, "tier1:publican_class" end
    elseif context == "schedule" then
        if SCHEDULE_BANNED_IDS[id] then return true, "tier1:schedule_banned_id" end
    elseif context == "conversationWalk" then
        if hasBannedIdPrefix(context, id) then return true, "tier1:id_prefix" end
    end


    local bl = getContextList(context, "actorBlacklists")
    local matched, matchReason = matchActorAgainstContextList(actor, rec, bl)
    if userLists.npcBlacklist[id] then
        matched = true
        matchReason = "actor:user_npc"
    end
    if matched then

        local wl = getContextList(context, "actorWhitelists")
        local whitelisted, _ = matchActorAgainstContextList(actor, rec, wl)
        if whitelisted then return false, "tier2_override:actor_whitelist" end
        return true, matchReason or "actor:context"
    end


    if HAS_EXCLUSIVE[context] then
        local exclusive = getContextList(context, "exclusiveWhitelists")
        local allowed, _ = matchActorAgainstContextList(actor, rec, exclusive)
        if not allowed then return true, "exclusive:context" end
    end

    return false, nil
end





local function gridKey(x, y)
    return string.format("%d,%d", x or 0, y or 0)
end

local function matchCellAgainstContextList(cellName, isExterior, gridX, gridY, list)
    if not list or type(list) ~= "table" then return false, nil end
    local lower = normalizeCellName(cellName)
    if list.names and list.names[lower] then return true, "cell:name" end
    if list.namePrefixes then
        for _, p in ipairs(list.namePrefixes) do
            if p ~= "" and lower:sub(1, #p) == p then return true, "cell:prefix" end
        end
    end
    if isExterior and list.gridCells then
        if list.gridCells[gridKey(gridX, gridY)] then return true, "cell:grid" end
    end
    return false, nil
end

function Blacklist.isCellBlacklisted(cellName, context, isExterior, gridX, gridY)
    if not context or not VALID_CONTEXTS[context] then return false end
    local lower = normalizeCellName(cellName)
    if lower == "" then return false end
    ensureBlacklistDataLoaded()

    local bl = getContextList(context, "cellBlacklists")
    local matched, reason = matchCellAgainstContextList(cellName, isExterior, gridX, gridY, bl)
    if userLists.cellBlacklist[lower] then
        matched = true
        reason = "cell:user"
    end
    if matched then
        local wl = getContextList(context, "cellWhitelists")
        local whitelisted, _ = matchCellAgainstContextList(cellName, isExterior, gridX, gridY, wl)
        if whitelisted then return false, "cell_whitelist" end
        return true, reason or "cell:context"
    end
    return false, nil
end

function Blacklist.isCellBlacklistedObj(cell, context)
    if not cell then return false end
    local isExterior = cell.isExterior
    local gx = cell.gridX
    local gy = cell.gridY
    local name = cell.name or ""
    return Blacklist.isCellBlacklisted(name, context, isExterior, gx, gy)
end





function Blacklist.isFurnitureWhitelisted(recordId, model)
    ensureBlacklistDataLoaded()
    local rid = recordId and string.lower(tostring(recordId)) or ""
    local mdl = model and string.lower(tostring(model)) or ""
    if rid ~= "" and FURNITURE_WHITELISTS[rid] then return true end
    if mdl ~= "" and FURNITURE_WHITELISTS[mdl] then return true end
    return false
end

function Blacklist.isObjectBlacklisted(recordId, model)
    ensureBlacklistDataLoaded()
    local rid = recordId and string.lower(tostring(recordId)) or ""
    local mdl = model and string.lower(tostring(model)) or ""
    if rid ~= "" and DATA_OBJECT_BLACKLIST[rid] then return true end
    if rid ~= "" and userLists.furnitureBlacklist[rid] then return true end
    if mdl ~= "" and DATA_OBJECT_BLACKLIST[mdl] then return true end
    if mdl ~= "" and userLists.furnitureBlacklist[mdl] then return true end
    return false
end

function Blacklist.isCellVerified(cellName, isExterior, gridX, gridY)
    ensureBlacklistDataLoaded()
    local lower = normalizeCellName(cellName)
    if VERIFIED_CELL_NAMES[lower] then return true end
    if isExterior and VERIFIED_GRID_CELL_SET[gridKey(gridX, gridY)] then
        return true
    end
    return false
end

function Blacklist.isCellVerifiedObj(cell)
    if not cell then return false end
    local isExterior = cell.isExterior
    local gx = cell.gridX
    local gy = cell.gridY
    local name = cell.name or ""
    return Blacklist.isCellVerified(name, isExterior, gx, gy)
end






function Blacklist.isSleepBlacklisted(actor)
    local blocked, reason = Blacklist._checkActorContext(actor, "sleep", {})
    setReason(reason)
    return blocked
end




function Blacklist.isSitBlacklisted(actor, hour, settings)
    local opts = {}
    if hour ~= nil then opts.hour = hour end
    if settings ~= nil then opts.settings = settings end
    local blocked, reason = Blacklist._checkActorContext(actor, "sit", opts)
    if blocked then
        setReason(reason)
        return true
    end

    local rec = getRecord(actor)
    if not rec then return true end

    setReason(nil)
    return false
end


function Blacklist.isConversationTravelBanned(actor)
    if not actor then return true end
    local rec = getRecord(actor)
    if not rec then return true end
    ensureBlacklistDataLoaded()
    if Blacklist.isCompanion(actor) then return true end
    if Blacklist.isHostileByDefault(actor) then return true end
    return CONVERSATION_TRAVEL_BAN_IDS[string.lower(rec.id or "")] == true
end


function Blacklist.isConversationWalkBlacklisted(actor)
    if not actor then return true end
    local blocked, reason = Blacklist._checkActorContext(actor, "conversationWalk", {})
    if blocked then
        setReason(reason)
        return true
    end
    setReason(nil)
    return false
end


function Blacklist.isConversationBlacklisted(actor)
    if not actor then return true end
    local blocked, reason = Blacklist._checkActorContext(actor, "conversation", {})
    if blocked then
        setReason(reason)
        return true
    end
    setReason(nil)
    return false
end



function Blacklist.isActorBlacklisted(actor, context, player, opts)
    opts = opts or {}
    opts.player = opts.player or player
    context = context or "schedule"
    if context == "sleep" then
        return Blacklist.isSleepBlacklisted(actor)
    end
    if context == "sit" then
        return Blacklist.isSitBlacklisted(actor, opts.hour, opts.settings)
    end
    if context == "conversation" then
        return Blacklist.isConversationBlacklisted(actor)
    end
    if context == "conversationWalk" then
        return Blacklist.isConversationWalkBlacklisted(actor)
    end
    if context == "activity" then
        local blocked, reason = Blacklist._checkActorContext(actor, "activity", opts)
        setReason(reason)
        return blocked
    end
    return Blacklist.isScheduleBlacklisted(actor, player)
end





function Blacklist.isScheduleBlacklisted(actor, player)
    if not actor then return true end
    local blocked, reason = Blacklist._checkActorContext(actor, "schedule", { player = player })
    if blocked then
        setReason(reason)
        return true
    end


    if Blacklist.hasProfileOverride(actor) then
        setReason(nil)
        return false
    end

    local rec = getRecord(actor)
    if not rec then return true end


    local allowed = matchActorAgainstContextList(actor, rec, getContextList("schedule", "actorWhitelists"))
    if allowed then
        setReason("tier2_override:actor_whitelist")
        return false
    end
    local id = string.lower(rec.id or "")


    for _, p in ipairs(EXEMPT_PATTERNS) do
        if id:find(p, 1, true) then
            setReason("schedule:pattern")
            return true
        end
    end

    local cls = string.lower(rec.class or "")
    if EXEMPT_CLASSES[cls] then
        setReason("schedule:exempt_class")
        return true
    end
    if TRAVEL_CLASSES[cls] then
        setReason("schedule:travel_class")
        return true
    end

    local cf = string.lower(actor.contentFile or "")
    if cf ~= "" and EXEMPT_MODS[cf] then
        setReason("schedule:exempt_mod")
        return true
    end

    local scriptName = string.lower(rec.mwscript or "")
    if scriptName ~= "" and not SCRIPT_WHITELIST[scriptName] and not isReviewed(actor) then
        setReason("schedule:script")
        return true
    end

    local model = string.lower(rec.model or "")
    if model ~= "" then
        local validAnim = false
        for _, anim in ipairs(ALLOWED_ANIMS) do
            if model:find(anim, 1, true) then
                validAnim = true; break
            end
        end
        if not validAnim then
            setReason("schedule:animation")
            return true
        end
    end

    if player and Blacklist.isQuestLocked(actor, player) then
        setReason("schedule:quest_locked")
        return true
    end

    setReason(nil)
    return false
end


function Blacklist.isCellWhitelisted(cellName)
    if not cellName then return false end
    ensureBlacklistDataLoaded()
    local lower = cellName:lower()
    if NAMED_CELL_WHITELIST_LOWER[lower] == true then
        return true
    end
    local cityPrefix = lower:match("^(.-),%s")
    if cityPrefix then
        return NAMED_CELL_WHITELIST_LOWER[cityPrefix] == true
    end
    return false
end


function Blacklist.isGridCellWhitelisted(gridX, gridY)
    ensureBlacklistDataLoaded()
    return GRID_CELL_WHITELIST_SET[gridKey(gridX, gridY)] == true
end


function Blacklist.isInCity(cellName)
    if not cellName then return false end
    ensureBlacklistDataLoaded()
    local lower = cellName:lower()
    return CITY_CELLS[lower] == true
end



function Blacklist.isStreetCell(cellName)
    if not cellName then return false end
    ensureBlacklistDataLoaded()
    return STREET_CELLS[cellName:lower()] ~= nil
end


function Blacklist.streetNeighbours(cellName)
    ensureBlacklistDataLoaded()
    local own = cellName:lower()
    local town, quarter = own:match("^(.-),"), STREET_CELLS[own]
    local near, far = {}, {}
    for name, itsQuarter in pairs(STREET_CELLS) do
        if name ~= own and name:match("^(.-),") == town then
            local list = itsQuarter == quarter and near or far
            list[#list + 1] = name
        end
    end
    table.sort(near)
    table.sort(far)
    return near, far
end


function Blacklist.classifyDestination(cellName)
    ensureBlacklistDataLoaded()
    local lower = normalizeCellName(cellName)
    local info = {
        safe = false,
        religious = false,
        military = false,
        shop = false,
        temple = false,
        imperialShrine = false,
        blacklisted = false,
    }
    if lower == "" then return info end

    if DATA_BLACKLISTED_INTERIORS[lower] then
        info.blacklisted = true
        return info
    end

    info.temple = DATA_TEMPLE_EXACT[lower] == true
    info.imperialShrine = DATA_IMPERIAL_EXACT[lower] == true
    info.religious = DATA_RELIGIOUS_EXACT[lower] == true
        or info.temple
        or info.imperialShrine
        or hasKeyword(lower, RELIGIOUS_KEYWORDS)
    info.military = DATA_MILITARY_EXACT[lower] == true
        or hasKeyword(lower, MILITARY_KEYWORDS)
    info.shop = DATA_SHOP_EXACT[lower] == true
        or hasKeyword(lower, SHOP_KEYWORDS)

    info.safe = DATA_SAFE_EXACT[lower] == true
        or hasKeyword(lower, SAFE_PLACE_KEYWORDS)

    if info.military and not DATA_SAFE_EXACT[lower] then
        info.safe = false
    end

    return info
end

function Blacklist.isDestinationBlacklisted(cellName, context)
    local class = Blacklist.classifyDestination(cellName)
    return class.blacklisted == true
end

function Blacklist.getDoorOverride(cellName, npcRecordId, contentFlags)
    ensureBlacklistDataLoaded()
    local lowerCell = normalizeCellName(cellName)
    local lowerNpc = npcRecordId and string.lower(tostring(npcRecordId)) or nil

    local source = nil
    if contentFlags and contentFlags.bcom then
        source = BlacklistData.doorOverridesBcom
    else
        source = BlacklistData.doorOverrides
    end
    if not source then return nil end

    if lowerNpc and source.npc and source.npc[lowerNpc] then
        return source.npc[lowerNpc][lowerCell]
    end
    return source[lowerCell]
end







function Blacklist.isSdpStaticSittingNpc(actor)
    local detector = getExternalSittingDetector()
    if not detector then return false end
    return detector.isSdpSittingNpc(actor) == true
end





local _questLockCache = {}
local QUEST_LOCK_TTL = 60.0

function Blacklist.isQuestLocked(actor, player)
    if not actor or not player then return false end
    local rec = getRecord(actor)
    if not rec then return false end
    ensureBlacklistDataLoaded()
    local id = string.lower(rec.id or "")

    local exceptions = QUEST_EXCEPTIONS[id]
    if not exceptions then return false end

    local now = core.getSimulationTime()
    local cached = _questLockCache[id]
    if cached and cached.expiry > now then
        return cached.result
    end

    local locked = false
    local quests = types.Player.quests(player)
    for _, ex in ipairs(exceptions) do
        local q = quests and quests[ex.quest]
        local stage = q and q.stage or 0
        local finished = q and q.finished == true
        if not finished then
            if stage >= ex.before and stage < ex.after then
                locked = true
                break
            end
        end
    end

    _questLockCache[id] = { result = locked, expiry = now + QUEST_LOCK_TTL }
    return locked
end

function Blacklist.invalidateQuestLock(npcId)
    _questLockCache[npcId] = nil
end

function Blacklist.invalidateAllQuestLocks()
    _questLockCache = {}
end





local function countMap(m)
    if type(m) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(m) do n = n + 1 end
    return n
end

function Blacklist.dumpPolicyForCell(cell, context)
    local isExterior = cell.isExterior
    local gx = cell.gridX
    local gy = cell.gridY
    local name = cell.name or ""
    print(string.format("[BlacklistPolicy] cell='%s' exterior=%s grid=%s,%s", name, tostring(isExterior),
        tostring(gx), tostring(gy)))
    if context then
        local blocked, reason = Blacklist.isCellBlacklisted(name, context, isExterior, gx, gy)
        print(string.format("[BlacklistPolicy] context=%s cellBlocked=%s reason=%s", context, tostring(blocked),
            tostring(reason)))
    else
        for ctx, _ in pairs(VALID_CONTEXTS) do
            local blocked, reason = Blacklist.isCellBlacklisted(name, ctx, isExterior, gx, gy)
            print(string.format("[BlacklistPolicy] context=%s cellBlocked=%s reason=%s", ctx, tostring(blocked),
                tostring(reason)))
        end
    end
    print(string.format("[BlacklistPolicy] user cell entries=%d", countMap(userLists.cellBlacklist)))
end



function Blacklist.onDumpPolicyEvent(ev)
    ev = ev or {}
    local cell = ev.cell
    if not cell and Context.isGlobal then
        local player = Context.world.players[1]
        if player then cell = player.cell end
    end
    if cell then
        Blacklist.dumpPolicyForCell(cell, ev.context)
    end
end


function Blacklist.resetRuntimeState()
    Blacklist.actorRevision = 0
    _questLockCache = {}
    lastReason = nil
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register('Blacklist.resetRuntimeState', Blacklist.resetRuntimeState)

return Blacklist
