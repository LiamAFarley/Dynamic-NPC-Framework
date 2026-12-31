

local core = require("openmw.core")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local TimeMatcher = require("scripts.ProceduralChatter.Profiles.TimeMatcher")
local ProfileMerge = require("scripts.ProceduralChatter.Profiles.ProfileMerge")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")


local globalWorld = Context.world
local localSelf = Context.self

local ProfileResolver = { policyRevision = 0 }



local generatedNpcProfile = nil

local questCache = {}
local QUEST_CACHE_TTL = 60


local layerOracle = nil

local preparedSource = nil

local SYSTEMS = { "activity", "sit", "sleep", "conversation", "schedule", "sequence" }

local function normalize(s)
    return s and string.lower(tostring(s)) or ""
end

local function clone(value)
    return ProfileMerge.clone(value)
end

local function deepMerge(dst, src)
    return ProfileMerge.deepMerge(dst, src)
end

local function asSet(list)
    if type(list) ~= "table" then return nil end
    local set = {}
    for _, v in ipairs(list) do set[normalize(v)] = true end
    return set
end

local function normalizePolicy(policy)
    if type(policy) ~= "table" then return nil end
    local out = clone(policy)
    for _, key in ipairs({
        "allowedProfiles", "deniedProfiles", "preferredTags", "allowedTags", "deniedTags",
        "allowedRecordIds", "deniedRecordIds", "allowedModels", "deniedModels", "deniedFormIds",
    }) do
        if out[key] then out[key] = asSet(out[key]) end
    end
    return out
end

local function defaultProfile()
    local systems = {}
    for _, subsystem in ipairs(SYSTEMS) do systems[subsystem] = { enabled = true } end
    systems.conversation.allowWalk = true
    systems.conversation.allowInitiate = true
    return {
        matched = false,
        mergePath = { "default" },
        systems = systems,
        furniture = {},
        exteriorAnchors = {},
        interactionSlots = {},
        sermonAttendance = {},
        gatheringAttendance = {},
        browseTargets = {},
        bindings = {},
        conversation = { enabled = true, allowWalk = true, allowInitiate = true },
        arrivalPolicy = { useRandomNavmeshArrival = false },



        venueType = nil,
        venue = {},
    }
end

local function ensureTime(ctx)
    ctx = ctx or {}
    if ctx.hour == nil then
        ctx.hour = TimeService.getHour()
    end
    if ctx.dayIndex == nil then
        ctx.dayIndex = TimeService.getDayIndex()
    end
    if ctx.period == nil then
        ctx.period = TimeService.getPeriod(ctx.hour)
    end
    return ctx
end

local exteriorNameCache = {}



local function exteriorCellName(gx, gy)
    if not globalWorld then return "" end
    local key = string.format("%d,%d", gx, gy)
    local name = exteriorNameCache[key]
    if name == nil then
        local cell = globalWorld.getExteriorCell(gx, gy)
        name = cell and cell.name or ""
        exteriorNameCache[key] = name
    end
    return name
end

local function isSameCell(cell, name, gx, gy)
    if gx ~= nil then
        return cell.isExterior == true and cell.gridX == gx and cell.gridY == gy
    end
    return normalize(cell.name) == normalize(name)
end





local function readCellContext(ctx)
    local cell = ctx.cell
    local name = ctx.cellName
    if name == "" then name = nil end
    local gx, gy = SpatialIdentity.parseExteriorKey(name)
    if gx == nil then gx, gy = SpatialIdentity.parseTransientExteriorKey(name) end
    if gx ~= nil then name = nil end

    if cell and ((name == nil and gx == nil) or isSameCell(cell, name, gx, gy)) then
        name = cell.name or ""
        if cell.isExterior == true then gx, gy = cell.gridX, cell.gridY end
    elseif gx ~= nil then
        name = exteriorCellName(gx, gy)
    elseif not cell and ctx.isExterior == true and ctx.gridX ~= nil and ctx.gridY ~= nil then
        gx, gy = ctx.gridX, ctx.gridY
        name = name or exteriorCellName(gx, gy)
    end

    ctx.cellName = ctx.cellName or name or ""
    ctx.cellNameKey = normalize(name)
    ctx.cellGridX, ctx.cellGridY, ctx.cellGridKey = nil, nil, nil
    if gx ~= nil and gy ~= nil then
        ctx.cellGridX, ctx.cellGridY = gx, gy
        ctx.cellGridKey = normalize(string.format("Exterior: %d, %d", gx, gy))
    end
    return ctx
