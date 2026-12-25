




















local SpatialIdentity = {}




SpatialIdentity.SECTION_NAME = "PC_SpatialBakeCache"

local EXTERIOR_PATTERN = "Exterior:%s*(%-?%d+)%s*,%s*(%-?%d+)%s*$"
local TRANSIENT_EXT_PATTERN = "^ext_(%-?%d+)_(%-?%d+)$"


function SpatialIdentity.parseExteriorKey(value)
    if type(value) ~= "string" then return nil end
    local xs, ys = value:match(EXTERIOR_PATTERN)
    if not xs or not ys then return nil end
    local gx, gy = tonumber(xs), tonumber(ys)
    if gx == nil or gy == nil then return nil end
    if gx % 1 ~= 0 or gy % 1 ~= 0 then return nil end
    return gx, gy
end


function SpatialIdentity.parseTransientExteriorKey(value)
    if type(value) ~= "string" then return nil end
    local xs, ys = value:match(TRANSIENT_EXT_PATTERN)
    if not xs or not ys then return nil end
    local gx, gy = tonumber(xs), tonumber(ys)
    if gx == nil or gy == nil then return nil end
    return gx, gy
end










function SpatialIdentity.normalizeCellKey(input)
    if input == nil then return nil end
    local inputType = type(input)
    if inputType == "userdata" or inputType == "table" then
        if input.isExterior == true then
            local gx, gy = input.gridX, input.gridY
            if type(gx) == "number" and type(gy) == "number" and gx % 1 == 0 and gy % 1 == 0 then
                return string.format("Exterior: %d, %d", gx, gy)
            end
            return nil
        end
        local name = input.name
        if type(name) == "string" and name ~= "" then
            local gx, gy = SpatialIdentity.parseExteriorKey(name)
            if gx then return string.format("Exterior: %d, %d", gx, gy) end
            return name
        end
        return nil
    end
    if inputType ~= "string" or input == "" then return nil end
    local gx, gy = SpatialIdentity.parseExteriorKey(input)
    if gx then return string.format("Exterior: %d, %d", gx, gy) end
    local tx, ty = SpatialIdentity.parseTransientExteriorKey(input)
    if tx then return string.format("Exterior: %d, %d", tx, ty) end
    return input
end


function SpatialIdentity.inNeighbourhood(cellKey, keep)
    if cellKey == nil or keep == nil then return false end
    if string.lower(cellKey) == string.lower(keep) then return true end
    local kx, ky = SpatialIdentity.parseExteriorKey(keep)
    local cx, cy = SpatialIdentity.parseExteriorKey(cellKey)
    return kx ~= nil and cx ~= nil and math.abs(kx - cx) <= 1 and math.abs(ky - cy) <= 1
end


function SpatialIdentity.cellKeyIsExterior(cellKey)
    return SpatialIdentity.parseExteriorKey(cellKey) ~= nil
end







function SpatialIdentity.stableHash(str)
    if type(str) ~= "string" then str = tostring(str) end
    local h = 5381
    for i = 1, #str do
        h = (h * 33 + string.byte(str, i)) % 4294967296
    end
    return string.format("%08x", h)
end

local function numberToken(value)
    if value == nil then return "nil" end
    if value ~= value then return "nan" end
    if value == math.huge then return "inf" end
    if value == -math.huge then return "-inf" end
    if value % 1 == 0 then return string.format("%d", value) end
    return string.format("%.6g", value)
end





