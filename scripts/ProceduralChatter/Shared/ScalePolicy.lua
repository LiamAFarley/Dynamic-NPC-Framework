





local ScalePolicy = {}

local function clamp(v, min, max)
    if v < min then return min elseif v > max then return max end
    return v
end

function ScalePolicy.getObjectScale(obj)
    if not obj then return 1.0 end
    local scale = obj.scale
    if type(scale) == "number" then return scale end
    return 1.0
end

function ScalePolicy.placementScale(obj)
    return clamp(ScalePolicy.getObjectScale(obj), 0.25, 4.0)
end

function ScalePolicy.clearanceObjectScale(obj)
    return clamp(ScalePolicy.getObjectScale(obj), 0.55, 1.75)
end

function ScalePolicy.actorPoseScale(actor)
    return clamp(ScalePolicy.getObjectScale(actor), 0.75, 1.35)
end



function ScalePolicy.bodyReachScale(actor)
    local types = require('openmw.types')
    local scale = ScalePolicy.getObjectScale(actor)
    if types.NPC.objectIsInstance(actor) then
        local record = types.NPC.record(actor)
        local race = types.NPC.races.record(record.race)
        scale = scale * (record.isMale and race.weight.male or race.weight.female)
    end
    return clamp(scale, 0.75, 1.35)
end

return ScalePolicy
