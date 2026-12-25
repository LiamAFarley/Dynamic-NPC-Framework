




local Distance = {}

Distance.Z_WEIGHT = 4.0


Distance.Z_DEADBAND = 32

function Distance.between(a, b)
    local dx = a.x - b.x
    local dy = a.y - b.y
    local dz = math.max(0, math.abs(a.z - b.z) - Distance.Z_DEADBAND) * Distance.Z_WEIGHT
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

return Distance
