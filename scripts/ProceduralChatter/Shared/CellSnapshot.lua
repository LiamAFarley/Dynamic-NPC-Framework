




local types = require('openmw.types')
local core = require('openmw.core')

local CellSnapshot = {}

function CellSnapshot.cellKey(cell)
    if not cell then return "" end
    local isExterior = cell.isExterior
    if isExterior then
        local gx = cell.gridX or 0
        local gy = cell.gridY or 0
        return string.format("ext_%d_%d", gx, gy)
    end
    return cell.name or ""
end






local CENSUS_PATTERNS = {
    shelves = { "shelf", "bookcase" },
    counters = { "counter" },
    goods = { "goods", "display" },
    altars = { "altar" },
    shrines = { "shrine" },
    pews = { "pew", "bench" },
    forges = { "forge" },
    anvils = { "anvil" },
    workbenches = { "workbench", "loom", "spinning" },
    hearths = { "hearth", "fireplace", "cookfire" },
    candles = { "candle" },
    dais = { "dais", "podium", "stage" },
    practice = { "target", "dummy" },
}


CellSnapshot.CENSUS_CLASSES = { "shelves", "counters", "goods", "altars", "shrines", "pews", "forges", "anvils",
    "workbenches", "hearths", "candles", "dais", "practice" }

local function classifyCensus(recordId)
    if type(recordId) ~= "string" or recordId == "" then return nil end
    local rid = string.lower(recordId)
    local matched = nil
    for className, patterns in pairs(CENSUS_PATTERNS) do
        for i = 1, #patterns do
            if rid:find(patterns[i], 1, true) then
                matched = matched or {}
                matched[className] = true
                break
            end
        end
    end
    return matched
end

CellSnapshot.classifyCensus = classifyCensus



function CellSnapshot.build(cell, caller, fields)
    if not cell then return nil end
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell, caller)
    if view then return RoomView.snapshot(view, caller or "CellSnapshot.build", fields) end
    local census = { objects = 0, npcs = 0, seats = 0, beds = 0, bars = 0, tables = 0, doors = 0 }
    for _, className in ipairs(CellSnapshot.CENSUS_CLASSES) do census[className] = 0 end
    local npcs = (fields == nil or fields.npcs) and cell:getAll(types.NPC) or {}
    census.npcs = #npcs
    return { cell = cell, cellKey = CellSnapshot.cellKey(cell), timestamp = core.getSimulationTime(), npcs = npcs,
        seats = {}, beds = {}, bars = {}, tables = {}, censusObjects = {}, census = census }
end

return CellSnapshot
