





local vfs = require("openmw.vfs")
local json = require("scripts.ProceduralChatter.lib.json")

local JsonMergeLoader = {}

local function readVfsFile(path)
    local stream = vfs.open(path)
    if not stream then return nil end
    local chunks = {}
    for line in stream:lines() do
        chunks[#chunks + 1] = line .. "\n"
    end
    stream:close()
    return table.concat(chunks)
end



function JsonMergeLoader.scan(prefix, handler)
    local count = 0
    local paths = {}
    for path in vfs.pathsWithPrefix(prefix) do
        paths[#paths + 1] = path
    end
    table.sort(paths)
    for _, path in ipairs(paths) do
        if path:lower():match("%.json$") then
            local text = readVfsFile(path)
            if text and text ~= "" then
                local ok, data = json.tryDecode(text)
                if ok and type(data) == "table" then

                    local hok, herr = pcall(handler, data, path)
                    if not hok then
                        print(string.format("[JsonMergeLoader] WARNING: handler failed for '%s': %s", path, tostring(herr)))
                    end
                else
                    print(string.format("[JsonMergeLoader] WARNING: failed to parse '%s': %s", path, tostring(data)))
                end
            else
                print(string.format("[JsonMergeLoader] WARNING: empty or unreadable file '%s'", path))
            end
            count = count + 1
        end
    end
    return count
end


function JsonMergeLoader.deepMerge(target, source)
    for k, v in pairs(source) do
        if type(v) == "table" and type(target[k]) == "table" then
            JsonMergeLoader.deepMerge(target[k], v)
        else
            target[k] = v
        end
    end
    return target
end


function JsonMergeLoader.mapMerge(target, source)
    for k, v in pairs(source) do
        target[k] = v
    end
    return target
end


function JsonMergeLoader.arrayConcat(target, source)
    for _, v in ipairs(source) do
        table.insert(target, v)
    end
    return target
end

return JsonMergeLoader
