

local storage = require('openmw.storage')
local section = storage.globalSection('PC_ScheduleTrack')

local Cursor = {}
function Cursor.get(id) return section:getCopy(tostring(id)) end


function Cursor.peek(id) return section:get(tostring(id)) end
function Cursor.put(id, row) section:set(tostring(id), row) end
function Cursor.clear(id) section:set(tostring(id), nil) end
function Cursor.rows() return section:asTable() end



function Cursor.smoothWindowHours(row)
    local grace = row and tonumber(row.graceDuration)
    if grace and grace >= 0 then return grace end
    return require('scripts.ProceduralChatter.Schedule.RelocatorState').DEFAULT_GRACE_DURATION
end





function Cursor.pastSmoothWindow(id)
    local row = Cursor.get(id)
    if not (row and row.blockEnd) then return false end
    local now = require('openmw.core').getGameTime() / 60
    if row.teardownHeld and row.teardownDeadline then return now >= row.teardownDeadline end
    return (now - row.blockEnd) / 60 >= Cursor.smoothWindowHours(row)
end
return Cursor
