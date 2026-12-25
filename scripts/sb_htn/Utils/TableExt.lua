
if table.size == nil then
    local own = {}
    for name, value in pairs(table) do own[name] = value end

    function own.size(t)
        local count = 0
        for _ in pairs(t) do count = count + 1 end
        return count
    end

    function own.removevalue(t, value)
        for i, v in ipairs(t) do
            if v == value then
                own.remove(t, i)
                break
            end
        end
    end

    function own.new(n, m)
        local t = {}
        for i = 1, n do
            t[i] = {}
            for j = 1, m do t[i][j] = {} end
        end
        return t
    end

    table = own
end

return table
