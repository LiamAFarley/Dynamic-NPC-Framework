


















local types         = require('openmw.types')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local Config        = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local PCLog         = require('scripts.ProceduralChatter.Shared.PCLog')
local DoorKeys       = require('scripts.ProceduralChatter.Schedule.DoorKeys')
local RelocatorState = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local PCIntentStore = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local SpatialBakeStore = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
local SpatialPlacementResolver = require('scripts.ProceduralChatter.Spatial.SpatialPlacementResolver')

local Chain = {}


Chain.MAX_LEGS = 4

local function preload()
    return require('scripts.ProceduralChatter.Spatial.InteriorPreload')
end

local function legFor(exit, fromCellName)
    local P = preload()
    return {
        door       = exit.door or P.door(exit),
        doorId     = exit.id,
        doorPos    = P.position(exit),
        fromCell   = fromCellName,
        toCell     = P.destName(exit),
        toCellKey  = exit.dest,
        landingPos = P.landing(exit),
        landingRot = P.landingRotation(exit),
        locked     = exit.locked,
        keyId      = exit.key,
    }
end

local function appendLeg(legs, leg)
    local out = {}
    for i = 1, #legs do out[i] = legs[i] end
    out[#out + 1] = leg
    return out
end



local function liveExits(cell)
    local exits = {}
    local tWalk = FrameTiming.mark()
    local doors = cell:getAll(types.Door)
    FrameTiming.part("walk.DoorRouter.Chain.liveExits", tWalk)
    if WorkCounters.on then WorkCounters.walk("DoorRouter.Chain.liveExits", cell, "Door", #doors) end
    for _, door in ipairs(doors) do
        local destCell = types.Door.isTeleport(door) and types.Door.destCell(door) or nil
        local landing = destCell and types.Door.destPosition(door)
        if landing then
            exits[#exits + 1] = {
                id = door.id and tostring(door.id) or nil,
                door = door, _pos = door.position, _landing = landing,
                _rot = types.Door.destRotation(door),
                dest = ScheduleUtils.cellIdentity(destCell),
                ext = destCell.isExterior == true or nil,
                name = destCell.name,
                label = tostring(door.recordId),
            }
        end
    end
    return exits
end

local function exitPassable(actor, exit)
    local door = exit.door or preload().door(exit)
    if door then return DoorKeys.canPass(actor, door) end
    return DoorKeys.canPassRecorded(actor, exit.locked, exit.key)
end



function Chain.findChain(actor, targetCellName)
    local source = actor and actor.cell
    if not source or source.isExterior then return nil, "not_interior" end
    if not targetCellName or targetCellName == "" then return nil, "no_route" end

    local visited = { [ScheduleUtils.cellIdentity(source)] = true }
    local queue = { { name = source.name, key = ScheduleUtils.cellIdentity(source), legs = {} } }
    local head = 1
    local lockedSkips = 0
    local origin = actor.position

    while head <= #queue do
        local node = queue[head]
        head = head + 1
        local exits
        if head == 2 then
            exits = liveExits(source)


            table.sort(exits, function(a, b)
                return (a._pos - origin):length() < (b._pos - origin):length()
            end)
        else
            exits = preload().exitsFor(node.key, "chain") or {}
        end
        for _, exit in ipairs(exits) do
            local destKey = exit.dest
            if not exitPassable(actor, exit) then
                lockedSkips = lockedSkips + 1
                PCLog.debug("[DoorChain] skip locked door=%s %s -> %s npc=%s",
                    tostring(exit.label or exit.id), tostring(node.name), tostring(destKey),
                    tostring(actor.id))
            elseif ScheduleUtils.sameCellIdentity(destKey, targetCellName) then
                local legs = appendLeg(node.legs, legFor(exit, node.name))
                PCLog.debug("[DoorChain] chain npc=%s %s -> %s legs=%d lockedSkips=%d",
                    tostring(actor.id), tostring(source.name), tostring(targetCellName), #legs, lockedSkips)
                return legs
            elseif not exit.ext and not visited[destKey]
                and #node.legs + 1 < Chain.MAX_LEGS then
                visited[destKey] = true
                queue[#queue + 1] = {
                    name = preload().destName(exit),
                    key = destKey,
                    legs = appendLeg(node.legs, legFor(exit, node.name)),
                }
            end
        end
    end
    local reason = lockedSkips > 0 and "locked" or "no_route"
    PCLog.debug("[DoorChain] no chain npc=%s %s -> %s reason=%s lockedSkips=%d",
        tostring(actor.id), tostring(source.name), tostring(targetCellName), reason, lockedSkips)
    return nil, reason
end



local chainCache = {}

local function chainPassable(actor, legs)
    for _, leg in ipairs(legs) do
        if leg.door and not leg.door:isValid() then return false end
        local passable
        if leg.door then
            passable = DoorKeys.canPass(actor, leg.door)
        else
            passable = DoorKeys.canPassRecorded(actor, leg.locked, leg.keyId)
        end
        if not passable then return false end
    end
    return true
end

function Chain.resetRuntimeState()
    chainCache = {}
end


function Chain.chainFor(actor, targetCellName)
    local source = actor and actor.cell
    if not source or source.isExterior then return nil, "not_interior" end
    local targetKey = ScheduleUtils.canonicalIdentityString(targetCellName)
    if not targetKey then return nil, "no_route" end
    local key = string.lower(ScheduleUtils.cellIdentity(source) .. "|" .. targetKey)
    local epoch = SpatialPlacementResolver.currentEpoch()
    local entry = chainCache[key]
    local legs, reason
    if entry and entry.epoch == epoch and chainPassable(actor, entry.legs) then
        legs = entry.legs
    else
        legs, reason = Chain.findChain(actor, targetCellName)
        if legs then chainCache[key] = { legs = legs, epoch = epoch } end
    end
    if legs then
        local doors = {}
        for _, leg in ipairs(legs) do
            if leg.door then doors[#doors + 1] = leg.door end
        end
        DoorKeys.provision(actor, doors)
    end
    return legs, reason
end

local function etaSpeed()
    return tonumber(Config.SCHEDULE_ARRIVAL_ETA_SPEED) or 230
end


function Chain.estimateSeconds(from, to)
    local d = to - from
    local flat = math.sqrt(d.x * d.x + d.y * d.y)
    local climb = math.abs(d.z) * (tonumber(Config.SCHEDULE_CHAIN_CLIMB_FACTOR) or 2)
    return (flat + climb) * (tonumber(Config.SCHEDULE_CHAIN_DETOUR_FACTOR) or 1.3) / etaSpeed()
end




local function cachedWalk(legs, i)
    local entered, onward = legs[i - 1], legs[i]
    return SpatialBakeStore.getDoorWalk(onward.fromCell, entered.doorId, onward.doorId,
        entered.landingPos, onward.doorPos)
end

function Chain.startTimer(record, legs, firstSeconds, startedAt)
    local seconds = { firstSeconds }
    for i = 2, #legs do
        local walked = cachedWalk(legs, i)
        seconds[i] = walked and walked / etaSpeed()
            or Chain.estimateSeconds(legs[i - 1].landingPos, legs[i].doorPos)
    end
    record.legSeconds, record.legIndex, record.legStartedAt = seconds, 1, startedAt
end

function Chain.timerTotal(record)
    if not record.legSeconds then return nil end
    local total = 0
    for _, seconds in ipairs(record.legSeconds) do total = total + seconds end
    return total
end


function Chain.measureLeg(record, distance, now, startPos)
    if not (record.legSeconds and record.legStartedAt) then return end
    local i = tonumber(record.legIndex) or 1
    record.legSeconds[i] = math.max(0, now - record.legStartedAt) + distance / etaSpeed()
    local legs = record.doorChain

    if legs and i > 1 and startPos
        and (startPos - legs[i - 1].landingPos):length() < 64 then
        SpatialBakeStore.putDoorWalk(legs[i].fromCell, legs[i - 1].doorId, legs[i].doorId,
            legs[i - 1].landingPos, legs[i].doorPos, distance)
    end
end



function Chain.timeTo(record, cellIdentity, now)
    local legs, seconds = record and record.doorChain, record and record.legSeconds
    if not (legs and seconds and record.legStartedAt) then return nil end
    local t = record.legStartedAt - now
    for i = tonumber(record.legIndex) or 1, #legs do
        t = t + (seconds[i] or 0)
        if ScheduleUtils.sameCellIdentity(legs[i].toCellKey, cellIdentity) then return math.max(0, t), i end
    end
    return nil
end



function Chain.destForChain(dest, legs)
    local final = legs[#legs]
    local out = {}
    for k, v in pairs(dest) do out[k] = v end
    out.door = final.door
    out.doorInsidePos = final.landingPos
    out.doorInsideRot = final.landingRot or out.doorInsideRot
    out.sourceDoorId = final.doorId
    out.doorChainLegs = #legs
    return out
end





function Chain.enterNextCell(npcId, npc, src, legs, reachedIndex)
    local leg, nextLeg = legs[reachedIndex], legs[reachedIndex + 1]
    ScheduleUtils.playDoorSound(leg.door)
    if not ScheduleUtils.safeTeleport(npc, leg.toCell, leg.landingPos, { rotation = leg.landingRot }) then
        require('scripts.ProceduralChatter.Schedule.Relocator').noWayIn(npcId, npc, src.dest)
        return
    end
    local refreshed = ScheduleUtils.findNpcById(npcId)
    local destIdentity = ScheduleUtils.canonicalIdentityString(src.dest and src.dest.destCellName)
    RelocatorState.activeTransitions[npcId] = {
        npc          = refreshed,
        targetPos    = nextLeg.doorPos,
        dest         = src.dest,
        moduleName   = src.moduleName,
        slotIndex    = src.slotIndex,
        holdUntil    = RelocatorState.gameHoursNow() + RelocatorState.exitHoldFor(npcId, destIdentity),
        arrivalTimer = src.arrivalTimer,
        operationId  = src.operationId,
        handoffReason = src.handoffReason,
        forcedHandoff = src.forcedHandoff,
        lastDoorDistance = src.lastDoorDistance,
        routeDistance = src.routeDistance,
        estimatedTravelSeconds = src.estimatedTravelSeconds or src.arrivalTimer,
        routeStartedAt = src.routeStartedAt or src.createdAt,
        doorChain    = legs,
        legIndex     = reachedIndex + 1,
        legSeconds   = src.legSeconds,
        legStartedAt = src.legSeconds and ScheduleUtils.nowSeconds() or nil,
    }
    PCIntentStore.set(npcId, "pendingTransitionWalk", {
        doorPos = nextLeg.doorPos,
        operationId = src.operationId,
    })
    PCLog.debug("[DoorChain] npc=%s entered '%s' (leg %d/%d) -> walking to door for '%s'",
        tostring(npcId), tostring(leg.toCell), reachedIndex, #legs, tostring(nextLeg.toCell))
    if refreshed then
        ScheduleUtils.safeSetEnabled(refreshed, true)
        refreshed:sendEvent("PC_HTNIntentDirty", {})
    end
end


function Chain.placeAtFinalLanding(npc, legs)
    local final = legs[#legs]
    ScheduleUtils.playDoorSound(final.door)
    PCLog.debug("[DoorChain] npc=%s final landing '%s' door=%s pos=%s",
        tostring(npc and npc.id), tostring(final.toCell), tostring(final.doorId), tostring(final.landingPos))
    return ScheduleUtils.safeTeleport(npc, final.toCell, final.landingPos, { rotation = final.landingRot })
end

return Chain
