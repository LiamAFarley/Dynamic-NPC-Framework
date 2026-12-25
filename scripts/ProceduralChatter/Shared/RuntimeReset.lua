




local RuntimeReset = {}

RuntimeReset.EARLY, RuntimeReset.DEFAULT, RuntimeReset.LATE = 10, 50, 90

local entries, registered = {}, {}







function RuntimeReset.register(name, fn, order)
    assert(not registered[name], 'duplicate runtime reset ' .. name)
    registered[name] = true
    entries[#entries + 1] = { name = name, fn = fn, order = order or RuntimeReset.DEFAULT, seq = #entries + 1 }
end

function RuntimeReset.run()

    local pass = {}
    for i, entry in ipairs(entries) do pass[i] = entry end
    table.sort(pass, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.seq < b.seq
    end)
    for _, entry in ipairs(pass) do
        entry.fn()



    end
end

return RuntimeReset
