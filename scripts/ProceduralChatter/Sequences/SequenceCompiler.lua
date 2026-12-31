






local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local PropAlignment = require("scripts.ProceduralChatter.Shared.PropAlignment")
local SequenceTemplates = require("scripts.ProceduralChatter.Sequences.SequenceTemplates")

local SequenceCompiler = {}

local KNOWN_ACTIONS = {
    moveTo = true, orient = true, pose = true, animate = true, wait = true, wander = true, stance = true, seatLean = true,
    ["prop.attach"] = true, ["prop.clear"] = true,
    ["prop.equip"] = true, ["prop.unequip"] = true, speak = true,
    ["target.resolve"] = true, barrier = true, ["object.disable"] = true,
    ["object.enable"] = true, ["object.restock"] = true,
    ["inventory.grant"] = true, ["inventory.remove"] = true, ["inventory.transfer"] = true,
    branch = true, release = true, parallel = true, group = true,
}



local COMPOSITE_CHILD_ACTIONS = {
    moveTo = true, orient = true, pose = true, animate = true, wait = true, wander = true, stance = true, seatLean = true,
    ["prop.attach"] = true, ["prop.clear"] = true,
    ["prop.equip"] = true, ["prop.unequip"] = true, speak = true,
    parallel = true, group = true,
}



local SEATED_CHILD_ACTIONS = {
    animate = true, wait = true, speak = true, orient = true, seatLean = true,
    ["prop.attach"] = true, ["prop.clear"] = true,
    ["prop.equip"] = true, ["prop.unequip"] = true,
}

local ROLE_REQUIRED = {
    moveTo = true, orient = true, pose = true, animate = true, wait = true, wander = true, stance = true, seatLean = true,
    ["prop.attach"] = true, ["prop.clear"] = true,
    ["prop.equip"] = true, ["prop.unequip"] = true, speak = true,
    ["inventory.grant"] = true, ["inventory.remove"] = true, ["object.disable"] = true,
    ["object.enable"] = true, ["object.restock"] = true,
}

local FAILURE_POLICIES = { abort = true, skip = true, retry = true }

local KNOWN_DEF_KEYS = {
    warmup = true, teardown = true, layers = true, audience = true,
    schemaVersion = true, description = true, roles = true, targets = true,
    props = true, itemPools = true, steps = true, inventoryPolicy = true,
    allowConversation = true, recovery = true, posture = true, priority = true,
    returnPolicy = true, visitorPolicy = true, cleanupEquipment = true,
    excludeBeast = true, interruptsSolo = true, protectSolo = true, unaware = true, tableForm = true, avoidSurface = true, needsTable = true,
    stepTemplates = true, consumes = true, visit = true, tags = true, filler = true, pose = true,
}

local VISIT_KEYS = { "definition", "host", "visitor", "target", "slot", "step" }

local CONSUME_KINDS = { meal = true, snack = true, drink = true }

local function consumeKindsError(kinds, label)
    if type(kinds) ~= "table" or #kinds == 0 then return label .. " must be a non-empty array of \"meal\", \"snack\" or \"drink\"" end
    for _, kind in ipairs(kinds) do
        if not CONSUME_KINDS[kind] then return label .. " kind '" .. tostring(kind) .. "' must be \"meal\", \"snack\" or \"drink\"" end
    end
    return nil
end




local DEF_POSTURES = { stand = true, both = true }


local POSTURE_BREAKING_ACTIONS = { moveTo = true, pose = true, wander = true, stance = true }




local REACTION_CONDITION_KEYS = {
    blacklist = true, class = true, faction = true, gender = true, initiator = true,
    location = true, quest = true, race = true, raceSexPairs = true, region = true,
    target = true, time = true, weather = true,
}

local KNOWN_STEP_KEYS = {
    startAfter = true, ['while'] = true,
    id = true, action = true, role = true, target = true, timeout = true,
    onFailure = true, maxRetries = true, backoff = true, next = true,
    replayable = true, commit = true, ["repeat"] = true, choose = true, waitFor = true,
    pose = true, lerpSeconds = true, animation = true, loops = true, mask = true, cues = true,
    ref = true, recordId = true, count = true, keepAfterRun = true, pool = true, ["from"] = true,
    ["return"] = true,
    to = true, seconds = true, ["until"] = true, snippet = true, chunk = true, clearStep = true,
    line = true, keepOverlay = true,
    hold = true, skipWhenSeatHeld = true,
    seat = true, keepSeat = true, durationFrom = true, completion = true, pick = true,
    quorum = true, onTimeout = true, arriveDistance = true,
    thresholdDegrees = true, yaw = true, duration = true, toward = true, onMeet = true, departTurn = true,
    focus = true, focusRadius = true, reaction = true,
    header = true, zTolerance = true, posture = true, anchor = true, distance = true, speed = true,
    forceLoop = true, blendDuration = true, priority = true,
    restore = true, keepPlaying = true, steps = true,
    startKey = true, stopKey = true, stance = true, rootTrack = true,
    lockPose = true, standNear = true, closeUp = true, around = true, fitVariants = true, durationMax = true, loopsMax = true, exits = true, finishLoop = true, weaponVariants = true, equipBest = true, lean = true,
    meet = true, across = true, heightRatio = true, seatOverlay = true, propBones = true, baseLayer = true, rootTrackScale = true,
    standAt = true, animationChoices = true, seatLean = true,
    equipmentPresentation = true, chance = true, secondsMax = true, hours = true,
}

local MEET_BLOCKED = { walk = true, stay = true }

local function hasRatioToken(name)
    return type(name) == "string" and name:find("{ratio}", 1, true) ~= nil
end



local FIT_MODES = { nearest = true, above = true, atOrAbove = true }

local function variantGridError(grid)
    if type(grid) ~= "table" then return "fitVariants variantGrid must be an object" end
    if type(grid.animation) ~= "string" or not grid.animation:find("{fit}", 1, true) then
        return "fitVariants variantGrid animation must contain {fit}"
    end
    for _, key in ipairs({ "fits", "edges" }) do
        local list = grid[key]
        if list ~= nil then
            if type(list) ~= "table" or #list == 0 then return "fitVariants variantGrid " .. key .. " must be a non-empty array" end
            for _, value in ipairs(list) do
                if tonumber(value) == nil then return "fitVariants variantGrid " .. key .. " must be numbers" end
            end
        end
    end
    if type(grid.fits) ~= "table" then return "fitVariants variantGrid needs fits" end
    if (grid.edges ~= nil) ~= (grid.animation:find("{edge}", 1, true) ~= nil) then
        return "fitVariants variantGrid edges and an {edge} in its animation go together"
    end
    if grid.leanSpots ~= nil then
        if type(grid.leanSpots) ~= "table" or not grid.edges then
            return "fitVariants variantGrid leanSpots needs a grid with edges"
        end
        for _, spot in ipairs(grid.leanSpots) do
            if type(spot) ~= "string" or not spot:match("^%d+e%d+$") then
                return "fitVariants variantGrid leanSpots entries are <fit>e<edge>"
            end
        end
    end
    return nil
end


