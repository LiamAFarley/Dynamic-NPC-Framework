


local vfs = require("openmw.vfs")
local json = require("scripts.ProceduralChatter.lib.json")

local CompanionDialogueFiles = {}

local FOLDERS = { "scripts/ProceduralChatter/Data/CompanionDialogue/", "scripts/Data/CompanionDialogue/" }

function CompanionDialogueFiles.normalize(id)
    return string.lower(tostring(id or ""):match("^%s*(.-)%s*$"))
end
local normalize = CompanionDialogueFiles.normalize

local function decode(path)
    local handle = vfs.open(path)
    local text = handle:read("*a")
    handle:close()
    local ok, data = json.tryDecode(text)
    if not ok or type(data) ~= "table" or type(data.entries) ~= "table" then
        print(string.format("[CompanionDialogue] WARNING: %s is no dialogue file: %s", path,
            ok and "no entries" or tostring(data)))
        return nil
    end
    local names = {}
    for name in tostring(data.companion or ""):gmatch("[^,]+") do
        if normalize(name) ~= "" then names[#names + 1] = normalize(name) end
    end
    if not names[1] then
        print(string.format("[CompanionDialogue] WARNING: %s names no companion", path))
        return nil
    end
    return data.entries, names
end


function CompanionDialogueFiles.each(handler)
    for _, folder in ipairs(FOLDERS) do
        for path in vfs.pathsWithPrefix(folder) do
            if string.lower(path):match("%.json$") then
                local entries, names = decode(path)
                if entries then handler(path, entries, names) end
            end
        end
    end
end


function CompanionDialogueFiles.declared()
    local declared = {}
    CompanionDialogueFiles.each(function(_, entries, names)
        for _, name in ipairs(names) do declared[name] = true end
        for _, entry in ipairs(entries) do
            if type(entry) == "table" then
                if entry.companion then declared[normalize(entry.companion)] = true end
                for _, name in ipairs(entry.participants or {}) do declared[normalize(name)] = true end
            end
        end
    end)
    return declared
end

return CompanionDialogueFiles
