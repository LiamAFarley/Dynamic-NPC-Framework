





local types = require('openmw.types')

local BedClipVariants = {}


BedClipVariants.POSES = {
    { name = "back", weight = 6 },
    { name = "side", weight = 3 },
    { name = "sprawl", weight = 1 },
}


BedClipVariants.FLOOR = {
    pose = "side",
    down = { group = "slee7", speed = 1.6, skip = 0.25 },
    up = { group = "slee9", speed = 1.8, skip = 0 },
}
BedClipVariants.BUNK_HEIGHTS = { 115, 125, 135, 145 }

BedClipVariants.HAMMOCK_POSE = "back"

BedClipVariants.LOW_HEIGHT, BedClipVariants.LOW_FROM = 24, 17

BedClipVariants.TALL_HEIGHT = 56


BedClipVariants.FLOOR_BED_BELOW = 19.5

BedClipVariants.STANDING_ROOM = 135

BedClipVariants.MAX_SIT_RAIL = 6
BedClipVariants.MAX_CLIMB_RAIL = 25
BedClipVariants.MAX_FOOTBOARD = 12

BedClipVariants.MIN_OVERHEAD = 54
BedClipVariants.MIN_CRAWL_OVERHEAD = 38

BedClipVariants.FLAT = { climb = true, foot = true, bunk = true }

BedClipVariants.SLING = "sling"

BedClipVariants.TOP_BUNK_DROP = 90

local function hash(id)
    local h = 7
    local text = tostring(id)
    for i = 1, #text do h = (h * 31 + string.byte(text, i)) % 104729 end
    return h
end


function BedClipVariants.pickPose(npcId)
    local total = 0
    for _, pose in ipairs(BedClipVariants.POSES) do total = total + pose.weight end
    local roll = hash(npcId) % total
    for _, pose in ipairs(BedClipVariants.POSES) do
        if roll < pose.weight then return pose.name end
        roll = roll - pose.weight
    end
    return BedClipVariants.POSES[1].name
end


function BedClipVariants.coin(npcId, salt, outOf, below)
    return hash(tostring(npcId) .. salt) % outOf < below
end



function BedClipVariants.pickBunk(effectiveDrop)
    local best, bestError
    for _, h in ipairs(BedClipVariants.BUNK_HEIGHTS) do
        local e = math.abs(h - effectiveDrop)
        if not bestError or e < bestError then best, bestError = h, e end
    end
    return best
end


function BedClipVariants.pickEdge(effectiveHeight, pick)
    local grid = pick(effectiveHeight)
    if grid then return grid end
    if effectiveHeight >= BedClipVariants.LOW_FROM and effectiveHeight < BedClipVariants.LOW_HEIGHT + 2 then
        return BedClipVariants.LOW_HEIGHT
    end
    if effectiveHeight > BedClipVariants.TALL_HEIGHT then return BedClipVariants.TALL_HEIGHT end
    return nil
end


function BedClipVariants.actor(npc)
    local record = types.NPC.record(npc)
    local race = types.NPC.races.record(record.race)
    local raceHeight = record.isMale and race.height.male or race.height.female
    return race.isBeast and "kna" or (record.isMale and "base" or "female"), raceHeight * npc.scale
end

return BedClipVariants
