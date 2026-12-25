






local SeatClipVariants = {}

SeatClipVariants.HEIGHTS = { 28, 32, 36, 40, 44, 48, 52, 56 }
SeatClipVariants.STEP = 4

function SeatClipVariants.actorHeight(raceHeight, objectScale)
    return (tonumber(raceHeight) or 1.0) * (tonumber(objectScale) or 1.0)
end

function SeatClipVariants.effectiveHeight(seatRootHeight, actorHeight)
    return seatRootHeight / actorHeight
end


function SeatClipVariants.pick(effectiveHeight)
    local best, bestError
    for _, h in ipairs(SeatClipVariants.HEIGHTS) do
        local e = math.abs(h - effectiveHeight)
        if not bestError or e < bestError then best, bestError = h, e end
    end
    if bestError > SeatClipVariants.STEP / 2 then return nil end
    return best
end

function SeatClipVariants.group(name, height)
    return string.format("%sh%d", name, height)
end




function SeatClipVariants.scaleKey(key, actorHeight, seatRootHeight, gridHeight)
    return {
        t = key.t,
        x = key.x * actorHeight,
        y = key.y * actorHeight,
        z = key.z * seatRootHeight / gridHeight,
        yaw = key.yaw,
    }
end

return SeatClipVariants
