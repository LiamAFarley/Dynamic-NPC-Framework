




local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local world         = require('openmw.world')
local types         = require('openmw.types')

local NPCState      = require("scripts.ProceduralChatter.State.NPCState")
local Blacklist     = require("scripts.ProceduralChatter.Managers.Blacklist")
local Utils         = require("scripts.ProceduralChatter.Shared.Utils")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SleepState    = require("scripts.ProceduralChatter.Sleep.State")
local FramePlayer   = require("scripts.ProceduralChatter.Shared.FramePlayer")

local Eligibility   = {}












function Eligibility.isBedClaimActuating(npcId)
    if not npcId then return false end
    local s = NPCState.get(npcId)
    if s == "pending_sleep" or s == "sleeping" or s == "waking" then return true end
    if PCIntentStore.hasKey(npcId, "wakeRequest") then return true end
    if SleepState.bedNpcs[npcId] or SleepState.wakingNpcs[npcId] then return true end


    if SleepState.deferredReturnNpcs and SleepState.deferredReturnNpcs[npcId] then return true end
    return false
end



function Eligibility.keepsPost(npc)
    if require('scripts.ProceduralChatter.Managers.ServicePolicy').isTransit(npc) then return true end
    if string.lower(types.NPC.record(npc).class or '') == 'slave' then return true end
    return require('scripts.ProceduralChatter.Profiles.ProfileResolver').sleepsOnFloor({ actor = npc,
        actorRecordId = npc.recordId, cell = npc.cell, cellName = NPCState.currentCellNameForProfile(npc) })
end


function Eligibility.isSleepExcluded(npc)
    if Blacklist.isCompanion(npc) then return true end

    local rec = types.NPC.record(npc)
    if not rec then return false end
    if require('scripts.ProceduralChatter.Shared.GuardRule').isGuard(rec) then return true end
    if require('scripts.ProceduralChatter.Shared.PublicanRule').isPublican(rec) then return true end


    if Blacklist.isActorBlacklisted(npc, "sleep") then return true end
    local c = npc.cell
    local cellName = c and c.name or ""
    local isExterior = c and c.isExterior or false
    local gx = c and c.gridX or nil
    local gy = c and c.gridY or nil
    if Blacklist.isCellBlacklisted(cellName, "sleep", isExterior, gx, gy) then return true end

    return false
end

function Eligibility.isPlayerActor(npc)
    if not npc then return false end
    local player = FramePlayer.get()
    if not player then return false end
    if npc.id == player.id then return true end
    return string.lower(npc.recordId or "") == "player"
end

function Eligibility.collectCellNpcs(cell)
    return Utils.collectCellNpcs(cell)
end

function Eligibility.refreshActorHandle(npcId, cell)
    local indexed = require("scripts.ProceduralChatter.Shared.ActorIndex").byId(npcId)
    if indexed then return indexed end
    for _, actor in ipairs(world.activeActors) do
        if actor.id == npcId then
            return actor
        end
    end

    if cell then
        local tWalk = FrameTiming.mark()
        local cellNpcs = cell:getAll(types.NPC)
        FrameTiming.part("walk.Eligibility.refreshActorHandle", tWalk)
        if WorkCounters.on then WorkCounters.walk("Eligibility.refreshActorHandle", cell, "NPC", #cellNpcs) end
        for _, actor in ipairs(cellNpcs) do
            if actor.id == npcId then
                return actor
            end
        end
    end
    return nil
end

return Eligibility
