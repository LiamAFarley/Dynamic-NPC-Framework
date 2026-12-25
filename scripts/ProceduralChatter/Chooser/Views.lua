

local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local Activities = require("scripts.ProceduralChatter.Data.Libraries.ActivityLibrary")
local CellAccess = require("scripts.ProceduralChatter.Chooser.CellAccess")
local Gates = require("scripts.ProceduralChatter.Chooser.Gates")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local TimeMatcher = require("scripts.ProceduralChatter.Profiles.TimeMatcher")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local core = require('openmw.core')
local types = require('openmw.types')

local Views = {}


local function logCost(what, t0, fmt, ...)
    if not WorkCounters.on then return end
    require("scripts.ProceduralChatter.Shared.PCLog").info("[Views] %s ms=%.1f sim=%.3f " .. fmt, what,
        (core.getRealTime() - t0) * 1000, core.getSimulationTime(), ...)
end

local compiledByKey = {}
local compiledByResolver = {}
local views = {}
local scope, lastScope = nil, nil

function Views.resetRuntimeState()
    compiledByKey, compiledByResolver, views = {}, {}, {}
    scope, lastScope = nil, nil
end

local function tokensNow(recordId)
    return {
        generation = ProfileDataLoader.getGeneration(),
        activities = Activities.getRevision(),
        sequences = SequenceLibrary.getRevision(),
        generated = ProfileResolver.generatedProfileFor(recordId),
        journey = ProfileResolver.journeyVariantFor(recordId),
    }
end


local function compiledCurrent(compiled)
    local now = tokensNow(compiled.recordId)
    local was = compiled.tokens
    return now.generation == was.generation and now.activities == was.activities
        and now.sequences == was.sequences and now.generated == was.generated and now.journey == was.journey
end

local function profileContext(npc)
    local cell = npc.cell
    return {
        actor = npc,
        actorRecordId = string.lower(tostring(npc.recordId or "")),
        cell = cell,
        cellName = cell.name or "",
        isExterior = cell.isExterior,
        gridX = cell.gridX,
        gridY = cell.gridY,
        subsystem = "activity",
    }
end

local function leadVerdicts(effective, list)
    local verdicts = {}
    local function note(ref)
        if ref and verdicts[ref] == nil then
            local verdict = ProfileResolver.sequenceVerdictEffective(effective, "lead", ref)
            if verdict == nil then verdict = "none" end
            verdicts[ref] = verdict
        end
    end
    for _, act in ipairs(list) do
        local ref = act.sequenceRef
        if ref then
            note(ref)
            local def = SequenceLibrary[ref]
            note(def and def.tableForm)
        end
    end
    return verdicts
end



