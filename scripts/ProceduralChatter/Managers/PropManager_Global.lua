
require("scripts.ProceduralChatter.Shared.FastIteration").install()
require("scripts.ProceduralChatter.Shared.SessionDataCache").allowGlobalRead()



local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
require("scripts.ProceduralChatter.Shared.DebugSwitch").read()
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local originalPrint = print
_G.print = function(...)
    if ScheduleConfig.DEBUG_MODE and not ArrivalDiagnostics.isQuietCaptureActive() then
        originalPrint(...)
    end
end

local types = require('openmw.types')
local world = require('openmw.world')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")


local function resetSaveRuntimeState(why)



    PCIntentStore.invalidateAll()
    require("scripts.ProceduralChatter.Shared.SessionDataCache").resetRuntimeState()





end



local function onEquipRequest(e)
    if e.actor and Block.isBlocked(e.actor.id) then return end
    local actor = e.actor
    local propId = e.propId
    local slot = e.slot

    if not actor:isValid() then return end
    if e.runId then
        local active = PCIntentStore.getKey(actor.id, "sequenceAction")
            or PCIntentStore.getKey(actor.id, "seatedSequence")
        if not active or tostring(active.runId) ~= tostring(e.runId)
            or tostring(active.actionId) ~= tostring(e.actionId)
            or tonumber(active.dispatchGeneration) ~= tonumber(e.dispatchGeneration) then
            return
        end
    end

    local inv = types.Actor.inventory(actor)
    local itemRef = inv:find(propId)


    if not itemRef then
        itemRef = world.createObject(propId, 1)
        itemRef:moveInto(inv)
        print(string.format("[PropManager_Global] Added prop '%s' to %s", propId, actor.recordId))






    end



    actor:sendEvent("PropManager_EquipConfirm", {
        propId = propId,
        slot = slot,
        runId = e.runId,
        actionId = e.actionId,
        dispatchGeneration = e.dispatchGeneration,
    })
    print(string.format("[PropManager_Global] Sent EquipConfirm for %s to %s", propId, actor.recordId))
end

local function onUnequipRequest(e)
    local actor = e.actor
    local propId = e.propId
    local slot = e.slot

    if not actor:isValid() then return end



    actor:sendEvent("PropManager_UnequipConfirm", {
        propId = propId,
        slot = slot
    })
    print(string.format("[PropManager_Global] Sent UnequipConfirm for %s to %s", propId, actor.recordId))
end


return {
    interfaceName = "PropManager_Global",
    interface = {



    },
    engineHandlers = {
        onLoad = function() resetSaveRuntimeState('save_load') end,
        onNewGame = function() resetSaveRuntimeState('new_game') end,
    },
    eventHandlers = {
        PC_SaveStateLoaded = function() resetSaveRuntimeState('save_load') end,
        PC_SaveStateNewGame = function() resetSaveRuntimeState('new_game') end,
        PropManager_EquipRequest = onEquipRequest,
        PropManager_UnequipRequest = onUnequipRequest,
        PropManager_GiveItem = function(e)
            local item = world.createObject(e.itemId, e.count or 1)
            item:moveInto(types.Actor.inventory(e.actor))
        end,
        PropManager_RemoveRequest = function(e)
            local actor = e.actor
            local propId = e.propId
            if not actor:isValid() then return end

            local inv = types.Actor.inventory(actor)
            if inv:countOf(propId) > 0 then


                local count = inv:countOf(propId)
                local item = inv:find(propId)
                if item then
                    item:remove(count)
                end
            end
        end
    }
}
