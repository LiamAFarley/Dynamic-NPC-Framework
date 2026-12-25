













local vfs = require("openmw.vfs")
local markup = require("openmw.markup")

local BedClipLoader = {}

BedClipLoader.FILES = {
    base = "animations/xbase_anim/xpc_bed.tracks.json",

    female = "animations/xbase_anim/xpc_bed.tracks.json",
    kna = "animations/xbase_animkna/xpc_bedkna.tracks.json",
}
BedClipLoader.GEOMETRY = "scripts/ProceduralChatter/Data/Furniture/Generated/bed-geometry.json"

local function heightMap(map)
    local out = {}
    for height, pair in pairs(map or {}) do
        out[tonumber(height)] = { enter = pair.enter, leave = pair.leave }
    end
    return out
end

local function flatKeys(group)
    local out, n = {}, 0
    for i = 1, #group.t do
        out[n + 1], out[n + 2], out[n + 3] = group.t[i], group.x[i], group.y[i]
        out[n + 4], out[n + 5], out[n + 6] = group.z[i], group.yaw[i], group.e[i]
        n = n + 6
    end
    return out
end

local function pack(data)
    local bundle = {
        anchor = data.anchor, inset = data.inset, hubRest = data.hubRest, seatDrop = data.seatDrop,
        poses = {}, groups = {},
        mounts = { foot = heightMap(data.mounts.foot), sitfoot = heightMap(data.mounts.sitfoot) },
    }
    for name, pose in pairs(data.poses) do
        bundle.poses[name] = {
            group = pose.group, rest = pose.rest, lie = pose.lie, rise = pose.rise,
            hub = { x = pose.hub[1], y = pose.hub[2], z = pose.hub[3] },
            settle = pose.settle, unsettle = pose.unsettle,
            flat = { x = pose.flat[1], y = pose.flat[2], z = pose.flat[3] },
        }
        if pose.sling then
            local entry = bundle.poses[name]
            entry.sling = { x = pose.sling[1], y = pose.sling[2], z = pose.sling[3] }
            entry.slingSettle, entry.slingSettleDeep = pose.hammockSettle, pose.hammockSettleHigh
            entry.slingUnsettle, entry.slingUnsettleDeep = pose.hammockUnsettle, pose.hammockUnsettleHigh
        end
    end
    for _, kind in ipairs({ "sit", "climb", "bunk", "sling" }) do
        bundle.mounts[kind] = {}
        for side, map in pairs(data.mounts[kind] or {}) do bundle.mounts[kind][side] = heightMap(map) end
    end
    for name, group in pairs(data.groups) do
        bundle.groups[name] = { length = group.length, keys = flatKeys(group) }
    end
    return bundle
end

local geometry, poses

local function posesOf(data)
    local out = {}
    for name, pose in pairs(data.poses) do
        out[name] = { group = pose.group, rest = pose.rest, pillow = pose.pillow, pillowHigh = pose.pillowHigh,
            hammock = pose.hammock, hammockHigh = pose.hammockHigh,
            headX = pose.head[1], headY = pose.head[2] }
    end
    return out
end

local function loadGeometry()
    geometry = vfs.fileExists(BedClipLoader.GEOMETRY) and markup.loadYaml(BedClipLoader.GEOMETRY).models or {}
end



function BedClipLoader.exportForPublish()
    local bundle, files, byPath = {}, 0, {}
    for skeleton, path in pairs(BedClipLoader.FILES) do
        if byPath[path] then
            bundle[skeleton] = byPath[path]
            files = files + 1
        elseif vfs.fileExists(path) then
            local data = markup.loadYaml(path)
            if path == BedClipLoader.FILES.base then poses = posesOf(data) end
            bundle[skeleton] = pack(data)
            byPath[path] = bundle[skeleton]
            files = files + 1
        end
    end
    if poses == nil then poses = {} end
    loadGeometry()
    bundle.fileCount = files
    return bundle
end


function BedClipLoader.geometry(model)
    if geometry == nil then loadGeometry() end
    return geometry[model]
end



function BedClipLoader.poses()
    if poses == nil then
        local path = BedClipLoader.FILES.base
        poses = vfs.fileExists(path) and posesOf(markup.loadYaml(path)) or {}
    end
    return poses
end

return BedClipLoader
