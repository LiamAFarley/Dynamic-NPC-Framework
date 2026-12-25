













local vfs = require("openmw.vfs")
local markup = require("openmw.markup")

local SeatClipLoader = {}

SeatClipLoader.FILES = {
    base = "animations/xbase_anim/xpc_seat_entry.tracks.json",

    female = "animations/xbase_anim/xpc_seat_entry.tracks.json",
    kna = "animations/xbase_animkna/xpc_seat_entrykna.tracks.json",
}

local FOLDERS = {
    base = { folder = "animations/xbase_anim/", suffix = "" },
    female = { folder = "animations/xbase_anim/", suffix = "" },
    kna = { folder = "animations/xbase_animkna/", suffix = "kna" },
}
local SIDECAR = ".tracks.json"

local MAPS = { "back", "front", "benchBack" }
local SIDE_MAPS = { "chairPull", "chairTurn" }

local function flatKeys(keys)
    if not keys then return nil end
    local out, n = {}, 0
    for _, key in ipairs(keys) do
        out[n + 1], out[n + 2], out[n + 3], out[n + 4], out[n + 5] = key.t, key.x, key.y, key.z or 0, key.yaw
        n = n + 5
    end
    return out
end

local function heightMap(map)
    local out = {}
    for height, pair in pairs(map or {}) do
        out[tonumber(height)] = { enter = pair.enter, leave = pair.leave }
    end
    return out
end

local function pack(data)
    local bundle = { groups = {} }
    for _, name in ipairs(MAPS) do bundle[name] = heightMap(data[name]) end
    for _, name in ipairs(SIDE_MAPS) do
        bundle[name] = {}
        for side, map in pairs(data[name] or {}) do bundle[name][side] = heightMap(map) end
    end
    for name, group in pairs(data.groups or {}) do
        bundle.groups[name] = {
            height = group.height,
            length = group.length,
            keys = flatKeys(group.keys),
            chair = flatKeys(group.chair),
        }
    end
    return bundle
end

local overlayCache = {}

local function overlaySets(skeleton)
    if overlayCache[skeleton] then return overlayCache[skeleton] end
    local where = FOLDERS[skeleton]
    local out = {}
    for path in vfs.pathsWithPrefix(where.folder) do
        local name = path:sub(#where.folder + 1)
        if name:sub(-#SIDECAR):lower() == SIDECAR and not name:find("/", 1, true) then
            local stem = name:sub(1, -#SIDECAR - 1)
            if where.suffix ~= "" and stem:sub(-#where.suffix):lower() == where.suffix then
                stem = stem:sub(1, -#where.suffix - 1)
            end
            local file = vfs.open(path)
            local text = file:read("*a")
            file:close()
            local data = text:find("seatedSpineOffsets", 1, true) and markup.decodeYaml(text) or nil
            if type(data) == "table" and type(data.seatedSpineOffsets) == "table" then
                out[stem:lower()] = {
                    offsets = data.seatedSpineOffsets,
                    tableHeights = data.tableHeights,
                    tableEdges = data.tableEdges,
                }
            end
        end
    end
    overlayCache[skeleton] = out
    return out
end



function SeatClipLoader.overlaySet(skeleton, name)
    if not FOLDERS[skeleton] or type(name) ~= "string" then return nil end
    return overlaySets(skeleton)[name:lower()]
end

function SeatClipLoader.exportForPublish()
    local bundle, files = {}, 0
    for skeleton, path in pairs(SeatClipLoader.FILES) do
        if vfs.fileExists(path) then
            bundle[skeleton] = pack(markup.loadYaml(path))
            bundle[skeleton].overlays = overlaySets(skeleton)
            files = files + 1
        end
    end
    bundle.fileCount = files
    return bundle
end

return SeatClipLoader
