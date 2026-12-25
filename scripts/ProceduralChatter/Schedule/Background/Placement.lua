
local util = require('openmw.util')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Identity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local Store = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
local Resolver = require('scripts.ProceduralChatter.Spatial.SpatialPlacementResolver')
local Idle = require('scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator')
local Allocator = require('scripts.ProceduralChatter.Spatial.Idle.IdleAllocator')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Helper = require('scripts.ProceduralChatter.Schedule.modules.ScheduleRelocationHelper')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local Occupancy = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local ProfileResolver = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
local Placement = {}

local function yaw(rotation)
    if not rotation then return nil end
    local f = rotation * util.vector3(0, 1, 0)
    return math.atan2(f.x, f.y)
end

function Placement.destination(npc, snap)
    if snap.cellType == 'interior' and snap.cellName then
        return Identity.normalizeCellKey(snap.cellName)
    end
    if snap.profileOnly and not snap.cellName then
        local home = NPCState.loadNativeOrigin(npc)
        if home and home ~= '' then return Identity.normalizeCellKey(home) end
    end
    local cell, pos = Helper.getExteriorNativeTarget(npc, npc.recordId,
        snap.details and snap.details.exteriorAnchorId)

    if pos and (snap.cellType == 'exterior' or not snap.cellName) then
        if cell and cell ~= '' and not Identity.cellKeyIsExterior(cell)
            and snap.profileOnly then return Identity.normalizeCellKey(cell) end
        return string.format('Exterior: %d, %d', math.floor(pos.x / 8192), math.floor(pos.y / 8192))
    end
    return Identity.normalizeCellKey(snap.exteriorTargetKey or snap.baseExteriorKey)
end

function Placement.anchor(npc, snap, cellKey)
    if Identity.cellKeyIsExterior(cellKey) then
        local _, pos, rot, authored = Helper.getExteriorNativeTarget(npc, npc.recordId,
            snap.details and snap.details.exteriorAnchorId)
        if not pos then return nil end
        local opts = Helper.buildExteriorReturnOptions(authored)
        return { cellKey = cellKey, position = ScheduleUtils.positionToTable(pos), yaw = yaw(rot),
            source = authored and 'json_anchor' or 'native_home',
            static = opts.static, wanderPackage = opts.wanderPackage }
    end
    local result = Idle.resolveCellPosition(npc.id, cellKey,
        { npc = npc, recordId = npc.recordId, existingOnly = true })
    if result then result.cellKey = cellKey end
    return result
end

function Placement.idleSet(cellKey)
    if Identity.cellKeyIsExterior(cellKey) then return nil end
    if not (Config.IDLE_CACHE_READS or Config.IDLE_CACHE_WRITES) then return nil end
    local row = Store.getIdleSet(cellKey)
    return row and row.canonical
end



local function doorRow(npc, cellKey)
    return Resolver.resolveDoorRowInto(cellKey,
        { ScheduleUtils.cellIdentity(npc.cell), NPCState.loadNativeOrigin(npc) })
end

function Placement.door(npc, cellKey, slot)
    local row = doorRow(npc, cellKey)
    return row and Resolver.doorHit(row, 'spread', slot or 1) or nil
end



function Placement.allocate(cellKey, movers)
    local set = Placement.idleSet(cellKey)
    if not set then return {} end
    local ctx = { set = set, bindings = {}, residents = {}, seeds = {} }
    local listed = Store.listRows('binding', cellKey, 10000)
    for _, row in ipairs(listed.rows) do
        local b = row.canonical
        if b and b.purpose == 'idle' and b.owner then ctx.bindings[tostring(b.owner.id)] = b end
    end
    for _, c in ipairs(set.candidates or {}) do
        if c.seedNpcId then ctx.residents[tostring(c.seedNpcId)] = true end
    end
    for _, move in ipairs(movers) do
        local id = move.id
        local npc = Registry.resolve(id)
        if npc then
            local home, pos = NPCState.loadNativeOrigin(npc)
            if ScheduleUtils.sameCellIdentity(home, cellKey) then
                ctx.residents[id] = true
                ctx.seeds[id] = { position = ScheduleUtils.positionToTable(pos) }
            end
        end
    end

    local ids = {}
    for _, move in ipairs(movers) do
        local npc = Registry.resolve(move.id)
        if not npc or ProfileResolver.getIdleAnchors({ actor = npc, actorRecordId = npc.recordId, cellName = cellKey }) then
            ids[#ids + 1] = move.id
        end
    end
    local plan = Allocator.planCell(cellKey, ids, ctx)
    local candidates, results = {}, {}
    for _, c in ipairs(set.candidates or {}) do candidates[c.id] = c end
    for _, a in ipairs(plan.assignments) do
        local c = candidates[a.candidateId]
        if c then
            results[a.npcId] = { cellKey = cellKey, position = c.position, yaw = c.yaw,
                source = 'baked_anchor', static = true, candidateId = c.id,
                binding = Allocator.toBinding(cellKey, a, ctx) }
        end
    end
    return results
end




function Placement.doorAtApply(npc, cellKey, claims)
    local row = doorRow(npc, cellKey)
    if not row then return nil end
    local first, firstKey
    local capacity = Config.SAFE_PLACE_MAX_OCCUPANCY or 6
    for slot = 1, capacity do
        local hit = Resolver.doorHit(row, 'spread', slot)
        if hit then
            local key = tostring(hit.placementKey) .. ':' .. tostring(slot)
            if not first then first, firstKey = hit, key end
            if not claims[key] and Occupancy.reserveCachedSlot(cellKey, hit.placementKey, slot, npc.id) then
                claims[key] = npc.id
                return hit
            end
        end
    end
    if first then claims[firstKey] = npc.id end
    return first
end

return Placement
