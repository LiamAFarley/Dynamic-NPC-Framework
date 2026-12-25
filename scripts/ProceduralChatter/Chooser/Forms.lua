








local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local SequenceForms = require("scripts.ProceduralChatter.Sequences.SequenceForms")
local SequenceEntryFit = require("scripts.ProceduralChatter.Sequences.SequenceEntryFit")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
local Reach = require("scripts.ProceduralChatter.Chooser.Reach")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local Forms = {}

local function exact(value)
    if type(value) == "number" then return string.format("%.17g", value) end
    return tostring(value)
end


local function surfaceKey(surface)
    if not surface then return "none" end
    local reach = surface.reach
    return table.concat({ exact(surface.fit), exact(tonumber(surface.step) or 0), exact(surface.edge),
        exact(reach and reach.near), exact(reach and reach.far) }, "|")
end


local function sizeOf(context)
    if context.bodySxy == nil then context.bodySxy, context.bodySz = SurfaceFit.bodyScale(context.npc) end
    return context.bodySxy, context.bodySz
end


local function libraryRevision(context)
    if context.libraryRevision == nil then
        context.libraryRevision = context.view and context.view.compiled.tokens.sequences
            or SequenceLibrary.getRevision()
    end
    return context.libraryRevision
end


local function sizeEntry(context)
    if not context.view then return nil end
    if context.sizeEntry == nil then
        local CellAccess = require("scripts.ProceduralChatter.Chooser.CellAccess")
        context.sizeEntry = CellAccess.sizeEntry(CellAccess.geometry(context.view.access, libraryRevision(context)),
            sizeOf(context))
    end
    return context.sizeEntry
end



local function seatRow(context, seat)
    context.seatRows = context.seatRows or {}
    local row = context.seatRows[seat.candidateId]
    if row then return row end
    local size = sizeEntry(context)
    if size then
        row = size.seats[seat.candidateId]
        if not row then
            local sxy, sz = sizeOf(context)
            local surface = SurfaceFit.claimedScaled(seat.snapshot, sxy, sz) or false
            local localKey = surfaceKey(surface or nil)

            local fits = size.fits[localKey]
            if not fits then
                fits = {}
                size.fits[localKey] = fits
            end
            row = { surface = surface, localKey = localKey, fits = fits }
            size.seats[seat.candidateId] = row
        end
    else
        local surface = SurfaceFit.claimed(context.npc, seat.snapshot) or false
        row = { surface = surface, localKey = surfaceKey(surface or nil), fits = {} }
    end
    context.seatRows[seat.candidateId] = row
    return row
end


local function scratch(surface)
    if not surface then return nil end
    local reach = surface.reach
    return { fit = surface.fit, step = surface.step, edge = surface.edge,
        reach = reach and { near = reach.near, far = reach.far } or nil }
end

local function memo(context, key, compute)
    context.formMemo = context.formMemo or {}
    local value = context.formMemo[key]
    if value == nil then
        value = compute() or false
        context.formMemo[key] = value
    end
    return value or nil
end


local function definitionOpen(context, definitionId, sitting)
    return memo(context, "open|" .. definitionId .. "|" .. tostring(sitting), function()
        local t = FrameTiming.mark()
        local compiled = context.view and context.compiled
        if compiled and compiled.effective == context.effectiveProfile then


            local leads = require("scripts.ProceduralChatter.Chooser.Views").leads(compiled, context.classBlocked,
                definitionId)
            t = FrameTiming.part("open.verdict", t)
            if not leads then return false end
        else
            local verdict = ProfileResolver.sequenceVerdictEffective(context.effectiveProfile, "lead", definitionId)
            t = FrameTiming.part("open.verdict", t)
            if verdict == false or (verdict == nil and context.classBlocked) then return false end
        end

        local LiveGates = context.view and require("scripts.ProceduralChatter.Chooser.LiveGates")
        local present
        if LiveGates then
            present = LiveGates.targetsPresent(context, definitionId)
        else
            present = SequenceManager.definitionTargetsPresent(definitionId, context.npc)
        end
        t = FrameTiming.part("open.targets", t)
        if not present then return false end
        local fits
        if LiveGates then
            fits = LiveGates.equipmentFits(context, definitionId)
        else
            fits = SequenceManager.definitionEquipmentFits(definitionId, context.npc)
        end
        t = FrameTiming.part("open.equipment", t)
        if not fits then return false end
        local consumption = SequenceManager.definitionConsumption(definitionId)
        if consumption == "self" and context.servedVenue then return false end
        if consumption then
            local open
            if LiveGates then
                open = LiveGates.consumptionOpen(context, definitionId, sitting)
            else
                open = SequenceManager.definitionConsumptionOpen(definitionId, context.npc.id, sitting,
                    context.isExterior == true)
            end
            FrameTiming.part("open.consumption", t)
            return open
        end
        return true
    end)
