




local core = require('openmw.core')
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")

local Urges = {}

local KEY_PREFIX = "urge:"
local HOUR = 3600

local names = {}
for name in pairs(UrgeConfig.urges) do names[#names + 1] = name end
table.sort(names)

local warnedUnknown = {}

local function period(name)
    return UrgeConfig.urges[name].hours * HOUR
end


local function startFraction(npcId, name)
    local s = name .. tostring(npcId) .. name
    local h = 5381
    for i = 1, #s do
        h = (h * 33 + s:byte(i)) % 4294967296
    end

    h = (h % 65536) * 40503 + math.floor(h / 65536) * 2654435
    return (h % 1000003) / 1000003
end

local function lastMet(npcId, name)
    return NPCState.getRoleCooldown(npcId, KEY_PREFIX .. name)
        or core.getGameTime() - startFraction(npcId, name) * period(name)
end

function Urges.level(npcId, name)
    local level = (core.getGameTime() - lastMet(npcId, name)) / period(name)
    return math.max(0, math.min(1, level))
end


function Urges.met(npcId, name, share)
    local now = core.getGameTime()
    if share and share < 1 then
        local level = math.max(0, Urges.level(npcId, name) - share)
        NPCState.setRoleCooldown(npcId, KEY_PREFIX .. name, now - level * period(name))
        return
    end
    NPCState.setRoleCooldown(npcId, KEY_PREFIX .. name, now)
end


function Urges.ensure(npcId)
    for _, name in ipairs(names) do
        local key = KEY_PREFIX .. name
        if NPCState.getRoleCooldown(npcId, key) == nil then
            NPCState.setRoleCooldown(npcId, key, core.getGameTime() - startFraction(npcId, name) * period(name))
        end
    end
end


function Urges.topLevel(npcId, urgeNames)
    local top = 0
    for _, name in ipairs(urgeNames) do
        top = math.max(top, Urges.level(npcId, name))
    end
    return top
end


function Urges.strongest(npcId)
    local bestName, bestLevel = nil, -1
    for _, name in ipairs(names) do
        local level = Urges.level(npcId, name)
        if level > bestLevel then bestName, bestLevel = name, level end
    end
    return bestName, bestLevel
end


function Urges.declared(entry)
    local meets = entry.meets
    local out = {}
    for _, name in ipairs(type(meets) == "table" and meets or { meets }) do
        if UrgeConfig.urges[name] then
            out[#out + 1] = name
        elseif not warnedUnknown[name] then
            warnedUnknown[name] = true
            PCLog.warn("[Chooser] entry %s meets unknown urge '%s'", tostring(entry.id), tostring(name))
        end
    end
    return out
end




function Urges.forEntry(entry)
    local out = Urges.declared(entry)
    local shares = {}
    for _, name in ipairs(out) do shares[name] = 1 end
    if entry.sequenceRef then
        local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
        for _, kind in ipairs(SequenceManager.definitionConsumesKinds(entry.sequenceRef)) do
            local urge = UrgeConfig.consumes[kind]
            if urge then
                local share = SequenceManager.definitionConsumeShare(entry.sequenceRef, kind)
                    or UrgeConfig.consumeShare[kind] or 1
                if not shares[urge] then out[#out + 1] = urge end
                shares[urge] = math.max(shares[urge] or 0, share)
            end
        end
    end
    return out, shares
end


function Urges.entryLevel(npcId, met, shares)
    local top = 0
    for _, name in ipairs(met) do
        top = math.max(top, Urges.level(npcId, name) * (shares[name] or 1))
    end
    return top
end

return Urges
