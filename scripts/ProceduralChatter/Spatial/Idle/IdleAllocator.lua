


















local IdleAllocator = {}

IdleAllocator.ROLE_RESIDENT = "resident"
IdleAllocator.ROLE_VISITOR = "visitor"


function IdleAllocator.isSeedCandidate(candidate)
    return type(candidate) == "table"
        and candidate.provenance == "native_pinned"
end




function IdleAllocator.seedAvailableTo(candidate, npcId, residents)
    if not IdleAllocator.isSeedCandidate(candidate) then return true end
    local owner = candidate.seedNpcId
    if owner ~= nil and tostring(owner) ~= "" then
        return tostring(npcId) == tostring(owner)
    end
    return residents ~= nil and residents[npcId] == true
end

IdleAllocator.WEIGHTS = {
    residentTag = 100,
    visitorTag = 100,
    displacementPerUnit = 0.5,
    displacementCap = 512,
    clusterBonus = 150,
}

local function distance2d(a, b)
    if not a or not b then return nil end
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function hasTag(tags, wanted)
    if type(tags) ~= "table" then return false end
    for i = 1, #tags do
        if tags[i] == wanted then return true end
    end
    return false
end











function IdleAllocator.planCell(cellKey, npcIds, ctx)
    ctx = ctx or {}
    local set = ctx.set
    local purpose = ctx.purpose or "idle"
    local plan = {
        cellKey = cellKey,
        purpose = purpose,
        venueType = ctx.venueType or (set and set.venueType),
        assignments = {},
        unassigned = {},
        stats = {
            considered = 0,
            assigned = 0,
            pinned = 0,
            ownedElsewhere = 0,
            exhausted = 0,
            noSet = 0,
            freeCandidates = 0,
        },
    }
    if type(npcIds) ~= "table" or #npcIds == 0 then return plan end
    if type(set) ~= "table" or type(set.candidates) ~= "table" then
        for i = 1, #npcIds do
            plan.unassigned[#plan.unassigned + 1] = {
                npcId = npcIds[i],
                role = ctx.residents and ctx.residents[npcIds[i]] and IdleAllocator.ROLE_RESIDENT
                    or IdleAllocator.ROLE_VISITOR,
                reason = "no_set",
            }
            plan.stats.noSet = plan.stats.noSet + 1
            plan.stats.considered = plan.stats.considered + 1
        end
        return plan
    end


    local candidates = {}
    for i = 1, #set.candidates do
        local candidate = set.candidates[i]
        if type(candidate) == "table" and candidate.id then
            candidates[#candidates + 1] = candidate
        end
    end
    table.sort(candidates, function(a, b) return a.id < b.id end)
    local candidateById = {}
    for i = 1, #candidates do candidateById[candidates[i].id] = candidates[i] end
    plan.stats.freeCandidates = #candidates


    local roles = {}
    local orderResidents, orderVisitors = {}, {}
    local claimed = {}
    local claimedClusters = {}
    local pending = {}
    local function claimCandidate(candidateId, npcId)
        local existing = claimed[candidateId]
        if existing == npcId then return end
        if existing == nil then
            local cand = candidateById[candidateId]
            if cand and cand.clusterId then
                claimedClusters[cand.clusterId] = (claimedClusters[cand.clusterId] or 0) + 1
            end
        end
        claimed[candidateId] = npcId
    end




    if type(ctx.claimed) == "table" then
        for candidateId, npcId in pairs(ctx.claimed) do
            if candidateById[tostring(candidateId)] then
                claimCandidate(tostring(candidateId), npcId or true)
            end
        end
    end
    if type(ctx.bindings) == "table" then
        for ownerId, binding in pairs(ctx.bindings) do
            local candidateId = type(binding) == "table" and binding.candidateId or nil
            if candidateId and candidateById[candidateId] then
                local claimer = tostring((binding.owner and binding.owner.id) or ownerId)



                if IdleAllocator.seedAvailableTo(candidateById[candidateId], claimer, ctx.residents) then
                    claimCandidate(candidateId, claimer)
                end
            end
        end
    end
    for i = 1, #npcIds do
        local npcId = npcIds[i]
        if npcId ~= nil then
            plan.stats.considered = plan.stats.considered + 1
            local role = (ctx.residents and ctx.residents[npcId]) and IdleAllocator.ROLE_RESIDENT
                or IdleAllocator.ROLE_VISITOR
            roles[npcId] = role
            local owned = ctx.ownedElsewhere and ctx.ownedElsewhere[npcId]
            if owned then
                plan.unassigned[#plan.unassigned + 1] = {
                    npcId = npcId, role = role, reason = "owned_elsewhere", owner = owned,
                }
                plan.stats.ownedElsewhere = plan.stats.ownedElsewhere + 1
            else
                local binding = ctx.bindings and ctx.bindings[npcId]
                local pinnedCandidate = binding and binding.candidateId and candidateById[binding.candidateId]
                if pinnedCandidate
                    and not IdleAllocator.seedAvailableTo(pinnedCandidate, npcId, ctx.residents) then
                    pinnedCandidate = nil
                end




                local stable = binding ~= nil
                if pinnedCandidate and stable
                    and (claimed[pinnedCandidate.id] == nil or claimed[pinnedCandidate.id] == npcId) then
                    claimCandidate(pinnedCandidate.id, npcId)
                    plan.assignments[#plan.assignments + 1] = {
                        npcId = npcId,
                        role = role,
                        candidateId = pinnedCandidate.id,
                        clusterId = pinnedCandidate.clusterId,
                        mode = "hard",
                        stable = true,
                        postPackage = binding.postPackage,
                        placementKey = binding.placementKey,
                        reason = "stable_pin",
                        score = { tag = 0, displacement = 0, cluster = 0, total = 0 },
                    }
                    plan.stats.assigned = plan.stats.assigned + 1
                    plan.stats.pinned = plan.stats.pinned + 1
                else
                    pending[#pending + 1] = npcId
                    if role == IdleAllocator.ROLE_RESIDENT then
                        orderResidents[#orderResidents + 1] = npcId
                    else
                        orderVisitors[#orderVisitors + 1] = npcId
                    end
                end
            end
        end
    end
    table.sort(orderResidents, function(a, b) return tostring(a) < tostring(b) end)
    table.sort(orderVisitors, function(a, b) return tostring(a) < tostring(b) end)
    local order = {}
    for i = 1, #orderResidents do order[#order + 1] = orderResidents[i] end
    for i = 1, #orderVisitors do order[#order + 1] = orderVisitors[i] end

    local clusterBonusActive = plan.venueType == "tavern" or plan.venueType == "hall"
    local weights = IdleAllocator.WEIGHTS


    for i = 1, #order do
        local npcId = order[i]
        local role = roles[npcId]
        local seed = ctx.seeds and ctx.seeds[npcId]
        local best, bestScore = nil, nil
        for c = 1, #candidates do
            local candidate = candidates[c]


            local claimer = claimed[candidate.id]
            if (claimer == nil or claimer == npcId)
                and IdleAllocator.seedAvailableTo(candidate, npcId, ctx.residents) then
                local tagScore = 0
                if role == IdleAllocator.ROLE_RESIDENT then
                    if hasTag(candidate.tags, "resident") then tagScore = weights.residentTag end
                else
                    if hasTag(candidate.tags, "visitor") then tagScore = weights.visitorTag end
                end
                local displacement = 0
                if seed and seed.position then
                    local distance = distance2d(seed.position, candidate.position)
                    if distance then
                        if distance > weights.displacementCap then distance = weights.displacementCap end
                        displacement = -weights.displacementPerUnit * distance
                    end
                end
                local clusterScore = 0
                if clusterBonusActive and candidate.clusterId and (claimedClusters[candidate.clusterId] or 0) > 0 then
                    clusterScore = weights.clusterBonus
                end
                local total = tagScore + displacement + clusterScore
                if not bestScore or total > bestScore.total
                    or (total == bestScore.total and candidate.id < bestScore.candidateId) then
                    best = candidate
                    bestScore = {
                        tag = tagScore,
                        displacement = displacement,
                        cluster = clusterScore,
                        total = total,
                        candidateId = candidate.id,
                    }
                end
            end
        end
        if best then
            claimCandidate(best.id, npcId)
            plan.assignments[#plan.assignments + 1] = {
                npcId = npcId,
                role = role,
                candidateId = best.id,
                clusterId = best.clusterId,
                mode = "hard",
                stable = role == IdleAllocator.ROLE_RESIDENT,
                reason = "assigned",
                score = bestScore,
            }
            plan.stats.assigned = plan.stats.assigned + 1
        else
            plan.unassigned[#plan.unassigned + 1] = {
                npcId = npcId, role = role, reason = "capacity_exhausted",
            }
            plan.stats.exhausted = plan.stats.exhausted + 1
        end
    end
    return plan
end



function IdleAllocator.toBinding(cellKey, assignment, ctx)
    ctx = ctx or {}
    local set = ctx.set
    local placementKey = nil
    if set and set.identity then
        placementKey = "entry:idleSet:" .. tostring(set.identity)
    end
    return {
        owner = { type = "npc", id = tostring(assignment.npcId) },
        purpose = "idle",
        mode = "hard",
        placementKey = placementKey,
        candidateId = assignment.candidateId,
        stable = assignment.stable == true,
        postPackage = assignment.postPackage or (ctx.postPackageByRole and ctx.postPackageByRole[assignment.role]),
        fallback = "door",
    }
end

return IdleAllocator
