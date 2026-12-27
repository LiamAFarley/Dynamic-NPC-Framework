


local AudienceFocus = require("scripts.ProceduralChatter.Managers.AudienceFocus")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local TargetResolver = require("scripts.ProceduralChatter.Sequences.SequenceTargetResolver")
local HeldSeat = require("scripts.ProceduralChatter.Sequences.SequenceHeldSeat")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
local SequenceConsumption = require("scripts.ProceduralChatter.Sequences.SequenceConsumption")
local DoorGeometry = require("scripts.ProceduralChatter.Shared.DoorGeometry")
local SequenceTeardown = require("scripts.ProceduralChatter.Sequences.SequenceTeardown")
local SequenceBranchFit = require("scripts.ProceduralChatter.Sequences.SequenceBranchFit")
local SequenceForms = require("scripts.ProceduralChatter.Sequences.SequenceForms")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local ActorIndex = require("scripts.ProceduralChatter.Shared.ActorIndex")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local core = require('openmw.core')
local types = require('openmw.types')
local world = require('openmw.world')

local M = {}


local function seatSkeleton(actor)
    local record = types.NPC.record(actor)
    local race = record and types.NPC.races.record(record.race)
    if race and race.isBeast then return "kna" end
    return record and record.isMale == false and "female" or "base"
end

local requiredTargetCache = setmetatable({}, { __mode = "k" })



