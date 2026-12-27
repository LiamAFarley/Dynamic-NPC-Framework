







local core = require('openmw.core')
local util = require('openmw.util')
local storage = require('openmw.storage')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local WorkSpots = require("scripts.ProceduralChatter.Shared.WorkSpots")
local SeatRoutes = require("scripts.ProceduralChatter.Managers.SeatRoutes")
local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local ChooserConfig = require("scripts.ProceduralChatter.Data.Config.ChooserConfig")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local LeanShape = require("scripts.ProceduralChatter.Shared.LeanShape")
local Actor = require('openmw.types').Actor
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local LeanGlobal = {}

local section = storage.globalSection("PC_LeanClaims")

local LEAVE_SECONDS = 15
local COMBAT_EXIT_SECONDS = 2
local SWEEP_SECONDS = 1

local slots = {}
local owners = {}
local tokens = {}
local tokenSeq = 0

local unusable = {}
local UNUSABLE_SPOT_REASONS = { approach_floor = true, lerp_rise = true, lerp_too_long = true }
local sweepAt = 0

local function log(fmt, ...)
    require("scripts.ProceduralChatter.Shared.PCLog").debug("[LeanGlobal] " .. fmt, ...)
end

LeanGlobal.slotKey = LeanShape.slotKey

local function publish(key, npcId)
    section:set(key, npcId)
end


function LeanGlobal.claimOf(slotKey)
    return slots[slotKey]
end


function LeanGlobal.slotOf(npcId)
    return owners[tostring(npcId)]
end


function LeanGlobal.holdOf(npcId)
    return PCIntentStore.getKey(npcId, "leanHold")
end


function LeanGlobal.isSettled(npcId)
    return PCIntentStore.field(npcId, "leanHold", "phase") == "settled"
end







local fallbackGeometry = nil

local function copyPoint(p)
    if p == nil then return nil end
    local out = {}
    for k, v in pairs(p) do out[k] = v end
    return out
end



local function leanGeometry(objects, specs, cellKey, sxy, sz, heights)
    local groups = {}
    if not heights and specs and #specs > 0 then heights = LeanShape.heightSet(specs) end
    for _, object in ipairs(objects) do
        if LeanShape.objectMatches(object.recordId, specs) then
            local spots = {}
            for index, spot in ipairs(object.spots) do
                local height = LeanShape.height((spot.top - spot.floor) / sz, specs, heights)
                if height then
                    local shape = LeanShape.place(spot, sxy)
                    spots[#spots + 1] = { key = LeanShape.slotKey(cellKey, object.objectId, index), index = index,
                        height = height, feet = shape.feet, approach = shape.approach, yaw = spot.yaw,
                        top = spot.top, floor = spot.floor, x = spot.x, y = spot.y }
                end
            end
            groups[#groups + 1] = { objectId = object.objectId, recordId = object.recordId,
                position = copyPoint(object.position), yaw = object.yaw, scale = object.scale, spots = spots }
        end
    end
    return groups
end




local function keptGeometry(npc, specs, objects, source, cellKey, sxy, sz)
    local size
    if source.access and objects ~= nil and objects == source.access.workObjects then
        local CellAccess = require("scripts.ProceduralChatter.Chooser.CellAccess")
        size = CellAccess.sizeEntry(CellAccess.geometry(source.access, source.sequenceRevision), sxy, sz)
    elseif objects == nil then
        local status, epoch, version
        objects, status, epoch, version = WorkSpots.objectsWithRevision(npc.cell)
        if type(objects) ~= "table" then return false, objects end
        local kept = fallbackGeometry
        if not (kept and kept.cellKey == cellKey and kept.objects == objects and kept.epoch == epoch
            and kept.version == version and kept.sequenceRevision == source.sequenceRevision) then
            kept = { cellKey = cellKey, objects = objects, epoch = epoch, version = version,
                sequenceRevision = source.sequenceRevision, sizes = {} }
            fallbackGeometry = kept
        end
        local byZ = kept.sizes[sxy]
        if not byZ then
            byZ = {}
            kept.sizes[sxy] = byZ
        end
        size = byZ[sz]
        if not size then
            size = { lean = {} }
            byZ[sz] = size
        end
    else
        return nil, objects
    end
    local fitKey = source.fitKey or LeanShape.fitKey(specs)
    local entry = size.lean[fitKey]
    if not (entry and entry.cellKey == cellKey and entry.objects == objects) then
        entry = { cellKey = cellKey, objects = objects, groups = leanGeometry(objects, specs, cellKey, sxy, sz, source.heights) }
        size.lean[fitKey] = entry
    end
    return entry.groups, objects
