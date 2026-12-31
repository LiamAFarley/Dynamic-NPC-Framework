
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")



local core                 = require('openmw.core')
local world                = require('openmw.world')
local types                = require('openmw.types')
local util                 = require('openmw.util')
local async                = require('openmw.async')

local Config               = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local NPCState             = require('scripts.ProceduralChatter.State.NPCState')
local SittingGlobal        = require('scripts.ProceduralChatter.Managers.SittingGlobal')
local PCIntentStore        = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Utils                = require('scripts.ProceduralChatter.Shared.Utils')
local PCLog                = require('scripts.ProceduralChatter.Shared.PCLog')
local CellIdentity         = require('scripts.ProceduralChatter.Shared.CellIdentity')
local MadeActors           = require('scripts.ProceduralChatter.Shared.MadeActors')

local ScheduleUtils        = {}

local function positionComponent(pos, name, index)
    if not pos then return nil end
    return pos[name] or pos[index]
end





function ScheduleUtils.positionToTable(pos)
    local x = tonumber(positionComponent(pos, "x", 1))
    local y = tonumber(positionComponent(pos, "y", 2))
    local z = tonumber(positionComponent(pos, "z", 3))
    if not (x and y and z) then return nil end
    return { x = x, y = y, z = z }
end



local ESTIMATED_WALK_SPEED = Config.SCHEDULE_ARRIVAL_ETA_SPEED or Config.ESTIMATED_WALK_SPEED or 230
local TEARDOWN_BUFFER      = 5.0



local function dbg(fmt, ...)
    PCLog.debug("[Relocator] " .. fmt, ...)
end
ScheduleUtils.dbg = dbg

function ScheduleUtils.nowSeconds()
    return core.getSimulationTime()
end

















function ScheduleUtils.parseExteriorGridIdentity(value)
    if type(value) ~= "string" then return nil, nil end
    local xs, ys = value:match("^%s*[Ee][Xx][Tt][Ee][Rr][Ii][Oo][Rr]:%s*(%-?%d+)%s*,%s*(%-?%d+)%s*$")
    if not xs or not ys then return nil, nil end
    local gx, gy = tonumber(xs), tonumber(ys)
    if gx == nil or gy == nil then return nil, nil end
    return gx, gy
end



function ScheduleUtils.exteriorGridIdentity(value)
    local gx, gy = ScheduleUtils.parseExteriorGridIdentity(value)
    if gx == nil then return nil end
    return string.format("Exterior: %d, %d", gx, gy)
end

ScheduleUtils.cellIdentity = CellIdentity.key




function ScheduleUtils.canonicalIdentityString(value)
    if type(value) ~= "string" or value == "" then return nil end
    return ScheduleUtils.exteriorGridIdentity(value) or value
end

ScheduleUtils.sameCellIdentity = CellIdentity.same



function ScheduleUtils.isAdjacentExteriorIdentity(a, b)
    local ax, ay = ScheduleUtils.parseExteriorGridIdentity(a)
    local bx, by = ScheduleUtils.parseExteriorGridIdentity(b)
    if not ax or not bx then return false end
    local dx = math.abs(ax - bx)
    local dy = math.abs(ay - by)
    return dx <= 1 and dy <= 1 and not (dx == 0 and dy == 0)
end








function ScheduleUtils.estimateRoute(npc, dest, finalPos, doorSnapshotOrExit)
    if not npc or not dest then return { distance = 0, seconds = 0 } end
    local totalDist = 0
    local currentPos = npc.position
    local npcIsInterior = (npc.cell ~= nil and not npc.cell.isExterior)

    local preDoorPos, preExtDoorPos = nil, nil
    local doorSnapshot = nil
    if type(doorSnapshotOrExit) == "table" then
        if doorSnapshotOrExit.doorPos ~= nil or doorSnapshotOrExit.exteriorDoorPos ~= nil then
            preDoorPos = doorSnapshotOrExit.doorPos
            preExtDoorPos = doorSnapshotOrExit.exteriorDoorPos
        elseif doorSnapshotOrExit.cellId ~= nil or doorSnapshotOrExit.descriptors ~= nil then
            doorSnapshot = doorSnapshotOrExit
        end
    end

    if npcIsInterior then
        local doorPos = preDoorPos
        if not doorPos then
            local DestRes = require("scripts.ProceduralChatter.Schedule.DestinationResolver")
            doorPos = DestRes.findExitDoor(npc, doorSnapshot)
        end
        if doorPos then
            totalDist = totalDist + (currentPos - doorPos):length()
        end
    elseif dest.doorExteriorPos or preExtDoorPos then
        totalDist = totalDist + (currentPos - (dest.doorExteriorPos or preExtDoorPos)):length()
    elseif dest.isReturn and finalPos then


        totalDist = totalDist + (currentPos - finalPos):length()
    end

    local time = totalDist / ESTIMATED_WALK_SPEED
    if npcIsInterior then time = time + TEARDOWN_BUFFER end

    return {
        distance = math.max(0, totalDist),
        seconds = math.max(0, time),
    }
