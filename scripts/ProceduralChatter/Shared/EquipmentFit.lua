




local types = require("openmw.types")
local vfs = require("openmw.vfs")
local ClosedHelmets = require("scripts.ProceduralChatter.Shared.ClosedHelmets")

local EquipmentFit = {}

local function meshPath(path)
    local value = path:gsub("\\", "/"):lower()
    return value:sub(1, 7) == "meshes/" and value or "meshes/" .. value
end


function EquipmentFit.select(spec, actor)
    local slot = types.Actor.EQUIPMENT_SLOT[spec.slot]
    local item = slot and types.Actor.getEquipment(actor, slot)
    if not (item and types.Armor.objectIsInstance(item)) then return nil, "equipment_missing" end
    local record = types.Armor.record(item)
    if not (record and type(record.model) == "string" and record.model ~= "") then
        return nil, "equipment_mesh_missing"
    end
    local mesh = meshPath(record.model)
    local variant = spec.variants[mesh]
    if not variant and spec.closedHelmets then
        local row = ClosedHelmets.row(mesh)
        variant = row and { mesh = row.mesh, transform = row.offset and { translation = row.offset } or nil }
    end
    if not variant then return nil, "equipment_mesh_unfitted" end
    mesh = variant.mesh or mesh
    local npc = types.NPC.record(actor)
    if npc and not npc.isMale and variant.femaleMesh then
        mesh = variant.femaleMesh
        variant = spec.variants[mesh]
    end
    local race = npc and npc.race and types.NPC.races.record(npc.race)
    if race and race.isBeast and variant.beast ~= true then return nil, "equipment_beast_unfitted" end
    if not vfs.fileExists(mesh) then return nil, "equipment_mesh_missing" end
    return { slot = slot, item = item, mesh = mesh, variant = variant }
end


function EquipmentFit.forActor(spec, actor)
    local fit, reason = EquipmentFit.select(spec, actor)
    if not fit then return nil, reason end
    local out = {}
    for k, v in pairs(spec) do out[k] = v end
    out.closedHelmets = nil
    out.variants = { [meshPath(types.Armor.record(fit.item).model)] = { mesh = fit.mesh,
        transform = fit.variant.transform, beast = fit.variant.beast } }
    return out
end

local required = setmetatable({}, { __mode = "k" })


local function requiredSpecs(def)
    if type(def) ~= "table" then return {} end
    local specs = required[def]
    if specs then return specs end
    specs = {}
    for _, step in ipairs(def.steps or {}) do
        if step.equipmentPresentation and (step.onFailure == nil or step.onFailure == "abort") then
            specs[#specs + 1] = step.equipmentPresentation
        end
    end
    required[def] = specs
    return specs
end


function EquipmentFit.definitionFits(def, actor)
    for _, spec in ipairs(requiredSpecs(def)) do
        local fit, reason = EquipmentFit.select(spec, actor)
        if not fit then return false, reason end
    end
    return true
end

return EquipmentFit