end



function LeanGlobal.warmGeometry(npc, specs, objects, source)
    if not (npc and npc.cell) or npc.cell.isExterior then return end
    keptGeometry(npc, specs, objects, source, SpatialIdentity.normalizeCellKey(npc.cell), source.sxy, source.sz)
end

local function inReach(pos, feet, floor)
    local dx, dy, dz = feet.x - pos.x, feet.y - pos.y, math.abs(floor - pos.z)
    local score = math.sqrt(dx * dx + dy * dy) + dz * dz * ScheduleConfig.LEAN_Z_SQUARE_SCALE
    if score < ScheduleConfig.LEAN_SCAN_DISTANCE then return score end
end


function LeanGlobal.hasSpot(context, chain, objects, sxy, sz)
    local npc = context.npc
    if not npc.cell or npc.cell.isExterior then return false end
    local cellKey = SpatialIdentity.normalizeCellKey(npc.cell)
    objects = objects or WorkSpots.objects(npc.cell)
    if type(objects) ~= "table" then return false end
    chain.heights = chain.heights or LeanShape.heightSet(chain.specs)
    context.reachableLeans = context.reachableLeans or {}
    local reachable = context.reachableLeans
    local pos = npc.position
    for _, object in ipairs(objects) do
        if LeanShape.objectMatches(object.recordId, chain.specs)
            and not FurnitureRegistry.isReservedForExternalId(object.objectId)
            and not SeatRoutes.isBlocked(npc.id, object.objectId) then
            for i, spot in ipairs(object.spots) do
                if LeanShape.accepts((spot.top - spot.floor) / sz, chain.heights) then
                    local free = reachable[spot]
                    if free == nil then
                        local key = LeanShape.slotKey(cellKey, object.objectId, i)
                        free = not slots[key] and not unusable[key]
                        if free then
                            local feet = LeanShape.place(spot, sxy).feet
                            free = inReach(pos, feet, spot.floor) ~= nil
                        end
                        reachable[spot] = free
                    end
                    if free then return true end
                end
            end
        end
    end
    return false
end






