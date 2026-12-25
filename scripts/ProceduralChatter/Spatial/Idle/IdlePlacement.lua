












local types = require("openmw.types")
local world = require("openmw.world")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local IdleAllocator = require("scripts.ProceduralChatter.Spatial.Idle.IdleAllocator")
local IdleVenue = require("scripts.ProceduralChatter.Spatial.Idle.IdleVenue")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local IdlePlacement = {}

local OWNED_INTENT_KEYS = {
    { key = "assignedSeat", reason = "seat_claim", subsystem = "sitting" },
    { key = "assignedBed", reason = "bed_claim", subsystem = "sleep" },
    { key = "sequenceAction", reason = "sequence" },
    { key = "seatedSequence", reason = "sequence" },
    { key = "pendingArrivalWalk", reason = "authored_arrival" },
    { key = "pendingTransitionWalk", reason = "transition_walk" },
    { key = "pendingExteriorTravel", reason = "exterior_travel" },
    { key = "scheduleDeparture", reason = "schedule_departure" },
}






local function ownedKeyActive(entry)
    if entry.subsystem == "sitting" then
        return ScheduleConfig.SITTING_GLOBAL_ENABLED == true
    end
    if entry.subsystem == "sleep" then
        return ScheduleConfig.SLEEP_MANAGER_ENABLED == true
    end
    return true
end




