



local BedHandout = {}



function BedHandout.assign(pairs, free)
    table.sort(pairs, function(a, b)
        if (a.first == true) ~= (b.first == true) then return a.first == true end
        if a.length ~= b.length then return a.length < b.length end
        if a.sleeper ~= b.sleeper then return tostring(a.sleeper) < tostring(b.sleeper) end
        return tostring(a.place) < tostring(b.place)
    end)
    local given, taken = {}, {}
    for _, pair in ipairs(pairs) do
        if not given[pair.sleeper] and not taken[pair.place] and free(pair.place, pair.sleeper) then
            given[pair.sleeper], taken[pair.place] = pair.place, true
        end
    end
    return given
end

return BedHandout
