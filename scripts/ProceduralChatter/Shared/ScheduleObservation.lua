



local core = require('openmw.core')
local world = require('openmw.world')
local FramePlayer = require('scripts.ProceduralChatter.Shared.FramePlayer')
local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Observation = {}


local active = { frame = nil, sim = nil, ids = nil, cells = nil }

local function activeNow()
    local frame, sim = FramePlayer.frame(), core.getSimulationTime()
    if active.frame ~= frame or active.sim ~= sim then
        active.frame, active.sim, active.cells = frame, sim, nil
        active.ids = {}
        for _, actor in ipairs(world.activeActors) do active.ids[actor.id] = true end
    end
    return active
end

local function holdsActiveActor(cellKey)
    local now = activeNow()
    if not now.cells then
        now.cells = {}
        for _, actor in ipairs(world.activeActors) do
            local key = Utils.cellIdentity(actor.cell)
            if key then now.cells[key] = true end
        end
    end
    return now.cells[cellKey] == true
end


function Observation.isCellLoaded(cellKey)
    local player = world.players[1]
    if not player or not player.cell then return false end
    local playerKey = Utils.cellIdentity(player.cell)
    local targetKey = Utils.canonicalIdentityString(cellKey)
    if not playerKey or not targetKey then return false end
    if Utils.sameCellIdentity(playerKey, targetKey) then return true end
    local px, py = Utils.parseExteriorGridIdentity(playerKey)
    local tx, ty = Utils.parseExteriorGridIdentity(targetKey)
    if not px or not tx then return false end
    local steps = math.max(math.abs(px - tx), math.abs(py - ty))
    return steps <= 1 or steps == 2 and holdsActiveActor(targetKey)
end



function Observation.isWalkable(position)
    local cell = world.players[1].cell
    if not cell.isExterior then return true end
    local x, y = position.x - cell.gridX * 8192, position.y - cell.gridY * 8192
    return x > -7992 and x < 16184 and y > -7992 and y < 16184
end


function Observation.isObserved(npc, destinationIdentity)
    if not npc or npc.enabled ~= true then return false end
    if destinationIdentity ~= nil then return Observation.isCellLoaded(destinationIdentity) end
    return activeNow().ids[npc.id] == true
end

return Observation
