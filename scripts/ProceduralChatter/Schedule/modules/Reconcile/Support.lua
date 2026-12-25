

local world = require('openmw.world')
local types = require('openmw.types')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')






local function profileGapHome(npc, recordId)
    local authored = JSONScheduleManager.getHomeCell(recordId)
    if type(authored) == "string" and authored ~= "" then
        return authored
    end
    if npc then
        local persisted = NPCState.loadPersistedNativeCell(npc)
        if type(persisted) == "string" and persisted ~= "" then
            return persisted
        end
    end
    return nil
end


local function isObjValid(npc)
    return Utils.isObjValid(npc)
end



local function getCellIdentity(cell)
    if not cell then return nil, false end
    return ScheduleUtils.cellIdentity(cell), cell.isExterior
end

local function getNpcCellKey(npc)
    local cell = npc and npc.cell or nil
    return ScheduleUtils.cellIdentity(cell)
end

local function isNpcEnabled(npc)
    return npc and npc.enabled or false
end


local function getRecordId(npc)
    if not npc then return nil end
    return string.lower(npc.recordId)
end

local function hasConversationOwnership(npcId)
    if not npcId then return false end
    local state = NPCState.get(npcId)
    if state == "conversation" or state == "pending_conversation" then
        return true
    end
    local intent = PCIntentStore.get(npcId)
    return intent and (intent.convPartner ~= nil or intent.convReturn ~= nil)
end


local function getScheduler()
    return require("scripts.ProceduralChatter.Schedule.Scheduler")
end


local function dbg(fmt, ...)
    PCLog.debug("[ScheduleCellReconciler] " .. fmt, ...)
end

local function warn(fmt, ...)
    PCLog.warn("[ScheduleCellReconciler] " .. fmt, ...)
end

local function isDebugEnabled()
    return PCLog.isEnabled(Config.LOG_LEVEL_DEBUG or 4)
end

local Relocator_lazy = nil
local function getRelocator()
    if Relocator_lazy then return Relocator_lazy end
    Relocator_lazy = require("scripts.ProceduralChatter.Schedule.Relocator")
    return Relocator_lazy
end




local function lookupActorFromIndex(actorIndex, npcId, npcRef)
    if actorIndex then
        local byId = actorIndex.byEntityId and actorIndex.byEntityId[npcId]
        if isObjValid(byId) then return byId end
    end
    return Utils.resolveActorHandle(npcRef, npcId)
end












