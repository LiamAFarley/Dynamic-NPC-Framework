



























local core = require("openmw.core")
local world = require("openmw.world")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local FurnitureBakeQueue = {}


FurnitureBakeQueue.PRIORITY_DEMAND = "demand"
FurnitureBakeQueue.PRIORITY_PROACTIVE = "proactive"

local PRIORITY_RANK = {
    proactive = 1,
    demand = 2,
}
local DEFAULT_PRIORITY = FurnitureBakeQueue.PRIORITY_PROACTIVE





local REQUEST_TIMEOUT_SECONDS = 30



local REJECT_COOLDOWN_SECONDS = 180

local pending = {}
local byIdentity = {}
local inFlight = nil
local cooldowns = {}
local nextBatchSeq = 0
local nextSeq = 0
local wholeSentFor = nil

local stats = {
    requested = 0,
    deduped = 0,
    upgraded = 0,
    cooldownRejected = 0,
    popped = 0,
    batchesSent = 0,
    batchesCompleted = 0,
    batchesFailed = 0,
    batchesCancelled = 0,
    pendingCancelled = 0,
    staleDropped = 0,
    timeouts = 0,
    itemsCompleted = 0,
    itemsStored = 0,
    itemsRejectedRows = 0,
    itemsFailed = 0,
    truncatedCells = 0,
}

local priorityStats = {
    demand = { requested = 0, popped = 0, completed = 0, stored = 0, failed = 0 },
    proactive = { requested = 0, popped = 0, completed = 0, stored = 0, failed = 0 },
}

local latency = {
    queuedToSentSum = 0, queuedToSentCount = 0, queuedToSentMax = 0,
    batchSum = 0, batchCount = 0, batchMax = 0,
    itemSum = 0, itemCount = 0, itemMax = 0,
}

local lastBatch = nil
local countersEnabled = SpatialCounters.isEnabled

local function count(name, units)
    if countersEnabled() then SpatialCounters.add("spatialBakeQueue." .. name, units) end
end

local function observe(name, ms)
    if countersEnabled() then SpatialCounters.observe("spatialBakeQueue." .. name, ms) end
end

local function normalizePriority(priority)
    if priority == FurnitureBakeQueue.PRIORITY_DEMAND then
        return FurnitureBakeQueue.PRIORITY_DEMAND
    end
    return DEFAULT_PRIORITY
end









function FurnitureBakeQueue.descriptorIdentity(descriptor)
    if type(descriptor) ~= "table" then return nil, "invalid_descriptor" end
    local cellKey = SpatialIdentity.normalizeCellKey(descriptor.cellKey)
    if not cellKey then return nil, "invalid_cell_key" end
    if descriptor.objectId == nil or tostring(descriptor.objectId) == "" then
        return nil, "missing_object_id"
    end
    local interaction = descriptor.interaction
    if interaction == "workSpot" then
        return SpatialIdentity.workSpotObjectKey(cellKey, descriptor.objectId)
    end
    if interaction ~= "sit" and interaction ~= "sleep" then
        return nil, "invalid_interaction"
    end
    local slotIndex = tonumber(descriptor.slotIndex) or 1
    if slotIndex < 1 then return nil, "invalid_slot_index" end
    if type(descriptor.profileId) ~= "string" then return nil, "invalid_profile_id" end
    if interaction == "sleep" then
        return FurnitureBakeCodec.bedIdentity(cellKey, descriptor.objectId, "sleep",
            descriptor.profileId, slotIndex, descriptor.targetHash)
    end
    return FurnitureBakeCodec.seatIdentity(cellKey, descriptor.objectId, "sit",
        descriptor.profileId, slotIndex, descriptor.targetHash)
end

local KIND_BY_INTERACTION = { sit = "seat", sleep = "bed", workSpot = "workSpot" }

local function descriptorPlacementKey(identity, interaction)
    return SpatialIdentity.entryKey(KIND_BY_INTERACTION[interaction] or "seat", identity)
end





