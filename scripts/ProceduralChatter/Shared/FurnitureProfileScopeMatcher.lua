







local Context = require("scripts.ProceduralChatter.Shared.Context")

local ScopeMatcher = {}

local function normalize(s)
    return s and string.lower(tostring(s)) or ""
end


local lastExt, lastGx, lastGy, lastName = nil, nil, nil, nil
local lastCellName, lastScopeKey = "", "|"

local function currentCellName()
    if not Context.isGlobal then return "" end
    local player = Context.world.players[1]
    local cell = player and player.cell
    if not cell then
        lastExt, lastCellName, lastScopeKey = nil, "", "|"
        return ""
    end
    local ext = cell.isExterior == true
    local gx, gy = cell.gridX, cell.gridY
    local name = not ext and cell.name or nil
    if ext == lastExt and gx == lastGx and gy == lastGy and name == lastName then return lastCellName end
    lastExt, lastGx, lastGy, lastName = ext, gx, gy, name
    if ext then
        lastCellName = normalize(string.format("exterior_%d_%d", gx or 0, gy or 0))
    else
        lastCellName = normalize(name or "")
    end
    lastScopeKey = lastCellName .. "|"
    return lastCellName
end



function ScopeMatcher.currentScopeKey()
    currentCellName()
    return lastScopeKey
end

local function currentRegionId()


    return ""
end




function ScopeMatcher.matches(scope)
    scope = scope or {}
    local placeKey = normalize(scope.placeKey)
    local cellPrefix = normalize(scope.cellPrefix)
    local cell = normalize(scope.cell)
    local region = normalize(scope.region)

    if placeKey == "" and cellPrefix == "" and cell == "" and region == "" then
        return true
    end

    local currentCell = currentCellName()
    local currentRegion = currentRegionId()

    if cell ~= "" and currentCell == cell then return true end
    if cellPrefix ~= "" and currentCell:sub(1, #cellPrefix) == cellPrefix then return true end
    if region ~= "" and currentRegion == region then return true end
    if placeKey ~= "" then




        local keyForMatch = placeKey:gsub("_", " ")
        local cellForMatch = currentCell:gsub("_", " ")
        if cellForMatch:find(keyForMatch, 1, true) then return true end
    end
    return false
end

return ScopeMatcher
