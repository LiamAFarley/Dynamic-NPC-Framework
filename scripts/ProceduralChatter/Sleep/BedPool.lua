





local TrackPolicy = require('scripts.ProceduralChatter.Shared.TrackPolicy')

local BedPool = {}

function BedPool.name(npcId)
    local goal = TrackPolicy.goal(npcId)
    local posture = goal and goal.kind == 'sleep' and goal.segment and goal.segment.posture
    return posture and posture.bedPool or nil
end

function BedPool.allows(npc, bed)
    local pool = BedPool.name(npc.id)
    if not pool then return true end
    return require('scripts.ProceduralChatter.Sequences.SequenceTargetResolver').matchesPool(npc, bed, pool)
end

return BedPool
