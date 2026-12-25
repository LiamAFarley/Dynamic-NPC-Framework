




local FrameMemo = {}
local serial, open = 0, false

function FrameMemo.begin()
    serial = serial + 1
    open = true
end

function FrameMemo.finish()
    open = false
end


function FrameMemo.getter(section)
    local values, readAt = {}, {}
    return function(key)
        if not open then return section:get(key) end
        if readAt[key] ~= serial then
            readAt[key] = serial
            values[key] = section:get(key)
        end
        return values[key]
    end
end


function FrameMemo.once(fn)
    local value, readAt = nil, nil
    return function()
        if not open then return fn() end
        if readAt ~= serial then
            readAt, value = serial, fn()
        end
        return value
    end
end

return FrameMemo
