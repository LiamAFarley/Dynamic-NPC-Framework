



local Config        = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local ScheduleObservation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local PCLog         = require('scripts.ProceduralChatter.Shared.PCLog')
local ArrivalDiagnostics = require('scripts.ProceduralChatter.Debug.ArrivalDiagnostics')

local AdmissionPacer = {}

local function dbg(fmt, ...)
    PCLog.debug('[AdmissionPacer] ' .. fmt, ...)
end

local function hashString(value)
    local hash = 2166136261
    for i = 1, #value do
        hash = (hash * 16777619 + string.byte(value, i)) % 2147483647
    end
    return hash
end

local function baseDelay(entry)
    local minDelay = tonumber(Config.SCHEDULE_ADMISSION_MIN_DELAY) or 0
    local maxDelay = tonumber(Config.SCHEDULE_ADMISSION_MAX_DELAY) or minDelay
    if maxDelay <= minDelay then return minDelay end
    local key = table.concat({
        tostring(entry.npcId), tostring(entry.blockToken or ''),
        tostring(entry.destinationIdentity or ''),
    }, '|')
    return minDelay + (hashString(key) % 100000) / 100000 * (maxDelay - minDelay)
end

local function sortForChannel(a, b)
    local ad, bd = tonumber(a._baseDelay) or 0, tonumber(b._baseDelay) or 0
    if ad ~= bd then return ad < bd end
    return tostring(a.npcId) < tostring(b.npcId)
end



local function jitterFraction(entry)
    local key = table.concat({
        'jitter', tostring(entry.npcId), tostring(entry.blockToken or ''),
        tostring(entry.destinationIdentity or ''),
    }, '|')
    return (hashString(key) % 100000) / 100000
end

