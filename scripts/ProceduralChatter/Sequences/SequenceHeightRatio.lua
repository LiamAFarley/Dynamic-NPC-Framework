





local types = require('openmw.types')
local SeatClipVariants = require("scripts.ProceduralChatter.Shared.SeatClipVariants")

local SequenceHeightRatio = {}

SequenceHeightRatio.VALUES = { 80, 90, 100, 110, 125 }
SequenceHeightRatio.TOKEN = "{ratio}"

function SequenceHeightRatio.effectiveHeight(actor)
    local raceHeight = 1.0
    if types.NPC.objectIsInstance(actor) then
        local record = types.NPC.record(actor)
        local race = types.NPC.races.record(record.race)
        raceHeight = record.isMale and race.height.male or race.height.female
    end
    return SeatClipVariants.actorHeight(raceHeight, actor.scale)
end


function SequenceHeightRatio.pick(ownHeight, partnerHeight, values)
    values = values or SequenceHeightRatio.VALUES
    local want = 100 * partnerHeight / ownHeight
    local best, bestError
    for _, value in ipairs(values) do
        local e = math.abs(value - want)
        if not bestError or e < bestError - 1e-9 or (math.abs(e - bestError) <= 1e-9 and value < best) then
            best, bestError = value, e
        end
    end
    return best
end

function SequenceHeightRatio.expand(name, ratio)
    if type(name) ~= "string" or ratio == nil then return name end
    return (name:gsub("{ratio}", string.format("%g", ratio)))
end


function SequenceHeightRatio.forStep(step, actor, partner)
    local spec = step.heightRatio
    if type(spec) ~= "table" then return nil end
    if not (actor and partner) then return nil, "height_ratio_partner_unloaded" end
    return SequenceHeightRatio.pick(SequenceHeightRatio.effectiveHeight(actor),
        SequenceHeightRatio.effectiveHeight(partner), spec.values)
end

return SequenceHeightRatio