local function sweepCooldowns(now)
    for identity, reasons in pairs(cooldowns) do
        local live = false
        for reason, expiresAt in pairs(reasons) do
            if now >= expiresAt then
                reasons[reason] = nil
            else
                live = true
            end
        end
        if not live then cooldowns[identity] = nil end
    end
end

local function cooldownReasonFor(identity, now)
    local reasons = cooldowns[identity]
    if not reasons then return nil end
    local active = nil
    for reason, expiresAt in pairs(reasons) do
        if now >= expiresAt then
            reasons[reason] = nil
        else
            active = active or reason
        end
    end
    if next(reasons) == nil then cooldowns[identity] = nil end
    return active
end

local function addCooldown(identity, reason, now)
    if identity == nil or reason == nil or reason == "" then return end
    local reasons = cooldowns[identity]
    if not reasons then
        reasons = {}
        cooldowns[identity] = reasons
    end
    reasons[tostring(reason)] = (now or core.getRealTime()) + REJECT_COOLDOWN_SECONDS
end









function FurnitureBakeQueue.request(descriptor, priority)
    local identity, identityErr = FurnitureBakeQueue.descriptorIdentity(descriptor)
    if not identity then return nil, identityErr end
    priority = normalizePriority(priority)
    local now = core.getRealTime()

    local activeReason = cooldownReasonFor(identity, now)
    if activeReason then
        stats.cooldownRejected = stats.cooldownRejected + 1
        count("cooldownRejected")
        return nil, "cooldown", activeReason
    end

    local existing = byIdentity[identity]
    if existing then
        stats.deduped = stats.deduped + 1
        count("deduped")
        if PRIORITY_RANK[priority] > PRIORITY_RANK[existing.priority] then
            existing.priority = priority
            stats.upgraded = stats.upgraded + 1
            count("upgraded")
        end
        existing.descriptor = descriptor
        return { queued = false, duplicate = true, depth = #pending, priority = existing.priority }
    end

    nextSeq = nextSeq + 1
    local entry = {
        identity = identity,
        placementKey = descriptorPlacementKey(identity, descriptor.interaction),
        descriptor = descriptor,
        priority = priority,
        queuedAtReal = now,
        seq = nextSeq,
    }
    pending[#pending + 1] = entry
    byIdentity[identity] = entry
    stats.requested = stats.requested + 1
    priorityStats[priority].requested = priorityStats[priority].requested + 1
    count("requested")
    count("requested." .. priority)
    return { queued = true, duplicate = false, depth = #pending, priority = priority }
end



function FurnitureBakeQueue.onBakeAgain(data)
    for _, descriptor in ipairs(data.descriptors) do
        cooldowns[FurnitureBakeQueue.descriptorIdentity(descriptor)] = nil
        FurnitureBakeQueue.request(descriptor)
    end
end



function FurnitureBakeQueue.cancelForCell(cellKey)
    local normalized = SpatialIdentity.normalizeCellKey(cellKey)
    if not normalized then return nil, "invalid_cell_key" end
    local removed = 0
    for i = #pending, 1, -1 do
        local entry = pending[i]
        if SpatialIdentity.normalizeCellKey(entry.descriptor.cellKey) == normalized then
            byIdentity[entry.identity] = nil
            table.remove(pending, i)
            removed = removed + 1
        end
    end
    if removed > 0 then
        stats.pendingCancelled = stats.pendingCancelled + removed
        count("cancelled.pending", removed)
    end
    if wholeSentFor == normalized then wholeSentFor = nil end
    local inFlightCancelled = false
    if inFlight and inFlight.cellKey == normalized then
        inFlight = nil
        inFlightCancelled = true
        stats.batchesCancelled = stats.batchesCancelled + 1
        count("cancelled.inFlight")
    end
    return { cancelled = removed, inFlightCancelled = inFlightCancelled, depth = #pending }
end


function FurnitureBakeQueue.depth()
    return #pending
end


function FurnitureBakeQueue.hasInFlight()
    return inFlight ~= nil
end


function FurnitureBakeQueue.busyFor(cellKey)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if inFlight and inFlight.cellKey == key then return true end
    for i = 1, #pending do
        if SpatialIdentity.normalizeCellKey(pending[i].descriptor.cellKey) == key then return true end
    end
    return false
end





local function averageItemMs()
    if latency.itemCount == 0 then return nil end
    return latency.itemSum / latency.itemCount
end





function FurnitureBakeQueue.popBatch(opts)
    if inFlight then return nil, "batch_in_flight" end
    opts = opts or {}
    local cellFilter = opts.cellKey ~= nil and SpatialIdentity.normalizeCellKey(opts.cellKey) or nil

    local selected = {}
    for i = 1, #pending do
        local entry = pending[i]
        if not cellFilter or SpatialIdentity.normalizeCellKey(entry.descriptor.cellKey) == cellFilter then
            selected[#selected + 1] = entry
        end
    end
    if #selected == 0 then return nil, "empty" end
    table.sort(selected, function(a, b)
        local ra, rb = PRIORITY_RANK[a.priority], PRIORITY_RANK[b.priority]
        if ra ~= rb then return ra > rb end
        if a.queuedAtReal ~= b.queuedAtReal then return a.queuedAtReal < b.queuedAtReal end
        return a.seq < b.seq
    end)

    if opts.whole then
        local batch, chosen = {}, {}
        local priorities = { demand = 0, proactive = 0 }
        for i = 1, #selected do
            local entry = selected[i]
            batch[i] = entry
            chosen[entry.identity] = true
            priorities[entry.priority] = priorities[entry.priority] + 1
        end
        local taken, meta = FurnitureBakeQueue.takeBatch(batch, chosen, priorities, cellFilter)
        meta.whole = true
        return taken, meta
    end
    local countBudget = tonumber(ScheduleConfig.SPATIAL_BAKE_BUDGET_COUNT) or 0
    if countBudget < 1 then countBudget = 1 end
    local msBudget = tonumber(ScheduleConfig.SPATIAL_BAKE_BUDGET_MS) or 0
    local perItem = averageItemMs()
    if msBudget > 0 and perItem and perItem > 0 then
        local msCap = math.floor(msBudget / perItem)
        if msCap < 1 then msCap = 1 end
        if msCap < countBudget then countBudget = msCap end
    end

    local batch = {}
    local chosen = {}
    local priorities = { demand = 0, proactive = 0 }
    for i = 1, #selected do
        if #batch >= countBudget then break end
        local entry = selected[i]
        batch[#batch + 1] = entry
        chosen[entry.identity] = true
        priorities[entry.priority] = priorities[entry.priority] + 1
    end
    if #batch == 0 then return nil, "empty" end
    return FurnitureBakeQueue.takeBatch(batch, chosen, priorities, cellFilter)
end

function FurnitureBakeQueue.takeBatch(batch, chosen, priorities, cellFilter)
    local kept = {}
    for i = 1, #pending do
        if not chosen[pending[i].identity] then kept[#kept + 1] = pending[i] end
    end
    pending = kept
    for i = 1, #batch do
        local entry = batch[i]
        byIdentity[entry.identity] = nil
        priorityStats[entry.priority].popped = priorityStats[entry.priority].popped + 1
        local waited = (core.getRealTime() - entry.queuedAtReal) * 1000
        latency.queuedToSentSum = latency.queuedToSentSum + waited
        latency.queuedToSentCount = latency.queuedToSentCount + 1
        if waited > latency.queuedToSentMax then latency.queuedToSentMax = waited end
    end
    stats.popped = stats.popped + #batch
    count("popped", #batch)
    count("popped." .. (priorities.demand > priorities.proactive and "demand" or "proactive"), #batch)
    return batch, { count = #batch, priorities = priorities, cellKey = cellFilter }
end



function FurnitureBakeQueue.noteBatchSent(batch, meta)
    if type(batch) ~= "table" or #batch == 0 then return nil, "empty_batch" end
    local cellKey = meta and meta.cellKey
    if not cellKey then
        cellKey = SpatialIdentity.normalizeCellKey(batch[1].descriptor.cellKey)
    end
    if not cellKey then return nil, "invalid_cell_key" end
    nextBatchSeq = nextBatchSeq + 1
    local descriptors = {}
    for i = 1, #batch do descriptors[i] = batch[i].descriptor end
    inFlight = {
        batchId = string.format("%s#%d", cellKey, nextBatchSeq),
        cellKey = cellKey,
        count = #batch,
        sentAtReal = core.getRealTime(),
        priorities = (meta and meta.priorities) or { demand = 0, proactive = 0 },
        entryBatch = meta ~= nil and meta.whole == true,
    }
    if meta and meta.whole then wholeSentFor = cellKey end
    stats.batchesSent = stats.batchesSent + 1
    count("batchesSent")



    if stats.firstBatchPriorities == nil then
        stats.firstBatchPriorities = {
            demand = (meta and meta.priorities and meta.priorities.demand) or 0,
            proactive = (meta and meta.priorities and meta.priorities.proactive) or 0,
        }
    end
    return {
        batchId = inFlight.batchId,
        cellKey = inFlight.cellKey,
        descriptors = descriptors,
        count = #batch,
        priorities = inFlight.priorities,
    }
end








function FurnitureBakeQueue.tick(dt, rider)
    local now = core.getRealTime()
    if inFlight then
        if (now - inFlight.sentAtReal) > REQUEST_TIMEOUT_SECONDS then
            PCLog.warn("[FurnitureBakeQueue] batch timed out cell=%s count=%d",
                tostring(inFlight.cellKey), inFlight.count)
            stats.timeouts = stats.timeouts + 1
            count("timeouts")
            if rider then rider.lost(inFlight.batchId) end
            inFlight = nil
        else
            return false
        end
    end
    if #pending == 0 then return false end
    if next(cooldowns) ~= nil then sweepCooldowns(now) end

    local players = world.players
    local player = players and players[1]
    if not player then return false end
    local cell = player.cell
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return false end


    local whole = not cell.isExterior and ScheduleConfig.INTERIOR_BAKE_AT_ENTRY and wholeSentFor ~= cellKey
    local batch, meta = FurnitureBakeQueue.popBatch({ cellKey = cellKey, whole = whole })
    if not batch then return false end
    local sent, sendErr = FurnitureBakeQueue.noteBatchSent(batch, meta)
    if not sent then return false end

    player:sendEvent("PC_SpatialBakeRequest", {
        batchId = sent.batchId,
        cellKey = sent.cellKey,
        descriptors = sent.descriptors,
        entered = whole or nil,
        walks = whole and rider and rider.attach(sent.cellKey, sent.descriptors, sent.batchId) or nil,
    })
    PCLog.debug("[FurnitureBakeQueue] sent batch=%s cell=%s items=%d demand=%d proactive=%d",
        tostring(sent.batchId), tostring(sent.cellKey), sent.count,
        sent.priorities.demand or 0, sent.priorities.proactive or 0)
    lastBatch = {
        batchId = sent.batchId,
        cellKey = sent.cellKey,
        count = sent.count,
        priorities = sent.priorities,
        sentAtReal = now,
        completed = nil,
    }
    return true
end





local function resultPriority(entry, result)
    local priority = result and result.priority
    if PRIORITY_RANK[priority] then return priority end
    local priorities = entry and entry.priorities
    if priorities and (priorities.demand or 0) > 0 and (priorities.proactive or 0) == 0 then
        return "demand"
    end
    return "proactive"
end

local function failResult(entry, result, reason)
    local identity = result and result.identity




    local key = identity or (result and result.placementKey)
    if key then
        addCooldown(key, reason, core.getRealTime())
    end
    stats.itemsFailed = stats.itemsFailed + 1
    local priority = resultPriority(entry, result)
    priorityStats[priority].failed = priorityStats[priority].failed + 1
    count("itemsFailed")
    count("failed." .. tostring(reason))
    PCLog.debug("[FurnitureBakeQueue] item failed key=%s reason=%s",
        tostring(key or "<identity-less>"), tostring(reason))
end

local function completeResult(entry, result, stored)
    stats.itemsCompleted = stats.itemsCompleted + 1
    local priority = resultPriority(entry, result)
    priorityStats[priority].completed = priorityStats[priority].completed + 1
    if stored then priorityStats[priority].stored = priorityStats[priority].stored + 1 end
    count("itemsCompleted")
    local itemMs = tonumber(result.ms)
    if itemMs and itemMs >= 0 then
        latency.itemSum = latency.itemSum + itemMs
        latency.itemCount = latency.itemCount + 1
        if itemMs > latency.itemMax then latency.itemMax = itemMs end
        observe("itemMs", itemMs)
    end
    return true
end



local function processWorkSpotResult(entry, result, solved)
    local payload = result.payload
    local valid, validateErr = FurnitureBakeCodec.validateWorkSpotPayload(payload)
    if not valid then
        failResult(entry, result, "codec:" .. tostring(validateErr))
        return false
    end
    local identity = SpatialIdentity.workSpotObjectKey(payload.cellKey, payload.object.objectId)
    if result.identity ~= nil and tostring(result.identity) ~= identity then
        failResult(entry, result, "identity_mismatch")
        return false
    end
    if SpatialIdentity.normalizeCellKey(payload.cellKey) ~= entry.cellKey then
        failResult(entry, result, "cell_mismatch")
        return false
    end
    solved[#solved + 1] = result
    return false
end


local function storeWorkSpots(entry, solved)
    if #solved == 0 then return 0 end
    local objects = {}
    for i, result in ipairs(solved) do objects[i] = result.payload.object end
    local row, putErr, putDetail = SpatialBakeStore.putWorkSpotObjects(entry.cellKey, objects,
        { source = "proactive", batchId = entry.batchId })
    for _, result in ipairs(solved) do
        if row then
            stats.itemsStored = stats.itemsStored + 1
            count("itemsStored")
            completeResult(entry, result, true)
        else
            failResult(entry, result,
                "put:" .. tostring(putErr) .. (putDetail and (":" .. tostring(putDetail)) or ""))
        end
    end
    if not row then return 0 end
    PCLog.debug("[FurnitureBakeQueue] workSpots cell=%s stored=%d objects=%d",
        entry.cellKey, #solved, #row.canonical.objects)
    return #solved
end




local function processResult(entry, result, solved)
    if type(result) ~= "table" then
        failResult(entry, result, "malformed_result")
        return false
    end
    local status = result.status
    if status ~= "valid" and status ~= "rejected" then
        failResult(entry, result, result.reason or "worker_failed")
        return false
    end
    local payload = result.payload
    local interaction = result.interaction or (payload and payload.interaction)
    if interaction == "workSpot" then return processWorkSpotResult(entry, result, solved) end
    local kind = interaction == "sleep" and "bed" or "seat"
    if kind == "seat" and payload and payload.interaction ~= "sit" then
        failResult(entry, result, "interaction_mismatch")
        return false
    end
    if kind == "bed" and payload and payload.interaction ~= "sleep" then
        failResult(entry, result, "interaction_mismatch")
        return false
    end

    local valid, validateErr
    if kind == "seat" then
        valid, validateErr = FurnitureBakeCodec.validateSeatPayload(payload)
    else
        valid, validateErr = FurnitureBakeCodec.validateBedPayload(payload)
    end
    if not valid then
        failResult(entry, result, "codec:" .. tostring(validateErr))
        return false
    end




    local identity = FurnitureBakeQueue.descriptorIdentity({
        cellKey = payload.cellKey,
        objectId = payload.object.objectId,
        interaction = interaction,
        profileId = payload.profileId,
        slotIndex = payload.slotIndex,
        targetHash = payload.targetHash,
    })
    if not identity then
        failResult(entry, result, "identity_invalid")
        return false
    end
    if result.identity ~= nil and tostring(result.identity) ~= identity then
        failResult(entry, result, "identity_mismatch")
        return false
    end
    if result.placementKey ~= nil
        and tostring(result.placementKey) ~= descriptorPlacementKey(identity, interaction) then
        failResult(entry, result, "placement_key_mismatch")
        return false
    end
    if SpatialIdentity.normalizeCellKey(payload.cellKey) ~= entry.cellKey then
        failResult(entry, result, "cell_mismatch")
        return false
    end

    local writeOpts = {
        cellKey = payload.cellKey,
        objectId = payload.object.objectId,
        interaction = interaction,
        profileId = payload.profileId,
        slotIndex = payload.slotIndex,
        targetHash = payload.targetHash,
        canonical = payload,
        evidence = {
            source = "proactive",
            batchId = entry.batchId,
            priority = resultPriority(entry, result),
        },
        lastValidatedAt = core.getSimulationTime(),
    }
    local row, putErr, putDetail
    if kind == "seat" then
        if status == "rejected" then
            writeOpts.status = "rejected"
            writeOpts.rejectionReason = payload.reason
        end
        row, putErr, putDetail = SpatialBakeStore.putSeat(writeOpts)
    else
        row, putErr, putDetail = SpatialBakeStore.putBed(writeOpts)
    end
    if not row then
        failResult(entry, result,
            "put:" .. tostring(putErr) .. (putDetail and (":" .. tostring(putDetail)) or ""))
        return false
    end
    if status == "rejected" then
        stats.itemsRejectedRows = stats.itemsRejectedRows + 1
        count("itemsRejected")
    else
        stats.itemsStored = stats.itemsStored + 1
        count("itemsStored")
    end

    return completeResult(entry, result, status == "valid")
end






function FurnitureBakeQueue.onBakeResult(data)
    if type(data) ~= "table" or type(data.batchId) ~= "string" then return false end
    local entry = inFlight
    if not entry or entry.batchId ~= data.batchId then
        stats.staleDropped = stats.staleDropped + 1
        count("staleDropped")
        return false
    end
    local players = world.players
    local player = players and players[1]
    local currentCellKey = player and SpatialIdentity.normalizeCellKey(player.cell) or nil
    local dataCellKey = SpatialIdentity.normalizeCellKey(data.cellKey)
    if dataCellKey ~= entry.cellKey
        or (currentCellKey ~= nil and currentCellKey ~= entry.cellKey) then
        stats.staleDropped = stats.staleDropped + 1
        count("staleDropped")
        inFlight = nil
        PCLog.debug("[FurnitureBakeQueue] dropped stale batch=%s batchCell=%s resultCell=%s playerCell=%s",
            tostring(entry.batchId), tostring(entry.cellKey), tostring(dataCellKey), tostring(currentCellKey))
        return true
    end
    inFlight = nil

    local batchMs = (core.getRealTime() - entry.sentAtReal) * 1000
    latency.batchSum = latency.batchSum + batchMs
    latency.batchCount = latency.batchCount + 1
    if batchMs > latency.batchMax then latency.batchMax = batchMs end
    observe("batchMs", batchMs)

    if data.cancelled == true then
        stats.batchesCancelled = stats.batchesCancelled + 1
        count("cancelled.result")
        return true
    end
    if data.ok ~= true then
        stats.batchesFailed = stats.batchesFailed + 1
        count("batchesFailed")
        PCLog.debug("[FurnitureBakeQueue] batch failed batch=%s error=%s",
            tostring(entry.batchId), tostring(data.error))
        return true
    end

    local results = type(data.results) == "table" and data.results or {}
    local completed, solved = 0, {}
    local t = FrameTiming.mark()
    for i = 1, #results do
        if processResult(entry, results[i], solved) then completed = completed + 1 end
    end
    t = FrameTiming.part("bakeResult.seats", t)
    completed = completed + storeWorkSpots(entry, solved)
    FrameTiming.part("bakeResult.workSpots", t)
    if completed < entry.count then
        stats.batchesFailed = stats.batchesFailed + 1
        count("batchesFailed")
    else
        stats.batchesCompleted = stats.batchesCompleted + 1
        count("batchesCompleted")
    end
    lastBatch = {
        batchId = entry.batchId,
        cellKey = entry.cellKey,
        count = entry.count,
        completed = completed,
        priorities = entry.priorities,
        sentAtReal = entry.sentAtReal,
        durationMs = batchMs,
        atReal = core.getRealTime(),
    }
    PCLog.debug("[FurnitureBakeQueue] batch=%s cell=%s items=%d completed=%d",
        tostring(entry.batchId), tostring(entry.cellKey), entry.count, completed)
    return true, entry.entryBatch
end





local function avg(sum, n)
    if n <= 0 then return 0 end
    return sum / n
end



function FurnitureBakeQueue.getQueueStats()
    local pendingByPriority = { demand = 0, proactive = 0 }
    for i = 1, #pending do
        pendingByPriority[pending[i].priority] = pendingByPriority[pending[i].priority] + 1
    end
    local cooldownRows = {}
    local cooldownCount = 0
    local now = core.getRealTime()
    for identity, reasons in pairs(cooldowns) do
        for reason, expiresAt in pairs(reasons) do
            if now < expiresAt then
                cooldownCount = cooldownCount + 1
                if #cooldownRows < 16 then
                    cooldownRows[#cooldownRows + 1] = {
                        identity = identity,
                        reason = reason,
                        remainingSeconds = expiresAt - now,
                    }
                end
            end
        end
    end
    table.sort(cooldownRows, function(a, b) return a.identity < b.identity end)

    return {
        depth = #pending,
        pendingByPriority = pendingByPriority,
        inFlight = inFlight and {
            batchId = inFlight.batchId,
            cellKey = inFlight.cellKey,
            count = inFlight.count,
            ageSeconds = now - inFlight.sentAtReal,
            priorities = inFlight.priorities,
        } or nil,
        stats = stats,
        priority = priorityStats,
        latency = {
            queuedToSentMs = {
                avg = avg(latency.queuedToSentSum, latency.queuedToSentCount),
                max = latency.queuedToSentMax,
                count = latency.queuedToSentCount,
            },
            batchMs = {
                avg = avg(latency.batchSum, latency.batchCount),
                max = latency.batchMax,
                count = latency.batchCount,
            },
            itemMs = {
                avg = avg(latency.itemSum, latency.itemCount),
                max = latency.itemMax,
                count = latency.itemCount,
            },
        },
        budget = {
            count = tonumber(ScheduleConfig.SPATIAL_BAKE_BUDGET_COUNT) or 0,
            ms = tonumber(ScheduleConfig.SPATIAL_BAKE_BUDGET_MS) or 0,
        },
        cooldowns = {
            count = cooldownCount,
            rows = cooldownRows,
        },
        lastBatch = lastBatch,
    }
end



function FurnitureBakeQueue.resetRuntimeState()
    pending = {}
    byIdentity = {}
    inFlight = nil
    cooldowns = {}
    lastBatch = nil
    nextBatchSeq = 0
    nextSeq = 0
    wholeSentFor = nil
    stats = {
        requested = 0, deduped = 0, upgraded = 0, cooldownRejected = 0,
        popped = 0, batchesSent = 0, batchesCompleted = 0, batchesFailed = 0,
        batchesCancelled = 0, pendingCancelled = 0, staleDropped = 0, timeouts = 0,
        itemsCompleted = 0, itemsStored = 0, itemsRejectedRows = 0,
        itemsFailed = 0, truncatedCells = 0,
        firstBatchPriorities = nil,
    }
    priorityStats = {
        demand = { requested = 0, popped = 0, completed = 0, stored = 0, failed = 0 },
        proactive = { requested = 0, popped = 0, completed = 0, stored = 0, failed = 0 },
    }
    latency = {
        queuedToSentSum = 0, queuedToSentCount = 0, queuedToSentMax = 0,
        batchSum = 0, batchCount = 0, batchMax = 0,
        itemSum = 0, itemCount = 0, itemMax = 0,
    }
    return true
end


function FurnitureBakeQueue.reset()
    return FurnitureBakeQueue.resetRuntimeState()
end


function FurnitureBakeQueue.noteTruncatedCell()
    stats.truncatedCells = stats.truncatedCells + 1
    count("truncatedCells")
end

return FurnitureBakeQueue
