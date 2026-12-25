




local types = require('openmw.types')

local ObjectFacts = {}


local TYPE_NAMES = { "NPC", "Creature", "Player", "Static", "Activator", "Container", "Door", "Light", "Book",
    "Weapon", "Armor", "Clothing", "Potion", "Ingredient", "Apparatus", "Lockpick", "Probe", "Repair",
    "Miscellaneous", "Actor", "Item", "Lockable" }
local ITEM_TYPES = { "Weapon", "Book", "Miscellaneous", "Armor", "Clothing", "Potion", "Ingredient", "Apparatus",
    "Lockpick", "Probe", "Repair" }
local MODELED = { "Static", "Activator", "Container", "Door", "Miscellaneous", "Light", "Book", "Weapon", "Armor",
    "Clothing", "Potion", "Ingredient", "Apparatus", "Lockpick", "Probe", "Repair" }
local SCRIPTED = { "Activator", "Container", "Door" }



local kinds = {}

local function kindOf(obj)
    local t = obj.type
    local kind = kinds[t]
    if not kind then
        kind = {}
        kinds[t] = kind
    end
    return kind
end


local function first(obj, field, list)
    local kind = kindOf(obj)
    local name = kind[field]
    if name == nil then
        name = false
        for _, candidate in ipairs(list) do
            if types[candidate].objectIsInstance(obj) then
                name = candidate
                break
            end
        end
        kind[field] = name
    end
    return name
end

local function typeNames(obj)
    local kind = kindOf(obj)
    if not kind.names then
        kind.names = {}
        for _, name in ipairs(TYPE_NAMES) do
            if types[name].objectIsInstance(obj) then kind.names[#kind.names + 1] = name end
        end
    end
    return kind.names
end


ObjectFacts.typeNames = typeNames

local ACTOR = { "Actor" }

function ObjectFacts.isActor(obj)
    return first(obj, "actor", ACTOR) ~= false
end

function ObjectFacts.modelOf(obj)
    local name = first(obj, "model", MODELED)
    return name and types[name].record(obj).model or nil
end

function ObjectFacts.scriptOf(obj)
    local name = first(obj, "script", SCRIPTED)
    return name and types[name].record(obj).mwscript or nil
end


function ObjectFacts.itemRecord(obj)
    local name = first(obj, "item", ITEM_TYPES)
    if not name then return nil end
    return types[name].record(obj), types[name], name
end

local LIGHT = { "Light" }


function ObjectFacts.isLoose(obj)
    if first(obj, "item", ITEM_TYPES) then return true end
    return first(obj, "light", LIGHT) and types.Light.record(obj).isCarriable == true
end



function ObjectFacts.live(obj, model)
    return { object = obj, id = tostring(obj.id), recordId = obj.recordId, position = obj.position, model = model }
end


function ObjectFacts.isType(facts, name)
    if facts.object then
        local api = types[tostring(name)]
        return api and api.objectIsInstance(facts.object) or false
    end
    for _, have in ipairs(facts.types) do
        if have == name then return true end
    end
    return false
end

function ObjectFacts.script(facts)
    if facts.object then return ObjectFacts.scriptOf(facts.object) end
    return facts.script
end


function ObjectFacts.itemType(facts)
    if facts.object then
        local rec, _, apiName = ObjectFacts.itemRecord(facts.object)
        if not rec then return nil end
        return rec.type, apiName
    end
    return facts.itemType, facts.itemApi
end


function ObjectFacts.isScroll(facts)
    if facts.object then
        if not types.Book.objectIsInstance(facts.object) then return nil end
        return types.Book.record(facts.object).isScroll == true
    end
    return facts.isScroll
end

function ObjectFacts.position(facts)
    if facts.position then return facts.position end
    if facts.object then return facts.object.position end
    return { x = facts.x, y = facts.y, z = facts.z }
end

return ObjectFacts
