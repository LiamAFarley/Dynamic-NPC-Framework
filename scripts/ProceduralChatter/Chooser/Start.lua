




local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local ActivityLifecycle = require("scripts.ProceduralChatter.Managers.ActivityLifecycle")
local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local Credit = require("scripts.ProceduralChatter.Chooser.Credit")
local Recent = require("scripts.ProceduralChatter.Chooser.Recent")
local Policy = require("scripts.ProceduralChatter.Chooser.Policy")
local Posture = require("scripts.ProceduralChatter.Chooser.Posture")
local Rest = require("scripts.ProceduralChatter.Chooser.Rest")
local Company = require("scripts.ProceduralChatter.Chooser.Company")
local Returns = require("scripts.ProceduralChatter.Chooser.Returns")
local Roster = require("scripts.ProceduralChatter.Chooser.Roster")
local Free = require("scripts.ProceduralChatter.Chooser.Free")
local Tree = require("scripts.ProceduralChatter.Chooser.Planner.Tree")
local Forms = require("scripts.ProceduralChatter.Chooser.Forms")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local types = require('openmw.types')

local Start = {}


local function getSimulationTime() return ActivityNpcUtils.getSimulationTime() end
local function normalizePosture(p) return ActivityNpcUtils.normalizePosture(p) end

local function dropped(entryId, recordId, reason)
    PCLog.debug("[Chooser] dropped id=%s npc=%s reason=%s", tostring(entryId), tostring(recordId), tostring(reason))
end

