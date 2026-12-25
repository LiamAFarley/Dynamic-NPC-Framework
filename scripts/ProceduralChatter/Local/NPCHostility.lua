


local core           = require('openmw.core')
local self           = require('openmw.self')
local ai             = require('openmw.interfaces').AI
local NPCState       = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PoseHold       = require("scripts.ProceduralChatter.Local.PoseHold")
local Utils          = require("scripts.ProceduralChatter.Shared.Utils")

local NPCHostility   = {}

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print("[NPCHostility] " .. string.format(fmt, ...))
    end
end

local wasHostile = false
local hostilityClearTimer = 0
local HOSTILITY_CLEAR_DELAY = 10.0

local HOSTILITY_CHECK_INTERVAL = 0.5
local hostilityCheckTimer = Utils.stableOffset(self.id, HOSTILITY_CHECK_INTERVAL)

function NPCHostility.isRuntimeHostileNow()
    local activePkg = ai.getActivePackage()
    if activePkg and (activePkg.type == "Combat" or activePkg.type == "Pursue") then
        return true
    end

    local targets = ai.getTargets("Combat")
    if targets and #targets > 0 then
        return true
    end

    return false
end

function NPCHostility.wasHostile()
    return wasHostile
end

function NPCHostility.update(dt)



    hostilityCheckTimer = hostilityCheckTimer + dt
    local isHostileNow = false
    local didHostilityCheck = false
    if hostilityCheckTimer >= HOSTILITY_CHECK_INTERVAL then
        hostilityCheckTimer = 0
        didHostilityCheck = true
        isHostileNow = NPCHostility.isRuntimeHostileNow()

        if NPCState.isHostile(self.id) and not wasHostile and not isHostileNow then
            dbg("NPC %s reconciling stale hostile intent -> PC_HostilityCleared", self.recordId)
            core.sendGlobalEvent("PC_HostilityCleared", { actor = self.object, npcId = self.id })
        end
    end

    if didHostilityCheck then
        if isHostileNow then
            if not wasHostile then
                dbg("NPC %s entered hostility!", self.recordId)
                wasHostile = true
                PoseHold.releaseAll()
                local leanExitToken = require("scripts.ProceduralChatter.Local.LeanPose").combatExit()



                core.sendGlobalEvent("PC_HostilityStarted", { actor = self.object, npcId = self.id,
                    leanExitToken = leanExitToken })
            end
            hostilityClearTimer = 0
        elseif wasHostile then
            hostilityClearTimer = hostilityClearTimer + HOSTILITY_CHECK_INTERVAL
            if hostilityClearTimer >= HOSTILITY_CLEAR_DELAY then
                wasHostile = false
                hostilityClearTimer = 0
                core.sendGlobalEvent("PC_HostilityCleared", { actor = self.object, npcId = self.id })
            end
        end
    end
end
return NPCHostility
