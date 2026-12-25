


local GuardRule = {}

local function names(text)
    text = string.lower(text or "")
    return text:find("guard", 1, true) ~= nil or text:find("ordinator", 1, true) ~= nil
end


function GuardRule.isGuard(record)
    return names(record.class) or names(record.name)
end

return GuardRule
