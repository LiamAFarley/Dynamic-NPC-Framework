


local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local Activities = require("scripts.ProceduralChatter.Data.Libraries.ActivityLibrary")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local VisitContext = require("scripts.ProceduralChatter.Managers.VisitContext")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
local WorkSpots = require("scripts.ProceduralChatter.Shared.WorkSpots")
local Forms = require("scripts.ProceduralChatter.Chooser.Forms")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local types = require('openmw.types')

local Gates = {}

local function dbg(fmt, ...) ActivityNpcUtils.dbg(fmt, ...) end
local function normalizePosture(p) return ActivityNpcUtils.normalizePosture(p) end

function Gates.newRejectCounts()
    return {
        posture = 0,
        location = 0,
        class = 0,
        time = 0,
        disabled = 0,

        fixed = 0,
    }
end


local function classAllowed(allowed, npcClass)
    if npcClass == nil then return false end
    local cls = string.lower(npcClass)
    if type(allowed) == "table" then
        for _, c in ipairs(allowed) do
            if string.lower(tostring(c)) == cls then return true end
        end
        return false
    end
    return string.lower(tostring(allowed)) == cls
end
Gates.classAllowed = classAllowed


function Gates.factionsOf(npc)
    local set = {}
    for _, id in ipairs(types.NPC.getFactions(npc)) do set[string.lower(id)] = true end
    return set
end



function Gates.classOpen(act, npcClass, factions)
    if act.excludeClass ~= nil and classAllowed(act.excludeClass, npcClass) then return false end
    if act.faction ~= nil then
        for _, id in ipairs(type(act.faction) == "table" and act.faction or { act.faction }) do
            if factions[string.lower(id)] then return true end
        end
        return act.class ~= nil and classAllowed(act.class, npcClass)
    end
    return act.class == nil or classAllowed(act.class, npcClass)
end



function Gates.serviceAllowed(act, serviceRole)
    if act.excludeService == nil or act.excludeService == false or serviceRole == nil then return true end
    if act.excludeService == true then return false end
    local banned = nil
    if type(act.excludeService) == "string" then
        banned = { act.excludeService }
    elseif type(act.excludeService) == "table" then
        banned = act.excludeService
    end
    if banned == nil then return true end
    serviceRole = tostring(serviceRole):lower()
    for _, b in ipairs(banned) do
        if tostring(b):lower() == serviceRole then return false end
    end
    return true
end


function Gates.recordAllowed(act, recordId)
    if act.excludeRecordIds == nil or act.excludeRecordIds == false then return true end
    local bannedIds = nil
    if type(act.excludeRecordIds) == "string" then
        bannedIds = { act.excludeRecordIds }
    elseif type(act.excludeRecordIds) == "table" then
        bannedIds = act.excludeRecordIds
    end
    if bannedIds == nil then return true end
    recordId = tostring(recordId or ""):lower()
    for _, b in ipairs(bannedIds) do
        if tostring(b):lower() == recordId then return false end
    end
    return true
end



