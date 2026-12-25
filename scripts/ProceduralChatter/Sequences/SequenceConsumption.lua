






local core = require('openmw.core')
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local Config = require("scripts.ProceduralChatter.Data.Config.ConsumptionConfig")

local M = {}

local HOUR = 3600
local KEY_PREFIX = "consume:"

M.KINDS = { meal = true, snack = true, drink = true }


function M.mealWindowEnd(gameTime)
    local hours = gameTime / HOUR
    local day = math.floor(hours / 24)
    local hour = hours - day * 24
    for _, window in ipairs(Config.mealWindows) do
        local from, to = window.from, window.to
        if from < to then
            if hour >= from and hour < to then return (day * 24 + to) * HOUR end
        elseif hour >= from then
            return ((day + 1) * 24 + to) * HOUR
        elseif hour < to then
            return (day * 24 + to) * HOUR
        end
    end
    return gameTime
end

local function windowAt(gameTime)
    local hour = (gameTime / HOUR) % 24
    for _, window in ipairs(Config.mealWindows) do
        local from, to = window.from, window.to
        if (from < to and hour >= from and hour < to) or (from >= to and (hour >= from or hour < to)) then
            return window
        end
    end
    return nil
end


function M.drinksAllowed(gameTime)
    local window = windowAt(gameTime)
    return window ~= nil and window.drinks == true
end


function M.mealsAllowed(gameTime)
    local window = windowAt(gameTime)
    return window ~= nil and window.meals == true
end


function M.snacksAllowed(gameTime)
    local window = windowAt(gameTime)
    return window ~= nil and window.snacks == true
end

function M.kindsOpen(npcId, kinds)
    if type(kinds) ~= "table" then return true end
    for _, kind in ipairs(kinds) do
        if kind == "drink" then
            if not M.drinksAllowed(core.getGameTime()) then return false end
        elseif kind == "meal" and not M.mealsAllowed(core.getGameTime()) then
            return false
        elseif kind == "snack" and not M.snacksAllowed(core.getGameTime()) then
            return false
        elseif npcId and NPCState.isRoleCooldownActive(tostring(npcId), KEY_PREFIX .. kind) then
            return false
        end
    end
    return true
end

function M.stamp(npcId, kinds)
    if not npcId or type(kinds) ~= "table" then return end
    local now = core.getGameTime()
    for _, kind in ipairs(kinds) do
        if kind == "meal" or kind == "snack" then
            NPCState.setRoleCooldown(tostring(npcId), KEY_PREFIX .. kind, M.mealWindowEnd(now))
        end
    end
end

local NO_KINDS = {}
local kindsCache = setmetatable({}, { __mode = "k" })

local function branchKinds(br)
    return type(br.consumes) == "table" and br.consumes or NO_KINDS
end



function M.kinds(def)
    if type(def) ~= "table" or type(def.consumes) ~= "table" then return NO_KINDS end
    local cached = kindsCache[def]
    if cached then return cached end
    local out, seen = {}, {}
    local function add(kind)
        if not seen[kind] then
            seen[kind] = true
            out[#out + 1] = kind
        end
    end
    for _, kind in ipairs(def.consumes.kinds or NO_KINDS) do add(kind) end
    for _, step in ipairs(def.steps or NO_KINDS) do
        local choose = step.action == "branch" and step.choose or nil
        local branches = choose and (choose.type == nil or choose.type == "weighted") and choose.branches or nil
        if type(branches) == "table" and #branches > 0 then
            local shared = {}
            for _, kind in ipairs(branchKinds(branches[1])) do shared[kind] = true end
            for i = 2, #branches do
                local here = {}
                for _, kind in ipairs(branchKinds(branches[i])) do here[kind] = true end
                for kind in pairs(shared) do
                    if not here[kind] then shared[kind] = nil end
                end
            end
            for _, kind in ipairs(branchKinds(branches[1])) do
                if shared[kind] then add(kind) end
            end
        end
    end
    kindsCache[def] = out
    return out
end


function M.runKinds(def, choices, branchConsumes, waitSkipped)
    if type(def) ~= "table" or type(def.consumes) ~= "table" then return NO_KINDS end
    local out, seen = {}, {}
    local function add(kind)
        if not seen[kind] then
            seen[kind] = true
            out[#out + 1] = kind
        end
    end
    local base = waitSkipped and M.kinds(def) or def.consumes.kinds
    for _, kind in ipairs(base or NO_KINDS) do add(kind) end
    for _, step in ipairs(def.steps or NO_KINDS) do
        local choose = step.action == "branch" and step.choose or nil
        local taken = choices and choose and (choose.type == nil or choose.type == "weighted") and choices[step.id]
        local kinds = branchConsumes and branchConsumes[step.id]
        if taken and not kinds then
            for _, br in ipairs(choose.branches or NO_KINDS) do
                if br.next == taken then
                    kinds = branchKinds(br)
                    break
                end
            end
        end
        for _, kind in ipairs(kinds or NO_KINDS) do add(kind) end
    end
    return out
end



function M.rolled(def)
    if type(def) ~= "table" then return false end
    for _, step in ipairs(def.steps or NO_KINDS) do
        local choose = step.action == "branch" and step.choose or nil
        local branches = choose and (choose.type == nil or choose.type == "weighted") and choose.branches or nil
        if type(branches) == "table" and #branches > 0 then
            local all = true
            for _, br in ipairs(branches) do
                if type(br.consumes) ~= "table" then all = false break end
            end
            if all then return true end
        end
    end
    return false
end


function M.consumerId(def, participants)
    local role = type(def) == "table" and type(def.consumes) == "table" and def.consumes.role or nil
    local participant = role and participants and participants[role] or nil
    return participant and participant.npcId or nil
end


function M.share(def, kind)
    local shares = type(def) == "table" and type(def.consumes) == "table" and def.consumes.shares or nil
    return shares and shares[kind] or nil
end


function M.served(def)
    return type(def) == "table" and type(def.consumes) == "table" and def.consumes.servedBy ~= nil
end


function M.selfServed(def)
    return type(def) == "table" and type(def.consumes) == "table" and def.consumes.servedBy == nil
end




function M.definitionOpen(def, npcId, branchFits, exterior)
    if type(def) ~= "table" or type(def.consumes) ~= "table" then return true end
    if exterior == true and def.consumes.exterior ~= true then return false, "consumption_exterior" end
    if not M.kindsOpen(npcId, def.consumes.kinds) then return false, "consumption_paced" end
    for _, step in ipairs(def.steps or {}) do
        local choose = step.action == "branch" and step.choose or nil
        local branches = choose and (choose.type == nil or choose.type == "weighted") and choose.branches or nil
        if type(branches) == "table" and #branches > 0 then
            local gated, open = true, false
            for _, br in ipairs(branches) do
                if type(br.consumes) ~= "table" then
                    gated = false
                    break
                end
                if not open and M.kindsOpen(npcId, br.consumes)
                    and (branchFits == nil or branchFits(br)) then
                    open = true
                end
            end
            if gated and not open then return false, "consumption_paced:" .. tostring(step.id) end
        end
    end
    return true
end

return M
