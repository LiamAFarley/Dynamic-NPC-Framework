

local types = require('openmw.types')
local vfs = require('openmw.vfs')

local ActivityPropLibrary = {}

local DEFAULT_BONE = "Weapon Bone"

local function copyList(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for _, value in ipairs(list) do
        table.insert(out, value)
    end
    return out
end

local PROP_POOLS = {
    eating_habits_food_common = {
        id = "eating_habits_food_common",
        backend = "vfx",
        kind = "ingredientModel",
        bone = DEFAULT_BONE,
        vfxId = "PC_VFX_food_common",
        ids = {
            "ingred_ash_yam_01",
            "ingred_kwama_cuttle_01",
            "ingred_crab_meat_01",
            "ingred_hound_meat_01",
            "ingred_saltrice_01",
            "ingred_scrib_jerky_01",
            "ingred_scuttle_01",
            "ingred_wickwheat_01",
            "ingred_bread_01",
        },
    },
    eating_habits_drink_common = {
        id = "eating_habits_drink_common",
        backend = "vfx",
        kind = "meshList",
        bone = DEFAULT_BONE,
        vfxId = "PC_VFX_drink_common",
        meshes = {
            "meshes/eatingh/o_goblet_juicr.nif",
            "meshes/eatingh/Comberry_brandy_01.nif",
            "meshes/eatingh/Comberry_wine_01.nif",
            "meshes/eatingh/Local_brew_01.nif",
            "meshes/eatingh/Local_liquor_01.nif",
            "meshes/dbs/Tankard.nif",
            "meshes/dbs/sujbottle.nif",
        },
    },
    eating_habits_drink_fancy = {
        id = "eating_habits_drink_fancy",
        backend = "vfx",
        kind = "meshList",
        bone = DEFAULT_BONE,
        vfxId = "PC_VFX_drink_fancy",
        meshes = {
            "meshes/eatingh/Cyro_brandy_01.nif",
            "meshes/eatingh/Cyro_whiskey_01.nif",
        },
    },
}

local function randomFrom(list)
    if type(list) ~= "table" or #list == 0 then return nil end
    return list[math.random(#list)]
end

local function availableMeshes(meshes)
    local available = {}
    for _, mesh in ipairs(meshes or {}) do
        if type(mesh) == "string" and vfs.fileExists(mesh) then
            available[#available + 1] = mesh
        end
    end
    return available
end



for _, pool in pairs(PROP_POOLS) do
    if pool.kind == 'meshList' then pool.meshes = availableMeshes(pool.meshes) end
end

local function modelForRecord(kind, id)
    if not id then return nil end
    local records = nil
    if kind == "ingredientModel" then
        records = types.Ingredient.records
    elseif kind == "potionModel" then
        records = types.Potion.records
    end
    local rec = records and records[id]
    return rec and rec.model or nil
end

local function mergeSpec(base, override)
    local spec = {}
    if type(base) == "table" then
        for k, v in pairs(base) do
            if k == "ids" or k == "meshes" then
                spec[k] = copyList(v)
            else
                spec[k] = v
            end
        end
    end
    if type(override) == "table" then
        for k, v in pairs(override) do
            if k ~= "ref" then
                if k == "ids" or k == "meshes" then
                    spec[k] = copyList(v)
                else
                    spec[k] = v
                end
            end
        end
    end
    return spec
end

function ActivityPropLibrary.resolveSpec(input)
    local inputType = type(input)
    local ref = nil
    local override = nil

    if inputType == "string" then
        ref = input
    elseif inputType == "table" then
        ref = input.ref
        override = input
    else
        return nil, "invalid_prop_spec"
    end

    local base = ref and PROP_POOLS[ref] or nil
    local spec = mergeSpec(base, override)
    if not spec.backend then
        spec.backend = "vfx"
    end
    spec.id = spec.id or ref or spec.vfxId or "activity_prop"
    spec.bone = spec.bone or spec.boneName or DEFAULT_BONE
    spec.vfxId = spec.vfxId or ("PC_VFX_" .. tostring(spec.id))

    if spec.backend ~= "vfx" then
        return spec
    end

    local mesh = spec.mesh
    if not mesh and spec.kind == "meshList" then


        if override and override.meshes then spec.meshes = availableMeshes(spec.meshes) end
        mesh = randomFrom(spec.meshes)
    elseif not mesh and (spec.kind == "ingredientModel" or spec.kind == "potionModel") then
        local id = randomFrom(spec.ids)
        spec.recordId = id
        mesh = modelForRecord(spec.kind, id)
        if not mesh then
            mesh = randomFrom(spec.fallbackMeshes)
        end
    end

    if not mesh then
        return nil, "missing_mesh"
    end

    spec.mesh = mesh
    return spec
end

return ActivityPropLibrary
