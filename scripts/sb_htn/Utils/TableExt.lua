

if not (table.size and table.clear and table.new and table.getKey and table.removevalue) then
    local own = {}
    for name, value in pairs(table) do own[name] = value end

    own.size = own.size or function(t)
        local count = 0
        for _ in pairs(t) do count = count + 1 end
        return count
    end

    own.clear = own.clear or function(t)
        for key in pairs(t) do t[key] = nil end
    end

    own.new = own.new or function() return {} end

    own.getKey = own.getKey or function(t, value)
        for key, v in pairs(t) do
            if v == value then return key end
        end
    end

    own.removevalue = own.removevalue or function(t, value)
        for i, v in ipairs(t) do
            if v == value then
                own.remove(t, i)
                break
            end
        end
    end

    table = own
end

return table
