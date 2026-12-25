


local types = require('openmw.types')

local DefaultHostility = {}

local FIGHT_THRESHOLD = 80

function DefaultHostility.isHostileByDefault(actor, rec)
    if not actor then return false end
    rec = rec or actor.type.record(actor)
    if not rec then return false end
    local stat = types.Actor.stats.ai.fight(actor)
    local fight = stat and (stat.base or stat.current)
    return fight ~= nil and fight >= FIGHT_THRESHOLD
end

return DefaultHostility
