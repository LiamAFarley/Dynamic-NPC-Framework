













local ObservationCandidates = {}



ObservationCandidates.MIN_SAMPLES = 1
ObservationCandidates.MIN_ACTORS = 1
ObservationCandidates.MAX_XY_SPREAD = 24
ObservationCandidates.MAX_Z_SPREAD = 16
ObservationCandidates.MAX_SECTORS_PER_SLOT = 4

local function finitePos(value)
    if type(value) ~= "table" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if not x or not y or not z then return nil end
    if x ~= x or y ~= y or z ~= z then return nil end
    if x == math.huge or x == -math.huge or y == math.huge or y == -math.huge
        or z == math.huge or z == -math.huge then
        return nil
    end
    return { x = x, y = y, z = z }
end




function ObservationCandidates.originSector(objectPos, origin)
    local obj = finitePos(objectPos)
    local from = finitePos(origin)
    if not obj or not from then return nil end
    local angle = math.atan2(from.y - obj.y, from.x - obj.x)
    if angle < 0 then angle = angle + 2 * math.pi end
    local sector = math.floor(angle / (math.pi / 2)) + 1
    if sector > 4 then sector = 4 end
    return sector
end


local function isPromotedCluster(cluster)
    if type(cluster) ~= "table" or cluster.promoted ~= true then return false end
    return finitePos(cluster.centroid) ~= nil
end



function ObservationCandidates.matchingPromoted(evidence, objectPos, origin)
    local clusters = type(evidence) == "table" and evidence.approachClusters or nil
    if type(clusters) ~= "table" then return {} end
    local wanted
    if origin ~= nil then
        wanted = ObservationCandidates.originSector(objectPos, origin)
        if wanted == nil then return {} end
    end
    local out = {}
    for i = 1, #clusters do
        local cluster = clusters[i]
        if isPromotedCluster(cluster) then
            if wanted == nil or tonumber(cluster.sector) == wanted then
                out[#out + 1] = cluster
            end
        end
    end
    return out
end

local function observedId(cluster)
    return string.format("observed:%d:%d",
        math.floor(tonumber(cluster.sector) or 0),
        math.floor(tonumber(cluster.floorBand) or 0))
end

local function observedMetadata(cluster)
    return {
        promoted = true,
        sector = tonumber(cluster.sector),
        floorBand = tonumber(cluster.floorBand),
        samples = tonumber(cluster.samples),
        distinctActors = tonumber(cluster.distinctActors),
    }
end





function ObservationCandidates.promotedSeatMembers(evidence, objectPos, origin)
    local out = {}
    for _, cluster in ipairs(ObservationCandidates.matchingPromoted(evidence, objectPos, origin)) do
        local centroid = finitePos(cluster.centroid)
        local member = {
            id = observedId(cluster),
            group = "sameGround",
            approachPos = { x = centroid.x, y = centroid.y, z = centroid.z },
            groundDelta = 0,
            navGroundDelta = 0,
        }
        for key, value in pairs(observedMetadata(cluster)) do member[key] = value end
        out[#out + 1] = member
    end
    return out
end



function ObservationCandidates.promotedBedExits(evidence, objectPos, origin)
    local out = {}
    for _, cluster in ipairs(ObservationCandidates.matchingPromoted(evidence, objectPos, origin)) do
        local centroid = finitePos(cluster.centroid)
        local entry = {
            id = observedId(cluster),
            position = { x = centroid.x, y = centroid.y, z = centroid.z },
            score = 0,
            farEnough = true,
            provenance = "observed_lerp",
        }
        for key, value in pairs(observedMetadata(cluster)) do entry[key] = value end
        out[#out + 1] = entry
    end
    return out
end

return ObservationCandidates
