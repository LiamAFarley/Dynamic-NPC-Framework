






local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Recommendations = require("scripts.ProceduralChatter.Schedule.DoorRouter.Recommendations")

local Exits = {}




function Exits.pick(npc, candidates)
    local recommended = Recommendations.exitsFor(npc.cell.name)
    if recommended then
        local preferred = {}
        for _, c in ipairs(candidates) do
            for _, pos in ipairs(recommended) do
                if (c.position - pos):length() < 1 then
                    preferred[#preferred + 1] = c
                    break
                end
            end
        end
        if #preferred > 0 then
            candidates = preferred
        else
            PCLog.debug("[DoorExits] no recommended exit usable in '%s'; nearest passable exit",
                tostring(npc.cell.name))
        end
    end

    local best, bestDist = nil, math.huge
    for _, c in ipairs(candidates) do
        local dist = (c.position - npc.position):length()
        if dist < bestDist then
            best, bestDist = c, dist
        end
    end
    return best
end

return Exits