local function rebuildChannel(state, channelKey)
    local pending = {}
    for _, entry in pairs(state.pendingAdmissions) do
        if entry.channelKey == channelKey then
            entry._baseDelay = entry._baseDelay or baseDelay(entry)
            pending[#pending + 1] = entry
        end
    end
    table.sort(pending, sortForChannel)






    local spacing = tonumber(Config.SCHEDULE_ADMISSION_MIN_SPACING) or 0
    local minDelay = tonumber(Config.SCHEDULE_ADMISSION_MIN_DELAY) or 0
    local maxDelay = tonumber(Config.SCHEDULE_ADMISSION_MAX_DELAY) or minDelay
    local span = math.max(0, maxDelay - minDelay)
    local tail = #pending - 1
    local slotWidth = tail > 0 and (span / tail) or 0
    local now = ScheduleUtils.nowSeconds()

    local cursor = nil
    for index, entry in ipairs(pending) do
        if entry.forceInstant then



            entry.readyAt = now
        elseif index == 1 and entry.readyAt == nil then


            entry.readyAt = now
            cursor = now
        else
            local frac = tonumber(entry._jitterFrac)
            if frac == nil then
                frac = 0
                if span > 0 then
                    frac = ((tonumber(entry._baseDelay) or minDelay) - minDelay) / span
                end
            end
            frac = math.max(0, math.min(1, frac))
            local delay = minDelay + frac * span
            if tail > 0 then
                local slot = math.max(0, index - 2)
                delay = minDelay + slot * slotWidth + frac * slotWidth
            end
            local deadline = (tonumber(entry.requestedAt) or now) + delay
            if entry.readyAt ~= nil then
                deadline = math.max(deadline, entry.readyAt)
            end
            if cursor then
                deadline = math.max(deadline, cursor + spacing)
            end
            entry.readyAt = deadline
            cursor = deadline
        end
    end
end



local dirtyChannels = {}

local function markChannelDirty(channelKey)
    if channelKey == nil then return end
    dirtyChannels[channelKey] = true
end

local function flushDirtyChannels(state)
    if next(dirtyChannels) == nil then return end
    local pending = dirtyChannels
    dirtyChannels = {}
    for channelKey in pairs(pending) do
        rebuildChannel(state, channelKey)
    end
end


local doorFree = {}



local function doorTurn(entry, now)
    local door = entry.endpointReturnDest and entry.endpointReturnDest.doorExteriorPos
    if not door then return now end
    local key = string.format('%.0f|%.0f|%.0f', door.x, door.y, door.z)
    if (doorFree[key] or now) > now then return doorFree[key] end
    doorFree[key] = now + Config.SCHEDULE_ADMISSION_MIN_SPACING
    return now
end

function AdmissionPacer.request(state, entry)
    if not state or not entry or not entry.npcId then return 'cancel' end
    if not Config.SCHEDULE_ADMISSION_PACING_ENABLED then return 'immediate' end
    if entry.forceInstant then
        local now = ScheduleUtils.nowSeconds()
        local at = doorTurn(entry, now)
        if at <= now then return 'immediate' end
        entry.forceInstant = false
        entry.requestedAt, entry.readyAt = now, at
        state.pendingAdmissions[entry.npcId] = entry
        dbg('DOOR TURN npc=%s dest=%s readyAt=%.2f', tostring(entry.npcId), tostring(entry.destinationIdentity), at)
        return 'queued'
    end

    local existing = state.pendingAdmissions[entry.npcId]
    if existing
        and existing.destinationIdentity == entry.destinationIdentity
        and tostring(existing.blockToken or '') == tostring(entry.blockToken or '') then
        existing.destination = entry.destination or existing.destination
        dbg('RETAIN npc=%s dest=%s block=%s readyAt=%.2f', tostring(entry.npcId),
            tostring(existing.destinationIdentity), tostring(existing.blockToken),
            tonumber(existing.readyAt) or 0)
        return 'retained'
    end

    state.pendingAdmissions[entry.npcId] = entry
    entry.requestedAt = tonumber(entry.requestedAt) or ScheduleUtils.nowSeconds()
    entry._baseDelay = baseDelay(entry)
    entry._jitterFrac = jitterFraction(entry)
    entry.readyAt = nil
    markChannelDirty(entry.channelKey)
    dbg('QUEUED npc=%s record=%s dest=%s block=%s channel=%s readyAt=%.2f',
        tostring(entry.npcId), tostring(entry.recordId), tostring(entry.destinationIdentity),
        tostring(entry.blockToken), tostring(entry.channelKey), tonumber(entry.readyAt) or 0)
    return 'queued'
end

function AdmissionPacer.cancel(state, npcId, reason)
    if not state or not npcId then return nil end
    local entry = state.pendingAdmissions[npcId]
    if entry then
        state.pendingAdmissions[npcId] = nil
        dbg('CANCEL npc=%s dest=%s reason=%s', tostring(npcId),
            tostring(entry.destinationIdentity), tostring(reason or 'unknown'))
    end
    return entry
end



function AdmissionPacer.prepareForWait(state, cancel)
    local waiting = {}
    for npcId, entry in pairs(state.pendingAdmissions) do
        if ScheduleObservation.isCellLoaded(entry.destinationIdentity) then waiting[#waiting + 1] = npcId end
    end
    for _, npcId in ipairs(waiting) do cancel(npcId, 'wait_reproject') end
end

function AdmissionPacer.update(state, execute)
    if not state or not execute or not Config.SCHEDULE_ADMISSION_PACING_ENABLED then return end

    flushDirtyChannels(state)
    local now = ScheduleUtils.nowSeconds()
    local due = {}
    for _, entry in pairs(state.pendingAdmissions) do
        if tonumber(entry.readyAt) and entry.readyAt <= now then due[#due + 1] = entry end
    end
    table.sort(due, function(a, b)
        if a.readyAt ~= b.readyAt then return a.readyAt < b.readyAt end
        return tostring(a.npcId) < tostring(b.npcId)
    end)

    local budget = math.max(1, math.floor(tonumber(Config.SCHEDULE_ADMISSION_MAX_PER_FRAME) or 1))
    local executed = 0
    for _, entry in ipairs(due) do
        if executed >= budget then break end
        local turn = state.pendingAdmissions[entry.npcId] == entry and doorTurn(entry, now)
        if turn and turn > now then
            entry.readyAt = turn
        elseif turn then
            state.pendingAdmissions[entry.npcId] = nil
            local arrivalId = ArrivalDiagnostics.ensureTrace(entry, entry.npcId,
                entry.recordId, entry.operationId, entry.destinationIdentity,
                entry.admissionMode)
            local dueStart = ArrivalDiagnostics.start()
            dbg('DUE npc=%s dest=%s readyAt=%.2f', tostring(entry.npcId),
                tostring(entry.destinationIdentity), tonumber(entry.readyAt) or 0)
            local result = execute(entry)
            executed = executed + 1
            if result == 'retry' and state.pendingAdmissions[entry.npcId] == nil then
                entry.readyAt = now + 1.0
                state.pendingAdmissions[entry.npcId] = entry
            elseif result ~= 'retry' then
                dbg('EXECUTE npc=%s result=%s', tostring(entry.npcId), tostring(result))
            end
            ArrivalDiagnostics.emit(dueStart, "admission_due",
                result == "retry" and "retry"
                    or (result == "cancel" and "cancelled" or "executed"),
                entry.npcId, entry.recordId, entry.operationId, arrivalId,
                entry.destinationIdentity, entry.admissionMode)
        end
    end
end



function AdmissionPacer.resetRuntimeState()
    dirtyChannels = {}
    doorFree = {}
end

return AdmissionPacer
