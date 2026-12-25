








local vfs = require("openmw.vfs")
local json = require("scripts.ProceduralChatter.lib.json")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local AnimKeyLoader = {}

AnimKeyLoader.FAMILIES = {
    { name = "base", folder = "animations/xbase_anim/" },
    { name = "female", folder = "animations/xbase_anim_female/" },
    { name = "kna", folder = "animations/xbase_animkna/" },
}
local SUFFIX = ".keys.json"

local function readText(path)
    local file = vfs.open(path)
    local text = file:read("*a")
    file:close()
    return text
end

local function kfBytes(path)
    if not vfs.fileExists(path) then return nil end
    local file = vfs.open(path)
    local size = file:seek("end")
    file:close()
    return size
end

local function readFamily(folder, dropped)
    local paths = {}
    for path in vfs.pathsWithPrefix(folder) do
        if path:sub(-#SUFFIX):lower() == SUFFIX then paths[#paths + 1] = path end
    end
    table.sort(paths)
    local groups, files = {}, 0
    for _, path in ipairs(paths) do
        local ok, data = json.tryDecode(readText(path))
        if not (ok and type(data) == "table" and type(data.kf) == "table" and type(data.groups) == "table") then
            PCLog.warn("[AnimKeyLoader] skipped %s: not a key file (%s)", path, tostring(data))
            dropped[#dropped + 1] = path
        else
            local kf = path:sub(1, -#SUFFIX - 1) .. ".kf"
            local bytes = kfBytes(kf)
            if bytes ~= data.kf.bytes then
                PCLog.warn("[AnimKeyLoader] dropped %s: its KF is %s bytes, the key file was made from %s",
                    path, tostring(bytes or "missing"), tostring(data.kf.bytes))
                dropped[#dropped + 1] = path
            else
                for group, keys in pairs(data.groups) do groups[group] = keys end
                files = files + 1
            end
        end
    end
    return groups, files
end



function AnimKeyLoader.exportForPublish()
    local bundle = { fileCount = 0, groupCount = 0, dropped = {} }
    for _, family in ipairs(AnimKeyLoader.FAMILIES) do
        local groups, files = readFamily(family.folder, bundle.dropped)
        bundle[family.name] = groups
        bundle.fileCount = bundle.fileCount + files
        for _ in pairs(groups) do bundle.groupCount = bundle.groupCount + 1 end
    end
    return bundle
end

return AnimKeyLoader