local function buildVariant(compiled, bits)
    local t = FrameTiming.mark()
    local effective = ProfileResolver.mergeLayers(compiled.ctx, bits)
    t = FrameTiming.part("views.layers", t)
    local pool = ProfileResolver.getActivityPoolFromEffective(effective) or Activities
    t = FrameTiming.part("views.pool", t)
    local list, served = Gates.materialize(pool)
    t = FrameTiming.part("views.materialize", t)
    local facts = compiled.facts
    local open, fixedById = {}, {}
    local fixed = Gates.newRejectCounts()
    for i, act in ipairs(list) do
        local loc = act.location or "both"
        local flags = {
            disabled = act.enabled == false,
            location = not ((loc == "both") or (loc == "interior" and not facts.isExterior)
                or (loc == "exterior" and facts.isExterior)),
            class = not Gates.classOpen(act, facts.npcClass, facts.factions),
            guard = not (act.guard == nil or (act.guard == true) == facts.isGuard),
            recordId = not Gates.recordAllowed(act, facts.recordId),
        }
        if flags.disabled or flags.location or flags.class or flags.guard or flags.recordId then
            fixed.fixed = fixed.fixed + 1
            for reason, failed in pairs(flags) do
                if failed then fixed[reason] = (fixed[reason] or 0) + 1 end
            end
            local entries = fixedById[act.id] or {}
            entries[#entries + 1] = flags
            fixedById[act.id] = entries
        else
            open[#open + 1] = i
        end
    end
    local radius = tonumber(effective.sittingRadius)
    if WorkCounters.on then WorkCounters.add("views.merge", #list) end
    FrameTiming.part("views.fixed", t)
    return {
        effective = effective,
        list = list,
        served = served,
        open = open,
        fixed = fixed,
        fixedById = fixedById,
        verdicts = leadVerdicts(effective, list),
        guardActivity = ProfileResolver.allowsGuardActivityEffective(effective),
        activityOn = ProfileResolver.isSubsystemEnabledEffective(effective, "activity"),
        sitOn = ProfileResolver.isSubsystemEnabledEffective(effective, "sit"),
        sitPolicy = ProfileResolver.getFurniturePolicyFromEffective(effective, "sit"),
        sitRadius = (radius and radius >= 0) and radius or ScheduleConfig.SIT_SCAN_DISTANCE,
    }
end


local function weekSamples(conditions)
    local bounds = TimeService.periodBoundaries()
    local points, seen = { 0 }, { [0] = true }
    for _, condition in ipairs(conditions) do
        if condition.matcher then
            for _, point in ipairs(TimeMatcher.changePoints(condition.matcher, bounds)) do
                if not seen[point] then
                    seen[point] = true
                    points[#points + 1] = point
                end
            end
        end
    end
    table.sort(points)
    local samples, combinations = {}, {}
    for day = 0, 6 do
        for _, hour in ipairs(points) do
            local time = { hour = hour, dayIndex = day, period = TimeService.getPeriod(hour) }
            local parts = {}
            for _, condition in ipairs(conditions) do
                if condition.matcher then
                    parts[#parts + 1] = TimeMatcher.matchesCompiled(condition.matcher, time) and "1" or "0"
                end
            end
            local signature = table.concat(parts)
            if not combinations[signature] then
                combinations[signature] = true
                samples[#samples + 1] = time
            end
        end
    end
    return samples
end

local function compile(npc, cellKey)
    local t0 = core.getRealTime()
    Activities.ensureLoaded()
    local recordId = string.lower(tostring(npc.recordId or ""))
    local tokens = tokensNow(recordId)
    local ctx, conditions = ProfileResolver.layers(profileContext(npc))
    local record = types.NPC.record(npc)
    local compiled = {
        recordId = recordId,
        cellKey = cellKey,
        resolverKey = recordId .. "|" .. ctx.cellNameKey .. "|" .. tostring(ctx.cellGridKey or ""),
        tokens = tokens,
        ctx = ctx,
        conditions = conditions,
        variants = {},
        facts = { npcClass = record and tostring(record.class) or nil, isGuard = ActivityNpcUtils.isGuard(npc),
            isExterior = npc.cell.isExterior, recordId = npc.recordId, factions = Gates.factionsOf(npc) },
    }
    local samples = weekSamples(conditions)
    local answers = ProfileResolver.questAnswers(conditions)
    for _, sample in ipairs(samples) do
        for _, answer in ipairs(answers) do
            local bits, signature = ProfileResolver.layerBits(ctx, conditions, sample, answer)
            compiled.variants[signature] = buildVariant(compiled, bits)
        end
    end
    if WorkCounters.on then WorkCounters.add("views.compile", #conditions) end
    local variants = 0
    for _ in pairs(compiled.variants) do variants = variants + 1 end
    logCost("compile", t0, "npc=%s cell=%s conditions=%d samples=%d answers=%d variants=%d", recordId, cellKey,
        #conditions, #samples, #answers, variants)
    return compiled
end


local function compiledFor(npc, cellKey)
    local key = string.lower(tostring(npc.recordId or "")) .. "|" .. cellKey
    local compiled = compiledByKey[key]
    if compiled and compiledCurrent(compiled) then return compiled end
    local t = FrameTiming.mark()
    compiled = compile(npc, cellKey)
    FrameTiming.part("views.compile", t)
    compiledByKey[key] = compiled
    compiledByResolver[compiled.resolverKey] = compiled
    return compiled
end


function Views.now(view)
    local hour = TimeService.getHour()
    local compiled = view.compiled
    local _, signature = ProfileResolver.layerBits(compiled.ctx, compiled.conditions,
        { hour = hour, dayIndex = TimeService.getDayIndex(), period = TimeService.getPeriod(hour) })
    if WorkCounters.on then WorkCounters.add("dep.layers", #compiled.conditions) end
    return assert(compiled.variants[signature], "missing chooser profile variant: " .. signature)
end


local function classBlockedOf(npc)
    return ServicePolicy.isActivityBlocked(npc)
end

local function prepareTargets(compiled, access)
    if compiled.setRevision == access.revision then
        if WorkCounters.on then WorkCounters.add("views.setReuse") end
        return
    end
    local t0 = core.getRealTime()
    local count = 0
    for _, variant in pairs(compiled.variants) do
        for _, i in ipairs(variant.open) do
            local ref = variant.list[i].sequenceRef
            local def = ref and SequenceLibrary[ref]
            for _, form in ipairs({ def, def and def.tableForm and SequenceLibrary[def.tableForm] or nil }) do
                for _, targetDef in pairs(form and form.targets or {}) do
                    CellAccess.targetMatches(access, targetDef)
                end
            end
        end
        count = count + #variant.open
    end
    compiled.setRevision = access.revision
    if WorkCounters.on then WorkCounters.add("views.setBuild", count) end
    logCost("targets", t0, "npc=%s entries=%d revision=%s", compiled.recordId, count, tostring(access.revision))
end

local function viewCurrent(view, npc, cellKey)
    return view.npc == npc and view.cellKey == cellKey and view.services == ServicePolicy.settingsRevision()
        and view.access.revision == view.accessRevision and compiledCurrent(view.compiled)
end



function Views.prepare(npc)
    local cellKey = npc.cell and SpatialIdentity.normalizeCellKey(npc.cell)
    if not cellKey then return nil end
    local access = CellAccess.view(npc.cell)
    local id = npc.id
    local view = views[id]
    if view and viewCurrent(view, npc, cellKey) then return view end
    local compiled = compiledFor(npc, cellKey)
    local classBlocked = classBlockedOf(npc)
    local t = FrameTiming.mark()
    prepareTargets(compiled, access)
    FrameTiming.part("views.targets", t)
    view = { id = id, npc = npc, cellKey = cellKey, compiled = compiled, access = access,
        accessRevision = access.revision, services = ServicePolicy.settingsRevision(), classBlocked = classBlocked }
    views[id] = view
    if WorkCounters.on then WorkCounters.add("views.build") end
    return view
end




function Views.prepareCast(actors, limit)
    for _, actor in ipairs(actors) do
        local cellKey = actor.cell and SpatialIdentity.normalizeCellKey(actor.cell)
        if cellKey then
            local key = string.lower(tostring(actor.recordId or "")) .. "|" .. cellKey
            local compiled = compiledByKey[key]
            if not (compiled and compiledCurrent(compiled)) then
                if limit ~= nil and limit <= 0 then return end
                compiledFor(actor, cellKey)
                if limit ~= nil then limit = limit - 1 end
            end
        end
    end
end


function Views.current(npc)
    local view = npc and views[npc.id]
    if not view then return nil end
    local cellKey = npc.cell and SpatialIdentity.normalizeCellKey(npc.cell)
    if not cellKey or not viewCurrent(view, npc, cellKey) then return nil end
    return view
end




function Views.retain(cellKey)
    if cellKey ~= scope then scope, lastScope = cellKey, scope end
    local function here(key) return SpatialIdentity.inNeighbourhood(key, cellKey) end
    local function kept(key)
        return here(key) or (lastScope ~= nil and SpatialIdentity.inNeighbourhood(key, lastScope))
    end
    for id, view in pairs(views) do
        if not here(view.cellKey) then views[id] = nil end
    end
    for key, compiled in pairs(compiledByKey) do
        if not kept(compiled.cellKey) then
            compiledByKey[key] = nil
            compiledByResolver[compiled.resolverKey] = nil
        end
    end
end

function Views.drop(id)
    views[id] = nil
end



function Views.preparedFor(ctx)
    if ctx.regionName ~= nil and ctx.regionName ~= "" then return nil end
    local compiled = compiledByResolver[tostring(ctx.actorRecordId) .. "|" .. tostring(ctx.cellNameKey) .. "|"
        .. tostring(ctx.cellGridKey or "")]
    if not compiled or not compiledCurrent(compiled) then return nil end
    local _, signature = ProfileResolver.layerBits(ctx, compiled.conditions,
        { hour = ctx.hour, dayIndex = ctx.dayIndex, period = ctx.period })
    local variant = compiled.variants[signature]
    return variant and variant.effective or nil
end

ProfileResolver.setPreparedSource(Views.preparedFor)



function Views.leads(variant, classBlocked, ref)
    local verdict = variant.verdicts[ref]
    if verdict == nil then
        verdict = ProfileResolver.sequenceVerdictEffective(variant.effective, "lead", ref)
        if verdict == nil then verdict = "none" end
        variant.verdicts[ref] = verdict
    end
    if verdict == false then return false end
    if verdict == "none" and classBlocked then return false end
    return true
end


function Views.census()
    local n = { views = 0, compiled = 0, sets = 0, variants = 0 }
    for _ in pairs(views) do n.views = n.views + 1 end
    for _, compiled in pairs(compiledByKey) do
        n.compiled = n.compiled + 1
        if compiled.setRevision then n.sets = n.sets + 1 end
        for _ in pairs(compiled.variants) do n.variants = n.variants + 1 end
    end
    return n
end

return Views