function IdlePlacement.ownedIntentsFor(npcId)
    local owned = nil
    for i = 1, #OWNED_INTENT_KEYS do
        local entry = OWNED_INTENT_KEYS[i]
        if ownedKeyActive(entry) and PCIntentStore.hasKey(npcId, entry.key) then
            owned = owned or {}
            owned[#owned + 1] = entry
        end
    end
    return owned
end

local function activeActorIds()
    local ids = nil
    local actors = world.activeActors
    if type(actors) == "table" then
        ids = {}
        for i = 1, #actors do
            local actor = actors[i]
            if actor and actor.id then ids[tostring(actor.id)] = true end
        end
    end
    return ids
end

local function findCandidate(set, candidateId)
    if type(set) ~= "table" or type(set.candidates) ~= "table" then return nil end
    for i = 1, #set.candidates do
        local candidate = set.candidates[i]
        if candidate and candidate.id == candidateId then return candidate end
    end
    return nil
end





















function IdlePlacement.resolveForIdle(npcId, cellKey, ctx)
    ctx = ctx or {}
    if not ScheduleConfig.IDLE_CACHE_READS then return nil, "reads_disabled" end
    if not npcId or not cellKey then return nil, "bad_request" end




    local set = ctx.set
    if not set then
        local row, status, why = SpatialBakeStore.getIdleSet(cellKey)
        if not row then
            return nil, "I1:" .. tostring(why or status or "no_row")
        end
        set = row.canonical
    end










    local npc = ctx.npc
    if not ctx.force and not ctx.anchorAssignment then
        local activeIds = activeActorIds()
        if activeIds and activeIds[tostring(npcId)] then return nil, "I4:active_actor" end
        if npc and Relocator.isPlayerObservingNpc(npc) then return nil, "I4:observed" end
    end


    if npc then
        if Blacklist.isCompanion(npc) then return nil, "I5:companion" end
        if Blacklist.isHostileByDefault(npc) then return nil, "I5:hostile_default" end
        if types.Actor.isDead(npc) then return nil, "I5:dead" end
    end
    if NPCState.isHostile(npcId) then return nil, "I5:hostile" end







    if not ctx.anchorAssignment then
        local owned = IdlePlacement.ownedIntentsFor(npcId)
        if owned and #owned > 0 then
            return nil, "I6:" .. owned[1].reason
        end
    end


    if ctx.allowInstant == false then return nil, "I7:smooth_lane" end


    local bindings = ctx.bindings
    if not bindings then
        bindings = {}
        local listed = SpatialBakeStore.listRows("binding", cellKey, 500)
        for i = 1, #listed.rows do
            local canonical = listed.rows[i].canonical
            if type(canonical) == "table" and canonical.owner and canonical.owner.id then
                bindings[tostring(canonical.owner.id)] = canonical
            end
        end
    end
    local residents = ctx.residents
    local seeds = ctx.seeds
    if (residents == nil or seeds == nil) and npc then
        residents = residents or {}
        seeds = seeds or {}
        local homeCell, position = NPCState.loadNativeOrigin(npc)
        if homeCell and SpatialIdentity.normalizeCellKey(homeCell) == cellKey then
            residents[npcId] = true
            if position then seeds[npcId] = { position = { x = position.x, y = position.y, z = position.z } } end
        end
    end
    local binding = bindings[npcId] or bindings[tostring(npcId)]


    local candidate = nil
    local pinned = false





    if binding and binding.candidateId then
        local found = findCandidate(set, binding.candidateId)
        if found and IdleAllocator.seedAvailableTo(found, npcId, residents) then
            candidate = found
            pinned = true
        end
    end
    if not candidate then
        local plan = IdleAllocator.planCell(cellKey, { npcId }, {
            set = set,
            bindings = bindings,
            residents = residents or {},
            seeds = seeds or {},
            venueType = set.venueType,
        })
        local assignment = plan.assignments[1]
        if assignment then
            candidate = findCandidate(set, assignment.candidateId)
        end
        if not candidate then
            local unassigned = plan.unassigned and plan.unassigned[1]
            return nil, "I3:" .. tostring(unassigned and unassigned.reason or "capacity_exhausted")
        end
    end


    if ctx.liveAreaFingerprint and set.areaFingerprint
        and ctx.liveAreaFingerprint ~= set.areaFingerprint then
        if binding then
            PCLog.debug("[IdlePlacement] I8 area changed npc=%s cell=%s baked=%s live=%s",
                tostring(npcId), tostring(cellKey), tostring(set.areaFingerprint), tostring(ctx.liveAreaFingerprint))
        end
        return nil, "I8:area_changed"
    end

    return IdlePlacement.describeAssignment(cellKey, {
        npcId = npcId,
        candidateId = candidate.id,
        reason = pinned and "stable_pin" or "assigned",
    }, { set = set, bindings = bindings })
end



function IdlePlacement.probeCell(cellKey, npcIds, ctx)
    ctx = ctx or {}
    local summary = {
        cellKey = cellKey,
        resolved = {},
        vetoed = {},
        counts = {},
    }
    if type(npcIds) ~= "table" or #npcIds == 0 then return summary end



    local survivors = {}
    for i = 1, #npcIds do
        local npcId = npcIds[i]
        local result, reason = IdlePlacement.resolveForIdle(npcId, cellKey, ctx)
        if result then
            survivors[#survivors + 1] = npcId
        else
            summary.vetoed[#summary.vetoed + 1] = { npcId = npcId, reason = reason }
            summary.counts[reason] = (summary.counts[reason] or 0) + 1
        end
    end
    if #survivors == 0 then return summary end



    local batch = IdleAllocator.planCell(cellKey, survivors, {
        set = ctx.set,
        bindings = ctx.bindings,
        residents = ctx.residents,
        seeds = ctx.seeds,
        ownedElsewhere = ctx.ownedElsewhere,
        venueType = ctx.venueType,
    })
    for i = 1, #batch.assignments do
        local assignment = batch.assignments[i]
        local result = IdlePlacement.describeAssignment(cellKey, assignment, ctx)
        if result then
            summary.resolved[#summary.resolved + 1] = result
            summary.counts.resolved = (summary.counts.resolved or 0) + 1
        end
    end
    for i = 1, #batch.unassigned do
        local unassigned = batch.unassigned[i]
        local reason = "I3:" .. tostring(unassigned.reason)
        summary.vetoed[#summary.vetoed + 1] = { npcId = unassigned.npcId, reason = reason }
        summary.counts[reason] = (summary.counts[reason] or 0) + 1
    end
    return summary
end


function IdlePlacement.describeAssignment(cellKey, assignment, ctx)
    ctx = ctx or {}
    local set = ctx.set
    if not set then return nil end
    local candidate = findCandidate(set, assignment.candidateId)
    if not candidate then return nil end
    local binding = (ctx.bindings and (ctx.bindings[tostring(assignment.npcId)] or ctx.bindings[assignment.npcId])) or nil
    local grammar = IdleVenue.getGrammar(set.venueType, nil)
    return {
        cellKey = cellKey,
        npcId = assignment.npcId,
        position = candidate.position,
        yaw = candidate.yaw,
        radius = candidate.radius,
        candidateId = candidate.id,
        clusterId = candidate.clusterId,
        provenance = candidate.provenance,
        source = "cached_idle",
        pinned = assignment.reason == "stable_pin",
        placementKey = binding and binding.placementKey,
        postPackage = binding and binding.postPackage or grammar.postPackage,
        venueType = set.venueType,
        venueProvenance = set.venueProvenance,
        score = assignment.score,
    }
end
return IdlePlacement
