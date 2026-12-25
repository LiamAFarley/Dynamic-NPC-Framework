


local Spread = {}

Spread.STACK_RADIUS = 64

local SPOTS = { {70, 0}, {0, -70}, {70, -70}, {0, -120} }
local RING_RADIUS, RING_SPOTS = 100, 8




function Spread.movers(items, actors, heightBand)
    local waiting, moving, out = {}, {}, {}
    for _, item in ipairs(items) do waiting[item.id] = true end
    local r2 = Spread.STACK_RADIUS * Spread.STACK_RADIUS
    for _, item in ipairs(items) do
        waiting[item.id] = nil
        local p = item.position
        for _, other in ipairs(actors) do
            local q = other.position
            local dx, dy = q.x - p.x, q.y - p.y
            if other.id ~= item.id and not waiting[other.id] and not moving[other.id]
                and dx * dx + dy * dy < r2 and math.abs(q.z - p.z) <= heightBand then
                local slot = 1
                for _, mover in ipairs(out) do
                    local mx, my = mover.item.position.x - p.x, mover.item.position.y - p.y
                    if mx * mx + my * my < r2 then slot = slot + 1 end
                end
                moving[item.id] = true
                out[#out + 1] = { item = item, slot = slot }
                break
            end
        end
    end
    return out
end



function Spread.points(anchor, forward, slot)
    local fx, fy = forward.x, forward.y
    local length = math.sqrt(fx * fx + fy * fy)
    if length < 1e-3 then fx, fy, length = 1, 0, 1 end
    fx, fy = fx / length, fy / length
    local rx, ry = fy, -fx
    local all = {}
    for _, spot in ipairs(SPOTS) do
        local side, along = spot[1], spot[2]
        all[#all + 1] = { x = anchor.x + rx * side + fx * along, y = anchor.y + ry * side + fy * along, z = anchor.z }
    end
    for i = 0, RING_SPOTS - 1 do
        local a = 2 * math.pi * i / RING_SPOTS
        all[#all + 1] = { x = anchor.x + RING_RADIUS * math.cos(a), y = anchor.y + RING_RADIUS * math.sin(a), z = anchor.z }
    end
    local out = {}
    for i = 0, #all - 1 do out[#out + 1] = all[(slot - 1 + i) % #all + 1] end
    return out
end

return Spread
