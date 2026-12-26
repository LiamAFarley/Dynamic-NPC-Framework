


local core = require('openmw.core')
local selfActor = require('openmw.self')
local BareHead = require('scripts.ProceduralChatter.Local.BareHead')
local BedArmour = require('scripts.ProceduralChatter.Local.BedArmour')
local EquipmentPresentation = require('scripts.ProceduralChatter.Local.EquipmentPresentation')
local NPCCommon = require('scripts.ProceduralChatter.Local.NPCCommon')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PoseHold = require('scripts.ProceduralChatter.Local.PoseHold')
local PropManager = require('scripts.ProceduralChatter.Local.PropManager')
local VfxPropManager = require('scripts.ProceduralChatter.Local.VfxPropManager')
local WanderPackage = require('scripts.ProceduralChatter.Shared.WanderPackage')

local PutBackLocal = {}

local step, package = nil, false

local STEPS = {
    function()
        PoseHold.releaseAll()
        VfxPropManager.cleanupOtherRuns(nil)
        VfxPropManager.clearRoutineProps()
        VfxPropManager.cleanupAll()
        selfActor:enableAI(true)
        EquipmentPresentation.closeActive()
        EquipmentPresentation.recover()
    end,
    BareHead.wearNow,
    PropManager.reconcileSequenceProps,
    PropManager.restoreHands,
    PropManager.restoreOutfit,
    BedArmour.putOn,
    function()
        NPCCommon.restoreHelloNow()
        if not package then return end
        local ai = require('scripts.ProceduralChatter.Local.BehaviorControl').interfaces.AI
        local origin = NPCState.loadStoredNativeOriginData(selfActor.id)
        ai.removePackages()
        if origin and origin.wander then ai.startPackage(WanderPackage.toAiPackage(origin.wander)) end
    end,
    function() core.sendGlobalEvent('PC_PutBackDone', { npcId = selfActor.id }) end,
}

function PutBackLocal.onRequest(data)
    step, package = 1, data.package == true
end


function PutBackLocal.update()
    if not step then return false end
    STEPS[step]()
    step = step < #STEPS and step + 1 or nil
    return true
end

return PutBackLocal
