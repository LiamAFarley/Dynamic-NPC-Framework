
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")






local TimeService                  = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState                     = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore                = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Scheduler                    = require("scripts.ProceduralChatter.Schedule.Scheduler")
local SittingGlobal                = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local ProfileResolver              = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ScheduleUtils                = require("scripts.ProceduralChatter.Shared.ScheduleUtils")
local Endings                      = require("scripts.ProceduralChatter.Chooser.Endings")
local SequenceRoutineHold          = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SequenceRunQuery             = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local util                         = require("openmw.util")
local PCLog                        = require("scripts.ProceduralChatter.Shared.PCLog")

local PostArrivalCoordinator       = {}

local pendingRandomArrivalRequests = {}
local randomArrivalRequestSeq      = 0

local function vectorFromArray(pos)
    if not pos then return nil end
    local x, y, z = pos.x or pos[1], pos.y or pos[2], pos.z or pos[3]
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not x or not y or not z then return nil end
    return util.vector3(x, y, z)
end

local function queueProfileArrivalWalk(npc, pos, yaw, source, opts)
    opts = opts or {}
    if not npc or not pos or Block.isBlocked(npc.id) then return false end




    local existing = PCIntentStore.get(npc.id).pendingArrivalWalk
    if existing
        and existing.slotPos
        and tonumber(existing.slotPos.x) == tonumber(pos.x)
        and tonumber(existing.slotPos.y) == tonumber(pos.y)
        and tonumber(existing.slotPos.z) == tonumber(pos.z)
        and tonumber(existing.yaw or 0) == tonumber(yaw or 0) then
        PCLog.debug("[PostArrivalCoordinator] SKIP duplicate %s for %s", tostring(source or "profile_arrival"),
            tostring(npc.recordId))
        return true
    end

    local slotPos = ScheduleUtils.positionToTable(pos)
    if not slotPos then return false end

    local intent = {
        slotPos = slotPos,
        yaw = tonumber(yaw),
        createdAt = ScheduleUtils.nowSeconds(),
        source = source or "profile_arrival",
        cellKey = NPCState.currentCellNameForProfile(npc),
    }
    if opts.wanderPackage then intent.wanderPackage = opts.wanderPackage end
    if opts.static then intent.static = true end
    local changed = PCIntentStore.set(npc.id, "pendingArrivalWalk", intent)
    if not changed and not PCIntentStore.hasKey(npc.id, "pendingArrivalWalk") then return false end
    if changed then npc:sendEvent("PC_HTNIntentDirty", {}) end
    PCLog.debug("[PostArrivalCoordinator] QUEUED %s for %s", tostring(source or "profile_arrival"),
        tostring(npc.recordId))
    return true
end

local function queueProfileArrivalTarget(npc, arrivalPolicy)
    if type(arrivalPolicy) ~= "table" then return false end
    local target = arrivalPolicy.arrivalTarget
    if type(target) ~= "table" then return false end
    local pos = vectorFromArray(target.position)
    if not pos then return false end
    return queueProfileArrivalWalk(npc, pos, target.yaw, "profile_arrival_target")
end

local function requestRandomProfileArrival(npc, arrivalPolicy)
    if type(arrivalPolicy) ~= "table" or arrivalPolicy.useRandomNavmeshArrival ~= true then return false end
    local world = require("openmw.world")
    if not world.players[1] then return false end

    local center = nil
    if type(arrivalPolicy.arrivalSampleCenter) == "table" then
        center = vectorFromArray(arrivalPolicy.arrivalSampleCenter.position or arrivalPolicy.arrivalSampleCenter)
    end
    center = center or vectorFromArray(arrivalPolicy.arrivalCenter and arrivalPolicy.arrivalCenter.position)
    center = center or npc.position
    if not center then return false end

    randomArrivalRequestSeq = randomArrivalRequestSeq + 1
    local requestId = string.format("profile-arrival:%s:%d", tostring(npc.id), randomArrivalRequestSeq)
    pendingRandomArrivalRequests[requestId] = {
        npcId = npc.id,
        cellKey = NPCState.currentCellNameForProfile(npc),
        yaw = tonumber(arrivalPolicy.arrivalYaw),
        createdAt = ScheduleUtils.nowSeconds(),
    }
    NPCState.beginScheduleHandoff(npc.id, requestId)

    world.players[1]:sendEvent("PC_RequestProfileArrivalSample", {
        requestId = requestId,
        actorId = npc.id,
        recordId = npc.recordId,
        origin = center,
        gridWidth = arrivalPolicy.arrivalGridWidth,
        gridHeight = arrivalPolicy.arrivalGridHeight,
        gridSpacing = arrivalPolicy.arrivalGridSpacing,
        searchRadius = arrivalPolicy.arrivalSearchRadius,
        maxVertical = arrivalPolicy.arrivalSampleMaxVertical,
    })
    PCLog.debug("[PostArrivalCoordinator] REQUEST random profile arrival sample for %s req=%s",
        tostring(npc.recordId), tostring(requestId))
    return true
