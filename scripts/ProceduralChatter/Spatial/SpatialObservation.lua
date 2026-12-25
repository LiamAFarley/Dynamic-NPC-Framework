



















local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local FurnitureFloorRules = require("scripts.ProceduralChatter.Shared.FurnitureFloorRules")
local ObservationCandidates = require("scripts.ProceduralChatter.Shared.ObservationCandidates")

local SpatialObservation = {}

local MIN_SAMPLES = ObservationCandidates.MIN_SAMPLES
local MIN_ACTORS = ObservationCandidates.MIN_ACTORS
local MAX_XY_SPREAD = ObservationCandidates.MAX_XY_SPREAD
local MAX_Z_SPREAD = ObservationCandidates.MAX_Z_SPREAD
local MAX_CLUSTERS_PER_SLOT = ObservationCandidates.MAX_SECTORS_PER_SLOT



local MAX_SAMPLES_PER_CLUSTER = 24
local MAX_ACTOR_IDS = 8
local ENTRY_PREFIX = "entry:"




local counters = {
    accepted = 0,
    rejected = 0,
    mismatch = 0,
    promoted = 0,
    writeFailed = 0,
    samples = 0,
    reasons = {},
}

local function count(name, reason)
    counters[name] = (counters[name] or 0) + 1
    if reason ~= nil then
        local key = tostring(reason)
        counters.reasons[key] = (counters.reasons[key] or 0) + 1
    end
end

