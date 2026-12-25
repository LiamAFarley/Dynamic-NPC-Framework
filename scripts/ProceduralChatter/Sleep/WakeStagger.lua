

local core = require('openmw.core')
local Config = require('scripts.ProceduralChatter.Sleep.Config')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Eligibility = require('scripts.ProceduralChatter.Sleep.Eligibility')
local Identity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local Guard = require('scripts.ProceduralChatter.Sleep.SleepPoseGuard')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Log = require('scripts.ProceduralChatter.Shared.PCLog')
local Stagger = {}
local pending, batches, lastStarted = {}, {}, {}

function Stagger.isPending(npcId) return pending[npcId] ~= nil end

function Stagger.smoothUntil(npcId)
    local row = pending[npcId]
    return row and row.opts.smoothUntil
end
function Stagger.cancel(npcId) pending[npcId] = nil end
function Stagger.resetRuntimeState() pending, batches, lastStarted = {}, {}, {} end

local function buildBatch(cell, now)
    local beds, order, offsets = {}, {}, {}
    local largest = 1
    for _, actor in ipairs(Eligibility.collectCellNpcs(cell)) do
        local claim = Intents.getKey(actor.id, 'assignedBed')
        if claim then
            local id = tostring(claim.bedId)
            if not beds[id] then beds[id] = {}; order[#order + 1] = id end
            local peers = beds[id]
            peers[#peers + 1] = { id = actor.id, slot = claim.slotIndex or 1 }
            largest = math.max(largest, #peers)
        end
    end
    table.sort(order)


    local room = math.max(0, Config.WAKE_STAGGER_WINDOW - (largest - 1) * Config.WAKE_STAGGER_BED_GAP)
    for index, id in ipairs(order) do
        local peers = beds[id]
        table.sort(peers, function(a, b)
            if a.slot ~= b.slot then return a.slot < b.slot end
            return tostring(a.id) < tostring(b.id)
        end)
        local start = #order > 1 and (index - 1) * room / (#order - 1) or 0
        for rank, peer in ipairs(peers) do
            offsets[peer.id] = start + (rank - 1) * Config.WAKE_STAGGER_BED_GAP
        end
    end
    return { start = now, offsets = offsets,
        expires = now + math.max(Config.WAKE_STAGGER_WINDOW, (largest - 1) * Config.WAKE_STAGGER_BED_GAP) }
end


function Stagger.enqueue(npc, bed, opts)
    if pending[npc.id] then return end
    local now = core.getSimulationTime()
    local cellKey = Identity.normalizeCellKey(npc.cell)
    local bedKey = cellKey .. '|' .. tostring(bed.bedId)
    local batch = batches[cellKey]
    if not batch or now > batch.expires then
        batch = buildBatch(npc.cell, now)
        batches[cellKey] = batch
    end
    pending[npc.id] = { npc = npc, cellKey = cellKey, bedId = tostring(bed.bedId),
        claimTime = bed.gameTime, bedKey = bedKey, opts = opts or {},
        due = batch.start + (batch.offsets[npc.id] or 0) }
end

local function byDue(a, b)
    if a.row.due ~= b.row.due then return a.row.due < b.row.due end
    return tostring(a.id) < tostring(b.id)
end

local function dispatchDue(cell, dispatch, now)
    local cellKey = Identity.normalizeCellKey(cell)
    local ready = {}
    for npcId, row in pairs(pending) do
        local npc = Utils.resolveActorHandle(row.npc, npcId)
        local bed = Intents.getKey(npcId, 'assignedBed')
        if row.cellKey ~= cellKey or not npc or Identity.normalizeCellKey(npc.cell) ~= row.cellKey
            or not bed or tostring(bed.bedId) ~= row.bedId or bed.gameTime ~= row.claimTime
            or Intents.hasKey(npcId, 'wakeRequest') or Guard.movementOwns(npcId) then
            pending[npcId] = nil
        elseif now >= row.due then
            row.npc = npc
            ready[#ready + 1] = { id = npcId, row = row }
        end
    end
    table.sort(ready, byDue)
    for _, entry in ipairs(ready) do
        local row = entry.row
        local previous = lastStarted[row.bedKey]
        if not previous or now - previous >= Config.WAKE_STAGGER_BED_GAP then
            pending[entry.id] = nil
            lastStarted[row.bedKey] = now
            Log.debug('[SleepManager] stagger wake npc=%s bed=%s simTime=%.3f', tostring(entry.id), row.bedId, now)
            dispatch(entry.id, row.npc, row.opts)
        end
    end
end

function Stagger.tick(cell, dispatch)
    local now = core.getSimulationTime()
    if next(pending) ~= nil then dispatchDue(cell, dispatch, now) end
    for key, time in pairs(lastStarted) do
        if now - time > Config.WAKE_STAGGER_BED_GAP then lastStarted[key] = nil end
    end
    for key, batch in pairs(batches) do
        if now > batch.expires then batches[key] = nil end
    end
end


return Stagger
