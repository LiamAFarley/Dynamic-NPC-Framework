local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local recentPairs = {}

local function diagnosticsEnabled()
    return ScheduleConfig.DEBUG_MODE == true
end

local function getPairKey(id1, id2)
    local a = tostring(id1 or "")
    local b = tostring(id2 or "")
    if a < b then
        return a .. "|" .. b
    end
    return b .. "|" .. a
end

local function isRecent(id1, id2)
    return recentPairs[getPairKey(id1, id2)] == true
end

local function clear()
    recentPairs = {}
    if diagnosticsEnabled() then
        print("[ProceduralChatter] Pair history cleared.")
    end
end

local function add(id1, id2)
    recentPairs[getPairKey(id1, id2)] = true
    if not diagnosticsEnabled() then return end
    local count = 0
    for _ in pairs(recentPairs) do count = count + 1 end
    print(string.format("[ProceduralChatter] History updated: %s <-> %s (blocked pairs: %d)",
        tostring(id1), tostring(id2), count))
end

local function remove(id1, id2)
    if not id1 or not id2 then return end
    local key = getPairKey(id1, id2)
    if recentPairs[key] then
        recentPairs[key] = nil
        if diagnosticsEnabled() then
            print(string.format("[ProceduralChatter] History removed for unplayed pair: %s <-> %s",
                tostring(id1), tostring(id2)))
        end
    end
end

return {
    getPairKey = getPairKey,
    isRecent = isRecent,
    add = add,
    remove = remove,
    clear = clear,
}