local function standingChainsFit(context, chains)
    context.standSurface = context.standSurface or {}
    if not context.cellActors then
        context.cellActors = context.npc.cell:getAll(types.NPC)
        if WorkCounters.on then
            WorkCounters.walk("Gates.standingChainsFit", context.npc.cell, "NPC", #context.cellActors)
        end
    end
    local ok, measured, why = WorkSpots.chainsFit(context.npc, chains, context.cellActors, context.standSurface)
    if not context.surfaceLogged and (measured or (why and why ~= "seated_spec")) and ActivityNpcUtils.isDebugEnabled() then
        context.surfaceLogged = true
        if measured then
            dbg("SURFACE %-24s baked spot fit=%.1f object=%s move=%.1f", tostring(context.npc.recordId),
                measured.fit, tostring(measured.recordId), measured.shift or 0)
        else
            dbg("SURFACE %-24s no baked spot: %s", tostring(context.npc.recordId), tostring(why))
        end
    end
    return ok
end

local function seatedSurface(context)
    if context.seatSurface == nil then
        context.seatSurface = SurfaceFit.seated(context.npc,
            PCIntentStore.getKey(context.npc.id, "assignedSeat")) or false
    end
    return context.seatSurface
end



local function tableVersion(context, act)
    local formId = SequenceManager.definitionTableForm(act.sequenceRef, context.npc, seatedSurface(context))
    if not formId then return act end
    local form = {}
    for k, v in pairs(act) do form[k] = v end
    form.sequenceRef = formId
    return form
end


local function topRank(context)
    if context.topRank == nil then
        local top = 0
        for _, factionId in ipairs(types.NPC.getFactions(context.npc)) do
            top = math.max(top, types.NPC.getFactionRank(context.npc, factionId))
        end
        context.topRank = top
    end
    return context.topRank
end


local function countChunk(list, startIdx, endIdx, context)
    WorkCounters.add("gate.entries", endIdx - startIdx + 1)
    if context.topRank == nil then
        for i = startIdx, endIdx do
            if list[i].minRank ~= nil then
                WorkCounters.add("dep.topRank")
                break
            end
        end
    end
    for i = startIdx, endIdx do
        local act = list[i]
        if act.residentOnly == true then WorkCounters.add("dep.visit") end
        if act.excludeService ~= nil and act.excludeService ~= false then WorkCounters.add("dep.serviceRole") end
        WorkCounters.add("dep.leadVerdict")
        WorkCounters.add("dep.targets")
        WorkCounters.add("dep.equipment")
        if context.isSitting then
            WorkCounters.add("dep.tableForm")
            WorkCounters.add("dep.surface")
            WorkCounters.add("dep.consumption")
        end
    end
end

function Gates.evaluateActivityChunk(list, startIdx, endIdx, context, validActs, rejectCounts)
    if WorkCounters.on and endIdx >= startIdx then countChunk(list, startIdx, endIdx, context) end
    for i = startIdx, endIdx do
        local act = list[i]
        if context.isSitting then act = tableVersion(context, act) end
        local p = normalizePosture(act.posture)
        local loc = act.location or "both"

        local validLoc = (loc == "both")
            or (loc == "interior" and not context.isExterior)
            or (loc == "exterior" and context.isExterior)

        if act.faction ~= nil and context.factions == nil then context.factions = Gates.factionsOf(context.npc) end
        local validClass = Gates.classOpen(act, context.npcClass, context.factions)



        local validGuard = act.guard == nil or (act.guard == true) == context.isGuard



        local validRank = act.minRank == nil or topRank(context) >= act.minRank



        local validTime = true
        if act.timeWindows then
            validTime = act.timeWindows[context.period] == true
        end





        local validPosture = (p == "both")
            or (p == "sit" and context.isSitting)
            or (p == "stand" and (not context.isSitting or act.standUp == true))
            or not context.isSitting
        if act.fromStanding and (context.isSitting or context.isLeaning) then validPosture = false end



        local validSitBan = not context.sitBanned or (p == "stand" and act.standUp == true)



        local validResident = true
        if act.residentOnly == true then
            local visit = VisitContext.get(context.npc)
            validResident = not (visit and visit.attender)
        end







        local validService = true
        if act.excludeService ~= nil and act.excludeService ~= false then
            validService = Gates.serviceAllowed(act, ServicePolicy.getServiceRole(context.npc))
        end




        local validRecordId = Gates.recordAllowed(act, context.npc.recordId)




        local validLead = true
        local leadVerdict = ProfileResolver.sequenceVerdictEffective(
            context.effectiveProfile, "lead", act.sequenceRef)
        if leadVerdict == false or (leadVerdict == nil and context.classBlocked) then
            validLead = false
        end




        local validSurface = true
        if context.isSitting then
            local chains = SequenceManager.definitionEntryFits(act.sequenceRef, true)
            if #chains > 0 then
                validSurface = SurfaceFit.chainsFit(context.npc, chains, seatedSurface(context), "top")
            end
            if SequenceManager.definitionBlockedAtTable(act.sequenceRef, seatedSurface(context)) then
                validSurface = false
            end
        end


        local validTarget = SequenceManager.definitionTargetsPresent(act.sequenceRef, context.npc)

        local validEquipment = SequenceManager.definitionEquipmentFits(act.sequenceRef, context.npc)


        local validConsumption = true
        if context.isSitting then
            local consumption = SequenceManager.definitionConsumption(act.sequenceRef)
            if consumption == "self" and context.servedVenue then
                validConsumption = false
            elseif consumption then
                validConsumption = SequenceManager.definitionConsumptionOpen(act.sequenceRef, context.npc.id,
                    context.isSitting == true, context.isExterior == true)
            end
        end

        local forms = nil
        if act.enabled ~= false and validLoc and validClass and validGuard and validRank and validTime
            and validPosture and validSitBan and validResident and validService
            and validRecordId and validLead and validSurface and validTarget
            and validEquipment and validConsumption then
            if context.isSitting then
                forms = { Forms.sitter(act) }
            else
                forms = Forms.stander(act, context, standingChainsFit)
                if #forms == 0 then
                    forms = nil
                    validPosture = false
                end
            end
        end
        if forms then
            context.forms = context.forms or {}
            context.forms[act] = forms
            table.insert(validActs, act)
        else
            if act.enabled == false or not (validLoc and validClass and validGuard and validRank and validTime
                and validService and validRecordId and validLead) then
                rejectCounts.fixed = rejectCounts.fixed + 1
            end
            if act.enabled == false then rejectCounts.disabled = rejectCounts.disabled + 1 end
            if not validLoc then rejectCounts.location = rejectCounts.location + 1 end
            if not validClass then rejectCounts.class = rejectCounts.class + 1 end
            if not validGuard then rejectCounts.guard = (rejectCounts.guard or 0) + 1 end
            if not validRank then rejectCounts.rank = (rejectCounts.rank or 0) + 1 end
            if not validTime then rejectCounts.time = rejectCounts.time + 1 end
            if not validPosture then rejectCounts.posture = rejectCounts.posture + 1 end
            if not validSitBan then rejectCounts.sitBan = (rejectCounts.sitBan or 0) + 1 end
            if not validResident then rejectCounts.resident = (rejectCounts.resident or 0) + 1 end
            if not validService then rejectCounts.service = (rejectCounts.service or 0) + 1 end
            if not validRecordId then rejectCounts.recordId = (rejectCounts.recordId or 0) + 1 end
            if not validLead then rejectCounts.lead = (rejectCounts.lead or 0) + 1 end
            if not validSurface then rejectCounts.surface = (rejectCounts.surface or 0) + 1 end
            if not validTarget then rejectCounts.target = (rejectCounts.target or 0) + 1 end
            if not validEquipment then rejectCounts.equipment = (rejectCounts.equipment or 0) + 1 end
            if not validConsumption then rejectCounts.consumption = (rejectCounts.consumption or 0) + 1 end
        end
    end
end


local activityListCache = setmetatable({}, { __mode = "k" })

function Gates.resetRuntimeState()
    activityListCache = setmetatable({}, { __mode = "k" })
end

function Gates.buildActivityList(context)
    local profileCtx = {
        actor = context.npc,
        actorRecordId = string.lower(tostring(context.npc and context.npc.recordId or "")),
        cell = context.npc and context.npc.cell,
        isExterior = context.isExterior,
        dayIndex = TimeService.getDayIndex(),
        hour = TimeService.getHour(),
        period = context.period,
        subsystem = "activity",
    }
    local effective = ProfileResolver.resolve(profileCtx)
    context.effectiveProfile = effective
    context.sitBanned = context.isSitting and not context.isSdpSitting
        and not ProfileResolver.isSubsystemEnabledEffective(effective, "sit")
    context.classBlocked = ServicePolicy.isActivityBlocked(context.npc)
    local list, served = Gates.materialize(ProfileResolver.getActivityPoolFromEffective(effective) or Activities)
    context.servedVenue = served
    return list
end



function Gates.materialize(activityPool)
    if type(activityPool) ~= "table" then
        return {}, false
    end





    local revision = Activities.getRevision()
    local sequenceRevision = SequenceLibrary.getRevision()
    local cached = activityListCache[activityPool]
    if cached and cached.revision == revision and cached.sequenceRevision == sequenceRevision then
        if WorkCounters.on then WorkCounters.add("pool.cacheHit") end
        return cached.list, cached.served
    end
    local list = {}


    local served = false
    for id, act in pairs(activityPool) do
        local entry = act
        if type(entry) == "table" and not entry.id then
            entry = {}
            for k, v in pairs(act) do entry[k] = v end
            entry.id = id
        end
        if type(entry) == "table" and entry.enabled ~= false and entry.sequenceRef
            and SequenceManager.definitionConsumption(entry.sequenceRef) == "served" then
            served = true
        end

        if type(entry) == "table" and entry.sequenceRef and not SequenceManager.definitionIsFiller(entry.sequenceRef) then
            table.insert(list, entry)
        end
    end
    activityListCache[activityPool] = { revision = revision, sequenceRevision = sequenceRevision, list = list,
        served = served }
    if WorkCounters.on then WorkCounters.add("pool.materialize", #list) end
    return list, served
end

return Gates
