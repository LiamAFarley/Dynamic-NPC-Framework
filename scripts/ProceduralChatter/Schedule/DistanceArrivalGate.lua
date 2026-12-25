



local Config        = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local PCLog         = require('scripts.ProceduralChatter.Shared.PCLog')
local DoorChain      = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain')

local DistanceArrivalGate = {}

local function dbg(fmt, ...)
    PCLog.debug('[DistanceArrivalGate] ' .. fmt, ...)
end

local function activeRecord(state, npcId, operationKind)
    if operationKind == 'transition' then return state.activeTransitions[npcId] end
    return state.activeDepartures[npcId]
end

local function recompute(state, destinationIdentity, atTime)
    local gates = {}
    for _, gate in pairs(state.distanceArrivalGates) do
        if ScheduleUtils.sameCellIdentity(gate.destinationIdentity, destinationIdentity) then
            gates[#gates + 1] = gate
        end
    end
    table.sort(gates, function(a, b)
        if a.remainingTravelSeconds ~= b.remainingTravelSeconds then
            return a.remainingTravelSeconds < b.remainingTravelSeconds
        end
        return tostring(a.npcId) < tostring(b.npcId)
    end)

    local now = atTime or ScheduleUtils.nowSeconds()
    local maxHold = tonumber(Config.SCHEDULE_DISTANCE_ARRIVAL_MAX_HOLD) or 20
    local followHold = tonumber(Config.SCHEDULE_DISTANCE_ARRIVAL_FOLLOW_MAX_HOLD) or 90
    local minSpacing = tonumber(Config.SCHEDULE_DISTANCE_ARRIVAL_MIN_SPACING) or 0.5
    local deadlineCursor = nil

    for _, gate in ipairs(gates) do
        local remaining = tonumber(gate.remainingTravelSeconds) or 0
        local rawRemaining = tonumber(gate.rawRemainingTravelSeconds) or remaining
        local isMinimumPending = rawRemaining <= 0 and remaining > 0

        local proposed = math.max(now, math.min(now + math.max(isMinimumPending and 1 or remaining, 0),
            gate.since + (gate.following and followHold or maxHold)))
        if deadlineCursor then
            proposed = math.max(proposed, deadlineCursor + minSpacing)
        end
        gate.readyAt = proposed
        deadlineCursor = proposed
    end
end




local dirtyChannels = {}

local function recomputeOrMark(state, destinationIdentity)
    local key = ScheduleUtils.canonicalIdentityString(destinationIdentity)
    local now = ScheduleUtils.nowSeconds()
    if not key then
        recompute(state, destinationIdentity, now)
        return
    end



    local pending = dirtyChannels[key]
    if pending then
        pending.markedAt = now
    else
        dirtyChannels[key] = { identity = destinationIdentity, markedAt = now }
    end
end

local function flushDirtyChannels(state)
    if next(dirtyChannels) == nil then return end
    local pending = dirtyChannels
    dirtyChannels = {}
    for _, entry in pairs(pending) do
        recompute(state, entry.identity, entry.markedAt)
    end
end

function DistanceArrivalGate.notePlayerCell(state, identity)
    local cells = state.playerCells
    if identity and not ScheduleUtils.sameCellIdentity(cells.current, identity) then
        cells.previous, cells.current = cells.current, identity
    end
end

function DistanceArrivalGate.create(state, npcId, destinationIdentity, operationKind)
    if not state or not npcId or not destinationIdentity
        or not Config.SCHEDULE_DISTANCE_ARRIVAL_ENABLED then return false end
    local live = activeRecord(state, npcId, operationKind)
    local routeStartedAt = live and tonumber(live.routeStartedAt or live.createdAt) or nil
    if not live or not live.operationId or not routeStartedAt then return false end
    local total = tonumber(live.estimatedTravelSeconds or live.arrivalTimer) or 0
    local elapsed = math.max(0, ScheduleUtils.nowSeconds() - routeStartedAt)
    local timed, leg = DoorChain.timeTo(live, destinationIdentity, ScheduleUtils.nowSeconds())
    local rawRemaining = timed or math.max(0, total - elapsed)

    local chainLeg = leg and leg < #live.doorChain and leg or nil

    local following = chainLeg ~= nil and state.playerCells.previous ~= nil
        and ScheduleUtils.sameCellIdentity(live.doorChain[chainLeg].fromCell, state.playerCells.previous)



    local remaining = (live.routeDistance and live.routeDistance > 0)
        and math.max(1, rawRemaining) or rawRemaining
    local old = state.distanceArrivalGates[npcId]
    if old and old.operationId == live.operationId
        and ScheduleUtils.sameCellIdentity(old.destinationIdentity, destinationIdentity) then
        old.remainingTravelSeconds = remaining
        old.rawRemainingTravelSeconds = rawRemaining
        old.chainLeg = chainLeg
        old.following = following
        old.observedAt = ScheduleUtils.nowSeconds()




        recomputeOrMark(state, old.destinationIdentity)
        dbg('RECALCULATED npc=%s op=%s remaining=%.2f readyAt=%.2f', tostring(npcId),
            tostring(old.operationId), remaining, tonumber(old.readyAt) or 0)
        return true
    end
    local gate = {
        npcId = npcId,
        destinationIdentity = ScheduleUtils.canonicalIdentityString(destinationIdentity),
        operationKind = operationKind,
        operationId = live.operationId,
        originalRouteDistance = tonumber(live.routeDistance) or 0,
        estimatedTravelSeconds = total,
        routeStartedAt = routeStartedAt,
        since = ScheduleUtils.nowSeconds(),
        observedAt = ScheduleUtils.nowSeconds(),
        rawRemainingTravelSeconds = rawRemaining,
        remainingTravelSeconds = remaining,
        chainLeg = chainLeg,
        following = following,
        readyAt = nil,
    }
    state.distanceArrivalGates[npcId] = gate
    recomputeOrMark(state, gate.destinationIdentity)
    dbg('CREATED npc=%s op=%s dest=%s distance=%.1f total=%.2f remaining=%.2f readyAt=%.2f',
        tostring(npcId), tostring(gate.operationId), tostring(gate.destinationIdentity),
        gate.originalRouteDistance, gate.estimatedTravelSeconds, gate.remainingTravelSeconds,
        tonumber(gate.readyAt) or 0)
    return true
end

function DistanceArrivalGate.clear(state, npcId, operationId, reason)
    local gate = state and state.distanceArrivalGates[npcId]
    if gate and (operationId == nil or gate.operationId == operationId) then
        state.distanceArrivalGates[npcId] = nil
        recomputeOrMark(state, gate.destinationIdentity)
        dbg('%s npc=%s op=%s reason=%s', reason == 'physical_completion'
            and 'PHYSICAL_COMPLETION' or 'CANCEL', tostring(npcId),
            tostring(gate.operationId), tostring(reason or 'unknown'))
        return gate
    end
    return nil
end

function DistanceArrivalGate.clearAll(state, reason, destinationIdentity)
    if not state then return end
    for npcId, gate in pairs(state.distanceArrivalGates) do
        if not destinationIdentity or ScheduleUtils.sameCellIdentity(gate.destinationIdentity, destinationIdentity) then
            DistanceArrivalGate.clear(state, npcId, nil, reason or 'player_left')
        end
    end
end

function DistanceArrivalGate.onPlayerCellChanged(state, cellIdentity)
    if not state then return end
    for npcId, gate in pairs(state.distanceArrivalGates) do
        if not ScheduleUtils.sameCellIdentity(gate.destinationIdentity, cellIdentity) then
            state.distanceArrivalGates[npcId] = nil
            dbg('PLAYER_LEFT npc=%s op=%s dest=%s', tostring(npcId), tostring(gate.operationId),
                tostring(gate.destinationIdentity))
        end
    end
end

function DistanceArrivalGate.update(state, execute)
    if not state or not execute or not Config.SCHEDULE_DISTANCE_ARRIVAL_ENABLED then return end

    flushDirtyChannels(state)
    local now = ScheduleUtils.nowSeconds()
    local due = {}
    for npcId, gate in pairs(state.distanceArrivalGates) do
        local live = activeRecord(state, npcId, gate.operationKind)
        if not live or live.operationId ~= gate.operationId then
            state.distanceArrivalGates[npcId] = nil
        elseif not ScheduleUtils.playerIsInCell(gate.destinationIdentity) then
            state.distanceArrivalGates[npcId] = nil
            dbg('PLAYER_LEFT npc=%s op=%s dest=%s', tostring(npcId), tostring(gate.operationId),
                tostring(gate.destinationIdentity))
        elseif gate.readyAt and gate.readyAt <= now then
            due[#due + 1] = gate
        end
    end
    table.sort(due, function(a, b)
        if a.readyAt ~= b.readyAt then return a.readyAt < b.readyAt end
        return tostring(a.npcId) < tostring(b.npcId)
    end)
    local budget = math.max(1, math.floor(tonumber(Config.SCHEDULE_DISTANCE_ARRIVAL_MAX_PER_FRAME) or 1))
    local executed = 0
    for _, gate in ipairs(due) do
        if executed >= budget then break end
        if state.distanceArrivalGates[gate.npcId] == gate then
            state.distanceArrivalGates[gate.npcId] = nil
            dbg('ESTIMATE_DUE npc=%s op=%s remaining=%.2f readyAt=%.2f', tostring(gate.npcId),
                tostring(gate.operationId), tonumber(gate.remainingTravelSeconds) or 0,
                tonumber(gate.readyAt) or 0)
            execute(gate)
            executed = executed + 1
        end
    end
end

function DistanceArrivalGate.resetRuntimeState()
    dirtyChannels = {}
end

return DistanceArrivalGate
