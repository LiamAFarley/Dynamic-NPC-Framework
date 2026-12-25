






local util = require("openmw.util")
local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")

local Recommendations = {}

local PREFIX = "scripts/proceduralchatter/data/routing/"

local loaded = false
local buildings = {}
local fileCount = 0

local function finite(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function parsePosition(value)
    if type(value) ~= "table" or #value ~= 3 then return nil end
    local x, y, z = value[1], value[2], value[3]
    if not (finite(x) and finite(y) and finite(z)) then return nil end
    return util.vector3(x, y, z)
end

local function parsePositions(list, label)
    if list == nil then return nil end
    if type(list) ~= "table" or #list == 0 then return nil, label .. " must be a nonempty list" end
    local out = {}
    for i, entry in ipairs(list) do
        local pos = type(entry) == "table" and parsePosition(entry.position) or nil
        if not pos then return nil, string.format("%s %d needs a position of three finite numbers", label, i) end
        out[#out + 1] = pos
    end
    return out
end

local function parseRecord(record)
    if type(record) ~= "table" then return nil, "needs an exits or entrances list" end
    local exits, exitErr = parsePositions(record.exits, "exit")
    if exitErr then return nil, exitErr end
    local entrances, entranceErr = parsePositions(record.entrances, "entrance")
    if entranceErr then return nil, entranceErr end
    if not exits and not entrances then return nil, "needs an exits or entrances list" end
    return { exits = exits, entrances = entrances }
end

local function applyFile(data, path)
    if type(data.buildings) ~= "table" then
        print(string.format("[Recommendations] WARNING: '%s' has no buildings object", path))
        return
    end
    for name, record in pairs(data.buildings) do
        if type(name) ~= "string" or name == "" then
            print(string.format("[Recommendations] WARNING: '%s' has an empty building key", path))
        elseif record == false then
            buildings[name:lower()] = nil
        else
            local parsed, err = parseRecord(record)
            if parsed then

                local key = name:lower()
                local merged = buildings[key] or {}
                merged.exits = parsed.exits or merged.exits
                merged.entrances = parsed.entrances or merged.entrances
                buildings[key] = merged
            else
                print(string.format("[Recommendations] WARNING: skipped '%s' in '%s': %s", name, path, err))
            end
        end
    end
end

function Recommendations.ensureLoaded()
    if loaded then return end
    buildings = {}
    fileCount = JsonMergeLoader.scan(PREFIX, applyFile)
    loaded = true
end


function Recommendations.exitsFor(cellName)
    if type(cellName) ~= "string" or cellName == "" then return nil end
    Recommendations.ensureLoaded()
    local record = buildings[cellName:lower()]
    return record and record.exits or nil
end



function Recommendations.entrancesFor(cellName)
    if type(cellName) ~= "string" or cellName == "" then return nil end
    Recommendations.ensureLoaded()
    local record = buildings[cellName:lower()]
    return record and record.entrances or nil
end

function Recommendations.fileCount()
    Recommendations.ensureLoaded()
    return fileCount
end

function Recommendations.reset()
    loaded = false
    buildings = {}
    fileCount = 0
end

return Recommendations
