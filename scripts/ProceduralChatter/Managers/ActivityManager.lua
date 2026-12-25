



local world = require('openmw.world')

local ActivityLifecycle = require("scripts.ProceduralChatter.Managers.ActivityLifecycle")
local Chooser = require("scripts.ProceduralChatter.Chooser.Chooser")
local Endings = require("scripts.ProceduralChatter.Chooser.Endings")
local Returns = require("scripts.ProceduralChatter.Chooser.Returns")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local TeleportQueue = require("scripts.ProceduralChatter.Managers.TeleportQueue")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local WaitRuntime = require("scripts.ProceduralChatter.Shared.WaitRuntime")

local ActivityManager = {}

local housekeepingTimer = 0
local HOUSEKEEPING_INTERVAL = 8.0
local wasEnabled = false


function ActivityManager.update(dt, menus)
    if WaitRuntime.isHolding() then

        if not ScheduleConfig.ACTIVITY_MANAGER_ENABLED then Endings.take() end
        return
    end
    TeleportQueue.tick(dt)
    if not ScheduleConfig.ACTIVITY_MANAGER_ENABLED then
        if wasEnabled then

            Returns.setOpen(false)
            Returns.writeAll()
        end
        wasEnabled = false

        Endings.take()
        return
    end
    if menus.waitMenuActive then return end
    if not wasEnabled then
        wasEnabled = true
        Returns.setOpen(true)
        Endings.everyone("enabled")
    end

    Chooser.update(menus.dialogueMenuActive)

    housekeepingTimer = housekeepingTimer + dt
    if not menus.dialogueMenuActive and housekeepingTimer > HOUSEKEEPING_INTERVAL then
        housekeepingTimer = 0
        local players = world.players
        if #players > 0 and players[1].cell then

            require("scripts.ProceduralChatter.Managers.SermonAudience")
                .sweepCellForLiveWindows(NPCState.currentCellNameForProfile(players[1]))
        end
    end
end

function ActivityManager.clearForNpc(npcOrId, reason)
    local isId = type(npcOrId) == "string" or type(npcOrId) == "number"
    local npc = not isId and npcOrId or nil
    local npcId = isId and npcOrId or (npc and npc.id)
    if not npcId then return end

    if not npc then
        local resolved = Utils.resolveActorHandle(nil, npcId)
        if resolved and Utils.isObjValid(resolved) then
            npc = resolved
        end
    end

    TeleportQueue.drop(npcId)
    ActivityLifecycle.clearActivityTracking(npcId)

    Chooser.clearNpc(npcId, reason == "conversation")

    if reason == "disabled" then



        PCIntentStore.clearKey(npcId, "waitWrapUp")
    end
    if npc then
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
end

function ActivityManager.resetRuntimeState()
    housekeepingTimer = 0
end

return ActivityManager