local function requiredKeyedTargets(def)
    local cached = requiredTargetCache[def]
    if cached then return cached end
    local ids, seen = {}, {}
    local function add(ref)
        local targetDef = ref and def.targets and def.targets[ref]
        if targetDef and type(targetDef.keys) == "table" and not seen[ref] then
            seen[ref] = true
            ids[#ids + 1] = ref
        end
    end
    local function collect(step)
        add(type(step.target) == "string" and step.target:match("^([^%.]+)") or nil)
        for _, child in ipairs(step.steps or {}) do collect(child) end
    end
    for _, step in ipairs(def.steps or {}) do
        if step.onFailure == nil or step.onFailure == "abort" then collect(step) end
    end
    for ref, targetDef in pairs(def.targets or {}) do
        if targetDef.required == true then add(ref) end
    end
    table.sort(ids)
    requiredTargetCache[def] = ids
    return ids
end
M.requiredKeyedTargets = requiredKeyedTargets


local function beastExcluded(def, actor)
    if def.excludeBeast ~= true or actor == nil or not types.NPC.objectIsInstance(actor) then return false end
    local race = types.NPC.races.records[types.NPC.record(actor).race]
    return race ~= nil and race.isBeast == true
end



local POSE_SECONDS = { rank = 5, stand = 60, seat = 120, lean = 90, unlean = 20 }

local RESERVE_SECONDS = 600


local BAR_REACH = 600

local function sortedKeys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

local castOrderCache = setmetatable({}, { __mode = "k" })



local function castOrder(def)
    local cached = castOrderCache[def]
    if cached then return cached end
    local required, optional = {}, {}
    for roleId, roleSpec in pairs(def.roles or {}) do
        if type(roleSpec.resolve) == "table" then
            local list = roleSpec.required ~= false and required or optional
            list[#list + 1] = roleId
        end
    end
    table.sort(required)
    table.sort(optional)
    for _, roleId in ipairs(optional) do required[#required + 1] = roleId end
    castOrderCache[def] = required
    return required
end

function M.new(deps)
    local COORD_ACTIONS = deps.COORD_ACTIONS
    local LOCAL_ACTIONS = deps.LOCAL_ACTIONS
    local SequenceManager = deps.SequenceManager
    local acquireHelloSuppression = deps.acquireHelloSuppression
    local actorFor = deps.actorFor
    local advance = deps.advance
    local cancelRun = deps.cancelRun
    local definitionPriority = deps.definitionPriority
    local dirtyActor = deps.dirtyActor
    local hasScheduleMovementIntent = deps.hasScheduleMovementIntent
    local log = deps.log
    local newRunId = deps.newRunId
    local resolveReturnAnchor = deps.resolveReturnAnchor
    local resolveTeardownAnchor = deps.resolveTeardownAnchor
    local setSpeakFocus = deps.setSpeakFocus
    local runtime = {}



    local owningRuns = SequenceRunStore.listPlaying



    local function interruptibleBy(def, aid)
        if not (def and def.interruptsSolo == true) then return false end
        local _, allSolo = SequenceRunStore.playingFacts(aid)
        return allSolo
    end




    function runtime.castPool()
        local tPool = FrameTiming.mark()
        local cast = {}
        local playerId = world.players[1] and tostring(world.players[1].id) or nil
        local active = ActorIndex.all()
        if WorkCounters.on then WorkCounters.add("cast.pool", #active) end
        for _, actor in ipairs(active) do
            if types.NPC.objectIsInstance(actor) and not Block.isBlocked(actor.id)
                and tostring(actor.id) ~= playerId then
                local aid = tostring(actor.id)
                cast[#cast + 1] = {
                    actor = actor,
                    inRun = SequenceRunStore.playingCount(aid) > 0,
                    intentBusy = PCIntentStore.hasKey(aid, "convPartner")
                        or PCIntentStore.hasKey(aid, "convReturn")
                        or PCIntentStore.hasKey(aid, "attend"),

                    unfit = PCIntentStore.hasKey(aid, "assignedBed")
                        or PCIntentStore.hasKey(aid, "floorSleep")
                        or PCIntentStore.hasKey(aid, "wakeRequest")
                        or types.Actor.isDead(actor) or NPCState.isHostile(aid)
                        or Blacklist.isHostileByDefault(actor) or Blacklist.isCompanion(actor),
                }
            end
        end
        FrameTiming.part("prep.castPool", tPool)
        return cast
    end



    local function candidateFact(facts, actor, name, read)
        local row = facts[actor]
        if not row then
            row = {}
            facts[actor] = row
        end
        local value = row[name]
        if value == nil then
            value = read(actor)
            row[name] = value
        end
        return value
    end
    local function lowerRecordId(actor) return tostring(actor.recordId or ""):lower() end
    local function lowerClass(actor) return tostring(types.NPC.record(actor).class):lower() end
    local function hasClass(wanted, class)
        for _, name in ipairs(type(wanted) == "table" and wanted or { wanted }) do
            if tostring(name):lower() == class then return true end
        end
        return false
    end
    local function serviceNpc(actor) return ServicePolicy.isServiceNpc(actor) == true end
    local function lowerServiceRole(actor) return tostring(ServicePolicy.getServiceRole(actor) or ""):lower() end
    local function defaultServiceBlocked(actor)
        return ServicePolicy.isActivityBlocked(actor)
    end






    local function findRoleCandidate(participants, roleSpec, anchorActor, definitionId, rank, cast)
        local resolve = roleSpec.resolve
        if type(resolve) ~= "table" then return nil, "no_resolve" end
        if resolve.nearby ~= true then rank = nil end
        local function alreadyCast(npcId)
            for _, participant in pairs(participants) do
                if tostring(participant.npcId) == tostring(npcId) then return true end
            end
            return false
        end
        local wanted = resolve.recordId and tostring(resolve.recordId):lower() or nil
        local maxDistance = tonumber(resolve.maxDistance) or 0
        local wantService = nil
        if type(resolve.service) == "string" then
            wantService = { tostring(resolve.service):lower() }
        elseif type(resolve.service) == "table" then
            wantService = {}
            for _, svc in ipairs(resolve.service) do
                wantService[#wantService + 1] = tostring(svc):lower()
            end
        end
        local requireStanding = resolve.requireStanding == true
        local excludeService = resolve.excludeService or nil
        local castDefinition = definitionId and SequenceLibrary[definitionId] or nil




        local chance = tonumber(resolve.chance)
        local cooldownHours = tonumber(resolve.cooldownGameHours) or 0
        local cooldownKey = nil
        if cooldownHours > 0 then
            cooldownKey = tostring(resolve.cooldownKey or resolve.meta or "role")
        end
        local gameNow = core.getGameTime()


        if chance and (chance <= 0 or math.random() > chance) then
            return nil, "chance_rejected"
        end
        local best, bestDist, bestRank = nil, nil, nil
        local pool = {}
        local sawCandidate = false
        local candidates = cast or runtime.castPool()
        candidates.facts = candidates.facts or {}
        local facts = candidates.facts
        if WorkCounters.on then WorkCounters.add("cast.candidates", #candidates) end
        for _, candidate in ipairs(candidates) do
            local actor = candidate.actor
            local castable = not alreadyCast(actor.id)
            if castable then
                local recordId = candidateFact(facts, actor, "recordId", lowerRecordId)
                if wanted ~= nil and recordId ~= wanted then
                    castable = false
                end
            end
            if castable and definitionId and SequenceLibrary[definitionId]
                and beastExcluded(SequenceLibrary[definitionId], actor) then
                castable = false
            end
            if castable and (candidate.intentBusy or candidate.unfit
                or (candidate.inRun and not interruptibleBy(castDefinition, tostring(actor.id)))) then
                castable = false
                sawCandidate = true
            end
            if castable and requireStanding
                and PCIntentStore.hasKey(tostring(actor.id), "assignedSeat") then
                castable = false
                sawCandidate = true
            end
            if castable and resolve.sameCell == true and anchorActor then





                local anchorCell = NPCState.currentCellNameForProfile(anchorActor)
                local actorCell = NPCState.currentCellNameForProfile(actor)
                if anchorCell ~= actorCell then
                    castable = false
                    sawCandidate = true
                end
            end
            if castable then




                local verdict = nil
                if definitionId then verdict = ProfileResolver.sequenceVerdict(actor, "participate", definitionId) end
                if verdict == false then
                    castable = false
                elseif verdict == nil and not wanted and not wantService then
                    if candidateFact(facts, actor, "defaultBlocked", defaultServiceBlocked) then
                        castable = false
                    end
                end
            end
            if castable and resolve.class and not hasClass(resolve.class, candidateFact(facts, actor, "class", lowerClass)) then
                castable = false
            end
            if castable and resolve.offersAny then

                local services = types.NPC.record(actor).servicesOffered
                local offered = false
                for _, name in ipairs(resolve.offersAny) do
                    if services[name] then offered = true break end
                end
                if not offered then castable = false end
            end
            if castable and cooldownKey then
                if NPCState.isRoleCooldownActive(tostring(actor.id), cooldownKey) then
                    castable = false
                    sawCandidate = true
                end
            end
            if castable and (wantService or excludeService) then
                if excludeService == true then
                    if candidateFact(facts, actor, "serviceNpc", serviceNpc) then castable = false end
                elseif excludeService and ServicePolicy.barred(excludeService, actor) then
                    castable = false
                end
                if wantService then
                    local serviceRole = candidateFact(facts, actor, "serviceRole", lowerServiceRole)
                    local matched = false
                    for _, svc in ipairs(wantService) do
                        if serviceRole:find(svc, 1, true) then
                            matched = true
                            break
                        end
                    end
                    if not matched then
                        castable = false
                    end
                end
            end
            if castable then
                sawCandidate = true
                local dist = 0
                if anchorActor and maxDistance > 0 then
                    dist = (actor.position - anchorActor.position):length()
                end
                if maxDistance == 0 or dist <= maxDistance then
                    pool[#pool + 1] = actor
                    if rank then
                        local score = rank(actor)
                        if bestRank == nil or score > bestRank or (score == bestRank and dist < bestDist) then
                            best, bestDist, bestRank = actor, dist, score
                        end
                    elseif bestDist == nil or dist < bestDist then
                        best, bestDist = actor, dist
                    end
                end
            end
        end

        if resolve.pick == "random" and rank == nil and #pool > 0 then return pool[math.random(#pool)] end
        if not best then
            return nil, sawCandidate and "role_busy" or "role_unavailable"
        end
        return best
    end




    local function findReactionFocusStep(def)
        for _, step in ipairs(def.steps or {}) do
            if type(step.reaction) == "table" then
                return step, step.reaction
            end
            if (step.action == "parallel" or step.action == "group")
                and type(step.steps) == "table" then
                for _, child in ipairs(step.steps) do
                    if type(child.reaction) == "table" then
                        return step, child.reaction
                    end
                end
            end
        end
        return nil, nil
    end

    local function claimStartTargets(run, def)
        local targets = def.targets or {}
        if next(targets) == nil then return true end
        local uses, ordered = {}, {}
        local function collect(step, inheritedRole, required)
            local role = step.role or inheritedRole
            local targetId = type(step.target) == "string" and step.target:match("^([^%.]+)")
            if targetId and targets[targetId] then
                local use = uses[targetId]
                if not use then
                    use = {}
                    uses[targetId] = use
                    ordered[#ordered + 1] = targetId
                end
                local posture = step.posture or step.pose
                use.furniture = use.furniture or (step.action == "pose" and posture == "sit")
                local participant = role and run.participants[role]
                if participant or role == nil then
                    use.active = true
                    use.required = use.required or required
                    use.anchor = use.anchor or (participant and actorFor(participant.npcId))
                end
            end
            for _, sub in ipairs(step.steps or {}) do collect(sub, role, required) end
        end
        for _, stepId in ipairs(def.stepOrder) do
            local step = def.stepById[stepId]
            collect(step, nil, step.onFailure == nil or step.onFailure == "abort")
        end
        local defaultAnchor = run.sourceNpcId and actorFor(run.sourceNpcId)
        if not defaultAnchor then
            local roleId = next(run.participants)
            local participant = roleId and run.participants[roleId]
            defaultAnchor = participant and actorFor(participant.npcId)
        end
        for _, targetId in ipairs(ordered) do
            local target, use = targets[targetId], uses[targetId]
            local browse = target.profile or target.keys or target.visits
            local explicitReservation = target.source == "currentPosition" or browse
            local reserves = target.source ~= "nativeOrigin"
                and target.reserve ~= false and (not explicitReservation or target.reserve == true)
            local required = use.required or target.required == true
                or (type(target.selector) == "string" and target.reserve == true)

            if use.active and not use.furniture and not target.binding and reserves and (not browse or required) then
                local descriptor, err = TargetResolver.resolve(run, def, targetId, use.anchor or defaultAnchor, true)
                if descriptor then
                    run.targets[targetId] = descriptor
                elseif required then
                    return false, "target_taken:" .. targetId .. ":" .. tostring(err)
                end
            end
        end
        return true
    end

    local function copyTargets(value)
        if type(value) ~= "table" then return value end
        local result = {}
        for key, child in pairs(value) do result[key] = copyTargets(child) end
        return result
    end



    local function applyStartStamps(def, participants, stamps)
        for _, cooldown in ipairs(stamps.cooldowns or {}) do
            NPCState.setRoleCooldown(cooldown.npcId, cooldown.key, core.getGameTime() + cooldown.hours * 3600)
        end
        if stamps.consume then
            SequenceConsumption.stamp(SequenceConsumption.consumerId(def, participants), def.consumes.kinds)
        end
    end

    function runtime.advanceStartedRun(run)
        if run.status == "suspended" or run.awaitingPose then return end
        if run.startStamps then
            applyStartStamps(SequenceLibrary[run.definitionId], run.participants, run.startStamps)
            run.startStamps = nil
            SequenceRunStore.update(run.runId, {}, { "startStamps" })
        end
        if run.startNote then
            require("scripts.ProceduralChatter.Chooser.Recent").note(run.sourceNpcId, run.startNote)
            run.startNote = nil
            SequenceRunStore.update(run.runId, {}, { "startNote" })
        end
        advance(run)
    end



    local settingUpNow = nil
    local issuePose

    local function poseFailed(run, roleId, op, reason)
        log("run %s role '%s' pose setup '%s' failed (%s); canceling", tostring(run.runId), tostring(roleId),
            tostring(op), tostring(reason))
        if settingUpNow and settingUpNow.runId == run.runId then settingUpNow.failed = true end
        cancelRun(run, "pose_setup_failed")
    end



    local function poseDone(run, roleId, row)
        local npcId = row.npcId
        if row.op == "rank" then

            local actor = actorFor(npcId)
            local seat = require("scripts.ProceduralChatter.Managers.SittingGlobal").heldSeatIntent(npcId)
            local surface = actor and seat and SurfaceFit.claimed(actor, seat) or nil
            if surface then
                surface.skeleton = seatSkeleton(actor)
                surface.stoolId, surface.slotIndex = seat.stoolId, seat.slotIndex
            end
            run.seatSurfaces = run.seatSurfaces or {}
            run.seatSurfaces[roleId] = surface
        elseif row.op == "seat" then
            require("scripts.ProceduralChatter.Managers.SittingGlobal").clearSeatSetup(npcId)
            run.seatedRoles = run.seatedRoles or {}
            run.seatedRoles[roleId] = true
            local actor = actorFor(npcId)
            local seat = PCIntentStore.getKey(npcId, "assignedSeat")
            local surface = actor and seat and SurfaceFit.claimed(actor, seat)
            if surface then
                surface.skeleton = seatSkeleton(actor)
                surface.stoolId, surface.slotIndex = seat.stoolId, seat.slotIndex
                run.seatSurfaces = run.seatSurfaces or {}
                run.seatSurfaces[roleId] = surface
            end
        end

        NPCState.set(npcId, "sequence")
        if row.next then
            row.op, row.next, row.after = row.next, row.after, nil
            return issuePose(run, roleId, row)
        end
        run.awaitingPose[roleId] = nil
        if next(run.awaitingPose) ~= nil then
            SequenceRunStore.update(run.runId, { awaitingPose = run.awaitingPose, seatedRoles = run.seatedRoles,
                seatSurfaces = run.seatSurfaces })
            return
        end
        run.awaitingPose = nil
        SequenceRunStore.update(run.runId, { seatedRoles = run.seatedRoles, seatSurfaces = run.seatSurfaces },
            { "awaitingPose" })
        log("run %s poses set up; starting steps", tostring(run.runId))
        runtime.advanceStartedRun(run)
    end



    function runtime.onPoseResult(owner, npcId, ok, reason)
        local run = owner and SequenceRunStore.get(owner.runId)
        local row = run and run.awaitingPose and run.awaitingPose[owner.roleId]
        if not row or row.generation ~= owner.generation or tostring(row.npcId) ~= tostring(npcId) then return end
        if not ok then return poseFailed(run, owner.roleId, row.op, reason) end
        poseDone(run, owner.roleId, row)
    end

    issuePose = function(run, roleId, row)
        run.poseGeneration = (run.poseGeneration or 0) + 1
        row.generation = run.poseGeneration
        row.deadline = core.getSimulationTime() + POSE_SECONDS[row.op]

        local tPublish = FrameTiming.mark()
        SequenceRunStore.update(run.runId, { awaitingPose = run.awaitingPose, poseGeneration = run.poseGeneration })
        FrameTiming.part("setup.publish", tPublish)
        local runId, npcId = run.runId, row.npcId
        local owner = { runId = runId, roleId = roleId, generation = row.generation }
        local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        local accepted, why
        local t = FrameTiming.mark()
        if row.op == "stand" then
            local def = SequenceLibrary[run.definitionId]
            local seat = PCIntentStore.getKey(npcId, "assignedSeat")
            accepted, why = SittingGlobal.requestStand(actorFor(npcId), {
                reason = "sequence_start",
                yieldToSchedule = true,

                standExitPos = seat and (seat.entryAnchor or seat.exitPos or seat.approachPos) or nil,

                holdSeat = row.holdSeat == true,
                holdSeconds = 600,
                holdKind = "sequence",
                runId = runId,
                runDefinition = run.definitionId,
                onResult = function(ok, reason) runtime.onPoseResult(owner, npcId, ok, reason) end,
            })
        elseif row.op == "rank" then
            local seat = run.poses[roleId].seat
            accepted, why = SittingGlobal.rankHeldSeat(npcId, { runId = runId }, seat.nearby,
                run.poses[roleId].seatUse == "reserve" and RESERVE_SECONDS or POSE_SECONDS.seat,
                function(ok, reason) runtime.onPoseResult(owner, npcId, ok, reason) end)
        elseif row.op == "seat" then
            accepted, why = SittingGlobal.promoteHeldSeat({ npcId = npcId, setup = owner })
        else
            accepted, why = require("scripts.ProceduralChatter.Managers.LeanGlobal").setupStep(row, owner)
        end
        t = FrameTiming.part("setup." .. row.op, t)
        if not accepted then
            runtime.onPoseResult(owner, npcId, false, why)
            FrameTiming.part("setup.reply", t)
        end
    end



    function runtime.setupPoses(run, resumed)
        local runId = run.runId
        local roles = sortedKeys(run.awaitingPose)
        for i, roleId in ipairs(roles) do
            local row = run.awaitingPose and run.awaitingPose[roleId]
            if row then
                local seat = resumed and row.op == "seat" and PCIntentStore.getKey(row.npcId, "assignedSeat")
                local hold = resumed and PCIntentStore.getKey(row.npcId, "leanHold")
                local owner = { runId = runId, roleId = roleId, generation = row.generation }
                if seat and type(seat.setup) == "table" and tostring(seat.setup.runId) == tostring(runId)
                    and seat.setup.roleId == roleId and seat.setup.generation == row.generation then
                    row.deadline = core.getSimulationTime() + POSE_SECONDS.seat
                    SequenceRunStore.update(runId, { awaitingPose = run.awaitingPose })
                elseif resumed and row.op == "lean" and hold and hold.token == row.leanToken then
                    if hold.phase == "settled" then
                        runtime.onPoseResult(owner, row.npcId, true, "leaning")
                    else
                        row.deadline = core.getSimulationTime() + POSE_SECONDS.lean
                        SequenceRunStore.update(runId, { awaitingPose = run.awaitingPose })
                    end
                elseif resumed and row.op == "unlean" and row.generation and not hold then
                    runtime.onPoseResult(owner, row.npcId, true, "left")
                else
                    issuePose(run, roleId, row)
                end

                if i < #roles then
                    run = SequenceRunStore.get(runId)
                    if not run then return end
                end
            end
        end
    end



    function runtime.checkPoses(run, now)
        local runId = run.runId
        local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        for _, roleId in ipairs(sortedKeys(run.awaitingPose)) do
            local row = run.awaitingPose and run.awaitingPose[roleId]
            if row and row.generation then
                local owner = { runId = run.runId, roleId = roleId, generation = row.generation }
                if row.op == "seat" then
                    local seat = PCIntentStore.getKey(row.npcId, "assignedSeat")
                    local mine = seat and type(seat.setup) == "table"
                        and tostring(seat.setup.runId) == tostring(runId)
                        and seat.setup.roleId == roleId and seat.setup.generation == row.generation
                    if mine and SittingGlobal.isSeatIdle(row.npcId) then
                        runtime.onPoseResult(owner, row.npcId, true, "seated")
                    elseif not mine then
                        runtime.onPoseResult(owner, row.npcId, false, "setup_seat_lost")
                    end
                elseif row.op == "lean" then
                    local hold = PCIntentStore.getKey(row.npcId, "leanHold")
                    if hold and hold.token == row.leanToken and hold.phase == "settled" then
                        runtime.onPoseResult(owner, row.npcId, true, "leaning")
                    elseif not (hold and hold.token == row.leanToken) then
                        runtime.onPoseResult(owner, row.npcId, false, "lean_lost")
                    end
                elseif row.op == "unlean" and not PCIntentStore.getKey(row.npcId, "leanHold") then
                    runtime.onPoseResult(owner, row.npcId, true, "left")
                end
                if run.awaitingPose and run.awaitingPose[roleId] == row and now > (row.deadline or now) then
                    runtime.onPoseResult(owner, row.npcId, false, "timeout")
                end
                run = SequenceRunStore.get(runId)
                if not run then return end
            end
        end
    end



    function runtime.releasePoseSetup(run)
        for _, roleId in ipairs(sortedKeys(run.awaitingPose or {})) do
            local row = run.awaitingPose[roleId]
            if row.op == "seat" then
                local seat = PCIntentStore.getKey(row.npcId, "assignedSeat")
                if seat and type(seat.setup) == "table" and tostring(seat.setup.runId) == tostring(run.runId)
                    and seat.setup.roleId == roleId and seat.setup.generation == row.generation then
                    local sitting = require("scripts.ProceduralChatter.Managers.SittingGlobal")
                    if sitting.isSeatIdle(row.npcId) then
                        sitting.clearSeatSetup(row.npcId)
                    else
                        sitting.releaseSetupSeat(row.npcId, "setup_canceled")
                    end
                end
            elseif row.op == "lean" or row.op == "unlean" then
                require("scripts.ProceduralChatter.Managers.LeanGlobal").cancelSetup(row, run.runId, roleId)
            end
        end
    end


    local function servedFromPost(def, participants, at)
        local serverId = participants[def.consumes.servedBy].npcId
        local server = actorFor(serverId)
        local post = resolveReturnAnchor(serverId, server) or server.position
        return math.abs(post.z - at.z) <= DoorGeometry.FLOOR_BAND
            and (post.x - at.x) ^ 2 + (post.y - at.y) ^ 2 <= BAR_REACH ^ 2
    end





    local function preparePoses(spec, def, participants, leadRole)
        local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        local poses, forms, chosen = {}, {}, {}
        local order = leadRole and participants[leadRole] and { leadRole } or {}
        for _, roleId in ipairs(sortedKeys(participants)) do
            if roleId ~= order[1] then order[#order + 1] = roleId end
        end
        for _, roleId in ipairs(order) do
            local npcId = participants[roleId].npcId
            local pose = roleId == leadRole and spec.leadPose or nil
            if pose == nil and spec.resolvePose and roleId ~= leadRole and SequenceForms.subject(def, roleId) then
                local t = FrameTiming.mark()
                pose = spec.resolvePose(roleId, actorFor(npcId), chosen, def)
                FrameTiming.part("pose.resolve", t)
            end
            local seated = PCIntentStore.getKey(npcId, "assignedSeat") ~= nil
            if pose then
                if not SequenceForms.allows(def, roleId, pose.form) then
                    return nil, "form_not_allowed:" .. tostring(roleId) .. ":" .. tostring(pose.form)
                end
                if SequenceForms.serviceBarred(def, roleId, pose.form,
                    ServicePolicy.getServiceRole(actorFor(npcId))) then
                    return nil, "form_service_excluded:" .. tostring(roleId)
                end
                local copy = {}
                for k, v in pairs(pose) do copy[k] = v end
                pose = copy
                if pose.seat then
                    local key = tostring(pose.seat.objectId) .. "#" .. tostring(pose.seat.slotIndex)
                    if chosen[key] then return nil, "seat_chosen_twice:" .. tostring(roleId) end
                    if seated then return nil, "seat_swap:" .. tostring(roleId) end
                    local free, taken = SittingGlobal.seatSlotFree(pose.seat.objectId, pose.seat.slotIndex, npcId)
                    if not free then return nil, "seat_taken:" .. tostring(taken) end
                    pose.seatUse = SequenceForms.seatUse(def, roleId)
                    if not pose.seatUse then return nil, "seat_unused:" .. tostring(roleId) end
                    chosen[key] = true
                end
                if pose.lean then
                    local key = "lean:" .. tostring(pose.lean.slotKey)
                    if chosen[key] then return nil, "lean_chosen_twice:" .. tostring(roleId) end
                    chosen[key] = true
                end
                poses[roleId] = pose
                forms[roleId] = pose.form
            else
                forms[roleId] = (seated and not (spec.leaveSeat == true and roleId == leadRole)) and "seated"
                    or "standing"


                local seat = forms[roleId] == "seated" and PCIntentStore.getKey(npcId, "assignedSeat")
                if seat and seat.serveAt and NPCState.isSitting(npcId) then
                    local orders = SequenceConsumption.served(def) and def.consumes.role == roleId
                    if not orders or servedFromPost(def, participants, seat.serveAt) then
                        if SequenceForms.servesAtBar(def, roleId) then
                            forms[roleId] = "bar"
                        elseif orders then
                            return nil, "served_at_bar:" .. tostring(roleId)
                        end
                    end
                end

                if SequenceForms.subject(def, roleId) then
                    if not SequenceForms.allows(def, roleId, forms[roleId]) then
                        return nil, "form_not_allowed:" .. tostring(roleId) .. ":" .. forms[roleId]
                    end
                    if SequenceForms.serviceBarred(def, roleId, forms[roleId],
                        ServicePolicy.getServiceRole(actorFor(npcId))) then
                        return nil, "form_service_excluded:" .. tostring(roleId)
                    end
                end
            end
        end
        for roleId, participant in pairs(participants) do
            local secured = (poses[roleId] and poses[roleId].seat)
                or (forms[roleId] == "seated" and PCIntentStore.getKey(participant.npcId, "assignedSeat") ~= nil)
            if not secured and SequenceForms.reachesHeldSeat(def, roleId, forms) then
                return nil, "seat_required:" .. tostring(roleId)
            end
            if forms[roleId] == "lean" and not (poses[roleId] and poses[roleId].lean) then
                return nil, "lean_spot_required:" .. tostring(roleId)
            end
        end
        return poses, forms
    end







    function runtime.prepareRun(spec)
        if type(spec) ~= "table" or not spec.definitionId then
            return nil, "missing_definition"
        end
        local def = SequenceLibrary[spec.definitionId]
        if not def then
            return nil, "unknown_definition"
        end
        if spec.source == "activity" and def.disabled then return nil, "definition_disabled" end
        local tp = FrameTiming.mark()
        if spec.tipHandoff then
            local tipper = actorFor(spec.participants[def.visit.visitor])
            local bard = actorFor(spec.participants[def.visit.host])
            if not (tipper and bard and Utils.isObjValid(tipper) and Utils.isObjValid(bard))
                or NPCState.currentCellNameForProfile(tipper) ~= NPCState.currentCellNameForProfile(bard)
                or hasScheduleMovementIntent(tipper.id)
                or not SequenceRoutineHold.isHeld(tipper.id)
                or PCIntentStore.getKey(tipper.id, "convReturn")
                or SequenceRunStore.playingCount(tipper.id) > 0 then
                return nil, "tipper_handoff_lost"
            end
        end
        if def.inventoryPolicy and def.inventoryPolicy ~= "disabled"
            and def.inventoryPolicy ~= "simulation" and def.inventoryPolicy ~= "strict" then
            return nil, "unknown_inventory_policy"
        end


        for _, sid in ipairs(def.stepOrder) do
            local step = def.stepById[sid]
            local action = step.action
            if not (LOCAL_ACTIONS[action] or COORD_ACTIONS[action]) then
                return nil, "unsupported_action:" .. tostring(sid) .. ":" .. tostring(action)
            end
            if step["repeat"] then
                local posture = step.posture or step.pose
                if not LOCAL_ACTIONS[action] or (action == "pose"
                    and (posture == "sit" or posture == "stand" or posture == "standing")) then
                    return nil, "unsupported_repeat_action:" .. tostring(sid)
                end
                local count = tonumber(step["repeat"].count)
                if count and count % 1 ~= 0 then return nil, "repeat_count_not_integer:" .. tostring(sid) end
            end
            if step.choose then
                local chooseType = tostring(step.choose.type or "weighted")
                if chooseType ~= "weighted" and chooseType ~= "condition" and chooseType ~= "posture"
                    and chooseType ~= "target" and chooseType ~= "form" then
                    return nil, "unsupported_choose:" .. tostring(sid)
                end
            end
            if step["repeat"] and step["repeat"]["until"] == "scheduleBlockEnd"
                and spec.source ~= "schedule" then
                return nil, "schedule_end_repeat_requires_schedule_source:" .. tostring(sid)
            end
        end

        tp = FrameTiming.part("prep.validate", tp)
        local participants = {}
        local roleCooldowns = {}
        local explicit = spec.participants or {}
        local requiredRoles = 0
        for roleId, roleSpec in pairs(def.roles) do
            if roleSpec.required ~= false then requiredRoles = requiredRoles + 1 end
            local npcId = explicit[roleId]
            if npcId then
                local actor = actorFor(npcId)
                if not actor or not Utils.isObjValid(actor) then
                    return nil, "participant_not_loaded:" .. tostring(npcId)
                end
                participants[roleId] = { npcId = tostring(npcId), recordId = tostring(actor.recordId or "") }
            end
        end
        if next(participants) == nil and spec.npcId then
            local roleId = SequenceForms.leadRole(def, spec.role)
            if roleId then
                local actor = actorFor(spec.npcId)
                if not actor or not Utils.isObjValid(actor) then
                    return nil, "participant_not_loaded:" .. tostring(spec.npcId)
                end
                participants[roleId] = { npcId = tostring(spec.npcId), recordId = tostring(actor.recordId or "") }
            end
        end
        local leadRole = nil
        for roleId, participant in pairs(participants) do
            if spec.npcId and participant.npcId == tostring(spec.npcId) then leadRole = roleId end
        end



        local castFailure = nil
        do
            local anchorActor = nil
            for _, participant in pairs(participants) do
                anchorActor = actorFor(participant.npcId)
                break
            end
            for _, roleId in ipairs(castOrder(def)) do
                local roleSpec = def.roles[roleId]
                if participants[roleId] == nil then
                    local rank = spec.rankRole and function(actor) return spec.rankRole(roleId, actor) end
                    local cast = spec.castPool or (spec.getCastPool and spec.getCastPool())
                    local best, why = findRoleCandidate(participants, roleSpec, anchorActor, spec.definitionId, rank, cast)
                    if not best and roleSpec.required ~= false then
                        castFailure = castFailure or ((why or "role_unavailable") .. ":" .. tostring(roleId))
                    end
                    if best then
                        participants[roleId] = {
                            npcId = tostring(best.id),
                            recordId = tostring(best.recordId or ""),
                        }


                        local res = roleSpec.resolve or {}
                        local cdHours = tonumber(res.cooldownGameHours) or 0
                        if cdHours > 0 then
                            local cdKey = tostring(res.cooldownKey or res.meta or "role")
                            roleCooldowns[#roleCooldowns + 1] = {
                                npcId = tostring(best.id), key = cdKey, hours = cdHours,
                            }
                        end
                        log("role '%s' resolved to %s (%s)", tostring(roleId),
                            tostring(best.recordId), tostring(best.id))
                    end
                end
            end
        end
        tp = FrameTiming.part("prep.cast", tp)
        local missing = {}
        for roleId, roleSpec in pairs(def.roles) do
            if (roleSpec.required ~= false) and participants[roleId] == nil then
                missing[#missing + 1] = roleId
            end
        end
        if #missing > 0 then
            return nil, castFailure or ("unfilled_roles:" .. table.concat(missing, ","))
        end
        for roleId, participant in pairs(participants) do
            if beastExcluded(def, actorFor(participant.npcId)) then
                return nil, "beast_excluded:" .. tostring(roleId)
            end
        end



        if spec.source == "activity" then
            local focusStep, focusReaction = findReactionFocusStep(def)
            if focusStep then
                local speaker = focusStep.role and participants[focusStep.role] or nil
                local speakerActor = speaker and actorFor(speaker.npcId) or nil
                local radius = tonumber(focusStep.focusRadius) or 1500
                if focusReaction.radius then radius = tonumber(focusReaction.radius) or radius end
                local reactors = speakerActor and AudienceFocus.countEligibleReactors(speakerActor, radius, focusReaction, 1)
                local busy = reactors and reactors > 0 and AudienceFocus.performanceLiveNear(speakerActor)
                FrameTiming.part("prep.audience", tp)
                if not reactors or reactors == 0 then
                    return nil, "no_audience:" .. tostring(spec.definitionId)
                end
                if busy then
                    return nil, "audience_busy:" .. tostring(spec.definitionId)
                end
            end
        end
        tp = FrameTiming.mark()
        for _, participant in pairs(participants) do
            if Block.isBlocked(participant.npcId) then return nil, "foreign_control" end
        end
        local castSeen = {}
        local castCell
        for roleId, participant in pairs(participants) do
            local key = tostring(participant.npcId)
            if castSeen[key] then
                return nil, "npc_already_cast:" .. key
            end
            castSeen[key] = roleId
            local cellKey = NPCState.currentCellNameForProfile(actorFor(key))
            if castCell and castCell ~= cellKey then return nil, "participants_in_different_cells" end
            castCell = cellKey
        end



        local newPriority = definitionPriority(def)
        local toPreempt = {}
        for _, participant in pairs(participants) do
            local interruptible = interruptibleBy(def, participant.npcId)
            for _, other in ipairs(owningRuns(participant.npcId)) do
                if not interruptible
                    and newPriority <= definitionPriority(SequenceLibrary[other.definitionId]) then
                    return nil, "npc_already_in_run:" .. tostring(participant.npcId)
                end
                toPreempt[tostring(other.runId)] = {
                    run = other,
                    reason = interruptible and "interrupted_solo" or "preempted_by_priority",
                }
            end








            local standUpAllowed = spec.standUp == true
                or (spec.source == "activity" and tostring(participant.npcId) ~= tostring(spec.npcId))
            if PCIntentStore.getKey(participant.npcId, "assignedSeat") and def.posture ~= "both"
                and not (spec.trackLayers and (spec.trackLayers.startAfter == "seated" or spec.trackLayers["while"] == "seated"))
                and not HeldSeat.holds(def, participant.npcId) then
                if not standUpAllowed then return nil, "actor_seated:" .. tostring(participant.npcId) end

                if hasScheduleMovementIntent(participant.npcId) then
                    return nil, "actor_seated_schedule:" .. tostring(participant.npcId)
                end
            end
            if PCIntentStore.getKey(participant.npcId, "assignedBed") then
                return nil, "actor_sleeping:" .. tostring(participant.npcId)
            end


            local ownSchedule = spec.source == "schedule" and tostring(participant.npcId) == tostring(spec.npcId)
            if not ownSchedule then
                if PCIntentStore.getKey(participant.npcId, "floorSleep")
                    or PCIntentStore.getKey(participant.npcId, "wakeRequest") then
                    return nil, "actor_sleeping:" .. tostring(participant.npcId)
                end
                if spec.source == "activity" and hasScheduleMovementIntent(participant.npcId) then
                    return nil, "actor_schedule_movement:" .. tostring(participant.npcId)
                end
            end
            local actor = actorFor(participant.npcId)
            if actor and Utils.isObjValid(actor) then
                if NPCState.isHostile(participant.npcId) then
                    return nil, "excluded_hostile:" .. tostring(participant.npcId)
                end
                if Blacklist.isHostileByDefault(actor) then
                    return nil, "excluded_hostile_by_default:" .. tostring(participant.npcId)
                end
                if Blacklist.isCompanion(actor) then
                    return nil, "excluded_companion:" .. tostring(participant.npcId)
                end
            end
        end
        tp = FrameTiming.part("prep.owners", tp)
        if spec.source == "activity" and spec.npcId then
            local lead = actorFor(spec.npcId)
            for _, targetId in ipairs(requiredKeyedTargets(def)) do
                if not TargetResolver.keyedTargetReachable(def.targets[targetId], lead, toPreempt) then
                    return nil, "target_unreachable:" .. targetId
                end
            end
            for targetId, targetDef in pairs(def.targets or {}) do
                if not TargetResolver.slotSetTargetFree(targetDef, lead, toPreempt) then
                    return nil, "target_taken:" .. targetId
                end
            end
        end
        tp = FrameTiming.part("prep.targets", tp)
        local poses, forms = preparePoses(spec, def, participants, leadRole)
        tp = FrameTiming.part("prep.poses", tp)
        if not poses then return nil, forms end

        local seatSurfaces = nil
        for roleId, participant in pairs(participants) do
            local actor = actorFor(participant.npcId)
            local seat = PCIntentStore.getKey(participant.npcId, "assignedSeat")
                or (poses[roleId] and poses[roleId].seat and poses[roleId].seat.snapshot)
            local surface = actor and seat and SurfaceFit.claimed(actor, seat)
            if surface then
                surface.skeleton = seatSkeleton(actor)
                surface.stoolId, surface.slotIndex = seat.stoolId, seat.slotIndex
                seatSurfaces = seatSurfaces or {}
                seatSurfaces[roleId] = surface
            end
        end
        tp = FrameTiming.part("prep.surfaces", tp)
        if spec.source == "activity" and def.consumes then
            local consumerId = SequenceConsumption.consumerId(def, participants)
            local consumer = consumerId and actorFor(consumerId)
            local open, why = SequenceConsumption.definitionOpen(def, consumerId, function(br)
                return SequenceBranchFit.seatFitOpen(def, br, seatSurfaces)
            end, consumer and consumer.cell and consumer.cell.isExterior == true)
            FrameTiming.part("prep.consume", tp)
            if not open then return nil, why end
        end
        return { spec = spec, def = def, participants = participants, roleCooldowns = roleCooldowns,
            toPreempt = toPreempt, newPriority = newPriority, poses = poses, forms = forms,
            seatSurfaces = seatSurfaces, leadRole = leadRole }
    end



    local function claimPoseSlots(prepared, runId)
        local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        local journal = {}
        local function undo()
            for i = #journal, 1, -1 do
                local taken = journal[i]
                if taken.kind == "seat" then
                    SittingGlobal.releaseSeatHold(taken.npcId, "admission_rollback", runId)
                    SittingGlobal.restoreSupersededHold(taken.npcId, taken.superseded)
                elseif taken.kind == "bound" then
                    require("scripts.ProceduralChatter.Managers.LeanGlobal").unbind(taken.npcId)
                else
                    require("scripts.ProceduralChatter.Managers.LeanGlobal").release(taken.token, "admission_rollback")
                end
            end
        end
        for _, roleId in ipairs(sortedKeys(prepared.poses)) do
            local pose = prepared.poses[roleId]
            local npcId = prepared.participants[roleId].npcId
            if pose.seat then

                local t = FrameTiming.mark()
                local hold, second = SittingGlobal.holdBakedSeat(npcId, pose.seat.candidateId, { runId = runId },
                    pose.seatUse == "reserve" and RESERVE_SECONDS or POSE_SECONDS.seat,
                    roleId == prepared.leadRole)
                FrameTiming.part("claim.seat", t)
                if not hold then
                    undo()
                    return false, "seat_claim:" .. tostring(second)
                end
                journal[#journal + 1] = { kind = "seat", npcId = npcId, superseded = second }
            end
            if pose.lean then
                local LeanGlobal = require("scripts.ProceduralChatter.Managers.LeanGlobal")
                local owner = { runId = runId, roleId = roleId }
                local token, why
                local t = FrameTiming.mark()
                if pose.lean.adopt then
                    token, why = LeanGlobal.bind(npcId, pose.lean.token, owner)
                else
                    token, why = LeanGlobal.claim(npcId, pose.lean, owner)
                end
                FrameTiming.part("claim.lean", t)
                if not token then
                    undo()
                    return false, "lean_claim:" .. tostring(why)
                end
                pose.lean.token = token
                journal[#journal + 1] = { kind = pose.lean.adopt and "bound" or "lean", token = token, npcId = npcId }
            end
        end
        return true
    end


    local function formChoices(def, forms)
        local choices = {}
        for _, sid in ipairs(def.stepOrder) do
            local step = def.stepById[sid]
            if step.action == "branch" and type(step.choose) == "table" and step.choose.type == "form" then
                local br = SequenceForms.formCase(step.choose, forms[step.role] or "standing")
                if br then choices[sid] = br.next end
            end
        end
        return choices
    end




    local function poseRows(def, spec, participants, adoptedSeats, poses)
        local LeanGlobal = require("scripts.ProceduralChatter.Managers.LeanGlobal")
        local rows = nil
        for roleId, participant in pairs(participants) do
            local npcId = participant.npcId
            local pose = poses[roleId]
            local row = nil
            local leaning = LeanGlobal.holdOf(npcId)
            if not adoptedSeats[roleId] and PCIntentStore.getKey(npcId, "assignedSeat") then
                row = { op = "stand",
                    holdSeat = not (spec.leaveSeat == true and tostring(npcId) == tostring(spec.npcId))
                        and SequenceTeardown.reclaimsSeat(def, roleId) or nil,
                    next = pose and pose.lean and "lean" or nil }
            elseif leaning and not (pose and pose.lean and pose.lean.adopt) then
                row = { op = "unlean", next = (pose and pose.seatUse == "sit" and "seat")
                    or (pose and pose.lean and "lean") or nil }
            elseif pose and pose.seat and pose.seatUse == "sit" then
                row = { op = "seat" }
            elseif pose and pose.lean and not pose.lean.adopt then
                row = { op = "lean" }
            end
            if pose and pose.seat and not (row and row.op == "stand") then
                row = { op = "rank", next = row and row.op, after = row and row.next }
            end
            if row then
                row.npcId = npcId
                row.leanToken = pose and pose.lean and pose.lean.token or nil
                rows = rows or {}
                rows[roleId] = row
            end
        end
        return rows
    end


    function runtime.commitRun(prepared)
        local spec, def, participants = prepared.spec, prepared.def, prepared.participants
        local roleCooldowns, toPreempt, newPriority = prepared.roleCooldowns, prepared.toPreempt, prepared.newPriority



        local tc = FrameTiming.mark()
        local runId = newRunId()
        local targets = copyTargets(spec.targets or {})
        local before
        if next(def.targets or {}) ~= nil or next(toPreempt) ~= nil then
            before = TargetResolver.reservationSnapshot()
        end
        for _, entry in pairs(toPreempt) do TargetResolver.releaseRun(entry.run.runId) end

        local claimed, claimErr = claimStartTargets({ runId = runId, definitionId = spec.definitionId,
            participants = participants, targets = targets, routinePolicy = spec.routinePolicy, sourceNpcId = spec.npcId,
            trackTarget = spec.trackTarget }, def)
        if not claimed then
            if before then TargetResolver.restoreReservations(before) end
            return nil, claimErr
        end
        tc = FrameTiming.part("commit.targets", tc)
        claimed, claimErr = claimPoseSlots(prepared, runId)
        tc = FrameTiming.part("commit.poseSlots", tc)
        if not claimed then
            if before then TargetResolver.restoreReservations(before) end
            return nil, claimErr
        end






        local convNpcIds = {}
        local partnerIds = {}
        for _, participant in pairs(participants) do
            convNpcIds[#convNpcIds + 1] = participant.npcId
            local cp = PCIntentStore.getKey(participant.npcId, "convPartner")
            if cp and cp.partnerId then
                partnerIds[tostring(cp.partnerId)] = true
            end
        end
        for partnerId in pairs(partnerIds) do
            PCIntentStore.clearKey(partnerId, "convPartner")
            dirtyActor(partnerId)
        end
        for _, participant in pairs(participants) do
            PCIntentStore.clearKey(participant.npcId, "convPartner")
            PCIntentStore.clearKey(participant.npcId, "convReturn")



            if PCIntentStore.getKey(participant.npcId, "attend") ~= nil then
                PCIntentStore.clearKey(participant.npcId, "attend")
            end
            dirtyActor(participant.npcId)
        end
        local player = world.players[1]
        if player then
            player:sendEvent("PC_SequenceEndConversation", {
                npcIds = convNpcIds,
                reason = "sequence_admission",
            })
        end

        tc = FrameTiming.part("commit.conversations", tc)
        local adoptedSeats, heldSeatRoles = {}, nil
        if def.posture == "both" or (spec.trackLayers and (spec.trackLayers.startAfter == "seated" or spec.trackLayers["while"] == "seated")) then
            for roleId, participant in pairs(participants) do
                local givesUp = spec.leaveSeat == true and tostring(participant.npcId) == tostring(spec.npcId)
                if PCIntentStore.getKey(participant.npcId, "assignedSeat") and not givesUp then
                    adoptedSeats[roleId] = true
                end
            end
        end
        for roleId, participant in pairs(participants) do
            if prepared.forms[roleId] == "bar" then adoptedSeats[roleId] = true end
            if not adoptedSeats[roleId] and HeldSeat.holds(def, participant.npcId) then
                adoptedSeats[roleId] = true
                heldSeatRoles = heldSeatRoles or {}
                heldSeatRoles[roleId] = true
            end
        end
        for _, entry in pairs(toPreempt) do
            local other = entry.run
            log("run definition '%s' (priority %s) cancels run %s of '%s' (priority %s): %s",
                tostring(spec.definitionId), tostring(newPriority), tostring(other.runId),
                tostring(other.definitionId),
                tostring(definitionPriority(SequenceLibrary[other.definitionId])), entry.reason)
            cancelRun(other, entry.reason)
        end
        tc = FrameTiming.part("commit.preempt", tc)





        local returnAnchors = {}
        local teardownAnchors = {}
        for roleId, participant in pairs(participants) do
            local actor = actorFor(participant.npcId)
            if actor and Utils.isObjValid(actor) then
                local anchor = resolveReturnAnchor(participant.npcId, actor)
                if anchor then returnAnchors[roleId] = anchor end
                local teardown = resolveTeardownAnchor(actor, def)
                if teardown then teardownAnchors[roleId] = teardown end
            end
        end
        if spec.tipHandoff then
            local visitor = def.visit.visitor
            teardownAnchors[visitor] = spec.tipHandoff.teardownAnchors[visitor]
        end
        tc = FrameTiming.part("commit.anchors", tc)

        local seatSurfaces = prepared.seatSurfaces

        for _, participant in pairs(participants) do
            local npcId = participant.npcId
            if npcId and PCIntentStore.getKey(npcId, "sequenceReturn") ~= nil then
                SequenceManager.releaseHoldForReturnIntent(npcId, "new_run_admission")
                PCIntentStore.clearKey(npcId, "sequenceReturn")
                dirtyActor(npcId, "sequenceReturn")
            end
        end
        local run = {
            runId = runId,
            definitionId = spec.definitionId,
            revision = def.revision,
            allowConversation = def.allowConversation == true,
            protectSolo = def.protectSolo == true,
            source = spec.source or "diagnostic",
            sourceToken = spec.sourceToken,
            sourceNpcId = spec.npcId and tostring(spec.npcId),
            routinePolicy = spec.routinePolicy,
            trackLayers = spec.trackLayers,
            trackTarget = spec.trackTarget,
            placeFirstMove = spec.placeFirstMove,
            cycleCount = tonumber(spec.cycleCount) or 1,
            songCount = tonumber(spec.songCount) or 0,
            speakBags = spec.speakBags,
            branchMemory = spec.branchMemory,
            credit = spec.credit,
            participants = participants,
            cursor = spec.tipHandoff and 2 or 1,
            currents = {},
            completed = spec.tipHandoff and { [def.visit.step] = true } or {},
            repeats = {},
            heldProps = {},
            generation = 0,
            choices = formChoices(def, prepared.forms),
            poses = next(prepared.poses) and prepared.poses or nil,
            forms = prepared.forms,
            seatedRoles = adoptedSeats,
            heldSeatRoles = heldSeatRoles,
            seatSurfaces = seatSurfaces,
            returnAnchors = returnAnchors,
            teardownAnchors = teardownAnchors,
            targets = targets,
            status = "active",
            startedAt = core.getSimulationTime(),
            updatedAt = core.getSimulationTime(),
        }
        run.awaitingPose = poseRows(def, spec, participants, adoptedSeats, prepared.poses)
        local stamps = { cooldowns = roleCooldowns,
            consume = def.consumes ~= nil and not SequenceConsumption.rolled(def) or nil }
        if run.awaitingPose then
            run.leaveSeat = spec.leaveSeat == true or nil
            run.startStamps = stamps
            run.startNote = spec.startNote
        end
        acquireHelloSuppression(run)
        SequenceRunStore.create(run)
        if not run.awaitingPose then applyStartStamps(def, participants, stamps) end
            SequenceRunQuery.invalidate()
            for _, participant in pairs(participants) do
                NPCState.set(participant.npcId, "sequence")
            end


            require("scripts.ProceduralChatter.Managers.SermonAudience").onRunStarted(run)
        log("run %s started definition=%s source=%s participants=%d", tostring(run.runId),
            tostring(run.definitionId), tostring(run.source), (function() local n = 0 for _ in pairs(participants) do n = n + 1 end return n end)())
        tc = FrameTiming.part("commit.record", tc)
        if run.awaitingPose then
            log("run %s setting up its participants' poses first", tostring(run.runId))
            settingUpNow = { runId = run.runId, failed = false }
            runtime.setupPoses(run)
            local failed = settingUpNow.failed
            settingUpNow = nil
            tc = FrameTiming.part("commit.setupPoses", tc)
            if failed then return nil, "pose_setup_failed" end
        else
            advance(run)
            tc = FrameTiming.part("commit.advance", tc)
        end
        if SequenceRunStore.contains(run.runId) then SequenceManager.prepareAudienceWalk(run) end
        FrameTiming.part("commit.audienceWalk", tc)
        return run.runId
    end

    function runtime.startRun(spec)
        local prepared, why = runtime.prepareRun(spec)
        if not prepared then return nil, why end
        return runtime.commitRun(prepared)
    end


    runtime.findRoleCandidate = findRoleCandidate
    return runtime
end

return M