function SpatialIdentity.stableSerialize(value)
    local t = type(value)
    if value == nil then return "nil" end
    if t == "number" then return numberToken(value) end
    if t == "string" then return string.format("%q", value) end
    if t == "boolean" then return value and "true" or "false" end
    if t ~= "table" then return "<" .. t .. ">" end
    local keys = {}
    for k in pairs(value) do
        local kt = type(k)
        if kt == "string" or kt == "number" then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys, function(a, b)
        local ta, tb = type(a), type(b)
        if ta ~= tb then return ta < tb end
        if ta == "number" then return a < b end
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for i = 1, #keys do
        local k = keys[i]
        parts[#parts + 1] = string.format("[%s]=%s", tostring(k), SpatialIdentity.stableSerialize(value[k]))
    end
    return "{" .. table.concat(parts, ",") .. "}"
end


function SpatialIdentity.hashValue(value)
    return SpatialIdentity.stableHash(SpatialIdentity.stableSerialize(value))
end

local function isArrayLikeTable(value)
    local n = 0
    for k in pairs(value) do
        if type(k) ~= "number" or k % 1 ~= 0 or k < 1 then return false end
        if k > n then n = k end
    end
    return n == #value
end





function SpatialIdentity.canonicalSerialize(value)
    local valueType = type(value)
    if value == nil then return "nil" end
    if valueType == "string" then return string.format("%q", value) end
    if valueType == "number" then return numberToken(value) end
    if valueType == "boolean" then return value and "true" or "false" end
    if valueType ~= "table" then return "<" .. valueType .. ">" end
    if isArrayLikeTable(value) then
        local parts = {}
        for i = 1, #value do parts[i] = SpatialIdentity.canonicalSerialize(value[i]) end
        table.sort(parts)
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = tostring(key) end
    table.sort(keys)
    local parts = {}
    for i = 1, #keys do
        local key = keys[i]
        parts[i] = key .. "=" .. SpatialIdentity.canonicalSerialize(value[key])
    end
    return "{" .. table.concat(parts, ",") .. "}"
end




function SpatialIdentity.hashCanonical(value)
    return SpatialIdentity.stableHash(SpatialIdentity.canonicalSerialize(value))
end





local ENTRY_PREFIX = "entry:"


function SpatialIdentity.entryKey(kind, identity)
    return ENTRY_PREFIX .. tostring(kind) .. ":" .. SpatialIdentity.stableHash(tostring(identity))
end

function SpatialIdentity.cellHash(cellKey)
    return SpatialIdentity.stableHash(tostring(cellKey))
end


function SpatialIdentity.idleSetKey(cellKey)
    return "idleSet|" .. tostring(cellKey)
end


function SpatialIdentity.workSpotsKey(cellKey)
    return "workSpots|" .. tostring(cellKey)
end


function SpatialIdentity.targetsKey(cellKey, worldSpaceId)
    return "targets|" .. string.lower(tostring(cellKey)) .. "|" .. string.lower(tostring(worldSpaceId or ""))
end


function SpatialIdentity.workSpotObjectKey(cellKey, objectId)
    return "workSpot|" .. tostring(cellKey) .. "|" .. tostring(objectId)
end


function SpatialIdentity.bindingKey(ownerType, ownerId, cellKey, purpose)
    return table.concat({
        "binding",
        tostring(ownerType),
        tostring(ownerId),
        tostring(cellKey),
        tostring(purpose),
    }, "|")
end



function SpatialIdentity.doorRouteKey(sourceCellKey, destinationCellKey, sourceDoorId)
    return table.concat({
        "door",
        tostring(sourceCellKey),
        tostring(destinationCellKey),
        tostring(sourceDoorId),
    }, "|")
end


function SpatialIdentity.furnitureSlotKey(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    return table.concat({
        "slot",
        tostring(cellKey),
        tostring(objectId),
        tostring(interaction),
        tostring(profileId),
        tostring(slotIndex),
        tostring(targetHash or ""),
    }, "|")
end




function SpatialIdentity.cellKeyFromSlotIdentity(identity)
    if type(identity) ~= "string" then return nil end
    local cellKey = identity:match("^slot|([^|]+)|")
    if not cellKey or cellKey == "" then return nil end
    return cellKey
end












function SpatialIdentity.backgroundClaimCellMatches(cell, intent)
    if intent == nil then return nil end
    local embedded = SpatialIdentity.cellKeyFromSlotIdentity(intent.candidateId)
    if not embedded then return nil end
    local current = SpatialIdentity.normalizeCellKey(cell)
    if not current then return false end
    return embedded == current
end







function SpatialIdentity.runNormalizationTests()
    local cell = { isExterior = true, gridX = -2, gridY = -9, name = "" }
    local cases = {
        { name = "cell_object", input = cell, expect = "Exterior: -2, -9" },
        { name = "canonical", input = "Exterior: -2, -9", expect = "Exterior: -2, -9" },
        { name = "canonical_spaced", input = "  Exterior:   -2 ,   -9  ", expect = "Exterior: -2, -9" },
        { name = "transient", input = "ext_-2_-9", expect = "Exterior: -2, -9" },
        { name = "interior", input = "Seyda Neen, Arrille's Tradehouse", expect = "Seyda Neen, Arrille's Tradehouse" },
        { name = "interior_cell", input = { isExterior = false, name = "Vodunius Nuccius' House" }, expect = "Vodunius Nuccius' House" },
        { name = "empty", input = "", expect = nil },
        { name = "nil", input = nil, expect = nil },
        { name = "malformed_exterior", input = "Exterior: x, y", expect = "Exterior: x, y" },
    }
    local results = {}
    local ok = true
    for i = 1, #cases do
        local c = cases[i]
        local got = SpatialIdentity.normalizeCellKey(c.input)
        local pass = got == c.expect
        if not pass then ok = false end
        results[#results + 1] = {
            name = c.name,
            got = got,
            expect = c.expect,
            pass = pass,
        }
    end
    return { ok = ok, cases = results }
end

return SpatialIdentity
