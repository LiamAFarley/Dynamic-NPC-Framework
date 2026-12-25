


local function isRow(value)
    return type(value) == "table" or type(value) == "userdata"
end

return function(profile)
    if not isRow(profile) then return false end
    if profile._order ~= nil and type(profile._order) ~= "number" then return false end
    local gates = profile.questConditions
    if gates == nil then return true end
    if not isRow(gates) then return false end
    for _, condition in ipairs(gates) do
        if not isRow(condition) then return false end
    end
    return true
end