local function resolvePose(roleId, actor, chosen, def)
    if not actor or (Posture.read(actor)) then return nil end
    local forms = require("scripts.ProceduralChatter.Sequences.SequenceForms")
    local lean = require("scripts.ProceduralChatter.Managers.LeanGlobal")
    local serviceRole = ServicePolicy.getServiceRole(actor)
    local canLean = forms.allows(def, roleId, "lean") and not forms.serviceBarred(def, roleId, "lean", serviceRole)
    local chain = canLean and forms.leanChain(def, roleId)
    local specs = chain and chain.specs
    if canLean and lean.isSettled(actor.id) then
        local own = lean.ownSpot(actor, specs)
        if own then return Forms.leadPose({ form = "lean", lean = own }) end
    end

    local view = require("scripts.ProceduralChatter.Chooser.Views").current(actor)
    if forms.allows(def, roleId, "seated") and not forms.serviceBarred(def, roleId, "seated", serviceRole) then
        local open = {}
        for _, seat in ipairs(require("scripts.ProceduralChatter.Chooser.Reach").seats({ npc = actor,
            isExterior = actor.cell.isExterior, view = view })) do
            if not chosen[seat.objectId .. "#" .. seat.slotIndex] then open[#open + 1] = { seat = seat } end
        end
        if open[1] then
            return Forms.leadPose({ form = "seated", seat = open[1].seat, among = open, index = 1 })
        end
    end
    if canLean and not forms.allows(def, roleId, "standing") and not lean.holdOf(actor.id) then

        local source = { access = view and view.access or nil, sequenceRevision = view and view.compiled.tokens.sequences
            or require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary").getRevision(),
            fitKey = chain.fitKey }
        for _, spot in ipairs(lean.spotRefsFor(actor, specs, view and view.access.workObjects or nil, source)) do
            if not chosen["lean:" .. spot.slotKey] then
                return Forms.leadPose({ form = "lean", lean = spot })
            end
        end
    end
    return nil
end



local function specFor(lead, entry, sitBanned, getCastPool, form)
    return {
        definitionId = form and form.definitionId or entry.sequenceRef,
        leadPose = Forms.leadPose(form),
        resolvePose = resolvePose,

        startNote = { id = entry.id, sequenceRef = entry.sequenceRef, tags = entry.tags },
        npcId = lead.id,
        source = "activity",
        sourceToken = entry.id,

        standUp = entry.standUp == true,

        leaveSeat = sitBanned == true and entry.standUp == true,
        rankRole = Policy.rankRole(entry),
        getCastPool = getCastPool,
        credit = Credit.forEntry(entry, lead.id),
    }
end



local function holds(runId, npcId)
    return SequenceRunStore.playsInId(runId, npcId)
end



local function heldByRun(npc, reason, runId, previousReturn)
    ActivityLifecycle.setBusyRun(npc.id, reason, runId)
    Roster.started(npc, reason)
    if Returns.held(npc.id) == previousReturn then Returns.drop(npc.id) end
end


local function commitScene(lead, entry, prepared)
    local previousReturn = Returns.held(lead.id)
    local runId = SequenceManager.commitRun(prepared)
    if not runId then return false end
    if not SequenceRunStore.hasStartNote(runId) then Recent.note(lead.id, entry) end
    if holds(runId, lead.id) then heldByRun(lead, entry.id, runId, previousReturn) end
    return runId
end



local function serveOffers(npc, now)
    local role = ServicePolicy.getServiceRole(npc)
    if not role then return nil end
    role = tostring(role):lower()
    if WorkCounters.on then WorkCounters.add("roster.visit", Roster.count()) end
    local offers, total = nil, 0
    for id, row in pairs(Roster.all()) do
        if id ~= npc.id and row.wants and row.restEnd and row.restEnd > now
            and Utils.isObjValid(row.npc) and Free.check(row.npc) then
            for _, want in ipairs(row.wants) do
                local serves = false
                for _, service in ipairs(want.services) do
                    if role:find(service, 1, true) then serves = true end
                end
                if serves then
                    offers = offers or {}
                    offers[#offers + 1] = { patron = row.npc, entry = want.entry, weight = want.weight, goal = "serve" }
                    total = total + want.weight
                end
            end
        end
    end
    return offers, total
end


local function wantsOf(weighed)
    local wants = nil
    for goal, ways in pairs(weighed.goals) do
        if goal ~= "pastime" and goal ~= "serve" then
            for _, way in ipairs(ways) do
                local entry = way.option.entry
                local services = entry.sequenceRef and SequenceManager.definitionServices(entry.sequenceRef)
                if services and #services > 0 then
                    wants = wants or {}
                    wants[#wants + 1] = { entry = entry, weight = way.weight, services = services }
                end
            end
        end
    end
    return wants
end



function Start.carryOut(npc, weighed, context, cell, validCount)
    local tChecks = FrameTiming.mark()
    local id = npc.id
    if not Utils.isObjValid(npc) or not npc.enabled or types.Actor.isDead(npc)
        or not CellIdentity.same(npc.cell, cell) then
        Returns.write(id)
        return dropped(nil, npc.recordId, "invalid_handle_or_cell")
    end
    local function refuse(reason)
        dropped(nil, npc.recordId, reason)
        Rest.begin(npc, weighed.restSeconds, reason)
    end
    if Block.isBlocked(id) then return refuse("foreign_control") end
    if not TrackPolicy.serves('activity', id) then return refuse("track_owned") end
    if ActivityLifecycle.isBusy(npc) or not ActivityNpcUtils.isActivityEligibleState(id)
        or NPCState.isHostile(id)
        or NPCState.scheduleMovementIntent(id)
        or PCIntentStore.truthy(id, "attend") then
        return refuse("state_changed_or_busy")
    end

    local isSitting, isSdpSitting = Posture.read(npc)
    local LeanGlobal = require("scripts.ProceduralChatter.Managers.LeanGlobal")
    if isSitting ~= (context.isSitting == true) or LeanGlobal.isSettled(id) ~= (context.isLeaning == true) then
        return refuse("posture_changed")
    end
    local state = NPCState.get(id)
    local seated = isSitting and (PCIntentStore.hasKey(id, "assignedSeat") or isSdpSitting)
        and ((state == "sitting" and NPCState.isSitting(id)) or isSdpSitting)
    if isSitting and not seated then
        return refuse("state_changed_or_busy")
    end


    local cast = nil
    local function getCastPool()
        cast = cast or SequenceManager.castPool()
        return cast
    end
    if WorkCounters.on then
        local ways = 0
        for _, list in pairs(weighed.goals) do ways = ways + #list end
        WorkCounters.add("ways.offered", ways)
    end
    local triedWays = {}
    local decision


    local function poseRefusal(err)
        local reason = tostring(err or "")
        return reason:find("^seat_") or reason:find("^lean_") or reason:find("^form_")
    end



    local function nextForm(way)
        local entry = way.patron and way.entry or way.option.entry
        local lead = way.patron or npc
        while way.formIndex < #way.forms do
            way.formIndex = way.formIndex + 1
            local form = way.forms[way.formIndex]
            if WorkCounters.on then WorkCounters.add("start.preflight") end
            local tPreflight = FrameTiming.mark()
            local prepared, err = SequenceManager.prepareRun(specFor(lead, entry,
                not way.patron and context.sitBanned or false, getCastPool, form))
            FrameTiming.part("start.preflight", tPreflight)
            local casts = prepared ~= nil
            if prepared and way.patron then
                casts = false
                for _, participant in pairs(prepared.participants) do
                    if participant.npcId == id then casts = true end
                end
                err = casts and err or (err or "another_server_cast")
            end
            if casts then
                way.prepared, way.form = prepared, form
                return true
            end
            PCLog.debug("[Chooser] %s cannot start for %s in form %s (%s)", tostring(entry.id),
                tostring(lead.recordId), tostring(form.form), tostring(err))
            local following = way.forms[way.formIndex + 1]
            if not (following and (poseRefusal(err) or following.definitionId ~= form.definitionId)) then
                return false
            end
        end
        return false
    end

    local function tryWay(way)
        triedWays[way] = true
        way.formIndex = 0
        if way.patron then
            local isPatronSitting = Posture.read(way.patron)
            way.forms = isPatronSitting and { Forms.sitter(way.entry) }
                or Forms.stander(way.entry, Start.patronContext(way.patron), function() return true end)
            return nextForm(way)
        end
        local option = way.option
        local entry = option.entry
        local p = normalizePosture(entry.posture)
        if not option.forms and ((p == "sit" and not isSitting) or (p == "stand" and isSitting and entry.standUp ~= true)) then
            dropped(entry.id, npc.recordId, "choice_posture_mismatch")
            return false
        end
        if option.forms and option.forms.deferred then
            way.forms = Forms.stander(entry, context, option.forms.deferred)
            return nextForm(way)
        end
        way.forms = option.forms or { isSitting and Forms.sitter(entry) or { form = "standing",
            definitionId = entry.sequenceRef } }
        return nextForm(way)
    end

    decision = { goals = weighed.goals, goalWeights = weighed.goalWeights, triesLeft = weighed.tries,
        try = tryWay, excluded = triedWays }
    local offers, offersWeight = serveOffers(npc, getSimulationTime())
    if offers then
        decision.goals.serve, decision.goalWeights.serve = offers, offersWeight
        PCLog.debug("[Chooser] offers npc=%s orders=%d weight=%.2f", tostring(npc.recordId), #offers, offersWeight)
    end

    local function startForm(way)
        if way.patron then
            local previousReturn = Returns.held(id)
            local runId = commitScene(way.patron, way.entry, way.prepared)
            if not runId then return false end

            if holds(runId, id) then
                Roster.started(npc, "serving")
                if Returns.held(id) == previousReturn then Returns.drop(id) end
            end
            PCLog.debug("[Chooser] serve npc=%s patron=%s id=%s", tostring(npc.recordId),
                tostring(way.patron.recordId), tostring(way.entry.id))
            return true
        elseif commitScene(npc, way.option.entry, way.prepared) then
            PCLog.debug("[Chooser] start kind=scene id=%s npc=%s form=%s", tostring(way.option.entry.id),
                tostring(npc.recordId), tostring(way.form.form))
            return true
        end
        return false
    end


    local function startWay(way)
        while true do

            if cast then cast.facts = nil end
            if WorkCounters.on then WorkCounters.add("start.commit") end
            local tCommit = FrameTiming.mark()
            local started = startForm(way)
            FrameTiming.part("start.commit", tCommit)
            if started then
                if WorkCounters.on then WorkCounters.add("start.committed") end
                return true
            end
            if decision.triesLeft <= 0 or way.formIndex >= #way.forms then return false end
            decision.triesLeft = decision.triesLeft - 1
            if not nextForm(way) then return false end
        end
    end

    FrameTiming.part("start.checks", tChecks)
    if WorkCounters.on then WorkCounters.add("start.plan") end
    local tPlan = FrameTiming.mark()

    local companySeconds = not offers and weighed.goalWeights.rest > 0
        and Company.wait(npc, getSimulationTime()) or nil
    local way = companySeconds and "rest" or Tree.plan(decision)
    FrameTiming.part("start.plan", tPlan)
    local startFailed = false
    while way and way ~= "rest" do
        if startWay(way) then return end
        startFailed = true
        cast = nil
        PCLog.debug("[Chooser] a way failed at its start for %s; trying another", tostring(npc.recordId))
        if WorkCounters.on and decision.triesLeft > 0 then WorkCounters.add("start.plan") end
        way = decision.triesLeft > 0 and Tree.plan(decision) or nil
    end
    if startFailed and not way then
        PCLog.warn("[Chooser] failed npc=%s reason=start_failed", tostring(npc.recordId))
        return Rest.begin(npc, UrgeConfig.REST_MIN_SECONDS, "start_failed")
    end
    if not way then
        PCLog.debug("[Chooser] nothing npc=%s valid=%d reason=no_startable", tostring(npc.recordId), validCount)
    end

    if context.isLeaning and not companySeconds and LeanGlobal.endRested(id) then return end
    local tRest = FrameTiming.mark()
    Rest.begin(npc, companySeconds or weighed.restSeconds, companySeconds and "company", way == "rest")
    Roster.row(npc).wants = wantsOf(weighed)
    FrameTiming.part("start.rest", tRest)
end


function Start.patronContext(patron)
    local cell = patron.cell
    return {
        npc = patron,

        view = require("scripts.ProceduralChatter.Chooser.Views").current(patron),
        isSitting = false,
        isLeaning = require("scripts.ProceduralChatter.Managers.LeanGlobal").isSettled(patron.id),
        isExterior = cell.isExterior,

        servedVenue = true,
        classBlocked = ServicePolicy.isAlwaysBlocked(patron) or ServicePolicy.isExteriorMerchant(patron)
            or ServicePolicy.isBlockedModMerchant(patron),
        effectiveProfile = ProfileResolver.sharedEffective({
            actor = patron,
            actorRecordId = string.lower(tostring(patron.recordId or "")),
            cell = cell,
            isExterior = cell.isExterior,
            dayIndex = TimeService.getDayIndex(),
            hour = TimeService.getHour(),
            subsystem = "activity",
        }),
    }
end

return Start