end





local function chainsFit(npc, row, def, sxy)
    local need = SequenceEntryFit.seatRequirement(def)
    if not need then return true, false end
    local ok = row.fits[need]
    if ok == nil then
        local t = FrameTiming.mark()
        ok = row.surface ~= false and SurfaceFit.chainsFit(npc, SequenceEntryFit.chains(def, true, "seated"),
            scratch(row.surface), "top", sxy) == true
        row.fits[need] = ok
        FrameTiming.part("seats.chains", t)
    end
    return ok, true
end


local function laterTableFits(npc, row, def, sxy)
    local chains = SequenceEntryFit.laterTableChains(def)
    if #chains == 0 then return false end
    local ok = row.fits[chains]
    if ok == nil then
        ok = row.surface ~= false and SurfaceFit.chainsFit(npc, chains, scratch(row.surface), "top", sxy) == true
        row.fits[chains] = ok
    end
    return ok
end


local function tableFormAt(npc, row, def, sxy)
    local form = def and def.tableForm and SequenceLibrary[def.tableForm]
    if not form then return nil end
    local ok, needsTable = chainsFit(npc, row, form, sxy)
    return ok and needsTable and def.tableForm or nil
end


local function blockedAt(row, ref, def)
    if not (def and def.avoidSurface and row.surface) then return false end
    local key = "avoid|" .. (def.tableForm or "")
    if row.fits[key] == nil then row.fits[key] = SequenceManager.definitionBlockedAtTable(ref, row.surface) end
    return row.fits[key]
end




local function seatedAt(context, entry, seat)
    local ref = entry.sequenceRef
    local tRow = FrameTiming.mark()
    local row = seatRow(context, seat)
    FrameTiming.part("seats.row", tRow)
    local result = memo(context, "seat|" .. ref .. "|" .. row.localKey, function()
        local def = SequenceLibrary[ref]
        local sxy = sizeOf(context)
        local tableId = tableFormAt(context.npc, row, def, sxy)
        if tableId and definitionOpen(context, tableId, true) then return { tableId, true } end
        local ok, needsTable = chainsFit(context.npc, row, def, sxy)
        if not ok or blockedAt(row, ref, def) or not definitionOpen(context, ref, true) then return false end
        needsTable = needsTable or laterTableFits(context.npc, row, def, sxy)
        if def.needsTable and not needsTable then return false end
        return { ref, needsTable }
    end)
    if not result then return nil end
    return result[1], result[2]
end


local function takenSeated(definitionId)
    for _, kind in ipairs(definitionId and SequenceManager.definitionConsumesKinds(definitionId) or {}) do
        if kind == "meal" or kind == "drink" then return true end
    end
    return false
end

local function serviceRole(context)
    if context.serviceRole == nil then context.serviceRole = ServicePolicy.getServiceRole(context.npc) or false end
    return context.serviceRole or nil
end


local function hasSurface(context, seats, def, key)
    context.seatAvailability = context.seatAvailability or {}
    local known = context.seatAvailability[key]
    if known ~= nil then return known end
    local sxy = sizeOf(context)
    for _, seat in ipairs(seats) do
        if chainsFit(context.npc, seatRow(context, seat), def, sxy) then
            context.seatAvailability[key] = true
            return true
        end
    end
    context.seatAvailability[key] = false
    return false
end

local function anySeat(context, entry, def, seats)
    if #seats == 0 then return false end
    local ref = entry.sequenceRef
    if not def then return definitionOpen(context, ref, true) end

    local base = definitionOpen(context, ref, true)
    if base and not def.avoidSurface and not def.needsTable then
        local key = SequenceEntryFit.seatRequirement(def)
        if not key or hasSurface(context, seats, def, key) then return true end
    end
    local alternate = def.tableForm
    if alternate and definitionOpen(context, alternate, true) then
        local target = SequenceLibrary[alternate]
        local key = target and SequenceEntryFit.seatRequirement(target)
        if key and hasSurface(context, seats, target, key) then return true end
    end
    if base and (def.avoidSurface or def.needsTable) then
        for _, seat in ipairs(seats) do
            if seatedAt(context, entry, seat) then return true end
        end
    end
    return false
end





