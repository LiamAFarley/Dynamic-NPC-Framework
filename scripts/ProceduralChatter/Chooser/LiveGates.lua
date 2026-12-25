







local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local ActorIndex = require("scripts.ProceduralChatter.Shared.ActorIndex")
local CellAccess = require("scripts.ProceduralChatter.Chooser.CellAccess")
local Forms = require("scripts.ProceduralChatter.Chooser.Forms")
local Gates = require("scripts.ProceduralChatter.Chooser.Gates")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
local VisitContext = require("scripts.ProceduralChatter.Managers.VisitContext")
local Views = require("scripts.ProceduralChatter.Chooser.Views")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local WorkSpots = require("scripts.ProceduralChatter.Shared.WorkSpots")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local types = require('openmw.types')

local LiveGates = {}

local function dep(kind)
    if WorkCounters.on then WorkCounters.add("dep." .. kind) end
end

local function memo(context, key, compute)
    context.liveMemo = context.liveMemo or {}
    local value = context.liveMemo[key]
    if value == nil then
        value = compute()
        if value == nil then value = false end
        context.liveMemo[key] = value
    end
    return value
end

local function seatedSurface(context)
    if context.seatSurface == nil then
        dep("surface")
        context.seatSurface = SurfaceFit.seated(context.npc,
            PCIntentStore.getKey(context.npc.id, "assignedSeat")) or false
    end
    return context.seatSurface
end

local function tableVersion(context, act)
    local formId = memo(context, "table|" .. act.sequenceRef, function()
        dep("tableForm")
        return SequenceManager.definitionTableForm(act.sequenceRef, context.npc, seatedSurface(context))
    end)
    if not formId then return act end
    local form = {}
    for k, v in pairs(act) do form[k] = v end
    form.sequenceRef = formId
    return form
end

local function topRank(context)
    if context.topRank == nil then
        dep("topRank")
        local top = 0
        for _, factionId in ipairs(types.NPC.getFactions(context.npc)) do
            top = math.max(top, types.NPC.getFactionRank(context.npc, factionId))
        end
        context.topRank = top
    end
    return context.topRank
end

local function serviceRole(context)
    if context.serviceRole == nil then
        dep("serviceRole")
        context.serviceRole = ServicePolicy.getServiceRole(context.npc) or false
    end
    return context.serviceRole or nil
end




function LiveGates.targetsPresent(context, ref)
    return memo(context, "targets|" .. ref, function()
        dep("targets")
        local def = SequenceLibrary[ref]
        local access = context.view.access
        for _, targetDef in pairs(def and def.targets or {}) do
            local Resolver = require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")
            local matches = CellAccess.targetMatches(access, targetDef)
            if matches == nil then
                if not Resolver.keyedTargetPresent(targetDef, context.npc) then return false end
            elseif matches ~= true and not CellAccess.firstLive(access, matches)
                and not Resolver.itemPresent(targetDef, context.npc.cell) then
                return false
            end
        end
        return true
    end)
end

function LiveGates.equipmentFits(context, ref)
    return memo(context, "equipment|" .. ref, function()
        dep("equipment")
        return SequenceManager.definitionEquipmentFits(ref, context.npc)
    end)
end

function LiveGates.consumptionOpen(context, ref, sitting)
    return memo(context, "consumption|" .. ref .. "|" .. tostring(sitting), function()
        dep("consumption")
        return SequenceManager.definitionConsumptionOpen(ref, context.npc.id, sitting, context.isExterior == true)
    end)
end



local function standingChainsFit(context, chains)
    context.standSurface = context.standSurface or {}
    if not context.roomActors then
        context.roomActors = ActorIndex.inCell(context.npc.cell)
    end
    return (WorkSpots.chainsFit(context.npc, chains, context.roomActors, context.standSurface,
        context.view.access.workObjects))
end



function LiveGates.prepare(context, view)
    local compiled = Views.now(view)
    context.view = view
    context.compiled = compiled
    context.effectiveProfile = compiled.effective
    context.sitBanned = context.isSitting and not context.isSdpSitting and not compiled.sitOn
    context.classBlocked = view.classBlocked
    context.servedVenue = compiled.served
    return compiled.list
end

local function rejectFixed(rejectCounts, why)
    rejectCounts.fixed = rejectCounts.fixed + 1
    if why.disabled then rejectCounts.disabled = rejectCounts.disabled + 1 end
    if why.location then rejectCounts.location = rejectCounts.location + 1 end
    if why.class then rejectCounts.class = rejectCounts.class + 1 end
    if why.guard then rejectCounts.guard = (rejectCounts.guard or 0) + 1 end
    if why.time then rejectCounts.time = rejectCounts.time + 1 end
    if why.recordId then rejectCounts.recordId = (rejectCounts.recordId or 0) + 1 end