end

local function buildProfileContext(npc, subsystem)
    local cellName = npc.cell and (npc.cell.name or "") or ""
    local isExterior = npc.cell and npc.cell.isExterior == true or false
    local gridX = npc.cell and npc.cell.gridX or nil
    local gridY = npc.cell and npc.cell.gridY or nil
    return {
        actor = npc,
        actorRecordId = string.lower(tostring(npc.recordId or "")),
        cell = npc.cell,
        cellName = cellName,
        isExterior = isExterior,
        gridX = gridX,
        gridY = gridY,
        dayIndex = TimeService.getDayIndex(),
        hour = TimeService.getHour(),
        subsystem = subsystem,
    }
end





function PostArrivalCoordinator.tryScheduleRoutine(npc, context)
    if not npc then return false end
    return require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').startSegment(npc)
end


function PostArrivalCoordinator.evaluate(npc, context, arrivalOptions)
    if Block.isBlocked(npc.id) then return false end
    local npcId = npc.id
    local contextName = tostring(context or "")
    local period = TimeService.getPeriod()
    local state = NPCState.get(npcId)
    PCLog.debug("[PostArrivalCoordinator] evaluate npc=%s context=%s state=%s period=%s", tostring(npc.recordId),
        tostring(context), tostring(state), tostring(period))






    if SequenceRoutineHold.isHeld(npcId) then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (routine chain holds the actor)", tostring(npc.recordId))
        return false
    end
    if SequenceRunQuery.isNpcActive(npcId) then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (sequence run owns the actor)", tostring(npc.recordId))
        return false
    end


    local schedAssign = Scheduler.getAssignment(npcId)
    if schedAssign and schedAssign.phase == "traveling_to_destination" then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (schedule traveling)", tostring(npc.recordId))
        return
    end



    if NPCState.isInTransit(npcId) then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (schedule state=%s)", tostring(npc.recordId),
            tostring(state))
        return
    end





    local pendingArrival = PCIntentStore.get(npcId).pendingArrivalWalk
    if pendingArrival then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (pending arrival walk)", tostring(npc.recordId))
        return
    end

    if require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').startSegment(npc) then return end



    local effective = nil
    local profileResolved = false
    local function getEffective()
        if not profileResolved then
            effective = ProfileResolver.resolve(buildProfileContext(npc, "schedule"))
            profileResolved = true
        end
        return effective
    end


    local skipProfileArrival = arrivalOptions and arrivalOptions.skipProfileArrival == true
    local anchorStillness = false
    if context == "materialized" and not skipProfileArrival then
        local arrivalPolicy = getEffective().arrivalPolicy
        if queueProfileArrivalTarget(npc, arrivalPolicy) then
            return
        end
        if requestRandomProfileArrival(npc, arrivalPolicy) then
            return
        end













        local IdleBakeCoordinator = require(
            "scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
        local resolved = IdleBakeCoordinator.resolveCellPosition(
            npcId, NPCState.currentCellNameForProfile(npc), { npc = npc })
        if resolved and resolved.position then
            local dx = npc.position.x - resolved.position.x
            local dy = npc.position.y - resolved.position.y
            local dz = npc.position.z - resolved.position.z
            local alreadyPlacedTolerance = 96
            if (dx * dx + dy * dy + dz * dz)
                <= alreadyPlacedTolerance * alreadyPlacedTolerance then
                local stillPackage = nil
                if type(resolved.wanderPackage) == "table" then
                    stillPackage = resolved.wanderPackage
                elseif resolved.static then
                    stillPackage = {
                        type = "Wander",
                        distance = 0,
                        duration = 0,
                        idle = WanderPackage.copyIdle(),
                        isRepeat = true,
                    }
                end
                if stillPackage then
                    PCIntentStore.set(npcId, "scheduleWander", stillPackage)
                end
                anchorStillness = true
                PCLog.debug("[PostArrivalCoordinator] SKIP %s (already at resolved %s, stillness=%s)",
                    tostring(npc.recordId), tostring(resolved.source),
                    tostring(stillPackage ~= nil))
            elseif queueProfileArrivalWalk(npc,
                util.vector3(resolved.position.x, resolved.position.y, resolved.position.z),
                resolved.yaw, "resolved_" .. tostring(resolved.source), {
                    wanderPackage = resolved.wanderPackage,
                    static = resolved.static,
                }) then
                return
            end
        end
    end



    if context == "materialized" or context == "hostility_cleared" or context == "arrival_finalized" then
        local Audience = require('scripts.ProceduralChatter.Managers.SermonAudience')
        local window = Audience.findWindowForCell(NPCState.currentCellNameForProfile(npc))
        if window then
            Audience.maybeSweep()
            local held = PCIntentStore.getKey(npcId, 'attend')
            if held or Audience.tryJoinArrival(npc) then return end
        end
    end


    if SittingGlobal.isAssigned(npcId) then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (sitting assigned)", tostring(npc.recordId))
        return
    end

    if arrivalOptions and arrivalOptions.startWander then
        local package = arrivalOptions.wanderPackage
        if type(package) ~= 'table' and arrivalOptions.static then
            package = { type = 'Wander', distance = 0, duration = 0,
                idle = WanderPackage.copyIdle(), isRepeat = true }
        end
        if type(package) == 'table' then PCIntentStore.set(npcId, 'scheduleWander', package) end
        npc:sendEvent('PC_StartWander', {
            wanderPackage = arrivalOptions.wanderPackage, static = arrivalOptions.static,
        })
        return
    end





    local homeCell = NPCState.loadNativeOrigin(npc, getEffective())
    if NPCState.nativeOriginMatchesCurrent(homeCell, npc) then
        PCLog.debug("[PostArrivalCoordinator] RESTORE native wander for %s (native cell %s)",
            tostring(npc.recordId), tostring(homeCell))


        npc:sendEvent("PC_StartWander", {})
        return
    end





    if anchorStillness then
        PCLog.debug("[PostArrivalCoordinator] SKIP %s (anchor stillness holds)", tostring(npc.recordId))
        npc:sendEvent("PC_StartWander", {})
        return
    end
    PCLog.debug("[PostArrivalCoordinator] SEND PC_StartWander to %s", tostring(npc.recordId))
    local wanderRadius = getEffective().wanderRadius
    if getEffective().idleAnchors == false and tonumber(wanderRadius) then

        PCIntentStore.set(npcId, "scheduleWander", { type = "Wander", distance = tonumber(wanderRadius),
            duration = 5 * 3600, idle = WanderPackage.copyIdle(), isRepeat = true })
        npc:sendEvent("PC_StartWander", {})
    elseif tonumber(wanderRadius) and tonumber(wanderRadius) >= 0 then
        npc:sendEvent("PC_StartWander", { distance = tonumber(wanderRadius) })
    else
        npc:sendEvent("PC_StartWander", {})
    end
end





function PostArrivalCoordinator.finishArrival(npc, opts)
    if Block.isBlocked(npc.id) or NPCState.isHostile(npc.id) then return end
    PCIntentStore.clearKey(npc.id, 'scheduleWander')
    if opts and opts.startWander then
        PostArrivalCoordinator.evaluate(npc, 'arrival_finalized', opts)
        Endings.ended(npc.id, "arrived")
    end
    npc:sendEvent('PC_HTNIntentDirty', { reason = 'schedule_arrival_finalized' })
end



function PostArrivalCoordinator.queueArrivalWalkForSermon(npc, pos, yaw)
    if not (npc and pos) then return false end
    local target = vectorFromArray(pos)
    if not target then return false end
    return queueProfileArrivalWalk(npc, target, yaw, "sermon_attendance")
end

function PostArrivalCoordinator.onRandomArrivalSampleResolved(ev)
    if not ev or not ev.requestId then return end
    local pending = pendingRandomArrivalRequests[ev.requestId]
    if not pending then return end
    pendingRandomArrivalRequests[ev.requestId] = nil

    if not NPCState.endScheduleHandoff(pending.npcId, ev.requestId) then return end
    if ScheduleUtils.nowSeconds() - pending.createdAt >= 10 then
        Endings.ended(pending.npcId, "arrived")
        return
    end
    local npc = ScheduleUtils.findNpcById(pending.npcId)
    if not ScheduleUtils.isValidNpc(npc) or Block.isBlocked(pending.npcId)
        or not ScheduleUtils.sameCellIdentity(pending.cellKey, NPCState.currentCellNameForProfile(npc)) then return end
    if NPCState.isInTransit(pending.npcId) or NPCState.scheduleMovementIntent(pending.npcId) then return end

    local pos = vectorFromArray(ev.sampledPosition or ev.position)
    if pos and queueProfileArrivalWalk(npc, pos, pending.yaw, "profile_random_arrival") then return end
    PostArrivalCoordinator.evaluate(npc, "profile_random_arrival_failed")
    Endings.ended(npc.id, "arrived")
end





function PostArrivalCoordinator.expirePendingArrivalSamples(now)
    for requestId, pending in pairs(pendingRandomArrivalRequests) do
        if now - pending.createdAt >= 10 then
            pendingRandomArrivalRequests[requestId] = nil
            if NPCState.endScheduleHandoff(pending.npcId, requestId) then
                Endings.ended(pending.npcId, "arrived")
            end
        end
    end
end

function PostArrivalCoordinator.resetRuntimeState()
    pendingRandomArrivalRequests = {}

end

return PostArrivalCoordinator
