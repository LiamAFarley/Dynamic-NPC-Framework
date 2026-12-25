






local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")

local SequenceEntryFit = {}

local PROBE_KEYS = {
    "probe", "mode", "ahead", "topIn", "topMin", "topMax", "reach", "lookZ", "lookLen",
    "fitTolerance", "stepTolerance", "nearer", "overMin", "overMax", "approach", "edge", "edgeTolerance", "reachBeyond",
    "seatLift", "seatForward",
}

local cache = setmetatable({}, { __mode = "k" })

local function listSignature(list)
    if type(list) ~= "table" then return "" end
    local parts = {}
    for i, v in ipairs(list) do parts[i] = tostring(v) end
    return table.concat(parts, ",")
end

local function reduce(spec)
    local out, sig = {}, {}
    for _, key in ipairs(PROBE_KEYS) do
        out[key] = spec[key]
        sig[#sig + 1] = tostring(spec[key])
    end
    out.match, out.exclude = spec.match, spec.exclude
    sig[#sig + 1] = listSignature(spec.match)
    sig[#sig + 1] = listSignature(spec.exclude)
    out.variants = {}
    local defaultEdge
    if spec.probe == "top" and spec.mode ~= "atOrAbove" then
        defaultEdge = SurfaceFit.option(spec, "edge")
    end
    for i, v in ipairs(spec.variants or {}) do
        out.variants[i] = { fit = v.fit, step = v.step, edge = v.edge }
        if spec.probe == "top" then
            local edge = tonumber(v.edge) or defaultEdge
            if edge and (not out.farthestEdge or edge > out.farthestEdge) then out.farthestEdge = edge end
        end
        sig[#sig + 1] = tostring(v.fit) .. "/" .. tostring(v.step or 0) .. "/" .. tostring(v.edge or "")
    end
    out.signature = table.concat(sig, "|")
    return out
end

local function collect(byId, step, sitting, chains, depth, form)
    if not step or depth > 8 then return end
    if step.action == "branch" then
        local choose = step.choose
        local branches = type(choose) == "table" and choose.branches or nil
        if type(branches) ~= "table" then return end
        if choose.type == "posture" then
            local want = sitting and "sit" or "stand"
            for _, br in ipairs(branches) do
                if br.posture == nil or br.posture == want then
                    return collect(byId, byId[br.next], sitting, chains, depth + 1, form)
                end
            end
        elseif choose.type == "form" then
            local br = require("scripts.ProceduralChatter.Sequences.SequenceForms").formCase(choose, form)
            if br then return collect(byId, byId[br.next], sitting, chains, depth + 1, form) end
        elseif choose.type == "weighted" or choose.type == "target" then
            for _, br in ipairs(branches) do
                collect(byId, byId[br.next], sitting, chains, depth + 1, form)
            end
        end
        return
    end
    if step.action ~= "animate" then return end
    local chain = {}
    local hops = 0
    while step and hops < 4 do
        local fit = step.action == "animate" and step.fitVariants or nil
        if type(fit) ~= "table" or fit.sameAs then return end
        chain[#chain + 1] = reduce(fit)
        step = type(step.onFailure) == "string" and byId[step.onFailure] or nil
        hops = hops + 1
    end
    chains[#chains + 1] = chain
end


local function seatKey(spec)
    if spec.probe ~= "top" or spec.mode ~= "atOrAbove" or spec.approach ~= nil then return nil end
    local sizes = {}
    for i, v in ipairs(spec.variants) do
        local fit, edge = tonumber(v.fit), tonumber(v.edge)
        if not fit or not edge then return nil end
        sizes[i] = string.format("%.17g/%.17g", fit, edge)
    end
    table.sort(sizes)
    local lift, forward = SurfaceFit.seatOffsetLimits(spec)
    return string.format("%.17g/%.17g/%.17g/%.17g:", SurfaceFit.option(spec, "fitTolerance"),
        SurfaceFit.option(spec, "reachBeyond"), lift, forward) .. table.concat(sizes, ",")
end

function SequenceEntryFit.seatRequirement(def)
    local chains = SequenceEntryFit.chains(def, true, "seated")
    if #chains == 0 then return false end
    local entry = cache[def]
    if entry.seatKey == nil then
        local common
        for _, chain in ipairs(chains) do
            local key = #chain == 1 and seatKey(chain[1])
            if not key or (common and common ~= key) then common = chains break end
            common = key
        end
        entry.seatKey = common
    end
    return entry.seatKey
end



function SequenceEntryFit.chains(def, sitting, form)
    if type(def) ~= "table" or type(def.steps) ~= "table" then return {} end
    local entry = cache[def]
    if not entry then
        entry = {}
        cache[def] = entry
    end
    form = form or (sitting and "seated" or "standing")
    local key = (sitting and "sit" or "stand") .. ":" .. form
    if entry[key] then return entry[key] end
    local chains = {}
    if not (sitting and def.posture ~= "both") then
        local byId = {}
        for _, step in ipairs(def.steps) do
            if step.id ~= nil then byId[step.id] = step end
        end
        collect(byId, def.steps[1], sitting, chains, 0, form)
    end
    entry[key] = chains
    return chains
end



function SequenceEntryFit.laterTableChains(def)
    if #SequenceEntryFit.chains(def, true, "seated") > 0 then return {} end
    local entry = cache[def]
    if not entry.later then
        entry.later = {}
        for _, step in ipairs(def.steps) do
            local fit = step.action == "animate" and step.fitVariants
            if type(fit) == "table" and fit.probe == "top" and not fit.sameAs then
                entry.later[#entry.later + 1] = { fit }
            end
        end
    end
    return entry.later
end



function SequenceEntryFit.fitsSeat(def, actor, surface, sxy)
    local chains = SequenceEntryFit.chains(def, true)
    return #chains > 0 and SurfaceFit.chainsFit(actor, chains, surface, "top", sxy)
end




function SequenceEntryFit.farthestTableEdge(library, byId)
    local far = 0
    for id, def in pairs(library) do
        if type(def) == "table" and type(def.steps) == "table" then
            local own = 0
            for _, step in ipairs(def.steps) do
                local fit = step.fitVariants
                if type(fit) == "table" and fit.probe == "top" then
                    local _, slide = SurfaceFit.seatOffsetLimits(fit)
                    for _, v in ipairs(fit.variants or {}) do
                        local edge = (tonumber(v.edge) or SurfaceFit.DEFAULTS.edge) + slide
                        if edge > own then own = edge end
                    end
                end
            end
            if byId then byId[id] = own end
            if own > far then far = own end
        end
    end
    return far
end



function SequenceEntryFit.blockedAtTable(def, surface, farthestEdge)
    if not (type(def) == "table" and def.avoidSurface == true and surface) then return false end
    local edge = tonumber(surface.edge)
    return not (edge and farthestEdge and edge > farthestEdge + SurfaceFit.DEFAULTS.reachBeyond)
end

return SequenceEntryFit