local function finiteNumber(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

local function finitePos(value)
    if type(value) ~= "table" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if not (finiteNumber(x) and finiteNumber(y) and finiteNumber(z)) then return nil end
    return { x = x, y = y, z = z }
end




local function classify(interaction)
    if interaction == "sit" then return "seat", "assignedSeat", "stoolId" end
    if interaction == "sleep" or interaction == "bed" then
        return "bed", "assignedBed", "bedId"
    end
    return nil
end



local function loadClusters(raw)
    local out = {}
    if type(raw) ~= "table" then return out end
    for i = 1, #raw do
        local cluster = raw[i]
        if type(cluster) == "table" then
            local centroid = finitePos(cluster.centroid)
            local sector = tonumber(cluster.sector)
            if centroid and sector then
                local points = {}
                local storedPoints = cluster.samplePoints
                if type(storedPoints) == "table" then
                    for j = 1, #storedPoints do
                        local point = finitePos(storedPoints[j])
                        if point then
                            point.yaw = finiteNumber(storedPoints[j].yaw) and storedPoints[j].yaw or nil
                            points[#points + 1] = point
                        end
                        if #points >= MAX_SAMPLES_PER_CLUSTER then break end
                    end
                end
                local actorIds = {}
                local storedActors = cluster.actorIds
                if type(storedActors) == "table" then
                    for j = 1, #storedActors do
                        local id = storedActors[j]
                        if type(id) == "string" and id ~= "" then
                            actorIds[#actorIds + 1] = id
                        end
                        if #actorIds >= MAX_ACTOR_IDS then break end
                    end
                end
                out[#out + 1] = {
                    sector = math.floor(sector),
                    floorBand = math.floor(tonumber(cluster.floorBand) or 0),
                    centroid = centroid,
                    yaw = finiteNumber(cluster.yaw) and cluster.yaw or nil,
                    spread = tonumber(cluster.spread) or 0,
                    zSpread = tonumber(cluster.zSpread) or 0,
                    promoted = cluster.promoted == true,
                    samplePoints = points,
                    actorIds = actorIds,
                }
            end
        end
    end
    for i = 1, #out do
        SpatialObservation.recomputeCluster(out[i])
    end
    table.sort(out, function(a, b)
        if a.sector ~= b.sector then return a.sector < b.sector end
        return a.floorBand < b.floorBand
    end)
    return out
end






function SpatialObservation.recomputeCluster(cluster)
    local points = cluster.samplePoints or {}
    local count = #points
    if count == 0 then
        cluster.samples = 0
        cluster.distinctActors = #(cluster.actorIds or {})
        cluster.spread = 0
        cluster.zSpread = 0
        return cluster
    end
    local cx, cy, cz = 0, 0, 0
    for i = 1, count do
        cx = cx + points[i].x
        cy = cy + points[i].y
        cz = cz + points[i].z
    end
    cx, cy, cz = cx / count, cy / count, cz / count
    local spread, zSpread = 0, 0
    for i = 1, count do
        local dx, dy, dz = points[i].x - cx, points[i].y - cy, points[i].z - cz
        local horizontal = math.sqrt(dx * dx + dy * dy)
        if horizontal > spread then spread = horizontal end
        local vertical = math.abs(dz)
        if vertical > zSpread then zSpread = vertical end
    end
    cluster.centroid = { x = cx, y = cy, z = cz }
    cluster.samples = count
    cluster.distinctActors = #(cluster.actorIds or {})
    cluster.spread = spread
    cluster.zSpread = zSpread
    for i = count, 1, -1 do
        if finiteNumber(points[i].yaw) then
            cluster.yaw = points[i].yaw
            break
        end
    end
    return cluster
end

local function actorKnown(cluster, npcId)
    for i = 1, #(cluster.actorIds or {}) do
        if cluster.actorIds[i] == npcId then return true end
    end
    return false
end



local function evaluatePromotion(cluster)
    if cluster.promoted then return true end
    if cluster.samples >= MIN_SAMPLES
        and cluster.distinctActors >= MIN_ACTORS
        and cluster.spread <= MAX_XY_SPREAD
        and cluster.zSpread <= MAX_Z_SPREAD then
        cluster.promoted = true
        return true
    end
    return false
end

local function reject(reason)
    count("rejected", reason)
    PCLog.debug("[SpatialObservation] rejected reason=%s", tostring(reason))
    return false
end

local function mismatch(reason)
    count("mismatch", reason)
    PCLog.debug("[SpatialObservation] mismatch reason=%s", tostring(reason))
    return false
end



local function persist(kind, identity, row, clusters)
    local evidence = {}
    if type(row.evidence) == "table" then
        for key, value in pairs(row.evidence) do evidence[key] = value end
    end
    evidence.approachClusters = clusters
    local written, status, reason = SpatialBakeStore.updateEvidence(kind, identity, evidence)
    if not written then
        count("writeFailed", tostring(reason or status or "unknown"))
        return false
    end
    return true
end



function SpatialObservation.onLerpObservation(ev)
    if ScheduleConfig.SPATIAL_OBSERVATION_ENABLED ~= true then return false end
    if type(ev) ~= "table" then return reject("bad_event") end

    local npcId = ev.npcId ~= nil and tostring(ev.npcId) or ""
    if npcId == "" then return reject("missing_npc") end
    local kind, intentKey, objectField = classify(ev.interaction)
    if not kind then return reject("bad_interaction") end

    local cellKey = SpatialIdentity.normalizeCellKey(ev.cellKey)
    if not cellKey then return reject("bad_cell_key") end
    local objectId = ev.objectId ~= nil and tostring(ev.objectId) or ""
    if objectId == "" then return reject("missing_object") end
    local slotIndex = tonumber(ev.slotIndex)
    if not slotIndex then return reject("missing_slot") end

    local placementKey = type(ev.placementKey) == "string" and ev.placementKey or ""
    local prefix = ENTRY_PREFIX .. kind .. ":"
    if placementKey:sub(1, #prefix) ~= prefix or #placementKey <= #prefix then
        return reject("bad_placement_key")
    end

    local startPos = finitePos(ev.startPos)
    if not startPos then return reject("bad_start_pos") end




    local intent = PCIntentStore.getKey(npcId, intentKey)
    if type(intent) ~= "table" then return mismatch("no_intent") end
    if intent[objectField] == nil or tostring(intent[objectField]) ~= objectId then
        return mismatch("intent_object")
    end
    if tonumber(intent.slotIndex) ~= slotIndex then return mismatch("intent_slot") end
    if tostring(intent.placementKey or "") ~= placementKey then return mismatch("intent_placement_key") end
    if kind == "seat" and type(intent.entryAnchor) ~= "table" then
        return mismatch("intent_entry_anchor")
    end






    local candidateRows, findReason = SpatialBakeStore.findRowsForObject(kind, cellKey, objectId, {
        slotIndex = slotIndex,
        limit = 64,
    })
    local row = nil
    if type(candidateRows) == "table" then
        for i = 1, #candidateRows do
            local candidate = candidateRows[i]
            if SpatialIdentity.entryKey(kind, candidate.identity) == placementKey then
                row = candidate
                break
            end
        end
    end
    if not row then return mismatch("row_" .. tostring(findReason or "no_row")) end
    if row.cellKey ~= cellKey then return mismatch("row_cell") end
    local canonical = row.canonical
    if type(canonical) ~= "table" or type(canonical.object) ~= "table" then
        return mismatch("row_canonical")
    end
    if tostring(canonical.object.objectId) ~= objectId then return mismatch("row_object") end
    if tonumber(canonical.slotIndex) ~= slotIndex then return mismatch("row_slot") end





    local objectPos = finitePos(canonical.object.position)
    if not objectPos then return reject("row_object_position") end
    local stool = { position = objectPos }
    local refFloorZ = FurnitureFloorRules.floorReferenceZ(stool, startPos)
    local ok, _, floorReason = FurnitureFloorRules.validateStandExit(stool, startPos, refFloorZ, false)
    if not ok then return reject("floor_" .. tostring(floorReason or "invalid")) end




    local sector = ObservationCandidates.originSector(objectPos, startPos)
    if not sector then return reject("sector") end
    local floorBand = math.floor((startPos.z - objectPos.z) / MAX_Z_SPREAD)

    local clusters = loadClusters(row.evidence and row.evidence.approachClusters)
    local cluster = nil
    for i = 1, #clusters do
        if clusters[i].sector == sector then
            cluster = clusters[i]
            break
        end
    end

    if cluster ~= nil and cluster.floorBand ~= floorBand then
        return reject("sector_floor_conflict")
    end

    if cluster == nil then
        if #clusters >= MAX_CLUSTERS_PER_SLOT then return reject("cluster_cap") end
        cluster = {
            sector = sector,
            floorBand = floorBand,
            centroid = { x = startPos.x, y = startPos.y, z = startPos.z },
            yaw = finiteNumber(ev.startYaw) and ev.startYaw or nil,
            spread = 0,
            zSpread = 0,
            promoted = false,
            samplePoints = {},
            actorIds = {},
        }
        clusters[#clusters + 1] = cluster
    end

    if cluster.promoted then
        count("accepted", "already_promoted")
        return true
    end
    if #cluster.samplePoints >= MAX_SAMPLES_PER_CLUSTER then return reject("cluster_full") end




    local addedActor = false
    if not actorKnown(cluster, npcId) then
        if #cluster.actorIds >= MAX_ACTOR_IDS then return reject("actor_cap") end
        cluster.actorIds[#cluster.actorIds + 1] = npcId
        addedActor = true
    end
    cluster.samplePoints[#cluster.samplePoints + 1] = {
        x = startPos.x, y = startPos.y, z = startPos.z,
        yaw = finiteNumber(ev.startYaw) and ev.startYaw or nil,
    }
    SpatialObservation.recomputeCluster(cluster)
    if cluster.spread > MAX_XY_SPREAD or cluster.zSpread > MAX_Z_SPREAD then
        table.remove(cluster.samplePoints)
        if addedActor then table.remove(cluster.actorIds) end
        SpatialObservation.recomputeCluster(cluster)
        return reject("spread_exceeded")
    end

    evaluatePromotion(cluster)

    table.sort(clusters, function(a, b)
        if a.sector ~= b.sector then return a.sector < b.sector end
        return a.floorBand < b.floorBand
    end)

    if not persist(kind, row.identity, row, clusters) then


        return false
    end

    count("accepted", "aggregated")
    count("samples", nil)
    if cluster.promoted then
        count("promoted", nil)
        PCLog.debug(
            "[SpatialObservation] promoted kind=%s npc=%s object=%s slot=%s sector=%d band=%d samples=%d actors=%d spread=%.1f",
            kind, npcId, objectId, tostring(slotIndex), cluster.sector, cluster.floorBand,
            cluster.samples, cluster.distinctActors, cluster.spread)
    end
    return true
end





local function sortReasons(reasons)
    local out = {}
    for reason, value in pairs(reasons) do
        out[#out + 1] = { reason = reason, count = value }
    end
    table.sort(out, function(a, b) return a.reason < b.reason end)
    return out
end






local function scanClusterCounts()
    local pending, promoted, rows, truncated = 0, 0, 0, false
    local kinds = { "seat", "bed" }
    for i = 1, #kinds do
        local listed = SpatialBakeStore.listRows(kinds[i], nil, 512)
        local list = type(listed) == "table" and listed.rows or nil
        if type(list) == "table" then
            rows = rows + #list
            if listed.truncated then truncated = true end
            for j = 1, #list do
                local clusters = type(list[j].evidence) == "table"
                    and list[j].evidence.approachClusters or nil
                if type(clusters) == "table" then
                    for k = 1, #clusters do
                        local cluster = clusters[k]
                        if type(cluster) == "table" then
                            if cluster.promoted == true then promoted = promoted + 1
                            else pending = pending + 1 end
                        end
                    end
                end
            end
        end
    end
    return {
        pending = pending,
        promoted = promoted,
        scannedRows = rows,
        truncated = truncated,
    }
end



function SpatialObservation.getEvidenceStats()
    return {
        enabled = ScheduleConfig.SPATIAL_OBSERVATION_ENABLED == true,
        accepted = counters.accepted,
        rejected = counters.rejected,
        mismatch = counters.mismatch,
        promoted = counters.promoted,
        writeFailed = counters.writeFailed,
        samples = counters.samples,
        reasons = sortReasons(counters.reasons),
        clusters = scanClusterCounts(),
    }
end

return SpatialObservation
