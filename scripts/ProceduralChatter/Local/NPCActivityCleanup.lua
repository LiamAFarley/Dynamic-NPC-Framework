


local self               = require('openmw.self')
local PCIntentStore      = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PropManager        = require("scripts.ProceduralChatter.Local.PropManager")
local ScheduleConfig     = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local NPCActivityCleanup = {}

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print("[NPCActivityCleanup] " .. string.format(fmt, ...))
    end
end

local _firstUpdateDone = false


local _orphanScanCountdown = 2.0


local STATE_MIGRATION = {
    conversing = "conversation",
    scheduleDeparting = "departing",
    scheduleTransitioning = "transitioning",
    scheduleArriving = "arriving",
}

function NPCActivityCleanup.runFirstUpdateMigrations()
    if _firstUpdateDone then return end
    _firstUpdateDone = true
    local NPCState = require("scripts.ProceduralChatter.State.NPCState")
    local NPCCommon = require("scripts.ProceduralChatter.Local.NPCCommon")
    local currentState = NPCState.get(self.id)
    local migrated = STATE_MIGRATION[currentState]
    if migrated then
        dbg("MIGRATING state %s -> %s", currentState, migrated)
        NPCCommon.sendStateChanged(migrated, currentState)
    end
end



local function sequenceOwnsProps()
    return PCIntentStore.getKey(self.id, "sequenceAction") ~= nil
        or PCIntentStore.getKey(self.id, "seatedSequence") ~= nil
end

function NPCActivityCleanup.update(dt)
    if _orphanScanCountdown and not sequenceOwnsProps() then
        _orphanScanCountdown = _orphanScanCountdown - dt
        if _orphanScanCountdown <= 0 then
            _orphanScanCountdown = nil
            PropManager.cleanupAllVfxProps()
        end
    end
end

return NPCActivityCleanup
