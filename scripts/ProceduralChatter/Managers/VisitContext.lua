






local core = require('openmw.core')
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local TrackCursor = require("scripts.ProceduralChatter.Schedule.Track.TrackCursor")

local VisitContext = {}

local CACHE_TTL = 30
local cache = {}




local function destinationNow(actor)
    local row = TrackCursor.get(actor.id)
    if not (row and row.cellKey and row.blockEnd) then return nil end
    if core.getGameTime() / 60 >= row.blockEnd then return nil end
    return row.cellKey
end




function VisitContext.get(actor)
    if not actor then return nil end
    local id = tostring(actor.id or "")
    local now = core.getSimulationTime()
    local hit = cache[id]
    if hit and (now - hit.at) < CACHE_TTL then
        return hit.value
    end
    local value = nil
    if actor.id then
        local destination = destinationNow(actor)
        if destination then
            local info = Blacklist.classifyDestination(destination) or {}
            local kind = nil
            if info.shop then
                kind = "shop"
            elseif info.temple then
                kind = "temple"
            elseif info.religious then
                kind = "religious"
            end
            local cellKey = actor.cell and NPCState.currentCellNameForProfile(actor) or nil
            local sameCell = cellKey ~= nil
                and tostring(cellKey):lower() == tostring(destination):lower()
            local service = ServicePolicy.isServiceNpc(actor) == true
            value = {
                destination = destination,
                kind = kind,
                sameCell = sameCell,
                service = service,
                attender = (kind ~= nil) and sameCell and not service,
            }
        end
    end
    cache[id] = { at = now, value = value }
    return value
end

function VisitContext.clear()
    cache = {}
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register('VisitContext.clear', VisitContext.clear)

return VisitContext
