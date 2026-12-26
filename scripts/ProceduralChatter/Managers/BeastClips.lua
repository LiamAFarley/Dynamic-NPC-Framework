








local world = require("openmw.world")
local types = require("openmw.types")
local util = require("openmw.util")

local BeastClips = {}

local MODEL = "meshes/base_animkna.nif"
local BELOW = util.vector3(0, 0, 400)

local holder = nil

local function create()
    local draft = types.Light.createRecordDraft({
        name = "", model = MODEL, radius = 0, duration = -1, isCarriable = true, isOffByDefault = true,
    })
    return world.createObject(world.createRecord(draft).id, 1)
end



function BeastClips.follow(player, cell)
    if not (holder and holder:isValid() and holder.count > 0) then holder = create() end
    if holder.cell and holder.cell.id == cell.id then return end
    holder:teleport(cell, player.position - BELOW)
end


function BeastClips.remove()
    if holder and holder:isValid() and holder.count > 0 then holder:remove() end
    holder = nil
end


function BeastClips.saved()
    return holder
end


function BeastClips.restore(saved)
    holder = saved
end

return BeastClips
