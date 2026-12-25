


local PublicanRule = {}


function PublicanRule.isPublican(record)
    return string.lower(record.class or ""):find("publican", 1, true) ~= nil
end

return PublicanRule
