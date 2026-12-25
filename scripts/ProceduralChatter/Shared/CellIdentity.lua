



local CellIdentity = {}

local function exteriorFromText(text)
    local xs, ys = text:match("^%s*[Ee][Xx][Tt][Ee][Rr][Ii][Oo][Rr]:%s*(%-?%d+)%s*,%s*(%-?%d+)%s*$")
    if not xs then return nil end
    return string.format("Exterior: %d, %d", tonumber(xs), tonumber(ys))
end



function CellIdentity.key(value)
    local kind = type(value)
    if kind == "string" then
        if value == "" then return nil end
        return exteriorFromText(value) or value
    end
    if kind ~= "userdata" and kind ~= "table" then return nil end
    if value.isExterior then
        local gx, gy = tonumber(value.gridX), tonumber(value.gridY)
        if not gx or not gy then return nil end
        return string.format("Exterior: %d, %d", gx, gy)
    end
    local name = value.name
    if type(name) ~= "string" or name == "" then return nil end
    return name
end


function CellIdentity.same(a, b)
    local ka, kb = CellIdentity.key(a), CellIdentity.key(b)
    return ka ~= nil and kb ~= nil and string.lower(ka) == string.lower(kb)
end

return CellIdentity
