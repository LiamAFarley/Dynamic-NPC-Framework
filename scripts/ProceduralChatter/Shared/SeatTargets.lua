
local SeatTargets = {}

local function position(target)
    if not target then return "" end
    local p = target.position
    return string.format("%.0f,%.0f,%.0f", p.x, p.y, p.z)
end

function SeatTargets.hash(bar, surface, facing)
    local key = (bar and tostring(bar.id) or "") .. "|" .. position(bar)
        .. "|" .. (surface and tostring(surface.id) or "") .. "|" .. position(surface)
    if facing then return key .. SeatTargets.facingKey(facing) end
    return key
end


function SeatTargets.facingKey(facing)
    return string.format("|%.0f,%.0f", facing.x, facing.y)
end



function SeatTargets.facingOf(hash)
    return hash and hash:match("^[^|]*|[^|]*|[^|]*|[^|]*(|.+)$")
end

local function same(a, b)
    return a.x == b.x and a.y == b.y and a.z == b.z
end

local function unchanged(saved, objects)
    if #saved ~= #objects then return false end
    for i, obj in ipairs(objects) do
        if saved[i].id ~= tostring(obj.id) or not same(saved[i].position, obj.position) then return false end
    end
    return true
end

local function copyTargets(objects)
    local result = {}
    for i, obj in ipairs(objects) do
        result[i] = { id = tostring(obj.id), position = obj.position }
    end
    return result
end


function SeatTargets.layout(snap)
    local bars, tables = snap.bars or {}, snap.tables or {}
    local room = snap.seatLayout
    local layout = room and room.targets
    if layout and unchanged(layout.bars, bars) and unchanged(layout.tables, tables) then return layout end
    layout = { bars = copyTargets(bars), tables = copyTargets(tables), seats = {} }
    if room then room.targets = layout end
    return layout
end

local function nearest(list, origin, limit)
    local best
    for _, target in ipairs(list) do
        local distance = (target.position - origin):length()
        if distance < limit then best, limit = target, distance end
    end
    return best
end

function SeatTargets.forSeat(layout, stool)
    local id, p = tostring(stool.id), stool.position
    local cached = layout.seats[id]
    if cached and same(cached.position, p) then return cached end
    local bar
    if #layout.bars > 0 and string.lower(stool.recordId or ""):find("barstool", 1, true) then
        bar = nearest(layout.bars, p, 500)
    end
    local surface = nearest(layout.tables, p, 300)
    local row = { position = p, bar = bar, surface = surface }
    layout.seats[id] = row
    return row
end

local function liveObject(world, target)
    if not target then return nil end
    local formId = target.id
    if formId:sub(1, 7) ~= "FormId:" then formId = "FormId:" .. formId end
    local obj = world.getObjectByFormId(formId)
    return obj and obj:isValid() and obj or nil
end



function SeatTargets.resolve(snap, stool, layout)
    local row = SeatTargets.forSeat(layout or SeatTargets.layout(snap), stool)
    local world = require("openmw.world")
    return liveObject(world, row.bar), liveObject(world, row.surface)
end

return SeatTargets
