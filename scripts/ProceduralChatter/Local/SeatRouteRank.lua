





local core = require('openmw.core')
local self = require('openmw.self')
local util = require('openmw.util')
local FurnitureRouteScorer = require("scripts.ProceduralChatter.Shared.FurnitureRouteScorer")
local DoorEntitlement = require("scripts.ProceduralChatter.Local.DoorEntitlement")

local SeatRouteRank = {}


local ANSWERS = 2



function SeatRouteRank.onRank(ev)
    DoorEntitlement.set(ev.entitled)
    local points = {}
    for i, seat in ipairs(ev.seats) do
        local p = seat.approach
        points[i] = { id = seat.id, pos = util.vector3(p.x, p.y, p.z) }
    end
    local ranked, _, blocked = FurnitureRouteScorer.rankPoints(self.object, points, nil, ANSWERS)
    core.sendGlobalEvent("PC_SeatRoutesRanked", { npcId = self.id, askId = ev.askId, ranked = ranked,
        blocked = blocked })
end

return SeatRouteRank