end


function ScheduleUtils.safeSetEnabled(npc, value)
    if npc and Block.isBlocked(npc.id) then return false end

    if not npc or not npc:isValid() or (value and npc.count == 0) then
        dbg("safeSetEnabled refused for npc=" .. tostring(npc and npc.id))
        return false
    end
    npc.enabled = value
    require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').markEnabled(npc, value)
    return true
end






ScheduleUtils.SAFE_TELEPORT_RESET = { preserveSchedule = true, resetHTN = true, reason = "safeTeleport" }



function ScheduleUtils.safeTeleport(npc, cellName, pos, opts, owner)
    if npc and Block.isBlocked(npc.id) then return false end
    local npcId = npc and npc.id


    local cell, meta = Utils.normalizeTeleportCell(cellName)
    if meta.missing then return false end
    if not (owner and owner.keepReset) then
        npc:sendEvent("PC_ClearMovementState", ScheduleUtils.SAFE_TELEPORT_RESET)
    end
    core.sendGlobalEvent("PC_SetBusy", { npc = npc, npcId = npc.id, busy = false })

    require('scripts.ProceduralChatter.Managers.TeleportQueue').drop(npcId)
    local result, err = require('scripts.ProceduralChatter.Shared.TeleportRollover').place(npc, cell, pos, opts, {
        label = 'safeTeleport', onLanded = owner and owner.onLanded, onAbandoned = owner and owner.onAbandoned,
    })
    if result == 'failed' then
        dbg("safeTeleport error for npc=" .. tostring(npcId) .. ": " .. tostring(err))
        return false
    end
    return true, result == 'deferred' and 'deferred' or nil
end

function ScheduleUtils.playerIsInCell(cellName)
    local target = ScheduleUtils.canonicalIdentityString(cellName)
    if not target then return false end
    local player = world.players[1]
    local playerIdentity = player and ScheduleUtils.cellIdentity(player.cell) or nil
    return playerIdentity ~= nil
        and string.lower(playerIdentity) == string.lower(target)
end


function ScheduleUtils.isValidNpc(npc)
    if not npc then return false end
    return Utils.isObjValid(npc)
end

local doorSoundCooldowns = {}

function ScheduleUtils.playDoorSound(door)
    if not Config.ENABLE_DOOR_SOUNDS then return end
    if not door then return end
    if not Utils.isObjValid(door) then return end

    local doorId = door.id
    if doorSoundCooldowns[doorId] then return end

    local doorRec = types.Door.record(door)
    if not (doorRec and doorRec.openSound and doorRec.openSound ~= '') then return end

    core.sound.playSound3d(doorRec.openSound, door)
    doorSoundCooldowns[doorId] = true

    async:newUnsavableSimulationTimer(Config.DOOR_SOUND_COOLDOWN, function()
        doorSoundCooldowns[doorId] = nil
    end)

    dbg("Door sound '%s' played for door: %s", doorRec.openSound, tostring(doorId))
end

