




local core = require("openmw.core")

local PlacedIds = {}

local FIELDS = { formId = true, formIds = true, deniedFormIds = true }


function PlacedIds.resolve(name)
    local plugin, number = name:match("^(.+):0x(%x+)$")
    if not plugin or not core.contentFiles.has(plugin) then return name end
    return (core.getFormId(plugin, tonumber(number, 16)):gsub("^FormId:", ""))
end

local function resolveField(value)
    if type(value) == "string" then return PlacedIds.resolve(value) end
    if type(value) ~= "table" then return value end
    for i, name in ipairs(value) do value[i] = PlacedIds.resolve(name) end
    return value
end


function PlacedIds.resolveAll(data)
    for key, value in pairs(data) do
        if FIELDS[key] then
            data[key] = resolveField(value)
        elseif type(value) == "table" then
            PlacedIds.resolveAll(value)
        end
    end
end

return PlacedIds