function LeanGlobal.spotRefsFor(npc, specs, objects, source)
    local t = FrameTiming.mark()
    local list = {}
    if not (npc and npc.cell) or npc.cell.isExterior then return list end
    local cellKey = SpatialIdentity.normalizeCellKey(npc.cell)
    local sxy, sz = source and source.sxy, source and source.sz
    if sxy == nil then sxy, sz = SurfaceFit.bodyScale(npc) end
    local groups = nil
    local tPart = FrameTiming.mark()
    if source then groups, objects = keptGeometry(npc, specs, objects, source, cellKey, sxy, sz) end
    if groups == false then return list end
    if not groups then
        objects = objects or WorkSpots.objects(npc.cell)
        if type(objects) ~= "table" then return list end
        groups = leanGeometry(objects, specs, cellKey, sxy, sz)
    end
    tPart = FrameTiming.part("lean.geometry", tPart)
    if WorkCounters.on then WorkCounters.add("lean.spotsFor", #objects) end
    local pos = npc.position
    for _, group in ipairs(groups) do
        if not FurnitureRegistry.isReservedForExternalId(group.objectId)
            and not SeatRoutes.isBlocked(npc.id, group.objectId) then
            for _, spot in ipairs(group.spots) do
                if not slots[spot.key] and not unusable[spot.key] then
                    local score = inReach(pos, spot.feet, spot.floor)
                    if score then
                        list[#list + 1] = { slotKey = spot.key, cellKey = cellKey, score = score, spot = spot,
                            group = group }
                    end
                end
            end
        end
    end
    tPart = FrameTiming.part("lean.scan", tPart)
    table.sort(list, function(a, b)
        if a.score ~= b.score then return a.score < b.score end
        return a.slotKey < b.slotKey
    end)
    FrameTiming.part("lean.sort", tPart)
    if WorkCounters.on then WorkCounters.add("lean.inRange", #list) end
    FrameTiming.part("lean.spotsFor", t)
    return list
end

local POINTS = { feet = true, approach = true, objectPos = true, edge = true }





function LeanGlobal.copySpot(spot)
    local ref = spot.spot
    if ref then
        local group = spot.group
        return {
            slotKey = spot.slotKey, cellKey = spot.cellKey, objectId = group.objectId, recordId = group.recordId,
            spotIndex = ref.index, feet = copyPoint(ref.feet), approach = copyPoint(ref.approach), yaw = ref.yaw,
            height = ref.height, score = spot.score, top = ref.top, floor = ref.floor, edge = { x = ref.x, y = ref.y },
            objectPos = copyPoint(group.position), objectYaw = group.yaw, objectScale = group.scale,
        }
    end
    local out = {}
    for k, v in pairs(spot) do
        if POINTS[k] then
            out[k] = copyPoint(v)
        elseif type(v) ~= "table" then
            out[k] = v
        end
    end
    return out
end


function LeanGlobal.spotsFor(npc, specs, objects, source)
    local list = LeanGlobal.spotRefsFor(npc, specs, objects, source)
    for i, ref in ipairs(list) do list[i] = LeanGlobal.copySpot(ref) end
    return list
end


function LeanGlobal.retainGeometry(keep)
    if fallbackGeometry and not (keep and SpatialIdentity.inNeighbourhood(fallbackGeometry.cellKey, keep)) then
        fallbackGeometry = nil
    end
end


function LeanGlobal.ownSpot(npc, specs)
    local hold = PCIntentStore.getKey(npc.id, "leanHold")
    if not (hold and hold.phase == "settled") then return nil end
    if not LeanShape.objectMatches(hold.recordId, specs) then return nil end
    local _, sz = SurfaceFit.bodyScale(npc)
    if not LeanShape.heightFits(hold.height, specs, (hold.top - hold.floor) / sz) then
        return nil
    end
    return { slotKey = hold.slotKey, cellKey = hold.cellKey, objectId = hold.objectId, spotIndex = hold.spotIndex,
        recordId = hold.recordId, feet = hold.feet, approach = hold.approach, yaw = hold.yaw, height = hold.height,
        adopt = true, token = hold.token }
end







function LeanGlobal.claim(npcId, spot, owner)
    local id = tostring(npcId)
    local key = spot and spot.slotKey
    if not key then return nil, "bad_spot" end
    if Block.isBlocked(id) then return nil, "foreign_control" end

    spot = LeanGlobal.copySpot(spot)
    if FurnitureRegistry.isReservedForExternalId(spot.objectId) then return nil, "external_reservation" end
    local held = slots[key]
    if held then return nil, held.npcId == id and "already_holds_spot" or "spot_taken" end
    if owners[id] then return nil, "holds_other_spot" end
    tokenSeq = tokenSeq + 1
    local token = string.format("lean:%s:%.3f:%d", id, core.getSimulationTime(), tokenSeq)
    owner = owner or {}
    slots[key] = { token = token, npcId = id, runId = owner.runId, roleId = owner.roleId, spot = spot }
    owners[id] = key
    tokens[token] = key
    publish(key, id)
    return token
end

local function slotByToken(token)
    local key = tokens[token]
    return key, slots[key]
end


function LeanGlobal.release(token, reason)
    local key, held = slotByToken(token)
    if not key then return false end
    slots[key] = nil
    tokens[token] = nil
    if owners[held.npcId] == key then owners[held.npcId] = nil end
    publish(key, nil)
    log("released npc=%s slot=%s reason=%s", held.npcId, key, tostring(reason))
    return true
end





local function dirty(npcId)
    local actor = Utils.resolveActorHandle(nil, npcId)
    if actor and Utils.isObjValid(actor) then actor:sendEvent("PC_HTNIntentDirty", { key = "leanHold" }) end
end

local function copy(hold)
    local out = {}
    for k, v in pairs(hold) do out[k] = v end
    return out
end

local function clearLabel(npcId)
    if NPCState.get(npcId) == "leaning" then NPCState.clear(npcId) end
end



local function finish(npcId, hold, reason)
    LeanGlobal.release(hold.token, reason)
    PCIntentStore.clearKey(npcId, "leanHold")
    clearLabel(npcId)
    dirty(npcId)
    return hold
end

local function replySetup(hold, npcId, ok, reason)
    if hold and hold.setup then
        require("scripts.ProceduralChatter.Managers.PoseSetup").reply(hold.setup, npcId, ok, reason)
    end
end



function LeanGlobal.activate(npcId, token, opts)
    local key, held = slotByToken(token)
    if not key or held.npcId ~= tostring(npcId) then return false, "claim_missing" end
    if Block.isBlocked(npcId) then return false, "foreign_control" end
    if PCIntentStore.getKey(npcId, "assignedSeat") then return false, "seated" end
    opts = opts or {}
    local spot = held.spot
    held.active = true
    held.runId, held.roleId = opts.runId or held.runId, opts.roleId or held.roleId
    PCIntentStore.set(npcId, "leanHold", {
        token = token, slotKey = key, cellKey = spot.cellKey, objectId = spot.objectId, recordId = spot.recordId,
        spotIndex = spot.spotIndex, feet = copyPoint(spot.feet), approach = copyPoint(spot.approach), yaw = spot.yaw,
        height = spot.height, top = spot.top, floor = spot.floor, edge = copyPoint(spot.edge),
        objectPos = copyPoint(spot.objectPos), objectYaw = spot.objectYaw, objectScale = spot.objectScale,
        phase = "approach", runId = held.runId, roleId = held.roleId,
        setup = opts.setup, createdAt = core.getSimulationTime(),
    })
    dirty(npcId)
    return true
end




function LeanGlobal.requestLeave(npcId, opts)
    opts = opts or {}
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if not hold then return false, "not_leaning" end
    if not opts.instant and require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding() then


        finish(npcId, hold, opts.reason or "wait")
        replySetup(hold, npcId, hold.phase ~= "approach", "wait")
        if opts.setup then require("scripts.ProceduralChatter.Managers.PoseSetup").reply(opts.setup, npcId, true, "wait") end
        return true
    end
    if hold.phase == "leave" and not opts.setup and not opts.instant then return true end
    if hold.phase == "approach" then

        finish(npcId, hold, opts.reason or "leave_during_approach")
        replySetup(hold, npcId, false, "lean_left_before_settled")
        if opts.setup then require("scripts.ProceduralChatter.Managers.PoseSetup").reply(opts.setup, npcId, true, "not_leaning") end
        return true
    end
    local leaving = copy(hold)
    if hold.phase ~= "leave" then
        tokenSeq = tokenSeq + 1
        leaving.phase = "leave"
        leaving.leave = { reason = opts.reason or "leave", requestToken = tokenSeq, instant = opts.instant == true,
            deadline = core.getSimulationTime() + (opts.instant and COMBAT_EXIT_SECONDS or LEAVE_SECONDS) }
    elseif opts.instant then
        leaving.leave = copy(hold.leave)
        tokenSeq = tokenSeq + 1
        leaving.leave.requestToken = tokenSeq
        leaving.leave.instant = true
        leaving.leave.deadline = core.getSimulationTime() + COMBAT_EXIT_SECONDS
    end
    if opts.setup then leaving.setup = opts.setup end
    PCIntentStore.set(npcId, "leanHold", leaving)
    dirty(npcId)
    return true
end


function LeanGlobal.endRested(npcId)
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if not (hold and hold.phase == "settled" and hold.restSince) or hold.runId or hold.setup
        or core.getSimulationTime() - hold.restSince < ChooserConfig.LEAN_REST_SECONDS then
        return false
    end
    return LeanGlobal.requestLeave(npcId, { reason = "rested" })
end



function LeanGlobal.drop(npcId, reason, endingRunId)
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if hold then
        finish(npcId, hold, reason)
        local runId = hold.runId or (hold.setup and hold.setup.runId)
        if runId then
            if runId ~= endingRunId then
                require("scripts.ProceduralChatter.Managers.SequenceManager").cancelRun(runId, reason, npcId)
            end
        else
            replySetup(hold, npcId, false, reason)
        end
        return true
    end
    local key = owners[tostring(npcId)]
    if key then LeanGlobal.release(slots[key].token, reason) end
    return false
end



function LeanGlobal.bind(npcId, token, owner)
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if not (hold and hold.token == token and hold.phase == "settled") or hold.runId then
        return nil, "lean_not_own"
    end
    local _, held = slotByToken(token)
    if not held then return nil, "claim_missing" end
    held.runId, held.roleId = owner.runId, owner.roleId
    local bound = copy(hold)
    bound.runId, bound.roleId = owner.runId, owner.roleId
    PCIntentStore.setSilent(npcId, "leanHold", bound)
    return token
end




function LeanGlobal.unbind(npcId, returnAnchor, runId)
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if not hold then return end
    local key, held = slotByToken(hold.token)
    if held then held.runId, held.roleId = nil, nil end
    if hold.runId or hold.roleId or hold.setup or runId then
        local free = copy(hold)
        free.runId, free.roleId, free.setup = nil, nil, nil
        if runId then
            free.returnAnchor, free.lastRunId = returnAnchor, runId
            free.restSince = core.getSimulationTime()
        end
        PCIntentStore.setSilent(npcId, "leanHold", free)
    end
    return key
end




function LeanGlobal.onRunEnded(run, finished)
    for _, participant in pairs(run.participants or {}) do
        local npcId = participant.npcId
        local hold = PCIntentStore.getKey(npcId, "leanHold")
        if hold and tostring(hold.runId) == tostring(run.runId) then
            if hold.phase == "settled" and finished then
                LeanGlobal.unbind(npcId, run.teardownAnchors and run.teardownAnchors[hold.roleId], run.runId)
            elseif hold.phase == "settled" then
                LeanGlobal.requestLeave(npcId, { reason = "run_canceled" })
                LeanGlobal.unbind(npcId)
            elseif hold.phase == "approach" then
                finish(npcId, hold, "run_ended_during_approach")
            else
                LeanGlobal.unbind(npcId)
            end
        end
    end
    for _, participant in pairs(run.participants or {}) do
        local key = owners[tostring(participant.npcId)]
        local held = key and slots[key]
        if held and tostring(held.runId) == tostring(run.runId) and not held.active then
            LeanGlobal.release(held.token, "run_ended")
        end
    end
end


function LeanGlobal.onRoleReleased(run, npcId)
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if hold and tostring(hold.runId) == tostring(run.runId) and hold.phase == "settled" then
        LeanGlobal.unbind(npcId, run.teardownAnchors and run.teardownAnchors[hold.roleId], run.runId)
    end
end







function LeanGlobal.setupStep(row, owner)
    if row.op == "lean" then
        return LeanGlobal.activate(row.npcId, row.leanToken,
            { runId = owner.runId, roleId = owner.roleId, setup = owner })
    end
    if not PCIntentStore.getKey(row.npcId, "leanHold") then
        require("scripts.ProceduralChatter.Managers.PoseSetup").reply(owner, row.npcId, true, "not_leaning")
        return true
    end
    return LeanGlobal.requestLeave(row.npcId, { reason = "setup", setup = owner })
end


function LeanGlobal.cancelSetup(row, runId, roleId)
    if row.op == "unlean" then

        local hold = PCIntentStore.getKey(row.npcId, "leanHold")
        if hold and hold.setup and hold.setup.runId == runId and hold.setup.roleId == roleId
            and hold.setup.generation == row.generation then
            local free = copy(hold)
            free.setup = nil
            PCIntentStore.setSilent(row.npcId, "leanHold", free)
        end
        return
    end
    if row.op ~= "lean" or not row.leanToken then return end
    local hold = PCIntentStore.getKey(row.npcId, "leanHold")
    if hold and hold.token == row.leanToken then
        if hold.phase == "approach" then
            finish(row.npcId, hold, "setup_canceled")
        else
            LeanGlobal.unbind(row.npcId)
        end
        return
    end
    LeanGlobal.release(row.leanToken, "setup_canceled")
end





local function matching(ev)
    local hold = PCIntentStore.getKey(ev.npcId, "leanHold")
    if not (hold and ev.token and hold.token == ev.token) then return nil end
    return hold
end

local function matchesLeave(hold, ev)
    if hold.phase ~= "leave" then return false end
    if hold.leave.instant then return ev.operation == "combat" end
    return ev.operation == "leave" and ev.requestToken == hold.leave.requestToken
end

function LeanGlobal.onCompleted(ev)
    local hold = matching(ev)
    if not hold then return end
    local npcId = ev.npcId
    if ev.reason == "applied" and hold.phase == "approach" then
        local settled = copy(hold)
        settled.phase = "settled"
        settled.entry = ev.entry or hold.approach
        settled.setup = nil
        PCIntentStore.setSilent(npcId, "leanHold", settled)
        local label = NPCState.get(npcId)
        if label ~= "sequence" then NPCState.set(npcId, "leaning") end
        log("leaning npc=%s slot=%s height=%s", tostring(npcId), tostring(hold.slotKey), tostring(hold.height))
        replySetup(hold, npcId, true, "leaning")
        if not (hold.runId or hold.setup) then
            require("scripts.ProceduralChatter.Chooser.Endings").ended(npcId, "leaned")
        end
    elseif ev.reason == "left" and matchesLeave(hold, ev) then
        finish(npcId, hold, "left")
        replySetup(hold, npcId, true, "left")
        if hold.leave.reason == "rested" and not hold.setup then
            require("scripts.ProceduralChatter.Managers.SequenceManager").writeLeanReturn(npcId, hold)
        end
        if not hold.setup then require("scripts.ProceduralChatter.Chooser.Endings").ended(npcId, "lean_left") end
    end
end

function LeanGlobal.onFailed(ev)
    local hold = matching(ev)
    if not hold then return end
    if hold.phase == "leave" then
        if not matchesLeave(hold, ev) then return end
    elseif ev.operation ~= "hold" then
        return
    end
    local npcId = ev.npcId
    log("lean failed npc=%s phase=%s reason=%s", tostring(npcId), tostring(hold.phase), tostring(ev.reason))
    if hold.phase == "approach" and UNUSABLE_SPOT_REASONS[ev.reason] then


        unusable[hold.slotKey] = ev.reason
    elseif hold.phase == "approach" and ev.reason == "approach_unreachable" then

        SeatRoutes.block(npcId, hold.objectId)
    end
    finish(npcId, hold, ev.reason or "failed")
    if hold.phase == "leave" then

        replySetup(hold, npcId, true, ev.reason)
    else
        replySetup(hold, npcId, false, ev.reason)
        if hold.runId and not hold.setup then
            require("scripts.ProceduralChatter.Managers.SequenceManager").cancelRun(hold.runId, "lean_lost")
        end
    end
    if not (hold.runId or hold.setup) then

        if hold.phase ~= "leave" and hold.lastRunId then
            require("scripts.ProceduralChatter.Managers.SequenceManager").writeLeanReturn(npcId, hold)
        end
        require("scripts.ProceduralChatter.Chooser.Endings").ended(npcId, "lean_lost")
    end
end



local function canApplyPose(actor, ev)
    local hold = matching(ev)
    return hold and actor.enabled and not Actor.isDead(actor)
        and NPCState.currentCellNameForProfile(actor) == hold.cellKey
        and ((hold.phase == "approach" and ev.operation == "hold") or matchesLeave(hold, ev))
end

function LeanGlobal.onPoseApply(ev)
    if not (ev and ev.npcId and ev.position) then return end
    local actor = Utils.resolveActorHandle(ev.npc, ev.npcId)
    if not (actor and Utils.isObjValid(actor)) then return end
    local function ack(placed, ok)
        placed:sendEvent("PC_LeanPoseApplied", { token = ev.token, operation = ev.operation,
            requestToken = ev.requestToken, finalId = ev.finalId, ok = ok })
    end
    if not canApplyPose(actor, ev) then
        if ev.final then ack(actor, false) end
        return
    end
    local pos = util.vector3(ev.position.x, ev.position.y, ev.position.z)
    local rotation = util.transform.rotateZ(tonumber(ev.yaw) or 0)
    if not ev.final then
        Utils.tryTeleport(actor, actor.cell, pos, { rotation = rotation, onGround = false })
        return
    end
    local status = require('scripts.ProceduralChatter.Shared.TeleportRollover').place(actor, actor.cell, pos,
        { rotation = rotation, onGround = false }, {
            label = 'leanPose',
            canApply = function(current) return canApplyPose(current, ev) end,
            onLanded = function(placed) ack(placed, true) end,
            onAbandoned = function()
                local current = Utils.resolveActorHandle(actor, ev.npcId)
                if current then ack(current, false) end
            end,
        })
    if status == 'failed' then ack(actor, false) end
end








function LeanGlobal.onHostility(npcId, exitToken)
    local hold = PCIntentStore.getKey(npcId, "leanHold")
    if not hold then return end
    if hold.token ~= exitToken then
        LeanGlobal.drop(npcId, "hostility")
        return
    end
    if hold.phase ~= "approach" then
        LeanGlobal.requestLeave(npcId, { reason = "combat", instant = true })
        return
    end
    tokenSeq = tokenSeq + 1
    local leaving = copy(hold)
    leaving.phase, leaving.setup = "leave", nil
    leaving.leave = { reason = "combat", requestToken = tokenSeq, instant = true,
        deadline = core.getSimulationTime() + COMBAT_EXIT_SECONDS }
    PCIntentStore.set(npcId, "leanHold", leaving)
    replySetup(hold, npcId, false, "hostility")
    dirty(npcId)
end



local SUCCESSORS = {
    scheduleDeparture = true, journeyWalk = true, pendingTransitionWalk = true, pendingArrivalWalk = true,
    pendingExteriorTravel = true, assignedBed = true, floorSleep = true, convPartner = true, attend = true,
    assignedSeat = true,
}

local function onOwnerWrite(key)
    return function(npcId, value)
        if value == nil then return end
        local hold = PCIntentStore.getKey(npcId, "leanHold")
        if not hold then return end
        if type(value) == "table" and (value.teleport == true or value.skipWalk == true) then
            LeanGlobal.drop(npcId, key .. "_placed")
            return
        end
        if key == "convPartner" and hold.runId then


            require("scripts.ProceduralChatter.Managers.SequenceManager").cancelForNpc(npcId, "conversation_successor")
            return
        end
        if (key == "assignedBed" or key == "floorSleep") and hold.runId then
            require("scripts.ProceduralChatter.Managers.SequenceManager").cancelRun(hold.runId, "sleep_successor", npcId)
            return
        end
        if hold.phase == "leave" then return end
        if key == "assignedSeat" and type(value) == "table" and value.setup then return end
        LeanGlobal.requestLeave(npcId, { reason = key })
    end
end

for key in pairs(SUCCESSORS) do PCIntentStore.observe(key, onOwnerWrite(key)) end


PCIntentStore.observe("leanHold", function(npcId, value)
    if value ~= nil then return end
    local key = owners[tostring(npcId)]
    local held = key and slots[key]
    if held and held.active then
        LeanGlobal.release(held.token, "intent_cleared")
        clearLabel(npcId)
        if held.runId then
            require("scripts.ProceduralChatter.Managers.SequenceManager").cancelRun(held.runId, "lean_cleared", npcId)
        end
    end
end)



function LeanGlobal.update(now)
    if now < sweepAt then return end
    sweepAt = now + SWEEP_SECONDS
    for id, key in pairs(owners) do
        local hold = PCIntentStore.getKey(id, "leanHold")
        local held = slots[key]
        if not hold and held and held.active then
            LeanGlobal.release(held.token, "intent_gone")
        elseif hold then
            local actor = Utils.resolveActorHandle(nil, id)
            local gone = not (actor and Utils.isObjValid(actor)) or not actor.enabled
                or Actor.isDead(actor)
                or NPCState.currentCellNameForProfile(actor) ~= hold.cellKey
            if gone then
                LeanGlobal.drop(id, "actor_moved_or_gone")
            elseif hold.phase == "leave" and now > (hold.leave and hold.leave.deadline or now) then
                finish(id, hold, "leave_deadline")
                replySetup(hold, id, true, "leave_deadline")
                if not hold.setup then require("scripts.ProceduralChatter.Chooser.Endings").ended(id, "lean_left") end
            end
        end
    end
end

function LeanGlobal.reconcileAfterWait()
    for id in pairs(owners) do
        local hold = PCIntentStore.getKey(id, "leanHold")
        if hold and hold.phase == "settled" then
            local actor = Utils.resolveActorHandle(nil, id)
            if not (actor and Utils.isObjValid(actor) and actor.enabled and not Actor.isDead(actor)
                and NPCState.currentCellNameForProfile(actor) == hold.cellKey
                and LeanShape.atFeet(actor.position, hold.feet)) then
                LeanGlobal.onFailed({ npcId = id, token = hold.token, operation = "hold", reason = "wait_displaced" })
            end
        end
    end
end





function LeanGlobal.resetRuntimeState()
    slots, owners, tokens, tokenSeq, sweepAt, unusable = {}, {}, {}, 0, 0, {}
    fallbackGeometry = nil
    for key in pairs(section:asTable()) do section:set(key, nil) end
end

local function restoreClaim(npcId, spot, token, owner)
    local key = spot.slotKey
    local held = slots[key]
    if held or owners[tostring(npcId)] or tokens[token] then return false end
    slots[key] = { token = token, npcId = tostring(npcId), runId = owner.runId, roleId = owner.roleId,
        spot = LeanGlobal.copySpot(spot), active = spot.phase ~= nil }
    owners[tostring(npcId)] = key
    tokens[token] = key
    publish(key, tostring(npcId))
    return true
end



function LeanGlobal.rebuild()
    LeanGlobal.resetRuntimeState()
    local json = require("scripts.ProceduralChatter.lib.json")
    local holds = {}
    for key, raw in pairs(storage.globalSection('PC_HTN_Assignments'):asTable()) do
        local npcId = tostring(key):match("^(.-)|leanHold$")
        if npcId and type(raw) == "string" and raw ~= "" then
            holds[#holds + 1] = { npcId = npcId, hold = json.decode(raw) }
        end
    end
    table.sort(holds, function(a, b)
        local sa, sb = a.hold.phase == "settled", b.hold.phase == "settled"
        if sa ~= sb then return sa end
        local ca, cb = tonumber(a.hold.createdAt) or 0, tonumber(b.hold.createdAt) or 0
        if ca ~= cb then return ca < cb end
        return a.npcId < b.npcId
    end)
    for _, row in ipairs(holds) do
        local hold = row.hold
        if hold.phase == "leave" and hold.leave.instant then
            PCIntentStore.clearKey(row.npcId, "leanHold")
        elseif not restoreClaim(row.npcId, hold, hold.token, hold) then
            PCIntentStore.clearKey(row.npcId, "leanHold")
            log("load: lean slot %s already held; dropped npc=%s", tostring(hold.slotKey), row.npcId)
        end
    end
    local runs = require("scripts.ProceduralChatter.Sequences.SequenceRunStore").list()
    table.sort(runs, function(a, b)
        local sa, sb = tonumber(a.startedAt) or 0, tonumber(b.startedAt) or 0
        if sa ~= sb then return sa < sb end
        return tostring(a.runId) < tostring(b.runId)
    end)

    for _, run in ipairs(runs) do
        for roleId, pose in pairs(run.poses or {}) do
            local lean = pose.lean
            local participant = run.participants and run.participants[roleId]
            local row = run.awaitingPose and run.awaitingPose[roleId]
            if row and row.next == "lean" and lean and lean.token and participant and not lean.adopt
                and not PCIntentStore.getKey(participant.npcId, "leanHold") then
                restoreClaim(participant.npcId, lean, lean.token, { runId = run.runId, roleId = roleId })
            end
        end
    end
end

return LeanGlobal
