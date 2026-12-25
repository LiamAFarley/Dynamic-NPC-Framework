








local DoorGeometry = {}


DoorGeometry.FLOOR_BAND = 64



function DoorGeometry.find(doors, pos)
    for _, door in ipairs(doors) do
        if (door.position - pos):length() < 1 then return door end
    end
end


function DoorGeometry.floorZ(door)
    local box = door:getBoundingBox()
    return box.center.z - box.halfSize.z
end


function DoorGeometry.horizontalDistance(pos, point)
    local dx, dy = pos.x - point.x, pos.y - point.y
    return math.sqrt(dx * dx + dy * dy)
end




function DoorGeometry.reached(pos, point, floorZ, radius)
    if not floorZ then
        local dist = (pos - point):length()
        return dist < radius, dist
    end
    local dist = DoorGeometry.horizontalDistance(pos, point)
    return dist < radius and math.abs(pos.z - floorZ) <= DoorGeometry.FLOOR_BAND, dist
end

return DoorGeometry