function ScheduleUtils.findDoorNearPos(cell, pos)
    if not cell or not pos then return nil end
    local tWalk = FrameTiming.mark()
    local all = cell:getAll(types.Door)
    FrameTiming.part("walk.ScheduleUtils.findDoorNearPos", tWalk)
    if not all then return nil end
    if WorkCounters.on then WorkCounters.walk("ScheduleUtils.findDoorNearPos", cell, "Door", #all) end

    local bestDoor = nil
    local bestDist = 200
    for _, obj in ipairs(all) do
        local dist = (obj.position - pos):length()
        if dist < bestDist then
            bestDist = dist
            bestDoor = obj
        end
    end
    return bestDoor
end

function ScheduleUtils.isExteriorReturnCell(cellName, exteriorCellName)
    if not cellName or cellName == "" then return true end
    if exteriorCellName and exteriorCellName ~= "" then
        return string.lower(cellName) == string.lower(exteriorCellName)
    end
    return false
end


function ScheduleUtils.findActorByFormId(id)
    if id:match("^0x%x+$") then
        local obj = world.getObjectByFormId("FormId:" .. id)
        return obj and obj:isValid() and types.Actor.objectIsInstance(obj) and obj or nil
    end
    local made = MadeActors.find(id)
    if made then return made end
    for _, actor in ipairs(world.activeActors) do
        if actor.id == id then return actor end
    end
    return nil
end













function ScheduleUtils.findNpcByFormId(npcId)
    if type(npcId) == "string" and npcId:sub(1, 1) == "@" then
        local made = MadeActors.find(npcId)
        return made and types.NPC.objectIsInstance(made) and made or nil
    end
    if type(npcId) ~= "string" or #npcId > 10 or not npcId:match("^0x%x+$") then
        return nil
    end
    local obj = world.getObjectByFormId("FormId:" .. npcId)
    if not obj or not obj:isValid() then return nil end
    if not types.NPC.objectIsInstance(obj) then return nil end
    if obj.id ~= npcId then return nil end
    dbg("findNpcByFormId npc=%s FOUND", tostring(npcId))
    return obj
end


function ScheduleUtils.findNpcById(npcId)
    if not npcId then return nil end



    local direct = ScheduleUtils.findNpcByFormId(npcId)
    if direct then return direct end

    local actors = world.activeActors
    if actors then
        for _, actor in ipairs(actors) do
            if actor.id == npcId and types.NPC.objectIsInstance(actor) then
                dbg("findNpcById npc=%s FOUND in activeActors", tostring(npcId))
                return actor
            end
        end
    end



    dbg("findNpcById npc=%s NOT FOUND", tostring(npcId))
    return nil
end




function ScheduleUtils.findActiveNpcById(npcId)
    if not npcId then return nil end
    local actors = world.activeActors
    if actors then
        for _, actor in ipairs(actors) do
            if actor.id == npcId and types.NPC.objectIsInstance(actor) then
                dbg("findActiveNpcById npc=%s FOUND", tostring(npcId))
                return actor
            end
        end
    end
    dbg("findActiveNpcById npc=%s NOT FOUND", tostring(npcId))
    return nil
end



function ScheduleUtils.arrivalYaw(dest)
    if not dest then return nil end
    if dest.isReturn then
        if not dest.doorInsideRot then return nil end
        local fwd = dest.doorInsideRot * util.vector3(0, 1, 0)
        return math.atan2(fwd.x, fwd.y)
    end
    return tonumber(dest.finalYaw)
end






function ScheduleUtils.deliverPendingArrivalWalk(npcId, actor, entry, targetPos, targetSource)
    if Block.isBlocked(npcId) then return false end
    if not npcId then return false end
    actor = actor or ScheduleUtils.findNpcById(npcId)
    if not ScheduleUtils.isValidNpc(actor) then return false end

    local dest = entry and (entry.dest or entry) or nil
    local target = targetPos or (dest and dest.finalPos)
    local tx = tonumber(positionComponent(target, "x", 1))
    local ty = tonumber(positionComponent(target, "y", 2))
    local tz = tonumber(positionComponent(target, "z", 3))
    if not (tx and ty and tz) then return false end
    local targetVector = util.vector3(tx, ty, tz)
    local targetTable = ScheduleUtils.positionToTable(targetVector)

    local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
    local source = targetSource or "schedule_final_pos"
    local createdAt = ScheduleUtils.nowSeconds()
    local yaw = ScheduleUtils.arrivalYaw(dest)
    local moduleName = entry and entry.moduleName
        or (dest and dest.isReturn and "return_to_origin" or nil)
    RelocatorState.arrivingNpcs[npcId] = {
        moduleName = moduleName,
        targetPos = targetVector,
        yaw = yaw,
        createdAt = createdAt,
        targetSource = source,
        wanderPackage = dest and dest.wanderPackage or nil,
        static = dest and dest.static or nil,
        _pcArrivalId = entry and entry._pcArrivalId or nil,
        _pcArrivalEpoch = entry and entry._pcArrivalEpoch or nil,
        _pcRecordId = entry and (entry._pcRecordId or entry.recordId) or nil,
        _pcOperationId = entry and (entry._pcOperationId or entry.operationId) or nil,
        _pcAdmissionMode = entry and entry._pcAdmissionMode or nil,
    }

    local changed = PCIntentStore.set(npcId, "pendingArrivalWalk", {
        slotPos = targetTable,
        yaw = yaw,
        createdAt = createdAt,
        source = source,
        moduleName = moduleName,
        wanderPackage = dest and dest.wanderPackage or nil,
        static = dest and dest.static or nil,
    })
    if not changed and not PCIntentStore.hasKey(npcId, "pendingArrivalWalk") then
        RelocatorState.arrivingNpcs[npcId] = nil
        return false
    end
    if changed then
        actor:sendEvent("PC_HTNIntentDirty", { key = "pendingArrivalWalk" })
    end
    dbg("queued pendingArrivalWalk npc=%s source=%s changed=%s", tostring(npcId),
        tostring(source), tostring(changed))
    return true
end

function ScheduleUtils.finalizeInstantArrival(npcId, actor, pending)
    if not pending then return false end
    actor = actor or ScheduleUtils.findNpcById(npcId)
    if not ScheduleUtils.isValidNpc(actor) then return false end

    if pending.dest and pending.dest.destCellName
        and actor.cell
        and not ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(actor.cell),
            pending.dest.destCellName) then


        return false
    end

    local enabled = ScheduleUtils.safeSetEnabled(actor, true)
    if not enabled then return false end

    local Scheduler = ScheduleUtils.getScheduler()
    local assignment = Scheduler.getAssignment(npcId) or nil
    if pending.dest and assignment and assignment.dest
        and not ScheduleUtils.sameCellIdentity(assignment.dest.destCellName,
            pending.dest.destCellName) then


        dbg("finalizeInstantArrival stale destination npc=%s pending='%s' current='%s'",
            tostring(npcId), tostring(pending.dest.destCellName),
            tostring(assignment.dest.destCellName))
        return true
    end
    if pending.moduleName and pending.dest and not Scheduler.getAssignment(npcId) then
        Scheduler.registerAssignment(npcId, pending.moduleName, pending.dest, actor)
    end
    if pending.dest and pending.dest.finalPos
        and not pending.dest.isReturn
        and ScheduleUtils.deliverPendingArrivalWalk(npcId, actor, pending,
            pending.dest.finalPos, "schedule_final_pos") then
        dbg("finalized instant arrival with authored walk npc=%s", tostring(npcId))
        return true
    end
    Scheduler.onArrivedDoor({ npc = actor, moduleName = pending.moduleName })
    dbg("finalized instant arrival npc=%s", tostring(npcId))
    return true