local function leanForms(context, ref, def, leadRole, preview)
    if context.isExterior or not SequenceForms.allows(def, leadRole, "lean")
        or SequenceForms.serviceBarred(def, leadRole, "lean", serviceRole(context))
        or not definitionOpen(context, ref, false) then
        return {}
    end
    local LeanGlobal = require("scripts.ProceduralChatter.Managers.LeanGlobal")
    local chain = SequenceForms.leanChain(def, leadRole)
    local specs, fitKey = chain.specs, chain.fitKey
    local forms = {}
    if context.isLeaning then
        context.ownLean = context.ownLean or {}
        local own = context.ownLean[fitKey]
        if own == nil then
            own = LeanGlobal.ownSpot(context.npc, specs) or false
            context.ownLean[fitKey] = own
        end
        if own then forms[1] = { form = "lean", definitionId = ref, lean = own } end
        return forms
    end
    if preview then
        context.leanAvailability = context.leanAvailability or {}
        local available = context.leanAvailability[fitKey]
        if available == nil then
            available = LeanGlobal.hasSpot(context, chain, context.view and context.view.access.workObjects,
                sizeOf(context))
            context.leanAvailability[fitKey] = available
        end
        if available then forms[1] = { form = "lean", needsMove = true } end
        return forms
    end
    context.leanSpots = context.leanSpots or {}
    local spots = context.leanSpots[fitKey]
    if not spots then
        local sxy, sz = sizeOf(context)
        spots = LeanGlobal.spotRefsFor(context.npc, specs, context.view and context.view.access.workObjects or nil,
            { access = context.view and context.view.access or nil, sequenceRevision = libraryRevision(context),
                sxy = sxy, sz = sz, fitKey = fitKey, heights = chain.heights })
        context.leanSpots[fitKey] = spots
    end
    for _, spot in ipairs(spots) do forms[#forms + 1] = { form = "lean", definitionId = ref, lean = spot } end
    return forms
end



function Forms.stander(entry, context, standingFits, preview)
    local forms = {}
    local ref = entry.sequenceRef
    local def = ref and SequenceLibrary[ref]
    local posture = ActivityNpcUtils.normalizePosture(entry.posture)
    local leadRole = def and SequenceForms.leadRole(def)
    local t = FrameTiming.mark()
    local canLean = def and (posture == "stand" or posture == "both")
    local canSeat = (posture == "sit" or posture == "both") and (not def
        or (SequenceForms.allows(def, leadRole, "seated")
            and not SequenceForms.serviceBarred(def, leadRole, "seated", serviceRole(context))))

    if canLean and context.isLeaning then
        forms = leanForms(context, ref, def, leadRole, preview)
        t = FrameTiming.part("forms.lean", t)
        if preview and #forms > 0 then
            forms.deferred = standingFits
            return forms
        end
    end
    local seated = 0
    if canSeat then
        local seats = Reach.seats(context, preview)
        t = FrameTiming.part("forms.reach", t)
        if preview then
            local available = anySeat(context, entry, def, seats)
            t = FrameTiming.part("forms.seats", t)
            if available then return { { form = "seated", needsMove = true }, deferred = standingFits } end
        else
            local atTables, others = {}, {}
            for _, seat in ipairs(seats) do
                local definitionId, atTable = seatedAt(context, entry, seat)
                if definitionId then
                    local form = { form = "seated", definitionId = definitionId,
                        seat = seat }
                    if atTable then atTables[#atTables + 1] = form else others[#others + 1] = form end
                end
            end
            for _, list in ipairs({ atTables, others }) do
                for i, form in ipairs(list) do
                    form.among, form.index = list, i
                    forms[#forms + 1] = form
                end
            end
            seated = #atTables + #others
            t = FrameTiming.part("forms.seats", t)
        end
    end
    if canLean and not context.isLeaning then
        local leans = leanForms(context, ref, def, leadRole, preview)
        t = FrameTiming.part("forms.lean", t)
        if preview and #leans > 0 then
            leans.deferred = standingFits
            return leans
        end
        for _, form in ipairs(leans) do forms[#forms + 1] = form end
    end
    if (posture == "stand" or posture == "both") and not (seated > 0 and takenSeated(ref)) then
        local fits = true
        if def then
            local ts = FrameTiming.mark()
            fits = SequenceForms.allows(def, leadRole, "standing")
                and not SequenceForms.serviceBarred(def, leadRole, "standing", serviceRole(context))
            ts = FrameTiming.part("standing.allows", ts)
            if fits then
                local chains = SequenceEntryFit.chains(def, false, "standing")
                ts = FrameTiming.part("standing.chains", ts)
                fits = #chains == 0 or standingFits(context, chains)
                FrameTiming.part("standing.fits", ts)
            end
            fits = fits and definitionOpen(context, ref, false) == true
        end
        if fits then forms[#forms + 1] = { form = "standing", definitionId = ref } end
        FrameTiming.part("forms.standing", t)
    end
    if WorkCounters.on then WorkCounters.add("forms.stander", #forms) end
    return forms
end


function Forms.sitter(entry)
    local posture = ActivityNpcUtils.normalizePosture(entry.posture)
    if posture == "stand" then return { form = "standing", definitionId = entry.sequenceRef } end
    return { form = "seated", definitionId = entry.sequenceRef, adopt = true }
end






function Forms.warmSeats(npc, view, seen)
    if #view.access.seats == 0 then return end
    local t = FrameTiming.mark()
    local context = { npc = npc, view = view }
    local sxy, sz = sizeOf(context)
    local revision = libraryRevision(context)
    local key = tostring(revision) .. "|" .. string.format("%.17g|%.17g", sxy, sz)
    local done = seen[key]
    if not done then
        done = {}
        seen[key] = done
    end
    local fitting, avoiding, serving = {}, {}, {}
    local function need(def)
        local key = def and SequenceEntryFit.seatRequirement(def)
        if key and not done[key] then
            done[key] = true
            fitting[#fitting + 1] = def
        end
    end
    for _, variant in pairs(view.compiled.variants) do
        if variant.activityOn then
            for _, i in ipairs(variant.open) do
                local act = variant.list[i]
                local ref = act.sequenceRef
                local def = ref and SequenceLibrary[ref]
                local posture = ActivityNpcUtils.normalizePosture(act.posture)
                if def and not done[ref] and (posture == "sit" or posture == "both")
                    and SequenceForms.allows(def, SequenceForms.leadRole(def), "seated") then
                    done[ref] = true
                    need(def)
                    need(def.tableForm and SequenceLibrary[def.tableForm])
                    if def.avoidSurface then avoiding[#avoiding + 1] = ref end
                    if #SequenceEntryFit.laterTableChains(def) > 0 then serving[#serving + 1] = def end
                end
            end
        end
    end
    for _, seat in ipairs(view.access.seats) do
        local row = seatRow(context, seat)

        for _, def in ipairs(fitting) do chainsFit(npc, row, def, sxy) end
        for _, ref in ipairs(avoiding) do blockedAt(row, ref, SequenceLibrary[ref]) end
        for _, def in ipairs(serving) do laterTableFits(npc, row, def, sxy) end
    end
    FrameTiming.part("warm.seats", t)
end




function Forms.warmLean(npc, view, seen)
    local workObjects = view.access.workObjects
    if type(workObjects) ~= "table" then return end
    local t = FrameTiming.mark()
    local context = { npc = npc, view = view }
    local sxy, sz = sizeOf(context)
    local revision = libraryRevision(context)
    local key = "lean|" .. tostring(revision) .. "|" .. string.format("%.17g|%.17g", sxy, sz)
    local done = seen[key]
    if not done then
        done = {}
        seen[key] = done
    end
    local LeanGlobal = require("scripts.ProceduralChatter.Managers.LeanGlobal")
    for _, variant in pairs(view.compiled.variants) do
        if variant.activityOn then
            for _, i in ipairs(variant.open) do
                local act = variant.list[i]
                local ref = act.sequenceRef
                local def = ref and SequenceLibrary[ref]
                local posture = ActivityNpcUtils.normalizePosture(act.posture)
                if def and (posture == "stand" or posture == "both") then
                    local leadRole = SequenceForms.leadRole(def)
                    if SequenceForms.allows(def, leadRole, "lean") then
                        local chain = SequenceForms.leanChain(def, leadRole)
                        if not done[chain.fitKey] then
                            done[chain.fitKey] = true
                            LeanGlobal.warmGeometry(npc, chain.specs, workObjects, { access = view.access,
                                sequenceRevision = revision, sxy = sxy, sz = sz, fitKey = chain.fitKey })
                        end
                    end
                end
            end
        end
    end
    FrameTiming.part("warm.lean", t)
end



function Forms.nearbySeats(list, index)
    local seats = {}
    for i = index, #list do
        local form = list[i]
        if form.definitionId == list[index].definitionId then
            seats[#seats + 1] = { candidateId = form.seat.candidateId, approach = form.seat.snapshot.approachPos }
            if #seats == ScheduleConfig.SIT_ROUTE_RANK_SIZE then break end
        end
    end
    return seats
end



function Forms.leadPose(form)
    if not form or form.adopt then return nil end
    local pose = { form = form.form }
    if form.seat then
        pose.seat = { candidateId = form.seat.candidateId, objectId = form.seat.objectId,
            slotIndex = form.seat.slotIndex, snapshot = form.seat.snapshot,
            nearby = Forms.nearbySeats(form.among, form.index) }
    end
    if form.lean then pose.lean = require("scripts.ProceduralChatter.Managers.LeanGlobal").copySpot(form.lean) end
    return pose
end

return Forms