end


local function cellRow(map, ctx)
    if type(map) ~= "table" then return nil end
    return (ctx.cellGridKey and map[ctx.cellGridKey])
        or (ctx.cellNameKey ~= "" and map[ctx.cellNameKey])
        or nil
end




local function mergeBrowseSpec(dest, spec)
    for key, value in pairs(spec) do
        if key == "keys" then
            dest.keys = value
        elseif type(value) == "table" and type(dest[key]) == "table" then
            deepMerge(dest[key], value)
        else
            dest[key] = value
        end
    end
end

local function applyBlock(effective, block, label)
    if type(block) ~= "table" then return end
    effective.matched = true
    effective.mergePath[#effective.mergePath + 1] = label
    if block.homeCell then effective.homeCell = block.homeCell end
    if type(block.systems) == "table" then
        for subsystem, policy in pairs(block.systems) do
            effective.systems[subsystem] = effective.systems[subsystem] or {}
            deepMerge(effective.systems[subsystem], policy)
            if subsystem == "conversation" then
                deepMerge(effective.conversation, policy)
            end
        end
    end
    if block.activities then
        effective.activityOps = effective.activityOps or {}
        effective.activityOps[#effective.activityOps + 1] = block.activities
    end
    if type(block.furniture) == "table" then
        for purpose, policy in pairs(block.furniture) do
            effective.furniture[purpose] = effective.furniture[purpose] or {}
            deepMerge(effective.furniture[purpose], policy)
        end
    end
    if block.schedule then
        effective.schedule = block.schedule
    end
    if block.nativePosition then
        effective.nativePosition = block.nativePosition
    end
    if block.wanderRadius ~= nil then effective.wanderRadius = block.wanderRadius end
    if block.idleAnchors ~= nil then effective.idleAnchors = block.idleAnchors end
    if block.sittingRadius ~= nil then effective.sittingRadius = block.sittingRadius end
    if type(block.arrivalPolicy) == "table" then
        deepMerge(effective.arrivalPolicy, block.arrivalPolicy)
    end
    if type(block.interactionSlots) == "table" then
        for name, slotSet in pairs(block.interactionSlots) do
            effective.interactionSlots[name] = effective.interactionSlots[name] or {}
            deepMerge(effective.interactionSlots[name], slotSet)
        end
    end



    if type(block.sermonAttendance) == "table" then
        for name, layout in pairs(block.sermonAttendance) do
            effective.sermonAttendance[name] = effective.sermonAttendance[name] or {}
            deepMerge(effective.sermonAttendance[name], layout)
        end
    end


    if type(block.gatheringAttendance) == "table" then
        for name, layout in pairs(block.gatheringAttendance) do
            effective.gatheringAttendance[name] = effective.gatheringAttendance[name] or {}
            deepMerge(effective.gatheringAttendance[name], layout)
        end
    end
    if type(block.browseTargets) == "table" then
        for name, spec in pairs(block.browseTargets) do
            effective.browseTargets[name] = effective.browseTargets[name] or {}
            mergeBrowseSpec(effective.browseTargets[name], spec)
        end
    end




    if type(block.bindings) == "table" then
        for name, binding in pairs(block.bindings) do
            effective.bindings[name] = effective.bindings[name] or {}
            deepMerge(effective.bindings[name], binding)
        end
    end
end


local compiledElsewhere = setmetatable({}, { __mode = "k" })

local function noteBoundary(ctx, compiled)
    if compiled.matchAll then return end
    local periods = compiled.hasPeriods and TimeService.periodBoundaries() or nil
    for _, point in ipairs(TimeMatcher.changePoints(compiled, periods)) do
        if point > ctx.hour and point < ctx.nextChangeHour then ctx.nextChangeHour = point end
    end
end

local function entryMatches(entry, ctx)
    if type(entry) ~= "table" then return false end
    local compiled = ProfileDataLoader.getCompiledWhen(entry) or compiledElsewhere[entry]
    if not compiled then
        compiled = TimeMatcher.compile(entry.when, ProfileDataLoader.getPresets())
        compiledElsewhere[entry] = compiled
    end
    if ctx.nextChangeHour then noteBoundary(ctx, compiled) end
    if layerOracle and not compiled.matchAll then
        local key = "when:" .. tostring(entry)
        if layerOracle.discover then
            if not layerOracle.seen[key] then
                layerOracle.seen[key] = true
                layerOracle.conditions[#layerOracle.conditions + 1] = { key = key, matcher = compiled }
            end
            return true
        end
        return layerOracle.bits[key] == true
    end
    return TimeMatcher.matchesCompiled(compiled, ctx)
end


local function orderedUniqueMerge(lists)
    local byKey = {}
    for _, list in ipairs(lists) do
        for _, item in ipairs(list or {}) do
            if item and item.key and not byKey[item.key] then
                byKey[item.key] = item
            end
        end
    end
    local matched = {}
    for _, item in pairs(byKey) do
        matched[#matched + 1] = item
    end
    table.sort(matched, function(a, b)
        local ra, rb = a.rank or 0, b.rank or 0
        if ra ~= rb then return ra < rb end
        return (a.key or "") < (b.key or "")
    end)
    return matched
end

local applyQuestGates

local function applyLocationProfiles(effective, ctx)
    local compiled = ProfileDataLoader.getCompiledLocations()
    if not compiled then return end

    local cellName = ctx.cellNameKey
    local regionName = normalize(ctx.regionName)
    local lists = {}

    if cellName ~= "" and compiled.byExactCell[cellName] then
        lists[#lists + 1] = compiled.byExactCell[cellName]
    end

    if ctx.cellGridKey then
        if compiled.byExactCell[ctx.cellGridKey] then
            lists[#lists + 1] = compiled.byExactCell[ctx.cellGridKey]
        end
        local gridKey = string.format("%d,%d", ctx.cellGridX, ctx.cellGridY)
        if compiled.byGrid[gridKey] then
            lists[#lists + 1] = compiled.byGrid[gridKey]
        end
    end

    if regionName ~= "" and compiled.byRegion[regionName] then
        lists[#lists + 1] = compiled.byRegion[regionName]
    end

    if cellName ~= "" and type(compiled.prefixRules) == "table" then
        local prefixHits = {}
        for _, rule in ipairs(compiled.prefixRules) do
            local p = rule.prefix or ""
            if p ~= "" and cellName:sub(1, #p) == p then
                prefixHits[#prefixHits + 1] = rule
            end
        end
        if #prefixHits > 0 then
            lists[#lists + 1] = prefixHits
        end
    end

    local matched = orderedUniqueMerge(lists)
    for _, item in ipairs(matched) do
        for _, entry in ipairs(item.profile.entries or {}) do
            if entryMatches(entry, ctx) then
                applyBlock(effective, entry, "location:" .. item.key)
            end
        end

        if type(item.profile.interactionSlots) == "table" then
            for name, slotSet in pairs(item.profile.interactionSlots) do
                effective.interactionSlots[name] = effective.interactionSlots[name] or {}
                deepMerge(effective.interactionSlots[name], slotSet)
            end
        end
        if type(item.profile.sermonAttendance) == "table" then
            for name, layout in pairs(item.profile.sermonAttendance) do
                effective.sermonAttendance[name] = effective.sermonAttendance[name] or {}
                deepMerge(effective.sermonAttendance[name], layout)
            end
        end
        if type(item.profile.gatheringAttendance) == "table" then
            for name, layout in pairs(item.profile.gatheringAttendance) do
                effective.gatheringAttendance[name] = effective.gatheringAttendance[name] or {}
                deepMerge(effective.gatheringAttendance[name], layout)
            end
        end
        if type(item.profile.browseTargets) == "table" then
            for name, spec in pairs(item.profile.browseTargets) do
                effective.browseTargets[name] = effective.browseTargets[name] or {}
                mergeBrowseSpec(effective.browseTargets[name], spec)
            end
        end


        if type(item.profile.bindings) == "table" then
            for name, binding in pairs(item.profile.bindings) do
                effective.bindings[name] = effective.bindings[name] or {}
                deepMerge(effective.bindings[name], binding)
            end
        end




        if type(item.profile.venueType) == "string" and item.profile.venueType ~= "" then
            effective.venueType = item.profile.venueType
        end
        if type(item.profile.venue) == "table" then
            deepMerge(effective.venue, item.profile.venue)
        end






        if type(item.profile.questConditions) == "table" then
            applyQuestGates(effective, ctx, item.profile.questConditions,
                "location:" .. item.key .. "/quest:")
        end
    end
end

local function nowSeconds()
    local core = require("openmw.core")
    local t = core.getSimulationTime()
    if tonumber(t) then return tonumber(t) end
    return 0
end

local function getQuestStage(ctx, questId)
    if not questId then return nil end
    local qid = tostring(questId)
    if type(ctx.questStages) == "table" and ctx.questStages[qid] ~= nil then
        return tonumber(ctx.questStages[qid])
    end
    local types = require("openmw.types")
    local player = ctx.player
    if not player and globalWorld then
        player = globalWorld.players[1]
    end
    if not player and localSelf and types.Player.objectIsInstance(localSelf) then
        player = localSelf
    end

    local cacheKey = qid .. ":" .. tostring(player and player.id or "unavailable")
    local now = nowSeconds()
    local cached = questCache[cacheKey]
    if cached and cached.expiresAt > now then return cached.stage end

    local stage = nil
    if player then
        local quests = types.Player.quests(player)
        local q = quests and quests[qid]
        stage = q and q.stage or 0
    end
    questCache[cacheKey] = { stage = stage, expiresAt = now + QUEST_CACHE_TTL }
    return stage
end

local function stageMatches(condition, stage)
    if stage == nil then return false end
    if condition.stageMin ~= nil and stage < tonumber(condition.stageMin) then return false end
    if condition.stageMax ~= nil and stage > tonumber(condition.stageMax) then return false end
    if condition.stage ~= nil and stage ~= tonumber(condition.stage) then return false end




    if type(condition.stages) == "table" or type(condition.excludeStages) == "table" then
        return false
    end
    return true
end


local function isQuestGate(condition)
    return type(condition) == "table" and (condition.quest or condition.any or condition.all) ~= nil
end

local function gateLabel(condition)
    return tostring(condition.quest or (condition.any and "any" or "all"))
end

local questStageMatches
function questStageMatches(condition, ctx)
    if not isQuestGate(condition) then return false end
    if condition.any then
        for _, part in ipairs(condition.any) do
            if questStageMatches(part, ctx) then return true end
        end
        return false
    end
    if condition.all then
        for _, part in ipairs(condition.all) do
            if not questStageMatches(part, ctx) then return false end
        end
        return #condition.all > 0
    end
    return stageMatches(condition, getQuestStage(ctx, condition.quest))
end


function ProfileResolver.gateHolds(condition)
    return questStageMatches(condition, {})
end

local function questConditionMatches(condition, ctx)
    if ctx.nextChangeHour then ctx.questDependent = true end
    if layerOracle and isQuestGate(condition) then
        local key = "quest:" .. tostring(condition)
        if layerOracle.discover then
            if not layerOracle.seen[key] then
                layerOracle.seen[key] = true
                layerOracle.conditions[#layerOracle.conditions + 1] = { key = key, quest = condition }
            end
            return true
        end
        return layerOracle.bits[key] == true
    end
    return questStageMatches(condition, ctx)
end




function applyQuestGates(effective, ctx, gates, prefix)
    for _, condition in ipairs(gates) do
        if questConditionMatches(condition, ctx) then
            local label = prefix .. gateLabel(condition)
            for _, entry in ipairs(condition.entries or {}) do
                if entryMatches(entry, ctx) then
                    applyBlock(effective, entry, label)
                end
            end
        end
    end
end

local function cellKeys(ctx)
    local keys = {}
    if ctx.cellNameKey ~= "" then keys[#keys + 1] = ctx.cellNameKey end
    if ctx.cellGridKey then keys[#keys + 1] = ctx.cellGridKey end
    return keys
end



local function applyQuestConditions(effective, ctx, npcProfile)
    if type(npcProfile) ~= "table" or type(npcProfile.questConditions) ~= "table" then return end
    local keys = cellKeys(ctx)
    for _, condition in ipairs(npcProfile.questConditions) do
        if questConditionMatches(condition, ctx) then
            local label = "quest:" .. gateLabel(condition)
            for _, entry in ipairs(condition.entries or {}) do
                if entryMatches(entry, ctx) then applyBlock(effective, entry, label) end
            end
            local cellEntries = condition.cellEntries or {}
            for _, cellKey in ipairs(keys) do
                for _, entry in ipairs(cellEntries[cellKey] or {}) do
                    if entryMatches(entry, ctx) then applyBlock(effective, entry, label .. "@" .. cellKey) end
                end
            end
        end
    end
end



local function applyNpcBase(effective, ctx, npcProfile, compiledNpc)
    if type(npcProfile) ~= "table" then return end
    effective.homeCell = npcProfile.homeCell or npcProfile.home or effective.homeCell
    for _, entry in ipairs(npcProfile.entries or {}) do
        if entryMatches(entry, ctx) then
            applyBlock(effective, entry, "npc:" .. normalize(ctx.actorRecordId))
        end
    end
    if npcProfile.schedule then
        effective.schedule = npcProfile.schedule
    end

    local natives = compiledNpc and compiledNpc.nativePositions or npcProfile.nativePositions
    if type(natives) == "table" then
        local native = cellRow(natives, ctx) or natives.default
        if native then effective.nativePosition = native end
    end

    if compiledNpc and type(compiledNpc.exteriorAnchors) == "table" then
        deepMerge(effective.exteriorAnchors, compiledNpc.exteriorAnchors)
    elseif type(npcProfile.exteriorAnchors) == "table" then
        deepMerge(effective.exteriorAnchors, npcProfile.exteriorAnchors)
    end

    if type(npcProfile.arrivalPolicy) == "table" then
        deepMerge(effective.arrivalPolicy, npcProfile.arrivalPolicy)
    end


    if type(npcProfile.bindings) == "table" then
        for name, binding in pairs(npcProfile.bindings) do
            effective.bindings[name] = effective.bindings[name] or {}
            deepMerge(effective.bindings[name], binding)
        end
    end
end



local function applyNpcCellOverrides(effective, ctx, npcProfile, compiledNpc)
    if type(npcProfile) ~= "table" then return end

    local keys = cellKeys(ctx)
    local cellEntries = npcProfile.cellEntries or {}
    for _, cellKey in ipairs(keys) do
        for _, entry in ipairs(cellEntries[cellKey] or {}) do
            if entryMatches(entry, ctx) then
                applyBlock(effective, entry, "npc-cell:" .. normalize(ctx.actorRecordId) .. "@" .. cellKey)
            end
        end
    end
    if type(npcProfile.arrivalPolicy) ~= "table" then return end
    local overrides = compiledNpc and compiledNpc.arrivalOverrides or npcProfile.arrivalPolicy.override
    if type(overrides) ~= "table" then return end
    for _, cellKey in ipairs(keys) do
        if overrides[cellKey] then deepMerge(effective.arrivalPolicy, overrides[cellKey]) end
    end
end

local function actorRecordIdOf(ctx)
    return normalize(ctx.actorRecordId or (ctx.actor and ctx.actor.recordId))
end

local function prepareContext(ctx)
    ctx = ensureTime(readCellContext(ctx or {}))
    if not ctx.actorRecordId and ctx.actor then
        ctx.actorRecordId = ctx.actor.recordId
    end
    ctx.actorRecordId = normalize(ctx.actorRecordId)
    return ctx
end

local function resolvePrepared(ctx)
    if WorkCounters.on then WorkCounters.add("profile.resolve") end
    local npcs = ProfileDataLoader.getNpcs()
    local effective = defaultProfile()

    local npcProfile = ctx.actorRecordId ~= "" and npcs[ctx.actorRecordId] or nil
    local compiledNpc = ctx.actorRecordId ~= "" and ProfileDataLoader.getCompiledNpc(ctx.actorRecordId) or nil

    local generated = not npcProfile and generatedNpcProfile and ctx.actorRecordId ~= ""
        and generatedNpcProfile(ctx.actorRecordId) or nil



    local inherits = not (npcProfile and npcProfile.inheritsLocationProfiles == false)
    if inherits then
        applyLocationProfiles(effective, ctx)
    end
    if npcProfile then
        applyNpcBase(effective, ctx, npcProfile, compiledNpc)
        applyNpcCellOverrides(effective, ctx, npcProfile, compiledNpc)
        applyQuestConditions(effective, ctx, npcProfile)
        local variant = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').variant(ctx.actorRecordId)
        if variant and npcProfile.scheduleVariants and npcProfile.scheduleVariants[variant] then
            applyBlock(effective, npcProfile.scheduleVariants[variant], 'journey-variant:' .. variant)
        end
    elseif generated then
        applyNpcBase(effective, ctx, generated, nil)
        applyNpcCellOverrides(effective, ctx, generated, nil)
    end
    for purpose, policy in pairs(effective.furniture or {}) do
        effective.furniture[purpose] = normalizePolicy(policy)
    end
    return effective
end





local frameMemo, frameStamp, frameGeneration = {}, nil, nil

local function sharedResolve(ctx)
    ctx = prepareContext(ctx)
    if ctx.questStages ~= nil then return resolvePrepared(ctx) end
    local now, generation = core.getSimulationTime(), ProfileDataLoader.getGeneration()
    if now ~= frameStamp or generation ~= frameGeneration then
        frameMemo, frameStamp, frameGeneration = {}, now, generation
    end
    local key = ctx.actorRecordId .. "|" .. ctx.cellNameKey .. "|" .. (ctx.cellGridKey or "") .. "|"
        .. normalize(ctx.regionName) .. "|" .. tostring(ctx.dayIndex) .. "|" .. tostring(ctx.hour)
        .. "|" .. tostring(ctx.period)
    local effective = frameMemo[key]
    if not effective then
        effective = preparedSource and preparedSource(ctx) or nil
        if effective then
            if WorkCounters.on then WorkCounters.add("profile.prepared") end
        else
            effective = resolvePrepared(ctx)
        end
        frameMemo[key] = effective
    elseif WorkCounters.on then
        WorkCounters.add("profile.memoHit")
    end
    return effective
end



function ProfileResolver.visitorEntries(cellName, kind)
    local compiled = ProfileDataLoader.getCompiledLocations()
    local key = normalize(cellName)
    if not compiled or key == "" then return nil end
    local lists = { compiled.byExactCell[key] or {} }
    local prefixHits = {}
    for _, rule in ipairs(compiled.prefixRules or {}) do
        local p = rule.prefix or ""
        if p ~= "" and key:sub(1, #p) == p then prefixHits[#prefixHits + 1] = rule end
    end
    lists[#lists + 1] = prefixHits
    local found = nil
    for _, item in ipairs(orderedUniqueMerge(lists)) do
        local visitors = item.profile.visitors
        if visitors and visitors[kind] then found = visitors[kind] end
    end
    if found then return found end
    local defaults = ProfileDataLoader.getVisitorDefaults()
    return defaults[kind] or defaults.any
end

function ProfileResolver.setGeneratedNpcProfileSource(source)
    ProfileResolver.policyRevision = ProfileResolver.policyRevision + 1
    generatedNpcProfile = source
    frameMemo = {}
end

function ProfileResolver.invalidateQuestCache()
    ProfileResolver.policyRevision = ProfileResolver.policyRevision + 1
    questCache = {}
    frameMemo = {}
end


function ProfileResolver.resetRuntimeState()
    ProfileResolver.policyRevision = 0
    questCache = {}
    frameMemo, frameStamp, frameGeneration = {}, nil, nil
    exteriorNameCache = {}
    compiledElsewhere = setmetatable({}, { __mode = "k" })
    layerOracle = nil
end



function ProfileResolver.generatedProfileFor(recordId)
    return generatedNpcProfile and generatedNpcProfile(normalize(recordId)) or nil
end


function ProfileResolver.journeyVariantFor(recordId)
    return require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').variant(normalize(recordId))
end

function ProfileResolver.resolve(ctx)
    return resolvePrepared(prepareContext(ctx))
end



function ProfileResolver.sharedEffective(ctx)
    return sharedResolve(ctx)
end


function ProfileResolver.windowedEffective(ctx)
    ctx = prepareContext(ctx)
    if preparedSource and ctx.questStages == nil then
        local effective = preparedSource(ctx)
        if effective then return effective end
    end
    return resolvePrepared(ctx)
end




function ProfileResolver.layers(ctx)
    ctx = prepareContext(ctx)
    layerOracle = { discover = true, seen = {}, conditions = {} }
    resolvePrepared(ctx)
    local conditions = layerOracle.conditions
    layerOracle = nil
    return ctx, conditions
end



function ProfileResolver.mergeLayers(ctx, bits)
    layerOracle = { bits = bits }
    local effective = resolvePrepared(ctx)
    layerOracle = nil
    return effective
end




function ProfileResolver.layerBits(ctx, conditions, time, quests)
    local bits, parts = {}, {}
    for i, condition in ipairs(conditions) do
        local pass
        if ctx.nextChangeHour then
            if condition.matcher then noteBoundary(ctx, condition.matcher)
            elseif condition.quest then ctx.questDependent = true end
        end
        if condition.matcher then
            pass = TimeMatcher.matchesCompiled(condition.matcher, time)
        elseif quests and quests[condition.key] ~= nil then
            pass = quests[condition.key]
        else
            pass = questStageMatches(condition.quest, ctx)
        end
        bits[condition.key] = pass
        parts[i] = pass and "1" or "0"
    end
    return bits, table.concat(parts)
end

function ProfileResolver.questAnswers(conditions)
    local byQuest = {}
    for _, condition in ipairs(conditions) do
        if condition.quest then

            local id = condition.quest.quest and tostring(condition.quest.quest) or condition.key
            byQuest[id] = byQuest[id] or {}
            table.insert(byQuest[id], condition)
        end
    end
    local answers = { {} }
    for _, gates in pairs(byQuest) do
        local stages, seen, combinations = { false, 0 }, {}, {}
        if not gates[1].quest.quest then
            stages, combinations = {}, { { [gates[1].key] = false }, { [gates[1].key] = true } }
        end
        for _, gate in ipairs(gates) do
            for _, field in ipairs({ "stage", "stageMin", "stageMax" }) do
                local bound = tonumber(gate.quest[field])
                if bound then

                    stages[#stages + 1] = math.ceil(bound) - 1
                    stages[#stages + 1] = math.floor(bound)
                    stages[#stages + 1] = math.floor(bound) + 1
                end
            end
        end
        for _, stage in ipairs(stages) do
            local bits, parts = {}, {}
            for i, gate in ipairs(gates) do
                local pass = stageMatches(gate.quest, stage or nil)
                bits[gate.key], parts[i] = pass, pass and "1" or "0"
            end
            local signature = table.concat(parts)
            if not seen[signature] then
                seen[signature] = true
                combinations[#combinations + 1] = bits
            end
        end
        local grown = {}
        for _, answer in ipairs(answers) do
            for _, combination in ipairs(combinations) do
                local copy = clone(answer)
                for k, v in pairs(combination) do copy[k] = v end
                grown[#grown + 1] = copy
            end
        end
        answers = grown
    end
    return answers
end


function ProfileResolver.setPreparedSource(fn)
    preparedSource = fn
end




function ProfileResolver.getInteractionSlots(ctx)
    local effective = sharedResolve(ctx or {})
    return effective.interactionSlots or {}
end




function ProfileResolver.getGatheringAttendance(ctx)
    local effective = ProfileResolver.resolve(ctx or {})
    local out = {}
    local function merge(blocks)
        if type(blocks) ~= "table" then return end
        for name, layout in pairs(blocks) do
            out[name] = layout
        end
    end
    merge(effective.sermonAttendance)
    merge(effective.gatheringAttendance)
    return out
end




function ProfileResolver.getBrowseTargets(ctx)
    local effective = sharedResolve(ctx or {})
    return effective.browseTargets or {}
end






function ProfileResolver.getBindings(ctx)
    local effective = sharedResolve(ctx or {})
    return effective.bindings or {}
end






function ProfileResolver.getVenue(ctx)
    local effective = ProfileResolver.resolve(ctx or {})
    return {
        venueType = effective.venueType,
        venue = effective.venue or {},
        matched = effective.matched == true,
        mergePath = effective.mergePath,
    }
end



function ProfileResolver.isTavernCell(cellName)

    local venue = ProfileResolver.getVenue({ cellName = cellName, hour = 12, dayIndex = 0, period = "afternoon" })
    return string.lower(tostring(venue.venueType or "")) == "tavern"
end

local keeperMemo, keeperGeneration = {}, nil



function ProfileResolver.venueKeeper(cellName)
    local generation = ProfileDataLoader.getGeneration()
    if generation ~= keeperGeneration then keeperMemo, keeperGeneration = {}, generation end
    local key = normalize(cellName)
    local keeper = keeperMemo[key]
    if keeper == nil then
        keeper = false
        for _, candidate in ipairs(ProfileDataLoader.getCompiledLocations().byExactCell[key] or {}) do
            if type(candidate.profile.keeper) == "string" then keeper = normalize(candidate.profile.keeper) end
        end
        keeperMemo[key] = keeper
    end
    return keeper or nil
end

function ProfileResolver.isSubsystemEnabledEffective(effective, subsystem)
    if not subsystem then return true end
    local policy = effective and effective.systems and effective.systems[subsystem]
    if policy and policy.enabled == false then return false end
    return true
end

function ProfileResolver.isSubsystemEnabled(ctx)
    if ctx and ctx.subsystem == "schedule" and not ProfileDataLoader.maySwitchSchedule(actorRecordIdOf(ctx)) then
        return true
    end
    local effective = ctx and ctx.nextChangeHour and ProfileResolver.windowedEffective(ctx) or sharedResolve(ctx)
    local result = ProfileResolver.isSubsystemEnabledEffective(effective, ctx and ctx.subsystem)
    return result ~= false
end


function ProfileResolver.sleepsOnFloor(ctx)
    local effective = sharedResolve(ctx)
    local policy = effective and effective.systems and effective.systems.sleep
    return policy ~= nil and policy.floor == true
end

function ProfileResolver.allowsGuardActivityEffective(effective)
    local policy = effective and effective.systems and effective.systems.activity
    return policy ~= nil and policy.allowGuard == true
end


function ProfileResolver.allowsGuardSitEffective(effective)
    local policy = effective and effective.systems and effective.systems.sit
    return policy ~= nil and policy.allowGuard == true
end

local function sequenceIdSet(list)
    local set = {}
    if type(list) == "string" then list = { list } end
    if type(list) ~= "table" then return nil end
    for _, id in ipairs(list) do set[normalize(id)] = true end
    return set
end





function ProfileResolver.sequenceVerdictEffective(effective, mode, definitionId)
    local block = effective and effective.systems and effective.systems.sequence
    local rule = block and block[mode]
    if rule == nil then return nil end
    if type(rule) == "boolean" then return rule end
    if type(rule) ~= "table" then return nil end
    local id = normalize(definitionId)
    local deny = sequenceIdSet(rule.deny)
    if deny and deny[id] then return false end
    local allow = sequenceIdSet(rule.allow)
    if allow then return allow[id] == true end
    return nil
end

function ProfileResolver.sequenceVerdict(actor, mode, definitionId)
    local cell = actor.cell
    local effective = sharedResolve({
        actor = actor,
        actorRecordId = string.lower(tostring(actor.recordId or "")),
        cell = cell,
        isExterior = cell and cell.isExterior == true,
        subsystem = "sequence",
    })
    return ProfileResolver.sequenceVerdictEffective(effective, mode, definitionId)
end

local function dereferenceActivityOp(op, pools)
    if type(op) ~= "table" then return nil end
    if type(op.pool) ~= "string" then return op end
    local pool = pools[normalize(op.pool)]
    if not pool or pool.type ~= "activities" then return op end
    local out = {}
    for k, v in pairs(op) do out[k] = v end
    out.pool = pool.entries or {}
    return out
end




function ProfileResolver.getActivityPoolFromEffective(effective)
    local Activities = require("scripts.ProceduralChatter.Data.Libraries.ActivityLibrary")
    Activities.ensureLoaded()
    local ops = effective and effective.activityOps
    if type(ops) ~= "table" or #ops == 0 then
        return Activities
    end
    if WorkCounters.on then WorkCounters.add("pool.merge", #ops) end
    return ProfileMerge.activityPool(Activities, ops, dereferenceActivityOp, ProfileDataLoader.getPools())
end

function ProfileResolver.getFurniturePolicyFromEffective(effective, purpose)
    return effective and effective.furniture and effective.furniture[purpose]
end

function ProfileResolver.getFurniturePolicy(ctx, purpose)
    return ProfileResolver.getFurniturePolicyFromEffective(ProfileResolver.resolve(ctx), purpose)
end

function ProfileResolver.getConversationPolicyFromEffective(effective)
    if not effective then return nil end
    return effective.conversation or (effective.systems and effective.systems.conversation)
end

function ProfileResolver.getScheduleOverride(ctx)
    return sharedResolve(ctx).schedule
end

function ProfileResolver.getNativePositionOverride(ctx)
    if not ProfileDataLoader.mayHaveNativePosition(actorRecordIdOf(ctx)) then return nil end
    return sharedResolve(ctx).nativePosition
end

function ProfileResolver.getExteriorAnchor(ctx, anchorId)
    if not anchorId then return nil end
    local key = normalize(anchorId)
    if key == "" then return nil end

    if ctx and ctx.actorRecordId then
        local compiledNpc = ProfileDataLoader.getCompiledNpc(ctx.actorRecordId)
        local anchor = compiledNpc and compiledNpc.exteriorAnchors and compiledNpc.exteriorAnchors[key]
        if anchor then
            local own = compiledNpc.place
                and require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').stand(compiledNpc.place, key)
            return own and { cell = own.cell, position = own.position, yaw = own.yaw, wanderPackage = anchor.wanderPackage }
                or anchor
        end
    end
    local anchors = sharedResolve(ctx).exteriorAnchors
    if type(anchors) ~= "table" then return nil end
    return anchors[key]
end


function ProfileResolver.getIdleAnchors(ctx)
    return sharedResolve(ctx).idleAnchors ~= false
end

return ProfileResolver
