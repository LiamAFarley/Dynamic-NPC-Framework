









local FastIteration = {}

local sandboxPairs, sandboxIpairs = pairs, ipairs


local ipairsIterator = sandboxIpairs(setmetatable({}, {}))

function FastIteration.pairs(v)
    if type(v) == "table" and getmetatable(v) == nil then return next, v, nil end
    return sandboxPairs(v)
end

function FastIteration.ipairs(v)
    if type(v) == "table" and getmetatable(v) == nil then return ipairsIterator, v, 0 end
    return sandboxIpairs(v)
end

function FastIteration.install()
    pairs = FastIteration.pairs
    ipairs = FastIteration.ipairs
end

return FastIteration