local function activeNpcIndex()
    local byRecord, pos = {}, {}
    for i, actor in ipairs(world.activeActors) do
        if types.NPC.objectIsInstance(actor) then
            pos[actor.id] = i
            local rid = string.lower(tostring(actor.recordId or ""))
            local bucket = byRecord[rid]
            if not bucket then
                bucket = {}
                byRecord[rid] = bucket
            end
            bucket[#bucket + 1] = actor
        end
    end
    return { byRecord = byRecord, pos = pos }
end



local function wantedActiveActors(only)
    if only.wantedActive then return only.wantedActive end
    local list = {}
    local index = only.activeIndex
    if index then
        local pos, seen = index.pos, {}
        local function add(actor)
            local id = actor.id
            if pos[id] and not seen[id] then
                seen[id] = true
                list[#list + 1] = actor
            end
        end
        for _, actor in ipairs(only.actors or {}) do add(actor) end
        for rid in pairs(only.records) do
            for _, actor in ipairs(index.byRecord[rid] or {}) do add(actor) end
        end
        table.sort(list, function(a, b) return pos[a.id] < pos[b.id] end)
    else
        for _, actor in ipairs(world.activeActors) do
            if types.NPC.objectIsInstance(actor)
                and (only.ids[actor.id] or only.records[string.lower(tostring(actor.recordId or ""))]) then
                list[#list + 1] = actor
            end
        end
    end
    only.wantedActive = list
    return list
end

local function buildOperationActorIndex(ctx, _Relocator, exactRosterSet, only)
    local byEntityId = {}
    local byRecordId = {}

    local function wanted(npcId, recordId)
        return not only or only.ids[npcId] or (recordId ~= nil and only.records[recordId])
    end

    local function addActor(actor)
        if not isObjValid(actor) then return end
        local npcId = actor.id
        if not npcId or byEntityId[npcId] then return end
        byEntityId[npcId] = actor
        local recordId = getRecordId(actor)
        if recordId then
            ctx.knownNpcs[npcId] = actor
            ctx.knownNpcRecordIds[npcId] = recordId
            local bucket = byRecordId[recordId]
            if not bucket then
                bucket = {}
                byRecordId[recordId] = bucket
            end
            bucket[#bucket + 1] = actor
        end
    end

    local activeActors = world.activeActors
    if only then
        for _, actor in ipairs(wantedActiveActors(only)) do addActor(actor) end
    elseif activeActors then
        for _, actor in ipairs(activeActors) do
            if types.NPC.objectIsInstance(actor) then addActor(actor) end
        end
    end

    for npcId, knownNpc in pairs(ctx.knownNpcs) do
        if not byEntityId[npcId] and wanted(npcId, ctx.knownNpcRecordIds[npcId]) then
            addActor(knownNpc)
        end
    end

    local unresolved = nil
    local unresolvedCount = 0
    for recordId, _ in pairs(exactRosterSet or {}) do
        local bucket = byRecordId[recordId]
        if not bucket or #bucket == 0 then
            unresolved = unresolved or {}
            unresolved[recordId] = true
            unresolvedCount = unresolvedCount + 1
        end
    end

    if unresolved and unresolvedCount > 0 then



        local ColdNpcResolver = require('scripts.ProceduralChatter.Schedule.ColdNpcResolver')
        for recordId in pairs(unresolved) do
            local refId = ColdNpcResolver.knownRef(recordId)
            if refId then
                local actor = ScheduleUtils.findNpcByFormId(refId)
                if actor then
                    addActor(actor)
                    unresolvedCount = unresolvedCount - 1
                end
            end
        end
    end

    return { byEntityId = byEntityId, byRecordId = byRecordId }
end

local function recoverDisabledScheduledNpc(ctx, npc, recordId, targetCell, reason, recoveryCell)
    if not isObjValid(npc) or not targetCell then return false end

    local npcId = npc.id
    if not require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').canEnable(npc) then return false end
    if not ScheduleUtils.safeSetEnabled(npc, true) then return false end





    local recoveryCellIdentity = ScheduleUtils.cellIdentity(recoveryCell)
    local npcCellIdentity = getNpcCellKey(npc)
    local exteriorRecovery = recoveryCell and recoveryCell.isExterior == true
        and recoveryCellIdentity ~= nil
        and ScheduleUtils.sameCellIdentity(npcCellIdentity, recoveryCellIdentity)
    local Scheduler = getScheduler()

    if exteriorRecovery then



        if Scheduler.getAssignment(npcId) then
            dbg("RECOVER clearing stale exterior Scheduler assignment npc=%s", tostring(npcId))
            Scheduler.clearAssignment(npcId, "exterior_recovery")
        end
        NPCState.clear(npcId)
        npc:sendEvent("PC_HTNIntentDirty", { reason = "exterior_recovery" })
    else
        if not Scheduler.getAssignment(npcId) then
            Scheduler.registerAssignment(npcId, "JSONSchedule", {
                destCellName = targetCell,
                label = "JSON Reconcile Recovery",
            }, npc)
        end
        local assignment = Scheduler.getAssignment(npcId)
        if assignment then
            assignment.phase = "at_destination"

        end

        NPCState.set(npcId, "at_destination")
    end




    ctx.knownNpcs[npcId] = npc
    ctx.knownNpcRecordIds[npcId] = recordId
    ctx.activeAssignments[npcId] = {
        recordId = recordId,
        cellName = targetCell,
    }

    dbg("RECOVER enabled scheduled npc=%s (%s) in '%s' exterior=%s reason=%s",
        tostring(npcId), tostring(recordId), tostring(targetCell), tostring(exteriorRecovery), tostring(reason))
    return true
end



local function addRecoveryIds(ids, known, exact, bases, forceInstant, relocator)
    if not next(exact) and not next(bases) then return end
    for id, record in pairs(known) do
        if not ids[id] and (exact[record] or bases[record]) and
            ((forceInstant and bases[record]) or relocator.isQueued(id) or relocator.isInTransit(id)) then
            ids[id] = true
        end
    end
end


local function addGapHomeIds(ids, known, refs, snapshot, cellName, only)
    for id, record in pairs(known) do
        local snap = not ids[id] and (not only or only.records[record]) and snapshot.assignmentByRecordId[record]
        if snap and snap.profileOnly and not snap.cellName
            and ScheduleUtils.sameCellIdentity(profileGapHome(refs[id], record), cellName) then
            ids[id] = true
        end
    end
end


local function scheduleHasHome(recordId, snap)


    return JSONScheduleManager.hasNightHome(recordId, snap and snap.cellName)
end





local function occupancyPriority(snapshot, npc, recordId)
    local snap = recordId and recordId ~= "" and snapshot.assignmentByRecordId[recordId] or nil
    if snap and (snap.profileOnly or snap.authored) then return 0 end
    if snap and scheduleHasHome(recordId, snap) then return 1 end
    return 2
end




local function gridsAround(playerCell, byCell, listedOnly)
    local grids = {}
    for dx = -1, 1 do
        for dy = -1, 1 do
            local x, y = playerCell.gridX + dx, playerCell.gridY + dy
            if (dx ~= 0 or dy ~= 0)
                and (not listedOnly or byCell[string.lower(string.format("Exterior: %d, %d", x, y))]) then
                grids[#grids + 1] = { x = x, y = y }
            end
        end
    end
    for key in pairs(byCell) do
        local x, y = ScheduleUtils.parseExteriorGridIdentity(key)
        if x and math.max(math.abs(x - playerCell.gridX), math.abs(y - playerCell.gridY)) == 2 then
            grids[#grids + 1] = { x = x, y = y }
        end
    end
    return grids
end



local function pruneReservations(ctx, snapshot, actors)
    local currentTargetByNpcId = {}
    local function add(npcId, recordId)
        local snap = snapshot.assignmentByRecordId[recordId]
        currentTargetByNpcId[npcId] = (snap and snap.cellName) or false
    end
    for npcId, recordId in pairs(ctx.knownNpcRecordIds) do add(npcId, recordId) end
    for _, npc in ipairs(actors) do add(npc.id, getRecordId(npc)) end
    OccupancyTracker.pruneAgainstSchedules(currentTargetByNpcId, ScheduleUtils.sameCellIdentity)
end


return {
    profileGapHome = profileGapHome,
    isObjValid = isObjValid,
    getCellIdentity = getCellIdentity,
    getNpcCellKey = getNpcCellKey,
    isNpcEnabled = isNpcEnabled,
    getRecordId = getRecordId,
    hasConversationOwnership = hasConversationOwnership,
    getScheduler = getScheduler,
    dbg = dbg,
    warn = warn,
    isDebugEnabled = isDebugEnabled,
    getRelocator = getRelocator,
    lookupActorFromIndex = lookupActorFromIndex,
    buildOperationActorIndex = buildOperationActorIndex,
    addRecoveryIds = addRecoveryIds,
    addGapHomeIds = addGapHomeIds,
    wantedActiveActors = wantedActiveActors,
    activeNpcIndex = activeNpcIndex,
    recoverDisabledScheduledNpc = recoverDisabledScheduledNpc,
    occupancyPriority = occupancyPriority,
    pruneReservations = pruneReservations,
    gridsAround = gridsAround,
}
