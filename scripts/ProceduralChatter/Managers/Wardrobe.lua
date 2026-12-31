




local types = require("openmw.types")
local world = require("openmw.world")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")

local Registry = require("scripts.ProceduralChatter.Schedule.Background.RefRegistry")

local Wardrobe = {}

local function give(actor, recordIds)
    if not actor:isValid() or types.Actor.isDead(actor) then return {} end
    local inventory = types.Actor.inventory(actor)
    local made = {}
    for _, recordId in ipairs(recordIds) do
        if inventory:countOf(recordId) == 0 then
            world.createObject(recordId, 1):moveInto(inventory)
            made[#made + 1] = recordId
        end
    end
    if made[1] then
        local row = Registry.learn(actor)
        row.given = row.given or {}
        for _, recordId in ipairs(made) do row.given[#row.given + 1] = recordId end
        Registry.put(actor.id, row)
    end
    return made
end


function Wardrobe.takeBack(npc)
    local row = Registry.get(npc.id)
    local inventory = types.Actor.inventory(npc)
    for _, recordId in ipairs(row and row.given or {}) do
        local item = inventory:find(recordId)
        if item then item:remove(1) end
    end
end


function Wardrobe.onQuery(data)
    if require("scripts.ProceduralChatter.Managers.PutBack").isRunning()
        or require("scripts.ProceduralChatter.Schedule.Journeys.MadePeople").outfit(data.npc) then return end
    local compiled = ProfileDataLoader.getCompiledNpc(data.npc.recordId)
    if not (compiled and compiled.wardrobe) then return end
    local made = give(data.npc, compiled.wardrobe)
    if made[1] then data.npc:sendEvent("PC_Dress", { recordIds = made }) end
end


function Wardrobe.onNightClothes(data)
    if give(data.npc, data.recordIds)[1] then data.npc:sendEvent("PC_NightClothes", {}) end
end

return Wardrobe
