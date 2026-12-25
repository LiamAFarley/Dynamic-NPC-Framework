




local util = require('openmw.util')
local Context = require('scripts.ProceduralChatter.Shared.Context')

local FurnitureGeometry = {}












function FurnitureGeometry.getOrientation(obj)


    local nearby = Context.nearby
    if not nearby then
        return "y", 100, obj.position.z, 50
    end

    local center = obj.position
    local xHits, yHits = 0, 0
    local xLength, yLength = 0, 0
    local zLevel = center.z


    for i = -5, 5 do
        local xFrom = center + util.vector3(i * 10, 0, 100)
        local xTo   = center + util.vector3(i * 10, 0, 0)
        local xRes  = nearby.castRay(xFrom, xTo, { collisionType = nearby.COLLISION_TYPE.World })
        if xRes.hit and xRes.hitObject == obj then
            xHits   = xHits + 1
            xLength = xLength + 10
            zLevel  = xRes.hitPos.z
        end

        local yFrom = center + util.vector3(0, i * 10, 100)
        local yTo   = center + util.vector3(0, i * 10, 0)
        local yRes  = nearby.castRay(yFrom, yTo, { collisionType = nearby.COLLISION_TYPE.World })
        if yRes.hit and yRes.hitObject == obj then
            yHits   = yHits + 1
            yLength = yLength + 10
            zLevel  = yRes.hitPos.z
        end
    end

    local axis, length, width
    if xHits >= yHits then
        axis   = "x"
        length = math.max(xLength, 10)
        width  = math.max(yLength, 10)
    else
        axis   = "y"
        length = math.max(yLength, 10)
        width  = math.max(xLength, 10)
    end

    return axis, length, zLevel, width
end







function FurnitureGeometry.getSlotPositions(obj, count)
    local axis, length, zLevel = FurnitureGeometry.getOrientation(obj)
    local center               = obj.position
    local half                 = length / 2
    count                      = count or 1

    if count == 1 then
        return { util.vector3(center.x, center.y, zLevel) }
    end


    local offset = half / 2
    if axis == "x" then
        return {
            util.vector3(center.x - offset, center.y, zLevel),
            util.vector3(center.x + offset, center.y, zLevel),
        }
    else
        return {
            util.vector3(center.x, center.y - offset, zLevel),
            util.vector3(center.x, center.y + offset, zLevel),
        }
    end
end

return FurnitureGeometry
