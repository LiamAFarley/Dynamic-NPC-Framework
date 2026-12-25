






local nearby = require("openmw.nearby")
local util = require("openmw.util")
local BakeAgentBounds = require("scripts.ProceduralChatter.Spatial.BakeAgentBounds")

local SurfaceTiles = {}


local TILE = 870.4

local REACH = 60
local INSIDE = 1

local CORNERS = {
    util.vector3(-REACH, -REACH, 0), util.vector3(-REACH, REACH, 0),
    util.vector3(REACH, -REACH, 0), util.vector3(REACH, REACH, 0),
}

local function keyOf(point)
    return math.floor(point.x / TILE) .. "," .. math.floor(point.y / TILE)
end

local function inside(point)
    local x, y = point.x % TILE, point.y % TILE
    return x > INSIDE and x < TILE - INSIDE and y > INSIDE and y < TILE - INSIDE
end



local function prove(tiles)
    local options = { agentBounds = BakeAgentBounds.get() }
    for _, tile in pairs(tiles) do
        for _, point in ipairs(tile.points) do
            if tile.proven then break end
            local found = nearby.findNearestNavMeshPosition(point, options)
            local lies = found and inside(found) and tiles[keyOf(found)]
            if lies then lies.proven = true end
        end
    end
end


function SurfaceTiles.missing(objects)
    local tiles = {}
    for _, object in ipairs(objects) do
        local seen = {}
        for _, corner in ipairs(CORNERS) do
            local point = object.position + corner
            local key = keyOf(point)
            local tile = tiles[key] or { points = {}, objects = {} }
            tiles[key] = tile
            tile.points[#tile.points + 1] = point
            if not seen[key] then
                seen[key] = true
                tile.objects[#tile.objects + 1] = object
            end
        end
    end
    prove(tiles)
    for key, tile in pairs(tiles) do
        if tile.proven then tiles[key] = nil end
    end
    return next(tiles) and tiles or nil
end


function SurfaceTiles.arrived(tiles)
    prove(tiles)
    local items, seen = {}, {}
    for key, tile in pairs(tiles) do
        if tile.proven then
            tiles[key] = nil
            for _, object in ipairs(tile.objects) do
                if not seen[object] then
                    seen[object] = true
                    for _, item in ipairs(object.items) do items[#items + 1] = item end
                end
            end
        end
    end
    return items
end

return SurfaceTiles