end



function ScheduleUtils.anchorToExterior(npc)
    local isInterior = npc.cell ~= nil and not npc.cell.isExterior
    if not isInterior then return true end

    local originCell, originPos, originRot = NPCState.loadNativeOrigin(npc)
    if originCell and originCell ~= "" and originPos then
        local npcId = npc.id
        local tpOk = ScheduleUtils.safeTeleport(npc, originCell, originPos, { rotation = originRot })
        if tpOk then
            dbg("anchorToExterior: moved npc=%s to exterior cell='%s'",
                tostring(npcId), originCell)
            return true
        else
            dbg("anchorToExterior: TELEPORT FAILED npc=%s; trying refresh", tostring(npcId))
            local refreshed = ScheduleUtils.findNpcById(npcId)
            if refreshed then
                tpOk = ScheduleUtils.safeTeleport(refreshed, originCell, originPos, { rotation = originRot })
                if tpOk then
                    dbg("anchorToExterior: refresh teleport OK npc=%s", tostring(npcId))
                    return true
                end
            end
            PCLog.warn("[Relocator] anchorToExterior: ABORT npc=%s still in interior after retry",
                tostring(npcId))
            return false
        end
    else
        dbg("anchorToExterior: no origin data npc=%s", tostring(npc.id))
        return false
    end
end


function ScheduleUtils.clearSittingForRelocation(npc, reason, instant)
    if not npc then return end
    if instant then
        SittingGlobal.forceRelease(npc.id, true)
    else
        SittingGlobal.forceStandForDeparture(npc.id)
    end
end

function ScheduleUtils.clearArrivalHandoffState(state, npcId, npc, reason)
    if not npcId then return end
    if state.arrivingNpcs[npcId] or state.pendingExteriorReturns[npcId]
        or state.pendingInstantArrivals[npcId] then
        dbg("clearing arrival handoff npc=%s reason=%s",
            tostring(npcId), tostring(reason or "unknown"))
    end
    state.arrivingNpcs[npcId] = nil
    state.pendingExteriorReturns[npcId] = nil
    state.pendingInstantArrivals[npcId] = nil
    NPCState.endScheduleHandoff(npcId)

    local s = NPCState.get(npcId)
    if s == "arriving" or s == "returning" or s == "transitioning"
        or s == "traveling_home" then
        NPCState.clear(npcId)
    end

    PCIntentStore.clearScheduleMovementKeys(npcId)
    if ScheduleUtils.isValidNpc(npc) then
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
end

function ScheduleUtils.getScheduler()

    return require("scripts.ProceduralChatter.Schedule.Scheduler")
end

return ScheduleUtils
