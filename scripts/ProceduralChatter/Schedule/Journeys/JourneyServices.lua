


local types = require('openmw.types')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local util = require('openmw.util')
local world = require('openmw.world')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Services = {}

function Services.boardingProvider(actor, leg)
    local expected = util.vector3(leg.providerPosition.x, leg.providerPosition.y, leg.providerPosition.z)
    local candidate
    local tWalk = FrameTiming.mark()
    local cell = actor.cell
    if cell.isExterior then
        cell = world.getExteriorCell(math.floor(expected.x / 8192), math.floor(expected.y / 8192))
    end
    local cellNpcs = cell:getAll(types.NPC)
    FrameTiming.part("walk.JourneyServices.boardingProvider", tWalk)
    if WorkCounters.on then WorkCounters.walk("JourneyServices.boardingProvider", cell, "NPC", #cellNpcs) end
    for _, npc in ipairs(cellNpcs) do
        if npc.recordId:lower() == leg.providerRecordId:lower()
            and npc.enabled and not types.Actor.isDead(npc)
            and Utils.sameCellIdentity(Utils.cellIdentity(npc.cell), Utils.cellIdentity(cell))
            and (npc.position - expected):length() <= (leg.providerRadius or 512) then
            if candidate then return nil, 'service_provider_ambiguous' end
            candidate = npc
        end
    end
    if not candidate then return nil, 'service_provider_unavailable' end
    return candidate
end

return Services
