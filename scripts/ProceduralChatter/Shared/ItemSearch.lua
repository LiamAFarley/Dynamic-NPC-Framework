

local core = require('openmw.core')
local types = require('openmw.types')

local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")
local ObjectFacts = require("scripts.ProceduralChatter.Shared.ObjectFacts")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local ItemSearch = {}

ItemSearch.ALL = "all"

local ITEM_TYPES = { "Weapon", "Book", "Miscellaneous", "Armor", "Clothing", "Potion", "Ingredient", "Apparatus",
    "Lockpick", "Probe", "Repair", "Light" }
local IS_ITEM_TYPE = {}
for _, name in ipairs(ITEM_TYPES) do IS_ITEM_TYPE[name] = true end
local SUBTYPED = { "Weapon", "Armor", "Clothing", "Book", "Potion", "Apparatus", "Miscellaneous" }

local memo, memoAt = {}, nil
local recordTypes = {}

function ItemSearch.resetRuntimeState()
    memo, memoAt, recordTypes = {}, nil, {}
end



function ItemSearch.itemTypeOfRecord(recordId)
    local id = string.lower(tostring(recordId))
    local known = recordTypes[id]
    if known == nil then
        known = false
        for _, name in ipairs(ITEM_TYPES) do
            local rec = types[name].record(id)
            if rec and (name ~= "Light" or rec.isCarriable == true) then
                known = name
                break
            end
        end
        recordTypes[id] = known
    end
    return known or nil
end

local function asList(value)
    if type(value) == "table" then return value end
    return { value }
end





function ItemSearch.typesFor(spec)
    if type(spec) == "string" then return ItemSearch.ALL end
    if type(spec) ~= "table" then return nil end
    local set = nil
    if spec.type ~= nil then
        set = {}
        for _, name in ipairs(asList(spec.type)) do
            name = tostring(name)
            if name == "Item" then
                for _, t in ipairs(ITEM_TYPES) do set[t] = true end
            elseif IS_ITEM_TYPE[name] then
                set[name] = true
            end
        end
        if next(set) == nil then return nil end
    end
    if spec.scroll ~= nil then
        if set and not set.Book then return nil end
        set = { Book = true }
    end
    if spec.subtype ~= nil and not set then
        set = {}
        for _, t in ipairs(SUBTYPED) do set[t] = true end
    end
    if spec.recordId ~= nil and not set then
        set = {}
        for _, id in ipairs(asList(spec.recordId)) do
            local t = ItemSearch.itemTypeOfRecord(id)
            if t then set[t] = true end
        end
        if next(set) == nil then return nil end
    end
    if set then return set end
    return ItemSearch.ALL
end


function ItemSearch.union(a, b)
    if a == nil then return b end
    if b == nil then return a end
    if a == ItemSearch.ALL or b == ItemSearch.ALL then return ItemSearch.ALL end
    local out = {}
    for name in pairs(a) do out[name] = true end
    for name in pairs(b) do out[name] = true end
    return out
end



local function stillHere(list, cell)
    local out = {}
    for _, obj in ipairs(list) do
        if obj:isValid() and obj.enabled ~= false and obj.cell and CellIdentity.same(obj.cell, cell) then
            out[#out + 1] = obj
        end
    end
    return out
end

local function frameRoom(cell)
    local now = core.getSimulationTime()
    if memoAt ~= now then memo, memoAt = {}, now end
    local key = string.lower(tostring(CellIdentity.key(cell)))
    local room = memo[key]
    if not room then
        room = {}
        memo[key] = room
    end
    return room
end

local function readRoom(room, cell, caller)
    if room.all then return end
    local tWalk = FrameTiming.mark()
    local all = cell:getAll()
    FrameTiming.part("walk.ItemSearch.readRoom", tWalk)
    if WorkCounters.on then WorkCounters.walk(caller, cell, nil, #all) end
    room.all = {}
    for _, name in ipairs(ITEM_TYPES) do room[name] = {} end
    for _, obj in ipairs(all) do
        local _, _, name = ObjectFacts.itemRecord(obj)
        if not name and types.Light.objectIsInstance(obj) and types.Light.record(obj).isCarriable == true then
            name = "Light"
        end
        if name then
            table.insert(room.all, obj)
            table.insert(room[name], obj)
        end
    end
end


function ItemSearch.find(cell, set, caller)
    if set == nil or not cell then return {} end
    local room = frameRoom(cell)
    if set == ItemSearch.ALL then
        if next(room) == nil then
            readRoom(room, cell, "ItemSearch:" .. tostring(caller))
        end
        if room.all then return stillHere(room.all, cell) end
    end
    local candidates = {}
    for _, name in ipairs(ITEM_TYPES) do
        if set == ItemSearch.ALL or set[name] then
            local list = room[name]
            if list == nil then
                list = {}
                local tWalk = FrameTiming.mark()
                local raw = cell:getAll(types[name])
                FrameTiming.part("walk.ItemSearch.find", tWalk)
                if WorkCounters.on then WorkCounters.walk("ItemSearch:" .. tostring(caller), cell, name, #raw) end
                for _, obj in ipairs(raw) do
                    if name ~= "Light" or ObjectFacts.isLoose(obj) then list[#list + 1] = obj end
                end
                room[name] = list
            end
            for _, obj in ipairs(list) do candidates[#candidates + 1] = obj end
        end
    end
    return stillHere(candidates, cell)
end

return ItemSearch