end




function LiveGates.evaluate(list, context, validActs, rejectCounts, only)
    local view = context.view
    local compiled = context.compiled
    local considered = 0
    if only == nil then
        for reason, count in pairs(compiled.fixed) do rejectCounts[reason] = count end
        considered = compiled.fixed.fixed
    else
        for _, flags in ipairs(compiled.fixedById[only] or {}) do
            rejectFixed(rejectCounts, flags)
            considered = considered + 1
        end
    end
    local visited = 0
    for _, i in ipairs(compiled.open) do
        local base = list[i]
        if only == nil or base.id == only then
            considered = considered + 1
            visited = visited + 1
            local act = base
            if context.isSitting then act = tableVersion(context, act) end
            local p = ActivityNpcUtils.normalizePosture(act.posture)
            local validRank = act.minRank == nil or topRank(context) >= act.minRank
            local validService = act.excludeService == nil or act.excludeService == false
                or Gates.serviceAllowed(act, serviceRole(context))
            local validLead = Views.leads(compiled, view.classBlocked, act.sequenceRef)

            local validTime = not act.timeWindows or act.timeWindows[context.period] == true
            if not (validRank and validService and validLead and validTime) then
                rejectCounts.fixed = rejectCounts.fixed + 1
                if not validTime then rejectCounts.time = rejectCounts.time + 1 end
                if not validRank then rejectCounts.rank = (rejectCounts.rank or 0) + 1 end
                if not validService then rejectCounts.service = (rejectCounts.service or 0) + 1 end
                if not validLead then rejectCounts.lead = (rejectCounts.lead or 0) + 1 end
            else
                local validPosture = (p == "both")
                    or (p == "sit" and context.isSitting)
                    or (p == "stand" and (not context.isSitting or act.standUp == true))
                    or not context.isSitting
                if act.fromStanding and (context.isSitting or context.isLeaning) then validPosture = false end
                local validSitBan = not context.sitBanned or (p == "stand" and act.standUp == true)
                local validResident = true
                if act.residentOnly == true then
                    local visit = memo(context, "visit", function()
                        dep("visit")
                        return VisitContext.get(context.npc)
                    end)
                    validResident = not (visit and visit.attender)
                end
                local ref = act.sequenceRef
                local validSurface = true
                if context.isSitting then
                    validSurface = memo(context, "surface|" .. ref, function()
                        local chains = SequenceManager.definitionEntryFits(ref, true)
                        local ok = true
                        if #chains > 0 then
                            ok = SurfaceFit.chainsFit(context.npc, chains, seatedSurface(context), "top")
                        end
                        if SequenceManager.definitionBlockedAtTable(ref, seatedSurface(context)) then ok = false end
                        return ok
                    end)
                end
                local validTarget = LiveGates.targetsPresent(context, ref)
                local validEquipment = LiveGates.equipmentFits(context, ref)
                local validConsumption = true
                if context.isSitting then
                    local consumption = SequenceManager.definitionConsumption(ref)
                    if consumption == "self" and context.servedVenue then
                        validConsumption = false
                    elseif consumption then
                        validConsumption = LiveGates.consumptionOpen(context, ref, context.isSitting == true)
                    end
                end
                local forms = nil
                if validPosture and validSitBan and validResident and validSurface and validTarget
                    and validEquipment and validConsumption then
                    if context.isSitting then
                        forms = { Forms.sitter(act) }
                    else
                        local tForms = FrameTiming.mark()
                        forms = Forms.stander(act, context, standingChainsFit, true)
                        FrameTiming.part("gate.stander", tForms)
                        if #forms == 0 then
                            forms = nil
                            validPosture = false
                        end
                    end
                end
                if forms then
                    context.forms = context.forms or {}
                    context.forms[act] = forms
                    validActs[#validActs + 1] = act
                else
                    if not validPosture then rejectCounts.posture = rejectCounts.posture + 1 end
                    if not validSitBan then rejectCounts.sitBan = (rejectCounts.sitBan or 0) + 1 end
                    if not validResident then rejectCounts.resident = (rejectCounts.resident or 0) + 1 end
                    if not validSurface then rejectCounts.surface = (rejectCounts.surface or 0) + 1 end
                    if not validTarget then rejectCounts.target = (rejectCounts.target or 0) + 1 end
                    if not validEquipment then rejectCounts.equipment = (rejectCounts.equipment or 0) + 1 end
                    if not validConsumption then
                        rejectCounts.consumption = (rejectCounts.consumption or 0) + 1
                    end
                end
            end
        end
    end
    if WorkCounters.on then WorkCounters.add("gate.live", visited) end
    return considered
end

return LiveGates