local function expandVariantGrid(spec)
    local grid = type(spec) == "table" and spec.variantGrid or nil
    if type(grid) ~= "table" or variantGridError(grid) then return end
    local variants = type(spec.variants) == "table" and spec.variants or {}
    local leans = {}
    for _, spot in ipairs(type(grid.leanSpots) == "table" and grid.leanSpots or {}) do leans[spot] = true end
    for _, fit in ipairs(grid.fits) do
        local name = grid.animation:gsub("{fit}", string.format("%g", fit))
        if grid.edges then
            for _, edge in ipairs(grid.edges) do
                variants[#variants + 1] = { fit = fit, edge = edge, animation = (name:gsub("{edge}", string.format("%g", edge))),
                    lean = leans[string.format("%ge%g", fit, edge)] }
            end
        else
            variants[#variants + 1] = { fit = fit, animation = name }
        end
    end
    spec.variants = variants
end

local function expandStepGrids(steps)
    for _, step in ipairs(type(steps) == "table" and steps or {}) do
        if type(step) == "table" then
            expandVariantGrid(step.fitVariants)
            expandStepGrids(step.steps)
        end
    end
end


local SEAT_OFFSET_MAX = { seatLift = 3, seatForward = 6 }

local function fitVariantsError(spec)
    if type(spec) ~= "table" then return "fitVariants must be an object" end
    if spec.mode ~= nil and not FIT_MODES[spec.mode] then
        return "fitVariants mode must be \"nearest\", \"above\" or \"atOrAbove\""
    end
    if spec.variantGrid ~= nil then
        local gridErr = variantGridError(spec.variantGrid)
        if gridErr then return gridErr end
    end
    if spec.spineOffsets ~= nil and (type(spec.spineOffsets) ~= "string" or spec.probe ~= "top") then
        return "fitVariants spineOffsets names a seated overlay set and needs probe \"top\""
    end
    if type(spec.variants) ~= "table" or #spec.variants == 0 then
        return "fitVariants needs a non-empty variants array"
    end
    if spec.approach ~= nil and (tonumber(spec.approach) == nil or tonumber(spec.approach) <= 0) then
        return "fitVariants approach must be a positive number"
    end
    if spec.stay ~= nil and type(spec.stay) ~= "boolean" then
        return "fitVariants stay must be a boolean"
    end
    if spec.sameAs ~= nil and (type(spec.sameAs) ~= "string" or spec.sameAs == "") then
        return "fitVariants sameAs must name a step"
    end
    if spec.probe ~= nil and spec.probe ~= "front" and spec.probe ~= "top" and spec.probe ~= "edge" then
        return "fitVariants probe must be \"front\", \"top\" or \"edge\""
    end
    local place = spec.placement
    if place ~= nil then
        if spec.probe ~= "top" or spec.mode ~= "atOrAbove" or type(place) ~= "table" then
            return "fitVariants placement is an object and needs probe \"top\" and mode \"atOrAbove\""
        end
        for key in pairs(place) do
            if key ~= "right" and key ~= "ahead" and key ~= "minAhead" and key ~= "footprint" then
                return "fitVariants placement has unknown key '" .. tostring(key) .. "'"
            end
            if tonumber(place[key]) == nil then return "fitVariants placement " .. key .. " must be a number" end
        end
    end
    for key, max in pairs(SEAT_OFFSET_MAX) do
        local v = spec[key]
        if v ~= nil then
            if spec.probe ~= "top" or spec.mode ~= "atOrAbove" then
                return "fitVariants " .. key .. " needs probe \"top\" and mode \"atOrAbove\""
            end
            if type(v) ~= "number" or v < 0 or v > max then
                return "fitVariants " .. key .. " must be a number from 0 to " .. max
            end
        end
    end
    for i, v in ipairs(spec.variants) do
        if type(v) ~= "table" or tonumber(v.fit) == nil or type(v.animation) ~= "string" or v.animation == "" then
            return "fitVariants variant " .. i .. " needs a numeric fit and an animation"
        end
        if v.lean ~= nil and type(v.lean) ~= "boolean" then return "fitVariants variant " .. i .. " lean must be a boolean" end
    end
    return nil
end

local KNOWN_SLOTS = { approach = true, pose = true, anchor = true }



local BINDING_OWNER_TYPES = {
    npc = true, role = true, sequence = true, routine = true, sermon = true,
    gathering = true, idle = true,
}
local BINDING_PURPOSES = { seat = true, bed = true, target = true, arrival = true, idle = true }





local SEQUENCE_BINDING_PURPOSES = { seat = true, bed = true }
local BINDING_MODES = { hard = true, preferred = true }
local BINDING_FALLBACKS = { live = true, ordinary_assignment = true, fail_step = true, door = true }




local function profileBindingNames()
    local names = ProfileDataLoader.getBindingNames()
    local out = {}
    for name in pairs(names or {}) do
        out[string.lower(tostring(name))] = true
    end
    return out
end




local function profileBindingPurposes()
    local purposes = ProfileDataLoader.getBindingPurposes()
    local out = {}
    for name, purpose in pairs(purposes or {}) do
        out[string.lower(tostring(name))] = purpose
    end
    return out
end



local SELECTOR_TYPES = {
    Static = true, Activator = true, Container = true, Door = true, Miscellaneous = true,
    Book = true, Light = true, Weapon = true,
}






local KNOWN_CONDITION_KEYS = {
    race = true, raceSexPairs = true, gender = true, class = true, faction = true,
    region = true, location = true, weather = true, time = true, quest = true,
    target = true, initiator = true, blacklist = true, offersAny = true, beast = true,
}

local function isNum(v)
    return type(v) == "number"
end

local function position(value)
    if type(value) ~= "table" then return nil end
    local x = value.x or value[1]
    local y = value.y or value[2]
    local z = value.z or value[3]
    if isNum(x) and isNum(y) and isNum(z) then
        return { x = x, y = y, z = z }
    end
    return nil
end



local function hashValue(value, key)
    if type(value) == "table" then
        local keys = {}
        for k in pairs(value) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local acc = key .. "{"
        for _, k in ipairs(keys) do
            acc = acc .. hashValue(value[k], tostring(k)) .. ","
        end
        return acc
    end
    return key .. "=" .. tostring(value)
end

local function revisionOf(def)
    local text = hashValue(def, "def")
    local h = 5381
    for i = 1, #text do
        h = (h * 33 + string.byte(text, i)) % 4294967296
    end
    return string.format("%08x", h)
end



local function lentEquipment(def)
    local seen, ids = {}, {}
    local function add(recordId)
        local key = string.lower(recordId)
        if seen[key] then return end
        seen[key] = true
        ids[#ids + 1] = recordId
    end
    for _, recordId in ipairs(def.cleanupEquipment or {}) do add(recordId) end
    local function scan(steps)
        for _, step in ipairs(steps) do
            local recordId = step.recordId
            if recordId and recordId:sub(1, 1) ~= "@" then
                if step.action == "prop.unequip" then
                    seen[string.lower(recordId)] = true
                elseif step.action == "prop.equip" then
                    add(recordId)
                end
            end
            if type(step.steps) == "table" then scan(step.steps) end
        end
    end
    scan(def.steps)
    return ids[1] and ids or nil
end

local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do
        out[k] = deepCopy(v)
    end
    return out
end



function SequenceCompiler.compile(id, def)
    local diag = { id = id, errors = {}, warnings = {} }
    local function err(where, message)
        diag.errors[#diag.errors + 1] = string.format("%s: %s", where, message)
    end
    local function warn(where, message)
        diag.warnings[#diag.warnings + 1] = string.format("%s: %s", where, message)
    end

    if type(def) ~= "table" then
        err(id, "definition is not an object")
        return nil, diag
    end
    def = deepCopy(def)
    for _, message in ipairs(SequenceTemplates.expand(def)) do err(id, message) end
    if #diag.errors > 0 then return nil, diag end
    expandStepGrids(def.steps)
    for key in pairs(def) do
        if not KNOWN_DEF_KEYS[key] then
            warn(id, "unknown definition key '" .. tostring(key) .. "'")
        end
    end
    if def.schemaVersion ~= 1 then
        err(id, "unsupported schemaVersion " .. tostring(def.schemaVersion))
        return nil, diag
    end
    if def.seated ~= nil then
        err(id, "'seated' was replaced by posture \"both\"")
    end
    if def.posture ~= nil and not DEF_POSTURES[def.posture] then
        err(id, "posture must be \"stand\" or \"both\" (got " .. tostring(def.posture) .. ")")
    end
    if type(def.props) == "table" then
        for ref, spec in pairs(def.props) do
            if type(spec) == "table" then
                local problem = PropAlignment.validate(spec)
                if problem then err(id, "props." .. tostring(ref) .. ": " .. problem) end
                if spec.pickMeshOnce ~= nil and type(spec.pickMeshOnce) ~= "boolean" then
                    err(id, "props." .. tostring(ref) .. ".pickMeshOnce must be boolean")
                end
                if spec.fixedScale ~= nil and type(spec.fixedScale) ~= "boolean" then
                    err(id, "props." .. tostring(ref) .. ".fixedScale must be boolean")
                end
                if spec.meshFromTarget ~= nil and (type(spec.meshFromTarget) ~= "string"
                    or type(def.targets) ~= "table" or not def.targets[spec.meshFromTarget]) then
                    err(id, "props." .. tostring(ref) .. ".meshFromTarget must name a target")
                end
                if (spec.pickMeshOnce or spec.meshFromTarget)
                    and (type(spec.meshes) ~= "table" or #spec.meshes == 0 or spec.backend ~= "vfx") then
                    err(id, "props." .. tostring(ref) .. " mesh selection requires a VFX mesh list")
                end
                if spec.fixedScale and not (spec.pickMeshOnce or spec.meshFromTarget) then
                    err(id, "props." .. tostring(ref) .. ".fixedScale requires mesh selection")
                end
                if spec.worldScale ~= nil then
                    local basis = type(spec.worldScale) == "table" and spec.worldScale.basis
                    local finite = function(v) return type(v) == "number" and v == v and v > -math.huge and v < math.huge end
                    if type(basis) ~= "table" or #basis ~= 3 or not (finite(basis[1]) and finite(basis[2]) and finite(basis[3])) then
                        err(id, "props." .. tostring(ref) .. ".worldScale.basis must contain three finite numbers")
                    end
                    local keep = type(spec.worldScale) == "table" and spec.worldScale.keep
                    if keep ~= nil then
                        local ok = type(keep) == "table"
                        for _, axis in ipairs(ok and keep or {}) do
                            if axis ~= "x" and axis ~= "y" and axis ~= "z" then ok = false end
                        end
                        if not ok then err(id, "props." .. tostring(ref) .. ".worldScale.keep must list axes x, y or z") end
                    end
                    if not (spec.pickMeshOnce or spec.meshFromTarget) or spec.fixedScale then
                        err(id, "props." .. tostring(ref) .. ".worldScale requires mesh selection and excludes fixedScale")
                    end
                end
            end
        end
    end
    if def.cleanupEquipment ~= nil then
        if type(def.cleanupEquipment) ~= "table" or #def.cleanupEquipment == 0 then
            err(id, "cleanupEquipment must be a non-empty array of record IDs")
        else
            for _, recordId in ipairs(def.cleanupEquipment) do
                if type(recordId) ~= "string" or recordId == "" then
                    err(id, "cleanupEquipment entries must be non-empty record IDs")
                end
            end
        end
    end

    local roles = def.roles
    if type(roles) ~= "table" or next(roles) == nil then
        err(id, "roles must be a non-empty object")
        return nil, diag
    end
    for roleId, roleSpec in pairs(roles) do
        local pick = type(roleSpec) == "table" and type(roleSpec.resolve) == "table" and roleSpec.resolve.pick
        if pick and pick ~= "nearest" and pick ~= "random" then
            err(id, "role '" .. tostring(roleId) .. "' resolve.pick must be \"nearest\" or \"random\"")
        end
        local resolve = type(roleSpec) == "table" and roleSpec.resolve
        local offers = type(resolve) == "table" and resolve.offersAny
        if offers then
            local ok = type(offers) == "table" and #offers > 0
            for _, name in ipairs(ok and offers or {}) do
                ok = ok and type(name) == "string" and name ~= ""
            end
            if not ok then
                err(id, "role '" .. tostring(roleId) .. "' resolve.offersAny must be a list of service names")
            end
        end
    end
    local targets = def.targets or {}
    if type(targets) ~= "table" then
        err(id, "targets must be an object")
        targets = {}
    end
    local itemPools = def.itemPools or {}
    if type(itemPools) ~= "table" then
        err(id, "itemPools must be an object")
        itemPools = {}
    end
    for poolId, spec in pairs(itemPools) do
        if type(spec) ~= "table" or type(spec.records) ~= "table" or #spec.records == 0 then
            err(id, "itemPool '" .. tostring(poolId) .. "' requires a non-empty records array")
        elseif spec.weights ~= nil and type(spec.weights) ~= "table" then
            err(id, "itemPool '" .. tostring(poolId) .. "' weights must be an array")
        end
    end


    local function validateSelectorShape(selector, where)
        local tlist = selector.type
        if tlist ~= nil then
            if type(tlist) ~= "table" then
                err(id, where .. " selector.type must be an array")
            else
                for _, tn in ipairs(tlist) do
                    if not SELECTOR_TYPES[tn] then
                        err(id, where .. " unknown selector type '" .. tostring(tn) .. "'")
                    end
                end
            end
        end
        if selector.keys ~= nil and type(selector.keys) ~= "table" then
            err(id, where .. " selector.keys must be an array")
        end
    end






    local function validateBindingRef(spec, where)
        if type(spec) == "string" then
            if spec == "" then
                err(id, where .. " binding reference must be non-empty")
            elseif not profileBindingNames()[string.lower(spec)] then
                err(id, where .. " binding references unknown profile binding '" .. tostring(spec) .. "'")
            else
                local boundPurpose = profileBindingPurposes()[string.lower(spec)]
                if boundPurpose ~= nil and not SEQUENCE_BINDING_PURPOSES[boundPurpose] then
                    err(id, where .. " binding '" .. tostring(spec) .. "' purpose '"
                        .. tostring(boundPurpose)
                        .. "' has no sequence establishment producer (seat|bed only)")
                end
            end
            return
        end
        if type(spec) ~= "table" then
            err(id, where .. " binding must be a profile binding name or an object")
            return
        end
        local owner = spec.owner
        if owner ~= nil then
            if type(owner) ~= "table" or not BINDING_OWNER_TYPES[owner.type]
                or type(owner.id) ~= "string" or owner.id == "" then
                err(id, where .. " binding.owner must be { type = npc|role|sequence|routine|sermon|gathering|idle, id = '...' }")
            end
        end
        if not BINDING_PURPOSES[spec.purpose] then
            err(id, where .. " binding.purpose must be seat|bed|target|arrival|idle")
        elseif not SEQUENCE_BINDING_PURPOSES[spec.purpose] then
            err(id, where .. " binding.purpose '" .. tostring(spec.purpose)
                .. "' has no sequence establishment producer (seat|bed only)")
        end
        if not BINDING_MODES[spec.mode] then
            err(id, where .. " binding.mode must be hard|preferred")
        end
        if spec.fallback ~= nil and not BINDING_FALLBACKS[spec.fallback] then
            err(id, where .. " binding.fallback must be live|ordinary_assignment|fail_step|door")
        elseif spec.mode == "hard" and spec.fallback == nil then
            warn(id, where .. " hard binding without an explicit fallback defaults to fail_step")
        end
        if spec.selector ~= nil then
            if type(spec.selector) ~= "table" then
                err(id, where .. " binding.selector must be an object")
            else
                validateSelectorShape(spec.selector, where .. " binding")
            end
        end
        local function checkStringList(value, label)
            if value == nil then return end
            local okShape = type(value) == "string" and value ~= ""
            if type(value) == "table" then
                okShape = #value > 0
                for _, entry in ipairs(value) do
                    if type(entry) ~= "string" then okShape = false end
                end
            end
            if not okShape then
                err(id, where .. " binding." .. label .. " must be a string or non-empty string array")
            end
        end
        checkStringList(spec.recordId, "recordId")
        checkStringList(spec.model, "model")
        if spec.yaw ~= nil and not isNum(spec.yaw) then
            err(id, where .. " binding.yaw must be a number")
        end
        if spec.yawTolerance ~= nil and (not isNum(spec.yawTolerance) or spec.yawTolerance < 0) then
            err(id, where .. " binding.yawTolerance must be a non-negative number")
        end
        if spec.slot ~= nil and (not isNum(spec.slot) or spec.slot % 1 ~= 0 or spec.slot < 1) then
            err(id, where .. " binding.slot must be an integer >= 1")
        end
        if spec.area ~= nil and type(spec.area) ~= "table" then
            err(id, where .. " binding.area must be an object")
        end
        if spec.placementKey ~= nil
            and (type(spec.placementKey) ~= "string"
                or not spec.placementKey:match("^entry:[%w_]+:[0-9a-f]+$")) then
            err(id, where .. " binding.placementKey must be an exact entry:<kind>:<hash> key")
        end
        if spec.selector == nil and spec.recordId == nil and spec.model == nil then
            err(id, where .. " binding needs a selector/recordId/model identity source")
        end
    end


    for tname, tspec in pairs(targets) do
        if type(tspec) ~= "table" then
            err(id, "target '" .. tostring(tname) .. "' must be an object")
        else
            if tspec.reserve ~= nil and type(tspec.reserve) ~= "boolean" then
                err(id, "target '" .. tostring(tname) .. "' reserve must be a boolean")
            end
            if tspec.reservationId ~= nil and (type(tspec.reservationId) ~= "string"
                or tspec.reservationId == "") then
                err(id, "target '" .. tostring(tname) .. "' reservationId must be a non-empty string")
            end
            if tspec.source ~= nil then
            if tspec.source ~= "nativeOrigin" and tspec.source ~= "currentPosition"
                and tspec.source ~= "routinePose" then
                err(id, "target '" .. tname .. "' source must be \"nativeOrigin\", \"currentPosition\" or \"routinePose\"")
            end
        elseif type(tspec.position) == "table" then

            local p = tspec.position
            if type(p.x) ~= "number" or type(p.y) ~= "number" or type(p.z) ~= "number" then
                err(id, "target '" .. tname .. "' position needs numeric x, y and z")
            end
            if tspec.yaw ~= nil and type(tspec.yaw) ~= "number" then
                err(id, "target '" .. tname .. "' yaw must be a number")
            end
        else
            local selector = tspec.selector
            local hasBinding = type(tspec.binding) == "string" or type(tspec.binding) == "table"
            if type(selector) == "table" then
                validateSelectorShape(selector, "target '" .. tname .. "'")
            elseif type(selector) ~= "string" and type(tspec.profile) ~= "string" and not hasBinding
                and type(tspec.keys) ~= "table" and type(tspec.keysFrom) ~= "string" and tspec.kinds == nil then
                err(id, "target '" .. tname .. "' requires a selector object, profile slot set name, "
                    .. "profile browse block name, keys list, or binding reference")
            end
            if tspec.binding ~= nil then
                validateBindingRef(tspec.binding, "target '" .. tname .. "'")
            end


            if tspec.keysFrom ~= nil then
                if type(tspec.keysFrom) ~= "string" or not tspec.keysFrom:find("^[^%.]+%.[^%.]+$") or tspec.keys ~= nil then
                    err(id, "target '" .. tname .. "' keysFrom must name \"<definition>.<target>\" and replaces keys")
                else

                    tspec.keys = {}
                end
            end
            if tspec.kinds ~= nil then
                local ok = type(tspec.kinds) == "table" and #tspec.kinds > 0 and tspec.keys == nil
                    and tspec.keysFrom == nil
                local seenKinds = {}
                for _, entry in ipairs(ok and tspec.kinds or {}) do
                    local good = type(entry) == "table" and type(entry.kind) == "string" and entry.kind ~= ""
                        and not seenKinds[entry.kind]
                    if good then
                        local from, own = entry.keysFrom, entry.keys
                        good = (type(from) == "string" and from:find("^[^%.]+%.[^%.]+$") ~= nil and own == nil)
                            or (from == nil and type(own) == "table" and #own > 0)
                        for _, key in ipairs(good and own or {}) do
                            good = good and type(key) == "table"
                        end
                    end
                    if not good then ok = false break end
                    seenKinds[entry.kind] = true
                end
                if ok then
                    tspec.keys = {}
                else
                    err(id, "target '" .. tname .. "' kinds must be { kind, keysFrom | keys } rows with distinct "
                        .. "kinds and replaces keys")
                end
            end
            local forSale = tspec.forSale
            if forSale ~= nil then
                if type(forSale) ~= "table" or type(tspec.keys) ~= "table" then
                    err(id, "target '" .. tname .. "' forSale must be an object on a keys target")
                else
                    if forSale.by ~= nil and not (type(def.roles) == "table" and def.roles[forSale.by]) then
                        err(id, "target '" .. tname .. "' forSale.by must name a role")
                    end
                    local least = forSale.minOwned
                    if least ~= nil and not (isNum(least) and least >= 1 and least % 1 == 0) then
                        err(id, "target '" .. tname .. "' forSale.minOwned must be an integer >= 1")
                    end
                    if forSale.widen ~= nil and type(forSale.widen) ~= "boolean" then
                        err(id, "target '" .. tname .. "' forSale.widen must be true or false")
                    end
                end
            end
            if tspec.ownedBy ~= nil and not (type(tspec.keys) == "table" and type(def.roles) == "table"
                and def.roles[tspec.ownedBy]) then
                err(id, "target '" .. tname .. "' ownedBy must name a role, on a keys target")
            end
            if tspec.order ~= nil and not (tspec.order == "stroll" and type(tspec.keys) == "table") then
                err(id, "target '" .. tname .. "' order must be \"stroll\", on a keys target")
            end
            local function checkStand(stand, what)
                if stand.offset ~= nil then
                    local pos = position(stand.offset)
                    if not pos then
                        err(id, "target '" .. tname .. "' " .. what .. " has malformed offset")
                    else
                        stand.offset = pos
                    end
                end
                for _, field in ipairs({ "yawOffset", "reach", "lerpSeconds", "maxShift" }) do
                    if stand[field] ~= nil and not tonumber(stand[field]) then
                        err(id, "target '" .. tname .. "' " .. what .. "." .. field .. " must be a number")
                    end
                end
                local rise = stand.rise
                if rise ~= nil and (type(rise) ~= "table"
                        or (rise.min ~= nil and not tonumber(rise.min))
                        or (rise.max ~= nil and not tonumber(rise.max))) then
                    err(id, "target '" .. tname .. "' " .. what .. ".rise must be { min, max } numbers")
                end
            end
            local keys = tspec.keys
            if keys ~= nil and type(keys) ~= "table" then
                err(id, "target '" .. tname .. "' keys must be an array")
            elseif type(keys) == "table" then
                for ki, key in ipairs(keys) do
                    if type(key) ~= "string" and type(key) ~= "table" then
                        err(id, "target '" .. tname .. "' key " .. tostring(ki) .. " must be a string or an object")
                    end
                    if type(key) == "table" and key.placedAt ~= nil then
                        local at = position(key.placedAt)
                        if not at or type(key.recordId) ~= "string" then
                            err(id, "target '" .. tname .. "' key " .. tostring(ki)
                                .. " placedAt must be an { x, y, z } reference position beside a recordId")
                        else
                            key.placedAt = at
                        end
                    end
                    if type(key) == "table" and key.placedTolerance ~= nil
                        and not (key.placedAt ~= nil and isNum(key.placedTolerance) and key.placedTolerance > 0) then
                        err(id, "target '" .. tname .. "' key " .. tostring(ki) .. " placedTolerance must be a positive number beside placedAt")
                    end
                    if type(key) == "table" and key.stand ~= nil then
                        if type(key.stand) ~= "table" or key.stands ~= nil then
                            err(id, "target '" .. tname .. "' key " .. tostring(ki) .. " stand must be an object, without stands")
                        else
                            checkStand(key.stand, "key " .. tostring(ki) .. " stand")
                        end
                    end
                    if type(key) == "table" and key.stands ~= nil and key.placedAt == nil then
                        err(id, "target '" .. tname .. "' key " .. tostring(ki) .. " stands need the placedAt of the checked reference")
                    elseif type(key) == "table" and key.stands ~= nil then
                        local ok = type(key.stands) == "table" and #key.stands > 0
                        for _, stand in ipairs(ok and key.stands or {}) do
                            local pos = type(stand) == "table" and position(stand.offset) or nil
                            if not pos or (stand.yawOffset ~= nil and not tonumber(stand.yawOffset)) then ok = false break end
                            stand.offset = pos
                        end
                        if not ok then
                            err(id, "target '" .. tname .. "' key " .. tostring(ki)
                                .. " stands must be { offset, yawOffset } points in the object's frame")
                        end
                    end
                end
            end
            local visits = tspec.visits
            if visits ~= nil then
                if type(visits) ~= "table" then
                    err(id, "target '" .. tname .. "' visits must be an object")
                else
                    if visits.min ~= nil and not tonumber(visits.min) then
                        err(id, "target '" .. tname .. "' visits.min must be a number")
                    end
                    if visits.max ~= nil and not tonumber(visits.max) then
                        err(id, "target '" .. tname .. "' visits.max must be a number")
                    end
                    local minV, maxV = tonumber(visits.min), tonumber(visits.max)
                    if minV and (minV < 1 or minV % 1 ~= 0) then
                        err(id, "target '" .. tname .. "' visits.min must be an integer >= 1")
                    end
                    if maxV and (maxV < 1 or maxV % 1 ~= 0) then
                        err(id, "target '" .. tname .. "' visits.max must be an integer >= 1")
                    end
                    if minV and maxV and maxV < minV then
                        err(id, "target '" .. tname .. "' visits.max must be >= visits.min")
                    end
                end
            end
            if tspec.profile ~= nil and type(tspec.profile) ~= "string" then
                err(id, "target '" .. tname .. "' profile must be a string")
            end
            local function normalizeSlots(slots, what)
                if slots ~= nil and type(slots) ~= "table" then
                    err(id, "target '" .. tname .. "' " .. what .. " must be an object")
                elseif type(slots) == "table" then
                    for sname, sspec in pairs(slots) do
                        if not KNOWN_SLOTS[sname] then
                            err(id, "target '" .. tname .. "' unknown slot '" .. tostring(sname) .. "'")
                        elseif type(sspec) == "table" and sspec.offset ~= nil then
                            local pos = position(sspec.offset)
                            if not pos then
                                err(id, "target '" .. tname .. "' slot '" .. sname .. "' has malformed offset")
                            else
                                sspec.offset = pos
                            end
                        end
                    end
                end
            end
            normalizeSlots(tspec.slots, "slots")
            if tspec.required ~= nil and (type(tspec.required) ~= "boolean" or type(tspec.keys) ~= "table") then
                err(id, "target '" .. tname .. "' required must be a boolean on a keys target")
            end
            local stand = tspec.stand
            if stand ~= nil then
                if type(stand) ~= "table" or type(tspec.keys) ~= "table" then
                    err(id, "target '" .. tname .. "' stand must be an object on a keys target")
                else
                    checkStand(stand, "stand")
                end
            end
            if tspec.sides ~= nil then
                if type(tspec.sides) ~= "table" or #tspec.sides == 0 then
                    err(id, "target '" .. tname .. "' sides must be a non-empty array")
                else
                    for _, side in ipairs(tspec.sides) do
                        normalizeSlots(side, "side")
                    end
                end
            end
        end
        end
    end

    if def.excludeBeast ~= nil and type(def.excludeBeast) ~= "boolean" then
        err(id, "excludeBeast must be a boolean")
    end
    if def.unaware ~= nil and type(def.unaware) ~= "boolean" then
        err(id, "unaware must be a boolean")
    end
    if def.tableForm ~= nil and (type(def.tableForm) ~= "string" or def.tableForm == "" or def.tableForm == id) then
        err(id, "tableForm must name another definition")
    end
    for _, key in ipairs({ "avoidSurface", "needsTable" }) do
        if def[key] ~= nil and type(def[key]) ~= "boolean" then err(id, key .. " must be a boolean") end
    end
    if def.tags ~= nil then
        local ok = type(def.tags) == "table" and #def.tags > 0
        for _, t in ipairs(ok and def.tags or {}) do
            if type(t) ~= "string" or t == "" then ok = false end
        end
        if not ok then err(id, "tags must be a non-empty list of names") end
    end
    if def.filler ~= nil and type(def.filler) ~= "boolean" then
        err(id, "filler must be a boolean")
    end
    if def.pose ~= nil and def.pose ~= "lean" then
        err(id, "pose must be \"lean\"")
    end
    if def.consumes ~= nil then
        local c = def.consumes
        if type(c) ~= "table" or type(c.role) ~= "string" or type(def.roles) ~= "table" or def.roles[c.role] == nil then
            err(id, "consumes needs a role the definition declares")
        else
            local kindsErr = c.kinds ~= nil and consumeKindsError(c.kinds, "consumes.kinds") or nil
            if kindsErr then err(id, kindsErr) end
            if c.servedBy ~= nil and (type(c.servedBy) ~= "string" or def.roles[c.servedBy] == nil
                or c.servedBy == c.role) then
                err(id, "consumes.servedBy must name another declared role")
            end
            if c.exterior ~= nil and type(c.exterior) ~= "boolean" then
                err(id, "consumes.exterior must be a boolean")
            end
            if c.shares ~= nil then
                local ok = type(c.shares) == "table" and next(c.shares) ~= nil
                for kind, share in pairs(ok and c.shares or {}) do
                    ok = ok and consumeKindsError({ kind }, "consumes.shares") == nil
                        and type(share) == "number" and share > 0 and share < 1
                end
                if not ok then err(id, "consumes.shares must map kinds to a number between 0 and 1") end
            end
            for key in pairs(c) do
                if key ~= "role" and key ~= "kinds" and key ~= "servedBy" and key ~= "exterior" and key ~= "shares" then
                    err(id, "consumes has unknown field '" .. tostring(key) .. "'")
                end
            end
        end
    end
    if def.protectSolo ~= nil and type(def.protectSolo) ~= "boolean" then
        err(id, "protectSolo must be a boolean")
    end
    if def.interruptsSolo ~= nil and type(def.interruptsSolo) ~= "boolean" then
        err(id, "interruptsSolo must be a boolean")
    end
    if def.inventoryPolicy ~= nil and def.inventoryPolicy ~= "disabled"
        and def.inventoryPolicy ~= "simulation" and def.inventoryPolicy ~= "strict" then
        err(id, "inventoryPolicy must be disabled, simulation or strict")
    end

    local steps = def.steps
    if type(steps) ~= "table" or #steps == 0 then
        err(id, "steps must be a non-empty array")
        return nil, diag
    end




    local WEAPON_KINDS = { oneHand = true, twoClose = true, twoWide = true, none = true }


    local function pairedStepError(step, action)
        if type(step.animation) == "string" and step.animation:find("{mesh}", 1, true) then
            local count = 0
            for _, cue in ipairs(type(step.cues) == "table" and step.cues or {}) do
                local prop = type(cue) == "table" and cue.action == "prop.attach"
                    and type(def.props) == "table" and def.props[cue.ref]
                if type(prop) == "table" and (prop.pickMeshOnce or prop.meshFromTarget) then count = count + 1 end
            end
            if action ~= "animate" or count ~= 1 then
                return "{mesh} in an animation requires one mesh-selecting attach cue"
            end
        end
        if step.meet ~= nil then
            if action ~= "moveTo" or step.anchor == nil then return "meet is only valid on a moveTo with an anchor" end
            if type(step.meet) ~= "table" then return "meet must be an object" end
            if step.meet.spacing ~= nil and not ((tonumber(step.meet.spacing) or 0) > 0) then
                return "meet spacing must be > 0"
            end
            if step.meet.blocked ~= nil and not MEET_BLOCKED[step.meet.blocked] then
                return "meet blocked must be \"walk\" or \"stay\""
            end
        end
        if step.across ~= nil and (step.across ~= true or action ~= "moveTo" or step.anchor == nil
                or step.meet ~= nil or step.distance ~= nil) then
            return "across is only valid as true on a moveTo with an anchor, without meet or distance"
        end
        local overlay = step.seatOverlay
        if overlay ~= nil then
            if action ~= "pose" or (step.posture or step.pose) ~= "sit" then
                return "seatOverlay is only valid on a sit pose"
            end
            if type(overlay) ~= "table" then return "seatOverlay must be an object" end
            if not (step.animation and step.mask) then return "seatOverlay needs the step's animation and mask" end
            for key in pairs(overlay) do
                if key ~= "bands" then return "seatOverlay has unknown key '" .. tostring(key) .. "'" end
            end
            local bands = overlay.bands
            if type(bands) ~= "table" or type(bands.fitStep) ~= "string" or bands.fitStep == "" then
                return "seatOverlay bands needs a fitStep"
            end
            if type(bands.groups) ~= "table" or next(bands.groups) == nil then
                return "seatOverlay bands needs groups"
            end
            for fit, group in pairs(bands.groups) do
                if tonumber(fit) == nil or type(group) ~= "string" or group == "" then
                    return "seatOverlay bands groups map a fit to an animation"
                end
            end
        end
        if step.propBones ~= nil then
            if action ~= "animate" then return "propBones is only valid on animate" end
            if type(step.propBones) ~= "table" or next(step.propBones) == nil then
                return "propBones must be a non-empty object"
            end
            for ref, bone in pairs(step.propBones) do
                if type(def.props) ~= "table" or def.props[ref] == nil then
                    return "propBones names unknown prop '" .. tostring(ref) .. "'"
                end
                if type(bone) ~= "string" or bone == "" then return "propBones values must be bone names" end
            end
        end
        local ratioNames = hasRatioToken(step.animation) or (type(overlay) == "table" and hasRatioToken(overlay.carry))
        local spec = step.heightRatio
        if spec == nil then
            if ratioNames then return "{ratio} in an animation name needs heightRatio" end
            return nil
        end
        if action ~= "animate" and action ~= "moveTo" and action ~= "pose" then
            return "heightRatio is only valid on animate, moveTo and pose"
        end
        if type(spec) ~= "table" or not roles[spec.partner] then return "heightRatio partner must be a defined role" end
        if spec.partner == step.role then return "heightRatio partner must be another role" end
        if spec.values ~= nil then
            if type(spec.values) ~= "table" or #spec.values == 0 then return "heightRatio values must be a non-empty array" end
            for _, value in ipairs(spec.values) do
                if not ((tonumber(value) or 0) > 0) then return "heightRatio values must be positive numbers" end
            end
        end
        if not ratioNames then return "heightRatio needs {ratio} in the step's animation" end
        if action == "pose" and (step.posture or step.pose) == "sit" and hasRatioToken(step.animation) then
            return "a sit pose takes {ratio} only in seatOverlay carry"
        end
        return nil
    end

    local function equipmentPresentationError(spec, step, action)
        if action ~= "animate" or step.animation or step.fitVariants or step.weaponVariants or step.duration
            or step.startKey or step.stopKey or step.forceLoop or (tonumber(step.loops) or 1) ~= 1 then
            return "equipmentPresentation needs an uncut, non-looping animate step with no other selector"
        end
        if type(spec) ~= "table" or spec.slot ~= "Helmet" then return "equipmentPresentation requires slot Helmet" end
        for _, key in ipairs({ "animation", "bone", "takeKey", "restoreKey" }) do
            if type(spec[key]) ~= "string" or spec[key] == "" then return "equipmentPresentation requires " .. key end
        end
        if spec.takeKey == spec.restoreKey then return "equipmentPresentation needs distinct text keys" end
        if spec.closedHelmets ~= nil and type(spec.closedHelmets) ~= "boolean" then
            return "equipmentPresentation closedHelmets must be a boolean"
        end
        local variants = spec.variants
        if type(variants) ~= "table" or next(variants) == nil then return "equipmentPresentation requires variants" end
        for mesh, variant in pairs(variants) do
            if type(mesh) ~= "string" or not mesh:match("^meshes/.+%.nif$") or mesh ~= mesh:lower()
                or mesh:find("\\", 1, true) or type(variant) ~= "table" then
                return "equipmentPresentation variants require normalized mesh paths"
            end
            if variant.femaleMesh ~= nil and (type(variant.femaleMesh) ~= "string" or not variants[variant.femaleMesh]) then
                return "equipmentPresentation femaleMesh must name a fitted variant"
            end
            if variant.beast ~= nil and type(variant.beast) ~= "boolean" then
                return "equipmentPresentation beast must be a boolean"
            end
            local fitError = PropAlignment.validate({ transform = variant.transform })
            if fitError then return "equipmentPresentation " .. mesh .. " " .. fitError end
        end
    end

    local function animateExtrasError(step, action, timeout)
        if step.equipmentPresentation ~= nil then
            local error = equipmentPresentationError(step.equipmentPresentation, step, action)
            if error then return error end
        end
        if step.weaponVariants ~= nil then
            if action ~= "animate" then return "weaponVariants is only valid on animate" end
            if type(step.weaponVariants) ~= "table" or next(step.weaponVariants) == nil then
                return "weaponVariants must be a non-empty object"
            end
            for kind, group in pairs(step.weaponVariants) do
                if not WEAPON_KINDS[kind] then
                    return "weaponVariants key " .. tostring(kind) .. " must be oneHand, twoClose, twoWide or none"
                end
                if type(group) ~= "string" or group == "" then return "weaponVariants values must be animation groups" end
            end
        end
        if action == "seatLean" and type(step.lean) ~= "boolean" then
            return "seatLean needs lean: true (lean in) or false (back upright)"
        end
        if step.lean ~= nil and action == "animate" then

            local work = type(step.lean) == "table" and step.lean.work or nil
            local upright = type(step.lean) == "table" and step.lean.upright
            local pieces = type(step.lean) == "table" and step.lean.pieces or nil
            if not (step.lean == true or (upright == true and work == nil)
                or (upright == nil and type(work) == "string" and work ~= "")
                or (pieces ~= nil and work == nil and (upright == nil or upright == true))) then
                return "lean on an animate step needs true, { upright = true }, { work = <suffix> } or { pieces = [...] }"
            end
            if pieces ~= nil then
                if type(pieces) ~= "table" or #pieces < 2 then
                    return "lean pieces must list at least a setup and a put-away"
                end
                local names = {}
                for i, piece in ipairs(pieces) do
                    if type(piece) == "table" then
                        local loops, loopsMax = piece.loops, piece.loopsMax or piece.loops
                        if i == 1 or i == #pieces then return "lean pieces start and end on a plain piece" end
                        if type(piece.loop) ~= "string" or piece.loop == "" or type(loops) ~= "number"
                            or loops % 1 ~= 0 or loops < 1 or type(loopsMax) ~= "number" or loopsMax % 1 ~= 0
                            or loopsMax < loops then
                            return "a lean loop piece is { loop = <suffix>, loops = n >= 1, loopsMax = m >= n }"
                        end
                        names[piece.loop] = true
                    elseif type(piece) == "string" and piece ~= "" then
                        names[piece] = true
                    else
                        return "lean pieces are suffixes or loop pieces"
                    end
                end
                for ci, cue in ipairs(type(step.cues) == "table" and step.cues or {}) do
                    if type(cue) == "table" and cue.piece ~= nil and not names[cue.piece] then
                        return "cue " .. ci .. " piece must name one of the step's lean pieces"
                    end
                end
            end
            local fit = step.fitVariants
            if type(fit) ~= "table" or type(fit.variants) ~= "table" or #fit.variants == 0 or fit.sameAs then
                return "a lean step needs its own fitVariants variants (one per counter height)"
            end
            for i, v in ipairs(fit.variants) do
                local height = tonumber(v.fit)
                if not (height and height % 2 == 0 and height >= 52 and height <= 82) then
                    return "lean step variant " .. i .. " fit must be an even counter height 52-82"
                end
            end
            if step.standAt ~= nil or step.seatLean ~= nil then return "a lean step neither walks nor seat-leans" end
        elseif step.lean ~= nil and action ~= "seatLean" then
            return "lean is only valid on seatLean or an animate step"
        end
        if step.seatLean ~= nil and (action ~= "animate"
                or (step.seatLean ~= "in" and step.seatLean ~= "out" and step.seatLean ~= "around"
                    and step.seatLean ~= "with")) then
            return "seatLean on an animate step is \"in\" (lean before the clip), \"with\" (with it), \"out\" (after it) or \"around\" (both)"
        end
        if step.equipBest ~= nil then
            if action ~= "stance" then return "equipBest is only valid on stance" end
            if type(step.equipBest) ~= "boolean" then return "equipBest must be a boolean" end
        end
        if step.exits ~= nil then
            if action ~= "animate" then return "exits is only valid on animate" end
            if type(step.exits) ~= "boolean" then return "exits must be a boolean" end
        end
        if step.finishLoop ~= nil then
            if action ~= "animate" then return "finishLoop is only valid on animate" end
            if type(step.finishLoop) ~= "boolean" then return "finishLoop must be a boolean" end
            if step.finishLoop and not tonumber(step.duration) then return "finishLoop needs a duration" end
            if step.finishLoop and step.exits == true then return "finishLoop and exits are exclusive" end
        end
        local pairErr = pairedStepError(step, action)
        if pairErr then return pairErr end
        if step.baseLayer ~= nil then
            if action ~= "animate" then return "baseLayer is only valid on animate" end
            if step.baseLayer ~= "keep" and step.baseLayer ~= "clear" then
                return "baseLayer must be \"keep\" or \"clear\""
            end
            if step.baseLayer == "keep" and step.mask ~= nil then return "a kept baseLayer plays unmasked" end
        end
        if step.rootTrackScale ~= nil and (step.rootTrackScale ~= "body" or step.rootTrack == nil) then
            return "rootTrackScale must be \"body\" on a step with a rootTrack"
        end
        if step.standAt ~= nil then
            local tname = action == "animate" and type(step.standAt) == "string" and step.standAt:match("^([^%.]+)%.[^%.]+$")
            if not (tname and type(def.targets) == "table" and def.targets[tname] ~= nil) then
                return "standAt must name \"<target>.<slot>\" of a declared target on animate"
            end
            if step.fitVariants ~= nil then return "standAt and fitVariants are exclusive" end
        end
        if step.animationChoices ~= nil then
            local choices = step.animationChoices
            if action ~= "animate" or type(choices) ~= "table" or #choices == 0 then
                return "animationChoices must be a non-empty array on animate"
            end
            for i, choice in ipairs(choices) do
                if type(choice) ~= "table" or type(choice.animation) ~= "string" or choice.animation == "" then
                    return "animationChoices " .. i .. " needs an animation"
                end
                for ref, mesh in pairs(choice.propMeshes or {}) do
                    if type(def.props) ~= "table" or def.props[ref] == nil or type(mesh) ~= "string" or mesh == "" then
                        return "animationChoices " .. i .. " propMeshes must map declared props to mesh paths"
                    end
                end
            end
        end
        if step.secondsMax ~= nil then
            if action ~= "wait" then return "secondsMax is only valid on wait" end
            local seconds, secondsMax = tonumber(step.seconds), tonumber(step.secondsMax)
            if not seconds then return "secondsMax needs seconds" end
            if not secondsMax or secondsMax <= seconds then return "secondsMax must be greater than seconds" end
        end
        if step.chance ~= nil then
            if action ~= "speak" then return "chance is only valid on speak" end
            local chance = tonumber(step.chance)
            if not chance or chance <= 0 or chance >= 100 then return "chance must be a percentage above 0 and below 100" end
        end
        if step.loopsMax ~= nil then
            if action ~= "animate" then return "loopsMax is only valid on animate" end
            local loops, loopsMax = tonumber(step.loops), tonumber(step.loopsMax)
            if not loops or loops % 1 ~= 0 then return "loopsMax needs a whole number of loops" end
            if not loopsMax or loopsMax % 1 ~= 0 or loopsMax <= loops then
                return "loopsMax must be a whole number greater than loops"
            end
        end
        if step.durationMax == nil then return nil end
        if action ~= "animate" then return "durationMax is only valid on animate" end
        local duration, durationMax = tonumber(step.duration), tonumber(step.durationMax)
        if not duration then return "durationMax needs a duration" end
        if not durationMax or durationMax <= duration then return "durationMax must be greater than duration" end
        if durationMax >= (timeout or 30) then
            return "durationMax (" .. tostring(durationMax) .. ") must be < timeout (" .. tostring(timeout or 30) .. ")"
        end
        return nil
    end


    local function validateStepCues(step, sid)
        if step.cues == nil then return end
        if step.action ~= "animate" then
            err(id, "step '" .. sid .. "' cues are only supported on animate")
        elseif type(step.cues) ~= "table" or #step.cues == 0 then
            err(id, "step '" .. sid .. "' cues must be a non-empty array")
        else
            local lastAt = -1
            local maxAt = tonumber(step.duration) or tonumber(step.timeout) or 30
            for ci, cue in ipairs(step.cues) do
                local where = "step '" .. sid .. "' cue " .. tostring(ci)
                if type(cue) ~= "table" then
                    err(id, where .. " must be an object")
                else
                    if cue.lastPass ~= nil and type(cue.lastPass) ~= "boolean" then
                        err(id, where .. " lastPass must be a boolean")
                    end
                    local at = tonumber(cue.at)
                    if not at or at < 0 then
                        err(id, where .. " needs a nonnegative numeric at")
                    elseif at < lastAt then
                        err(id, where .. " cues must be sorted by at")
                    else
                        lastAt = at
                        if at > maxAt + 1 then
                            err(id, where .. " at exceeds the step duration/timeout window")
                        end
                    end
                    if cue.atKey ~= nil and (type(cue.atKey) ~= "string" or cue.atKey == "") then
                        err(id, where .. " atKey must be a non-empty text key name")
                    end
                    if cue.piece ~= nil and not (type(step.lean) == "table" and step.lean.pieces) then
                        err(id, where .. " piece is only valid on a lean step with pieces")
                    end
                    local cueAction = tostring(cue.action or "")
                    if cueAction == "prop.attach" or cueAction == "prop.clear" then
                        if type(cue.ref) ~= "string" or cue.ref == "" then
                            err(id, where .. " " .. cueAction .. " requires ref")
                        end
                    elseif cueAction == "sound" then
                        local named = cue.sound ~= nil and cue.sound or cue.file
                        if type(named) ~= "string" or named == "" then
                            err(id, where .. " sound requires file or sound")
                        end
                    elseif cueAction == "speak" then
                        if not cue.snippet then
                            err(id, where .. " speak requires snippet")
                        end
                    elseif cueAction == "orient" then
                        if cue.toward == nil and cue.yaw == nil then
                            err(id, where .. " orient requires toward or yaw")
                        end
                    elseif cueAction == "vfx" then
                        if type(cue.model) ~= "string" and type(cue.static) ~= "string" then
                            err(id, where .. " vfx requires model or static")
                        end
                    else
                        err(id, where .. " unknown cue action '" .. cueAction .. "'")
                    end
                    if cue.every ~= nil then
                        local every = tonumber(cue.every)
                        if not every or every <= 0 then
                            err(id, where .. " every must be a positive number")
                        elseif cueAction ~= "sound" and cueAction ~= "vfx" then
                            err(id, where .. " every is only supported on sound and vfx cues")
                        end
                    end
                    if cue.chance ~= nil then
                        local chance = tonumber(cue.chance)
                        if not chance or chance <= 0 or chance > 100 then
                            err(id, where .. " chance must be a percentage above 0 and at most 100")
                        elseif cueAction ~= "sound" and cueAction ~= "vfx" and cueAction ~= "speak" then
                            err(id, where .. " chance is only supported on sound, vfx and speak cues")
                        end
                    end
                end
            end
        end
    end

    local stepById, order = {}, {}
    for i, step in ipairs(steps) do
        if type(step) ~= "table" then
            err(id, "steps[" .. i .. "] is not an object")
        else
            local sid = step.id
            if type(sid) ~= "string" or sid == "" then
                err(id, "steps[" .. i .. "] missing id")
            elseif stepById[sid] then
                err(id, "duplicate step id '" .. sid .. "'")
            else
                stepById[sid] = step
                order[#order + 1] = sid
                for key in pairs(step) do
                    if not KNOWN_STEP_KEYS[key] then
                        warn(id, "step '" .. sid .. "' unknown key '" .. tostring(key) .. "'")
                    end
                end
                if step.keepSeat ~= nil and not (step.action == "pose"
                        and (step.posture == "stand" or step.posture == "standing")) then
                    err(id, "step '" .. sid .. "' keepSeat is only valid on a pose step with posture \"stand\"")
                end
                if step.action == "object.disable" then
                    if step.target == nil then
                        err(id, "step '" .. sid .. "' object.disable requires a target")
                    end
                    if step.hold ~= nil and step.hold ~= "run" and step.hold ~= "routine" then
                        err(id, "step '" .. sid .. "' object.disable hold must be \"run\" or \"routine\"")
                    end
                elseif step.action == "object.enable" or step.action == "object.restock" then
                    if step.target == nil then
                        err(id, "step '" .. sid .. "' " .. step.action .. " requires a target")
                    end
                    if step.hours ~= nil and (step.action ~= "object.restock" or not ((tonumber(step.hours) or 0) > 0)) then
                        err(id, "step '" .. sid .. "' hours must be a positive number on object.restock")
                    end
                elseif step.hold ~= nil and step.action == "pose" then
                    if step.hold ~= "routine" or step.posture ~= "sit" or step.target == nil then
                        err(id, "step '" .. sid .. "' pose hold is only valid as \"routine\" on a sit pose with a target")
                    end
                end
                if step.reaction ~= nil then
                    local where = "step '" .. sid .. "' reaction"
                    local function isArray(list)
                        return type(list) == "table" and (#list > 0 or next(list) == nil)
                    end
                    local function checkLines(spec, whereLines)
                        if spec == nil then return end
                        if type(spec) ~= "table" or spec.snippet == nil then
                            err(id, whereLines .. " requires a snippet")
                            return
                        end
                        if spec.chunk ~= nil and type(spec.chunk) ~= "string" then
                            err(id, whereLines .. ".chunk must be a string")
                        end
                        if spec.say ~= nil and type(spec.say) ~= "boolean" then
                            err(id, whereLines .. ".say must be a boolean")
                        end
                    end
                    local function checkConditions(conds, whereConds, depth)
                        if conds == nil then return end
                        if type(conds) ~= "table" then
                            err(id, whereConds .. " must be an object")
                            return
                        end
                        if (depth or 0) > 2 then return end
                        for key, value in pairs(conds) do
                            if not REACTION_CONDITION_KEYS[key] then
                                err(id, whereConds .. " unknown condition key '" .. tostring(key) .. "'")
                            elseif key == "target" then
                                checkConditions(value, whereConds .. ".target", (depth or 0) + 1)
                            elseif key == "time" and type(value) == "table" then
                                for timeKey in pairs(value) do
                                    if timeKey ~= "min" and timeKey ~= "max" then
                                        err(id, whereConds .. ".time unknown key '" .. tostring(timeKey) .. "'")
                                    end
                                end
                            end
                        end
                    end
                    local function checkOutcomes(list, whereList)
                        if list == nil then return end
                        if not isArray(list) then
                            err(id, whereList .. " must be an array")
                            return
                        end
                        for oi, outcome in ipairs(list) do
                            local whereOutcome = whereList .. "[" .. oi .. "]"
                            if type(outcome) ~= "table" then
                                err(id, whereOutcome .. " must be an object")
                            else
                                if outcome.kind ~= nil and type(outcome.kind) ~= "string" then
                                    err(id, whereOutcome .. ".kind must be a string")
                                end
                                if outcome.anim ~= nil and type(outcome.anim) ~= "string" then
                                    err(id, whereOutcome .. ".anim must be a string")
                                end
                                for _, numKey in ipairs({ "mask", "duration", "weight", "radius" }) do
                                    if outcome[numKey] ~= nil and tonumber(outcome[numKey]) == nil then
                                        err(id, whereOutcome .. "." .. numKey .. " must be a number")
                                    end
                                end
                                if outcome.say ~= nil and type(outcome.say) ~= "boolean" then
                                    err(id, whereOutcome .. ".say must be a boolean")
                                end
                                checkLines(outcome.lines, whereOutcome .. ".lines")
                            end
                        end
                    end
                    local function stepHasSpeak(node)
                        if type(node) ~= "table" then return false end
                        if node.action == "speak" then return true end
                        if type(node.steps) == "table" then
                            for _, child in ipairs(node.steps) do
                                if stepHasSpeak(child) then return true end
                            end
                        end
                        return false
                    end
                    if type(step.reaction) ~= "table" then
                        err(id, where .. " must be an object")
                    else
                        local reaction = step.reaction
                        if reaction.kind ~= nil and type(reaction.kind) ~= "string" then
                            err(id, where .. ".kind must be a string")
                        end
                        if reaction.anim ~= nil and type(reaction.anim) ~= "string" then
                            err(id, where .. ".anim must be a string")
                        end
                        for _, numKey in ipairs({ "radius", "mask", "duration", "zWeight" }) do
                            if reaction[numKey] ~= nil and tonumber(reaction[numKey]) == nil then
                                err(id, where .. "." .. numKey .. " must be a number")
                            end
                        end
                        local barred = reaction.excludeService
                        if barred ~= nil and type(barred) ~= "boolean" and type(barred) ~= "string"
                            and type(barred) ~= "table" then
                            err(id, where .. ".excludeService is a boolean, a service role or a list of them")
                        end
                        if reaction.mask ~= nil and tonumber(reaction.mask) == nil then
                            err(id, where .. ".mask must be a number")
                        end
                        if reaction.duration ~= nil and tonumber(reaction.duration) == nil then
                            err(id, where .. ".duration must be a number")
                        end
                        checkConditions(reaction.listenerConditions, where .. ".listenerConditions", 0)
                        checkLines(reaction.lines, where .. ".lines")
                        checkOutcomes(reaction.outcomes, where .. ".outcomes")
                        if reaction.outcome ~= nil and type(reaction.outcome) ~= "table" then
                            err(id, where .. ".outcome must be an object")
                        end
                        if not stepHasSpeak(step) then
                            warn(id, where .. " has no speak in this step subtree; reactions are published by speak steps")
                        end
                        if reaction.responses ~= nil then
                            if not isArray(reaction.responses) then
                                err(id, where .. ".responses must be an array")
                            else
                                for ri, rule in ipairs(reaction.responses) do
                                    local whereRule = where .. ".responses[" .. ri .. "]"
                                    if type(rule) ~= "table" then
                                        err(id, whereRule .. " must be an object")
                                    else
                                        if rule.replace ~= nil and type(rule.replace) ~= "boolean" then
                                            err(id, whereRule .. ".replace must be a boolean")
                                        end
                                        if rule.weight ~= nil and tonumber(rule.weight) == nil then
                                            err(id, whereRule .. ".weight must be a number")
                                        end
                                        checkConditions(rule.conditions, whereRule .. ".conditions", 0)
                                        checkOutcomes(rule.outcomes, whereRule .. ".outcomes")
                                    end
                                end
                            end
                        end
                    end
                end
                local action = step.action
                if not KNOWN_ACTIONS[action] then
                    err(id, "step '" .. sid .. "' unknown action '" .. tostring(action) .. "'")
                else
                    if step.role == nil and ROLE_REQUIRED[action] then
                        err(id, "step '" .. sid .. "' (" .. action .. ") requires a role")
                    end
                    if step.role ~= nil and roles[step.role] == nil and action ~= "inventory.transfer" then
                        err(id, "step '" .. sid .. "' unknown role '" .. tostring(step.role) .. "'")
                    end
                    local target = step.target
                    if target ~= nil then
                        if type(target) == "table" then

                            if target.heldSeat == true then
                                if action ~= "moveTo" then
                                    err(id, "step '" .. sid .. "' target.heldSeat is only valid on moveTo")
                                end
                            elseif target.type == nil and target.recordId == nil and target.formId == nil
                                and target.formIds == nil and target.model == nil and target.modelPrefix == nil
                                and target.modelContains == nil and target.slot == nil and target.keys == nil then
                                err(id, "step '" .. sid .. "' target object is not a selector or heldSeat form")
                            end
                        else
                            local tname, slot = tostring(target):match("^([^%.]+)%.(.+)$")
                            tname = tname or tostring(target)
                            if targets[tname] == nil then
                                err(id, "step '" .. sid .. "' unknown target '" .. tname .. "'")
                            elseif slot then
                                local tspec = targets[tname]
                                local slots = type(tspec) == "table" and tspec.slots or nil
                                if slots ~= nil then
                                    if slots[slot] == nil then
                                        err(id, "step '" .. sid .. "' unknown slot '" .. slot .. "' on target '" .. tname .. "'")
                                    end
                                elseif type(tspec) == "table" then
                                    local browseTarget = type(tspec.profile) == "string"
                                        or type(tspec.visits) == "table"
                                        or type(tspec.keys) == "table"
                                        or (type(tspec.selector) == "table" and tspec.selector.keys ~= nil)
                                    local bindingTarget = type(tspec.binding) == "string"
                                        or type(tspec.binding) == "table"
                                    if browseTarget then



                                        if slot ~= "next" and slot ~= "approach" and slot ~= "pose" then
                                            err(id, "step '" .. sid .. "' unknown slot '" .. slot
                                                .. "' on keyed browse target '" .. tname .. "' (allowed: next, approach, pose)")
                                        end
                                    elseif bindingTarget then


                                        if slot ~= "pose" and slot ~= "approach" then
                                            err(id, "step '" .. sid .. "' unknown slot '" .. slot
                                                .. "' on binding target '" .. tname .. "' (allowed: pose, approach)")
                                        end
                                    elseif type(tspec.selector) ~= "string"
                                        and type(tspec.source) ~= "string"
                                        and type(tspec.position) ~= "table" then
                                        err(id, "step '" .. sid .. "' target '" .. tname .. "' has no slots")
                                    end
                                end
                            end
                        end
                    end
                    validateStepCues(step, sid)
                    if step.closeUp ~= nil and (action ~= "moveTo" or not step.target or type(step.closeUp) ~= "boolean") then
                        err(id, "step '" .. sid .. "' closeUp is a boolean on a moveTo with a target")
                    end
                    if step.around ~= nil and (action ~= "moveTo" or not step.target or step.closeUp
                            or type(step.around) ~= "table" or type(step.around.min) ~= "number"
                            or type(step.around.max) ~= "number" or step.around.min <= 0
                            or step.around.max < step.around.min) then
                        err(id, "step '" .. sid .. "' around is { min, max } on a moveTo with a target, without closeUp")
                    end
                    local extrasErr = animateExtrasError(step, action, tonumber(step.timeout))
                    if extrasErr then err(id, "step '" .. sid .. "' " .. extrasErr) end
                    if step.fitVariants ~= nil then
                        local fitErr = action == "animate" and fitVariantsError(step.fitVariants)
                            or (action ~= "animate" and "fitVariants is only valid on animate") or nil
                        if fitErr then err(id, "step '" .. sid .. "' " .. fitErr) end
                    end
                    if action == "animate" and not step.animation and step.fitVariants == nil
                        and step.weaponVariants == nil and step.equipmentPresentation == nil then
                        err(id, "step '" .. sid .. "' animate requires animation")
                    elseif action == "animate" and step.duration ~= nil then
                        local duration = tonumber(step.duration)
                        local timeout = tonumber(step.timeout) or 30
                        if not duration or duration <= 0 then
                            err(id, "step '" .. sid .. "' animate duration must be > 0")
                        elseif timeout and duration >= timeout then
                            err(id, "step '" .. sid .. "' animate duration (" .. tostring(duration)
                                .. ") must be < timeout (" .. tostring(timeout) .. ")")
                        end
                    elseif step.pick ~= nil and action ~= "speak" then
                        err(id, "step '" .. sid .. "' pick is only valid on speak steps")
                    elseif step.pick ~= nil and step.pick ~= "cycle" then
                        err(id, "step '" .. sid .. "' pick must be \"cycle\" when present")
                    elseif step.durationFrom ~= nil and step.durationFrom ~= "line" then
                        err(id, "step '" .. sid .. "' durationFrom must be \"line\" when present")
                    elseif step.completion ~= nil and action ~= "parallel" and action ~= "group" then
                        err(id, "step '" .. sid .. "' completion is only valid on composite steps")
                    elseif step.completion ~= nil and step.completion ~= "all" and step.completion ~= "first" then
                        err(id, "step '" .. sid .. "' completion must be all or first")
                    elseif action == "speak" and step.pool ~= nil then
                        err(id, "step '" .. sid .. "' speak pool is not supported in v1")
                    elseif action == "speak" then
                        if not step.snippet then
                            err(id, "step '" .. sid
                                .. "' speak requires snippet (pool speech is not supported in v1)")
                        end
                    elseif (action == "prop.attach" or action == "prop.clear") and not step.ref then
                        err(id, "step '" .. sid .. "' " .. action .. " requires ref")
                    elseif (action == "prop.equip" or action == "prop.unequip") and not step.recordId then
                        err(id, "step '" .. sid .. "' " .. action .. " requires recordId")
                    elseif (action == "inventory.grant" or action == "inventory.remove")
                        and not (step.recordId or step.pool) then
                        err(id, "step '" .. sid .. "' " .. action .. " requires recordId or pool")
                    elseif action == "inventory.transfer" and not (step.recordId or step.pool) then
                        err(id, "step '" .. sid .. "' inventory.transfer requires recordId or pool")
                    elseif action == "wait" and not (step.seconds or step["until"]) then
                        err(id, "step '" .. sid .. "' wait requires seconds or until")
                    elseif action == "wander" and not ((tonumber(step.seconds) or 0) > 0) then
                        err(id, "step '" .. sid .. "' wander requires seconds > 0")
                    elseif action == "wander" and step.distance ~= nil
                        and not ((tonumber(step.distance) or 0) > 0) then
                        err(id, "step '" .. sid .. "' wander distance must be > 0")
                    elseif action == "barrier" and type(step.waitFor) ~= "table" then
                        err(id, "step '" .. sid .. "' barrier requires waitFor")
                    elseif action == "moveTo" and not step.target and not step.anchor
                        and step["return"] ~= true then
                        err(id, "step '" .. sid .. "' moveTo requires target, anchor or return")
                    elseif action == "moveTo" and step["return"] == true
                        and (step.target or step.anchor) then
                        err(id, "step '" .. sid .. "' moveTo return cannot be combined with target or anchor")
                    elseif action == "moveTo" and step.anchor then
                        if step.target then
                            err(id, "step '" .. sid .. "' moveTo cannot have both target and anchor")
                        end
                        if not roles[step.anchor] then
                            err(id, "step '" .. sid .. "' moveTo anchor '" .. tostring(step.anchor)
                                .. "' is not a defined role")
                        end
                        if step.distance ~= nil then
                            local distance = tonumber(step.distance)
                            if not distance or distance <= 0 then
                                err(id, "step '" .. sid .. "' moveTo distance must be > 0")
                            end
                        end
                    elseif step.anchor then
                        err(id, "step '" .. sid .. "' anchor is only supported on moveTo")
                    end
                    if step.restore == true and action ~= "orient" then
                        err(id, "step '" .. sid .. "' restore is only supported on orient")
                    end
                    if step.departTurn ~= nil and (type(step.departTurn) ~= "boolean" or action ~= "moveTo") then
                        err(id, "step '" .. sid .. "' departTurn is a boolean on moveTo")
                    end
                    if step.onMeet ~= nil then
                        if type(step.onMeet) ~= "boolean" then
                            err(id, "step '" .. sid .. "' onMeet must be a boolean")
                        elseif action ~= "orient" or step.toward == nil then
                            err(id, "step '" .. sid .. "' onMeet is only supported on orient toward")
                        end
                    end
                    if action == "barrier" then
                        local quorum = step.quorum
                        if quorum ~= nil and quorum ~= "all" then
                            if type(quorum) == "table" then
                                if quorum.count == nil and quorum.percent == nil then
                                    err(id, "step '" .. sid .. "' barrier quorum needs count or percent")
                                end
                                if quorum.percent ~= nil and (tonumber(quorum.percent) or 0) <= 0 then
                                    err(id, "step '" .. sid .. "' barrier quorum percent must be > 0")
                                end
                            elseif type(quorum) ~= "number" then
                                err(id, "step '" .. sid .. "' barrier quorum must be a number or {count}/{percent}")
                            end
                        end
                    end
                    if step.pool ~= nil and action ~= "speak" and itemPools[step.pool] == nil then
                        err(id, "step '" .. sid .. "' unknown item pool '" .. tostring(step.pool) .. "'")
                    end
                end
                local onFailure = step.onFailure
                if onFailure ~= nil and not FAILURE_POLICIES[onFailure] and type(onFailure) ~= "string" then
                    err(id, "step '" .. sid .. "' onFailure must be a policy or step id")
                end
                if onFailure == "retry" and (step.maxRetries or 0) < 1 then
                    err(id, "step '" .. sid .. "' onFailure=retry requires maxRetries >= 1")
                end
                if step.commit and onFailure == "retry" then
                    err(id, "step '" .. sid .. "' commit action must not retry")
                end
                local repeatSpec = step["repeat"]
                if repeatSpec ~= nil then
                    if type(repeatSpec) ~= "table" then
                        err(id, "step '" .. sid .. "' repeat must be an object")
                    else
                        if repeatSpec["until"] ~= nil and repeatSpec["until"] ~= "scheduleBlockEnd" then
                            err(id, "step '" .. sid .. "' repeat.until '" .. tostring(repeatSpec["until"]) .. "' unsupported")
                        end
                        if repeatSpec.count ~= nil and (not isNum(repeatSpec.count) or repeatSpec.count < 1) then
                            err(id, "step '" .. sid .. "' repeat.count must be >= 1")
                        end
                        if repeatSpec.countMax ~= nil and (not isNum(repeatSpec.count) or not isNum(repeatSpec.countMax)
                            or repeatSpec.countMax < repeatSpec.count) then
                            err(id, "step '" .. sid .. "' repeat.countMax needs a count and must be >= it")
                        end
                        if repeatSpec.endBeforeMinutes ~= nil and (repeatSpec["until"] ~= "scheduleBlockEnd"
                            or not isNum(repeatSpec.endBeforeMinutes) or repeatSpec.endBeforeMinutes < 0) then
                            err(id, "step '" .. sid .. "' repeat.endBeforeMinutes needs until=scheduleBlockEnd and a number >= 0")
                        end
                        if repeatSpec.duration ~= nil and (not isNum(repeatSpec.duration) or repeatSpec.duration <= 0) then
                            err(id, "step '" .. sid .. "' repeat.duration must be > 0")
                        end
                    end
                end
                local choose = step.choose
                if choose ~= nil then
                    if type(choose) ~= "table" or type(choose.branches) ~= "table" or #choose.branches == 0 then
                        err(id, "step '" .. sid .. "' choose requires non-empty branches")
                    else
                        local chooseType = tostring(choose.type or "weighted")
                        if chooseType ~= "weighted" and chooseType ~= "condition" and chooseType ~= "posture"
                            and chooseType ~= "target" and chooseType ~= "form" then
                            err(id, "step '" .. sid .. "' choose type '" .. chooseType .. "' unsupported")
                        elseif chooseType == "form" then
                            if type(step.role) ~= "string" then
                                err(id, "step '" .. sid .. "' form choose requires a role")
                            end
                            local seenForms, defaults = {}, 0
                            for bi, br in ipairs(choose.branches) do
                                local form = type(br) == "table" and br.form or nil
                                if form == nil then
                                    defaults = defaults + 1
                                    if bi ~= #choose.branches then
                                        err(id, "step '" .. sid .. "' form choose default must be the last branch")
                                    end
                                elseif form ~= "seated" and form ~= "lean" and form ~= "standing" and form ~= "bar" then
                                    err(id, "step '" .. sid .. "' branch " .. bi
                                        .. " form must be 'seated', 'lean', 'standing' or 'bar'")
                                elseif seenForms[form] then
                                    err(id, "step '" .. sid .. "' form '" .. form .. "' named twice")
                                end
                                if form then seenForms[form] = true end
                                local barred = type(br) == "table" and br.excludeService or nil
                                if barred ~= nil and barred ~= true and type(barred) ~= "string"
                                    and type(barred) ~= "table" then
                                    err(id, "step '" .. sid .. "' branch " .. bi
                                        .. " excludeService is true, a service role or a list of them")
                                end
                            end
                            if defaults > 1 then err(id, "step '" .. sid .. "' form choose has more than one default") end
                        elseif chooseType == "target" then
                            local target = type(def.targets) == "table" and def.targets[choose.target]
                            if type(target) ~= "table" or type(target.kinds) ~= "table" then
                                err(id, "step '" .. sid .. "' target choose needs a target with kinds")
                            else
                                local known = {}
                                for _, entry in ipairs(target.kinds) do
                                    if type(entry) == "table" and entry.kind then known[entry.kind] = true end
                                end
                                for bi, br in ipairs(choose.branches) do
                                    if type(br) == "table" and br.kind ~= nil and not known[br.kind] then
                                        err(id, "step '" .. sid .. "' branch " .. bi .. " kind '" .. tostring(br.kind)
                                            .. "' is not one of the target's kinds")
                                    end
                                end
                            end
                        elseif chooseType == "posture" then
                            if type(step.role) ~= "string" then
                                err(id, "step '" .. sid .. "' posture choose requires a role")
                            end
                            for bi, br in ipairs(choose.branches) do
                                local posture = type(br) == "table" and br.posture or nil
                                if posture ~= nil and posture ~= "sit" and posture ~= "stand" and posture ~= "lean" then
                                    err(id, "step '" .. sid .. "' branch " .. bi .. " posture must be 'sit', 'stand' or 'lean'")
                                end
                            end
                        elseif chooseType == "condition" then
                            local seenDefault = false
                            for bi, br in ipairs(choose.branches) do
                                local condition = type(br) == "table" and br.condition or nil
                                if condition == nil then
                                    seenDefault = true
                                elseif type(condition) ~= "table" then
                                    err(id, "step '" .. sid .. "' branch " .. bi .. " condition must be an object")
                                else
                                    if seenDefault then
                                        warn(id, "step '" .. sid .. "' branch " .. bi
                                            .. " is unreachable (a branch without a condition is the default)")
                                    end
                                    for key in pairs(condition) do
                                        if not KNOWN_CONDITION_KEYS[key] then
                                            warn(id, "step '" .. sid .. "' branch " .. bi
                                                .. " unknown condition key '" .. tostring(key) .. "'")
                                        end
                                    end
                                    local offers = condition.offersAny
                                    if type(offers) == "table" and #offers > 0 then
                                        for _, offer in ipairs(offers) do
                                            if type(offer) ~= "string" or offer == "" then
                                                err(id, "step '" .. sid .. "' offersAny entries must be service names")
                                                break
                                            end
                                        end
                                    elseif offers ~= nil and (type(offers) ~= "string" or offers == "") then
                                        err(id, "step '" .. sid .. "' offersAny requires a service name or list")
                                    end
                                end
                            end
                        end
                        for bi, br in ipairs(choose.branches) do
                            local when = type(br) == "table" and br.whenTarget or nil
                            if when ~= nil then
                                if chooseType ~= "weighted" then
                                    err(id, "step '" .. sid .. "' branch " .. bi .. " whenTarget needs a weighted choose")
                                elseif type(when) ~= "string" or type(def.targets) ~= "table"
                                    or type(def.targets[when]) ~= "table" then
                                    err(id, "step '" .. sid .. "' branch " .. bi .. " whenTarget names unknown target '"
                                        .. tostring(when) .. "'")
                                end
                            end
                        end
                    end
                end
                for _, key in ipairs({ "timeout", "backoff" }) do
                    local val = step[key]
                    if val ~= nil and (not isNum(val) or val < 0) then
                        err(id, "step '" .. sid .. "' " .. key .. " must be >= 0")
                    end
                end
            end
        end
    end


    local teardown = def.teardown
    if teardown ~= nil then
        if type(teardown) == "table" then
            local sections = teardown.sections
            if sections ~= nil then
                local index = {}
                for i, step in ipairs(def.steps or {}) do
                    if type(step) == "table" and step.id then index[step.id] = i end
                end
                if type(sections) ~= "table" or #sections == 0 then
                    err(id, "teardown.sections must be a non-empty array")
                else
                    for si, section in ipairs(sections) do
                        local a = type(section) == "table" and index[section.from]
                        local b = type(section) == "table" and index[section.through]
                        local c = type(section) == "table" and index[section.to]
                        if not (a and b and c) then
                            err(id, "teardown.sections " .. si .. " needs top-level from, through and to step ids")
                        elseif not (a <= b and b < c) then
                            err(id, "teardown.sections " .. si .. " runs from..through, with to after them")
                        end
                    end
                end
            end
            if teardown.from == nil and sections == nil then
                err(id, "teardown object requires a 'from' step id or sections")
            elseif teardown.from ~= nil and type(teardown.from) ~= "string" then
                err(id, "teardown.from must be a step id")
            elseif teardown.from ~= nil and stepById[teardown.from] == nil then
                err(id, "teardown.from references unknown step '" .. teardown.from .. "'")
            end
        elseif teardown ~= "quick" and teardown ~= "delayed" then
            err(id, "teardown must be 'quick', 'delayed' or an object with a 'from' step id")
        end
    end


    local fittedIds = {}
    local function collectFitted(s)
        if type(s.fitVariants) == "table" and s.id ~= nil then fittedIds[s.id] = true end
        for _, child in ipairs(type(s.steps) == "table" and s.steps or {}) do collectFitted(child) end
    end
    for _, sid in ipairs(order) do collectFitted(stepById[sid]) end
    for _, sid in ipairs(order) do
        local step = stepById[sid]
        if step.next ~= nil and stepById[step.next] == nil then
            err(id, "step '" .. sid .. "' next references unknown step '" .. tostring(step.next) .. "'")
        end
        local onFailure = step.onFailure
        if onFailure ~= nil and not FAILURE_POLICIES[onFailure] and stepById[onFailure] == nil then
            err(id, "step '" .. sid .. "' onFailure references unknown step '" .. tostring(onFailure) .. "'")
        end
        if type(step.waitFor) == "table" then
            for _, ref in ipairs(step.waitFor) do
                if stepById[ref] == nil then
                    err(id, "step '" .. sid .. "' waitFor references unknown step '" .. tostring(ref) .. "'")
                end
            end
        end
        local bands = type(step.seatOverlay) == "table" and step.seatOverlay.bands or nil
        if type(bands) == "table" and type(bands.fitStep) == "string" then
            local fitStep = stepById[bands.fitStep]
            local fit = fitStep and fitStep.fitVariants
            if type(fit) ~= "table" or fit.probe ~= "top" then
                err(id, "step '" .. sid .. "' seatOverlay bands fitStep '" .. bands.fitStep
                    .. "' is not a step with a seated table fit")
            end
        end
        local function checkSameAs(s, label)
            local sameAs = type(s.fitVariants) == "table" and s.fitVariants.sameAs or nil
            if type(sameAs) == "string" and not fittedIds[sameAs] then
                err(id, "step '" .. label .. "' fitVariants sameAs '" .. sameAs .. "' is not a fitted step")
            end
            for _, child in ipairs(type(s.steps) == "table" and s.steps or {}) do
                checkSameAs(child, tostring(child.id or label))
            end
        end
        checkSameAs(step, sid)
        if type(step.choose) == "table" and type(step.choose.branches) == "table" then
            for _, br in ipairs(step.choose.branches) do
                if type(br) == "table" and (br.next == nil or stepById[br.next] == nil) then
                    err(id, "step '" .. sid .. "' choose branch references unknown step '" .. tostring(br.next) .. "'")
                end
                if type(br) == "table" and br.consumes ~= nil then
                    local kindsErr = consumeKindsError(br.consumes, "step '" .. sid .. "' branch consumes")
                    if tostring(step.choose.type or "weighted") ~= "weighted" then
                        err(id, "step '" .. sid .. "' consumes is only valid on a weighted branch")
                    elseif type(def.consumes) ~= "table" then
                        err(id, "step '" .. sid .. "' branch consumes needs a definition consumes role")
                    elseif kindsErr then
                        err(id, kindsErr)
                    end
                end
                if type(br) == "table" and br.seatFit ~= nil then
                    local fitStep = stepById[br.seatFit]
                    local fit = fitStep and fitStep.fitVariants
                    if tostring(step.choose.type or "weighted") ~= "weighted" then
                        err(id, "step '" .. sid .. "' seatFit is only valid on a weighted branch")
                    elseif type(fit) ~= "table" or fit.probe ~= "top" or fit.sameAs ~= nil then
                        err(id, "step '" .. sid .. "' seatFit '" .. tostring(br.seatFit)
                            .. "' must name a step with its own seated fitVariants (probe \"top\")")
                    end
                end
            end
        end
        if step.action == "prop.clear" and step.clearStep ~= nil then
            local target = stepById[step.clearStep]
            local targetRef = target and target.ref
            local isAttach = target ~= nil and target.action == "prop.attach"
            if target and not isAttach then

                for _, cue in ipairs(target.cues or {}) do
                    if cue.action == "prop.attach" and cue.persist == true and cue.ref then
                        if not isAttach or cue.ref == step.ref then targetRef = cue.ref end
                        isAttach = true
                    end
                end
            end
            if target == nil then
                err(id, "step '" .. sid .. "' clearStep references unknown step '"
                    .. tostring(step.clearStep) .. "'")
            elseif not isAttach then
                err(id, "step '" .. sid .. "' clearStep '" .. tostring(step.clearStep)
                    .. "' is not a prop.attach step or a persisted cue attach")
            elseif step.ref ~= nil and targetRef ~= step.ref then
                err(id, "step '" .. sid .. "' clearStep '" .. tostring(step.clearStep)
                    .. "' attaches ref '" .. tostring(targetRef) .. "', not '"
                    .. tostring(step.ref) .. "'")
            end
        elseif step.clearStep ~= nil then
            err(id, "step '" .. sid .. "' clearStep is only valid on prop.clear steps")
        end
    end


    local adjacency = {}
    local index = {}
    for i, sid in ipairs(order) do
        index[sid] = i
        local step = stepById[sid]
        local edges = {}
        local nxt = step.next
        local jumps = type(step.choose) == "table" and step.onFailure ~= "skip"
        if nxt == nil then

            if order[i + 1] and not jumps then edges[#edges + 1] = order[i + 1] end
        else
            edges[#edges + 1] = nxt
        end
        local onFailure = step.onFailure
        if onFailure ~= nil and not FAILURE_POLICIES[onFailure] then
            edges[#edges + 1] = onFailure
        end
        if type(step.choose) == "table" and type(step.choose.branches) == "table" then
            for _, br in ipairs(step.choose.branches) do
                if type(br) == "table" and br.next then edges[#edges + 1] = br.next end
            end
        end
        adjacency[sid] = edges
    end
    local seen, queue = {}, { order[1] }
    while #queue > 0 do
        local cur = table.remove(queue, 1)
        if cur and not seen[cur] then
            seen[cur] = true
            for _, nxt in ipairs(adjacency[cur] or {}) do
                queue[#queue + 1] = nxt
            end
        end
    end
    for _, sid in ipairs(order) do
        if not seen[sid] then
            err(id, "step '" .. sid .. "' is unreachable from '" .. order[1] .. "'")
        end
    end


    local bounded = {}
    for _, sid in ipairs(order) do
        local step = stepById[sid]
        local repeatSpec = step["repeat"]
        if type(repeatSpec) == "table" and (repeatSpec.count or repeatSpec.duration) then
            bounded[sid] = true
        elseif step.onFailure == "retry" and (step.maxRetries or 0) >= 1 then
            bounded[sid] = true
        end
    end
    local color, stack = {}, {}
    local function dfs(node)
        color[node] = 1
        stack[#stack + 1] = node
        for _, nxt in ipairs(adjacency[node] or {}) do
            if color[nxt] == 1 then
                local startIdx
                for i, s in ipairs(stack) do
                    if s == nxt then startIdx = i break end
                end
                local hasBound = false
                for i = startIdx, #stack do
                    if bounded[stack[i]] then hasBound = true break end
                end
                if not hasBound then
                    err(id, "unbounded cycle: " .. table.concat(stack, " -> ") .. " -> " .. nxt)
                end
            elseif color[nxt] == nil then
                dfs(nxt)
            end
        end
        stack[#stack] = nil
        color[node] = 2
    end
    for _, sid in ipairs(order) do
        if color[sid] == nil then dfs(sid) end
    end



    local COMPOSITE_CHILD_CONTROL_KEYS = {
        "onFailure", "maxRetries", "backoff", "next", "repeat", "choose",
        "waitFor", "commit", "replayable",
    }
    local function validateComposite(composite, depth)
        local cid = tostring(composite.id or "?")
        if depth > 3 then
            err(id, "step '" .. cid .. "' composite nesting exceeds depth 3")
            return false, false
        end
        local subs = composite.steps
        if type(subs) ~= "table" or #subs == 0 then
            err(id, "step '" .. cid .. "' (" .. tostring(composite.action) .. ") requires a non-empty steps array")
            return false, false
        end
        local seatedSafe = true
        local ok = true
        local childIds = {}
        for si, sub in ipairs(subs) do
            local where = "step '" .. cid .. "' child " .. tostring(si)
            if type(sub) ~= "table" then
                err(id, where .. " must be an object")
                ok = false
            else
                local subId = (sub.id and (cid .. ":" .. tostring(sub.id))) or (cid .. ":#" .. tostring(si))
                if sub.id and stepById[sub.id] then
                    err(id, where .. " id '" .. tostring(sub.id) .. "' duplicates a top-level step id")
                    ok = false
                end
                if sub.id and childIds[sub.id] then
                    err(id, where .. " id '" .. tostring(sub.id) .. "' duplicates a sibling child id")
                    ok = false
                end
                if sub.id then childIds[sub.id] = true end


                for _, key in ipairs(COMPOSITE_CHILD_CONTROL_KEYS) do
                    if sub[key] ~= nil then
                        err(id, where .. " '" .. key .. "' is not supported on composite children; put it on the composite step")
                        ok = false
                    end
                end
                local action = sub.action
                if not COMPOSITE_CHILD_ACTIONS[action] then
                    err(id, where .. " action '" .. tostring(action) .. "' is not allowed inside a composite")
                    ok = false
                else
                    if sub.role == nil then
                        sub.role = composite.role
                    elseif sub.role ~= composite.role then
                        err(id, where .. " role '" .. tostring(sub.role)
                            .. "' must match the composite role '" .. tostring(composite.role) .. "'")
                        ok = false
                    end
                    local timeout = tonumber(sub.timeout)
                    local extrasErr = animateExtrasError(sub, action, timeout)
                    if extrasErr then
                        err(id, where .. " " .. extrasErr)
                        ok = false
                    end
                    if sub.fitVariants ~= nil then
                        local fitErr = action == "animate" and fitVariantsError(sub.fitVariants)
                            or (action ~= "animate" and "fitVariants is only valid on animate") or nil
                        if fitErr then
                            err(id, where .. " " .. fitErr)
                            ok = false
                        end
                    end
                    if action == "animate" and not sub.animation and sub.fitVariants == nil
                        and sub.weaponVariants == nil and sub.equipmentPresentation == nil then
                        err(id, where .. " animate requires animation")
                        ok = false
                    elseif action == "animate" and sub.duration ~= nil then
                        local duration = tonumber(sub.duration)
                        if not duration or duration <= 0 then
                            err(id, where .. " animate duration must be > 0")
                            ok = false
                        elseif duration >= (timeout or 30) then
                            err(id, where .. " animate duration (" .. tostring(duration)
                                .. ") must be < " .. (timeout and ("timeout (" .. tostring(timeout) .. ")")
                                    or "the default timeout (30)"))
                            ok = false
                        end
                    elseif action == "speak" and not sub.snippet then
                        err(id, where .. " speak requires snippet")
                        ok = false
                    elseif action == "prop.attach" or action == "prop.clear" then
                        if not sub.ref then
                            err(id, where .. " " .. action .. " requires ref")
                            ok = false
                        end
                        if sub.clearStep ~= nil then
                            err(id, where .. " clearStep is not supported on composite children; use a top-level prop.clear")
                            ok = false
                        end
                    elseif action == "prop.equip" or action == "prop.unequip" then
                        if not sub.recordId then
                            err(id, where .. " " .. action .. " requires recordId")
                            ok = false
                        end
                    elseif action == "wait" then
                        if not (sub.seconds or sub["until"]) then
                            err(id, where .. " wait requires seconds or until")
                            ok = false
                        end
                        if sub["until"] ~= nil and sub.seconds == nil then
                            warn(id, where .. " wait.until is not implemented yet; the child will fail at runtime")
                        end
                    elseif action == "wander" then
                        if not ((tonumber(sub.seconds) or 0) > 0) then
                            err(id, where .. " wander requires seconds > 0")
                            ok = false
                        end
                        if sub.distance ~= nil and not ((tonumber(sub.distance) or 0) > 0) then
                            err(id, where .. " wander distance must be > 0")
                            ok = false
                        end
                    elseif action == "moveTo" then
                        if not sub.target and not sub.anchor and sub["return"] ~= true then
                            err(id, where .. " moveTo requires target, anchor or return")
                            ok = false
                        end
                        if sub["return"] == true and (sub.target or sub.anchor) then
                            err(id, where .. " moveTo return cannot be combined with target or anchor")
                            ok = false
                        end
                        if sub.anchor then
                            if not roles[sub.anchor] then
                                err(id, where .. " moveTo anchor '" .. tostring(sub.anchor)
                                    .. "' is not a defined role")
                                ok = false
                            end
                            if sub.distance ~= nil then
                                local distance = tonumber(sub.distance)
                                if not distance or distance <= 0 then
                                    err(id, where .. " moveTo distance must be > 0")
                                    ok = false
                                end
                            end
                        end
                    elseif action == "orient" then
                        if sub.toward == nil and sub.yaw == nil
                            and sub.target == nil and sub.restore ~= true then
                            err(id, where .. " orient requires toward, yaw, target or restore")
                            ok = false
                        end
                    end
                    if (sub.target ~= nil or sub.anchor ~= nil or sub["return"] ~= nil)
                        and (action == "parallel" or action == "group") then
                        err(id, where .. " composite does not support target, anchor or return")
                        ok = false
                    end
                    if sub.restore ~= nil and action ~= "orient" then
                        err(id, where .. " restore is only supported on orient")
                        ok = false
                    end
                    validateStepCues(sub, subId)
                    if action == "parallel" or action == "group" then
                        local childSafe, childOk = validateComposite(sub, depth + 1)
                        if not childOk then ok = false end
                        if not childSafe then seatedSafe = false end
                    elseif not SEATED_CHILD_ACTIONS[action] then
                        seatedSafe = false
                    end
                end
            end
        end
        composite.seatedSafe = seatedSafe and ok
        return seatedSafe, ok
    end
    for _, sid in ipairs(order) do
        local step = stepById[sid]
        if step.action == "parallel" or step.action == "group" then
            if step.role == nil then
                err(id, "step '" .. tostring(sid) .. "' composite requires a role")
            end
            if step.target ~= nil or step.anchor ~= nil or step["return"] ~= nil then
                err(id, "step '" .. tostring(sid) .. "' composite does not support target, anchor or return")
            end
            if step.action == "parallel" then
                local speaks, moves, animations = 0, 0, 0
                for _, sub in ipairs(step.steps or {}) do
                    if type(sub) == "table" then
                        if sub.action == "speak" then speaks = speaks + 1 end
                        if sub.action == "moveTo" or sub.action == "orient" then moves = moves + 1 end
                        if sub.action == "animate" or sub.action == "pose" then animations = animations + 1 end
                    end
                end
                if animations > 1 then warn(id, "parallel animation conflict: first authored child wins") end
                if speaks > 1 then
                    warn(id, "step '" .. tostring(sid) .. "' parallel has " .. tostring(speaks)
                        .. " speak children; only one voice channel exists per actor")
                end
                if moves > 1 then
                    warn(id, "step '" .. tostring(sid) .. "' parallel has " .. tostring(moves)
                        .. " moveTo children; only one motion channel exists per actor")
                end
            end
            validateComposite(step, 1)
        end
    end

    if def.posture == "both" then
        for _, sid in ipairs(order) do
            local step = stepById[sid]
            if POSTURE_BREAKING_ACTIONS[step.action]
                or ((step.action == "parallel" or step.action == "group") and step.seatedSafe ~= true) then
                err(id, "step '" .. tostring(sid) .. "' uses '" .. tostring(step.action)
                    .. "', which a seated actor cannot run; posture \"both\" allows only in-place actions")
            end
        end
    end

    if #diag.errors > 0 then
        return nil, diag
    end

    if def.returnPolicy ~= nil and def.returnPolicy ~= "native" and def.returnPolicy ~= "origin" then
        warn(id, "returnPolicy must be \"native\" or \"origin\" (got " .. tostring(def.returnPolicy)
            .. "); the runtime treats it as native")
    end
    if def.visitorPolicy ~= nil and def.visitorPolicy ~= "wander" and def.visitorPolicy ~= "origin" then
        warn(id, "visitorPolicy must be \"wander\" or \"origin\" (got " .. tostring(def.visitorPolicy)
            .. "); the runtime treats it as wander")
    end

    for _, step in ipairs(def.steps or {}) do
        if step.startAfter ~= nil and step.startAfter ~= 'seated' and step.startAfter ~= 'standing' then
            err(id, 'invalid startAfter in ' .. tostring(step.id))
        end
        if step['while'] ~= nil and step['while'] ~= 'seated' and step['while'] ~= 'standing' and step['while'] ~= 'moving' then
            err(id, 'invalid while in ' .. tostring(step.id))
        end
    end
    if def.visit ~= nil then
        local visit = def.visit
        if type(visit) ~= "table" then
            err(id, "visit must be an object")
        else
            local complete = true
            for _, key in ipairs(VISIT_KEYS) do
                if type(visit[key]) ~= "string" or visit[key] == "" then
                    err(id, "visit." .. key .. " must be a non-empty string")
                    complete = false
                end
            end
            for key in pairs(visit) do
                local known = false
                for _, name in ipairs(VISIT_KEYS) do known = known or name == key end
                if not known then err(id, "visit has unknown field '" .. tostring(key) .. "'") end
            end
            if complete then
                local roles = type(def.roles) == "table" and def.roles or {}
                local target = type(def.targets) == "table" and def.targets[visit.target] or nil
                local first = stepById[order[1]]
                if visit.definition == id then err(id, "visit.definition must name another definition") end
                if visit.host == visit.visitor then err(id, "visit.host and visit.visitor must differ") end
                if not roles[visit.host] then err(id, "visit.host is not a declared role") end
                if type(roles[visit.visitor]) ~= "table" or type(roles[visit.visitor].resolve) ~= "table" then
                    err(id, "visit.visitor must be a declared role with a resolve block")
                end
                if type(target) ~= "table" or target.role ~= visit.host then
                    err(id, "visit.target must be a declared target bound to the host role")
                end
                if not KNOWN_SLOTS[visit.slot] then err(id, "visit.slot is not a known slot") end

                if order[1] ~= visit.step or not first or first.action ~= "moveTo" or first.role ~= visit.visitor
                    or first.target ~= visit.target .. "." .. visit.slot then
                    err(id, "visit.step must be the first step: a moveTo for the visitor to visit.target.slot")
                end
            end
        end
    end
    if #diag.errors > 0 then return nil, diag end
    local compiled = deepCopy(def)
    compiled.id = id
    compiled.stepById = {}
    compiled.stepOrder = {}
    for i, sid in ipairs(order) do
        compiled.stepById[sid] = compiled.steps[i]
        compiled.stepOrder[i] = sid
    end
    compiled.successors = adjacency
    compiled.cleanupEquipment = lentEquipment(def)
    compiled.revision = revisionOf(def)
    return compiled, diag
end

return SequenceCompiler
