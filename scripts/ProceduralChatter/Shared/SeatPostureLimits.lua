

local SeatPostureLimits = {
    H_RADIUS = 160,
    V_RADIUS = 140,
}

function SeatPostureLimits.nearPose(position, seat)
    if not seat then return false end
    local pos = seat.finalPos or seat.hitPos
    if not pos or pos.x == nil or pos.y == nil or pos.z == nil then
        return false
    end
    local dx = position.x - pos.x
    local dy = position.y - pos.y
    local dz = position.z - pos.z
    return (dx * dx + dy * dy) <= (SeatPostureLimits.H_RADIUS * SeatPostureLimits.H_RADIUS)
        and math.abs(dz) <= SeatPostureLimits.V_RADIUS
end

return SeatPostureLimits
