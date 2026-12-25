



local core = require('openmw.core')
local world = require('openmw.world')
local types = require('openmw.types')
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local ActivityNpcUtils = {}

local function normalizePosture(posture)
    if posture == "sitting" then return "sit" end
    if posture == "standing" then return "stand" end
    return posture or "both"
end

local function isServiceProvider(npc)
    local rec = types.NPC.record(npc)
    if not rec then return false end
    local services = rec.services
    if not services then return false end
    for _, val in pairs(services) do
        if val then return true end
    end
    return false
end

local function isGuard(npc)
    local record = types.NPC.record(npc)
    if not record then return false end

    return require('scripts.ProceduralChatter.Shared.GuardRule').isGuard(record)
end

local function isActivityEligibleState(npcId)
    return NPCState.canActivity(npcId)
end

local function isPlayerActor(npc)
    if not npc then return false end
    local player = world.players[1]
    if not player then return false end
    if npc.id == player.id then return true end
    return string.lower(npc.recordId or "") == "player"
end

local function dbg(fmt, ...)
    PCLog.debug("[ActivityManager] " .. fmt, ...)
end

local function isDebugEnabled()
    return PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4)
end

local function collectCellNpcs(cell)
    return Utils.collectCellNpcs(cell)
end

local function getSimulationTime()
    return core.getSimulationTime()
end

ActivityNpcUtils.normalizePosture = normalizePosture
ActivityNpcUtils.isServiceProvider = isServiceProvider
ActivityNpcUtils.isGuard = isGuard
ActivityNpcUtils.isActivityEligibleState = isActivityEligibleState
ActivityNpcUtils.isPlayerActor = isPlayerActor
ActivityNpcUtils.dbg = dbg
ActivityNpcUtils.isDebugEnabled = isDebugEnabled
ActivityNpcUtils.collectCellNpcs = collectCellNpcs
ActivityNpcUtils.getSimulationTime = getSimulationTime

return ActivityNpcUtils
