





local SequenceForms = {}

SequenceForms.FORMS = { seated = true, lean = true, standing = true, bar = true }

local cache = setmetatable({}, { __mode = "k" })

local function entry(def)
    local row = cache[def]
    if not row then
        row = { reach = {} }
        cache[def] = row
    end
    return row
end

local function isHeldSeatStep(step)
    return step.action == "pose" and (step.posture or step.pose) == "sit" and step.seat == "held"
end

local function isLeanStep(step)
    return step.action == "animate" and (step.lean == true or type(step.lean) == "table")
end


function SequenceForms.formCase(choose, form)
    local fallback = nil
    for _, br in ipairs(choose.branches or {}) do
        if br.form == form then return br end
        if br.form == nil and fallback == nil then fallback = br end
    end
    return fallback
end



function SequenceForms.reachable(def, forms)
    forms = forms or {}
    local keyParts = {}
    for roleId, form in pairs(forms) do keyParts[#keyParts + 1] = roleId .. "=" .. form end
    table.sort(keyParts)
    local key = table.concat(keyParts, ",")
    local row = entry(def)
    if row.reach[key] then return row.reach[key] end
    local seen, queue = {}, { def.stepOrder[1] }
    while #queue > 0 do
        local sid = table.remove(queue)
        if sid and not seen[sid] then
            seen[sid] = true
            local step = def.stepById[sid]
            local choose = step and step.choose
            if step and step.action == "branch" and type(choose) == "table" and choose.type == "form" then
                local br = SequenceForms.formCase(choose, forms[step.role] or "standing")
                if br then queue[#queue + 1] = br.next end
            else
                for _, nxt in ipairs(def.successors[sid] or {}) do queue[#queue + 1] = nxt end
            end
        end
    end
    row.reach[key] = seen
    return seen
end

local function scan(def)
    local row = entry(def)
    if row.roles then return row end
    local roles = {}
    local function roleRow(roleId)
        local r = roles[roleId]
        if not r then
            r = { cases = {}, heldSeat = false, lean = false, formBranch = false }
            roles[roleId] = r
        end
        return r
    end
    for _, sid in ipairs(def.stepOrder or {}) do
        local step = def.stepById[sid]
        if step.role then
            local r = roleRow(step.role)
            if isHeldSeatStep(step) then r.heldSeat = true end
            if isLeanStep(step) then r.lean = true end
            local choose = step.choose
            if step.action == "branch" and type(choose) == "table" and choose.type == "form" then
                r.formBranch = true
                for _, br in ipairs(choose.branches or {}) do r.cases[br.form or "default"] = true end
            end
        end
    end
    row.roles = roles
    return row
end



function SequenceForms.subject(def, roleId)
    local r = scan(def).roles[roleId]
    return r ~= nil and (r.formBranch or r.heldSeat or r.lean)
end



function SequenceForms.seatUse(def, roleId)
    if def.posture == "both" then return "sit" end
    local r = scan(def).roles[roleId]
    if r and r.heldSeat then return "reserve" end
    return nil
end


local POSE_BREAKING = { moveTo = true, pose = true, wander = true, stance = true, orient = true, seatLean = true }




function SequenceForms.leanChain(def, roleId)
    local row = scan(def)
    row.lean = row.lean or {}
    local known = row.lean[roleId]
    if known then return known end
    local specs, ok, idle, waits = {}, true, true, false
    for sid in pairs(SequenceForms.reachable(def, { [roleId] = "lean" })) do
        local step = def.stepById[sid]
        local mine = step.role == roleId
        if mine then
            if step.action == "wait" then waits = true
            elseif step.action ~= "branch" and step.action ~= "release" then idle = false end
        end
        if mine and POSE_BREAKING[step.action] then ok = false end
        if mine and step.action == "animate" and type(step.fitVariants) == "table" then
            if isLeanStep(step) then specs[#specs + 1] = step.fitVariants else ok = false end
        end
        for _, child in ipairs(step.steps or {}) do
            if mine and (POSE_BREAKING[child.action] or (child.action == "animate" and child.fitVariants)) then
                ok = false
            end
        end
    end

    local counters = idle and waits and def.pose == "lean" and row.roles[roleId].cases.lean
        and require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles").leanCounters()
    if counters then
        local shape = require("scripts.ProceduralChatter.Shared.LeanShape")
        local variants = {}
        for height = shape.MIN_HEIGHT, shape.MAX_HEIGHT, 2 do variants[#variants + 1] = { fit = height } end
        specs[1] = { match = counters.match, exclude = counters.exclude, variants = variants, fitTolerance = 1 }
    end
    known = { ok = ok and #specs > 0, specs = specs,
        fitKey = require("scripts.ProceduralChatter.Shared.LeanShape").fitKey(specs) }
    row.lean[roleId] = known
    return known
end




function SequenceForms.allows(def, roleId, form)
    local r = scan(def).roles[roleId]
    local cases = r and r.formBranch and r.cases or nil
    if cases and not (cases[form] or cases.default) then return false end
    if form == "bar" then return cases ~= nil and cases.bar == true end
    if form == "seated" then
        return def.posture == "both" or (r ~= nil and (r.heldSeat or (cases ~= nil and cases.seated == true)))
    elseif form == "lean" then
        return def.pose == "lean" and r ~= nil and (r.lean or (cases ~= nil and cases.lean == true))
            and SequenceForms.leanChain(def, roleId).ok
    end
    if r and r.lean and not (cases and (cases.standing or cases.default)) then return false end
    return true
end


function SequenceForms.servesAtBar(def, roleId)
    local r = scan(def).roles[roleId]
    return r ~= nil and r.cases.bar == true
end


function SequenceForms.reachesHeldSeat(def, roleId, forms)
    local r = scan(def).roles[roleId]
    if not (r and r.heldSeat) then return false end
    local reach = SequenceForms.reachable(def, forms)
    for sid in pairs(reach) do
        local step = def.stepById[sid]
        if step.role == roleId and isHeldSeatStep(step) then return true end
    end
    return false
end



function SequenceForms.serviceBarred(def, roleId, form, serviceRole)
    if not serviceRole then return false end
    for _, sid in ipairs(def.stepOrder or {}) do
        local step = def.stepById[sid]
        local choose = step.choose
        if step.role == roleId and step.action == "branch" and type(choose) == "table" and choose.type == "form" then
            local br = SequenceForms.formCase(choose, form)
            local barred = br and br.excludeService
            if barred == true then return true end
            local role = string.lower(tostring(serviceRole))
            for _, name in ipairs(type(barred) == "table" and barred or (type(barred) == "string" and { barred } or {})) do
                if string.lower(tostring(name)) == role then return true end
            end
        end
    end
    return false
end



function SequenceForms.leadRole(def, wanted)
    local roles = def.roles or {}
    if wanted and roles[wanted] and roles[wanted].required ~= false then return wanted end
    local names = {}
    for roleId, spec in pairs(roles) do
        if spec.required ~= false then names[#names + 1] = roleId end
    end
    table.sort(names)
    for _, roleId in ipairs(names) do
        if roles[roleId].resolve == nil then return roleId end
    end
    for _, roleId in ipairs(names) do
        if type(roles[roleId].resolve) ~= "table" then return roleId end
    end
    return names[1]
end

return SequenceForms
