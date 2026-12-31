
require("scripts.ProceduralChatter.Shared.FastIteration").install()





local ScheduleConfig      = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
require("scripts.ProceduralChatter.Shared.DebugSwitch").read()
local ArrivalDiagnostics  = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local originalPrint       = print
_G.PC_ORIGINAL_PRINT      = originalPrint
_G.print                  = function(...)
    if ScheduleConfig.DEBUG_MODE and not ArrivalDiagnostics.isQuietCaptureActive() then
        originalPrint(...)
    end
end

local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local CompatibilityObserver = require("scripts.ProceduralChatter.Local.CompatibilityObserver")




local core                = require('openmw.core')
local types               = require('openmw.types')
local self                = require('openmw.self')
local ai                  = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local PropManager         = require("scripts.ProceduralChatter.Local.PropManager")
local EquipmentPresentation = require("scripts.ProceduralChatter.Local.EquipmentPresentation")
local BareHead            = require("scripts.ProceduralChatter.Local.BareHead")
local BedArmour           = require("scripts.ProceduralChatter.Local.BedArmour")
local VfxPropManager      = require("scripts.ProceduralChatter.Local.VfxPropManager")
local SequenceKeptOverlay = require("scripts.ProceduralChatter.Local.SequenceKeptOverlay")
local SeatPosture = require("scripts.ProceduralChatter.HTN.Operators.Sequence.Actions.SeatPosture")
local NPCState            = require("scripts.ProceduralChatter.State.NPCState")
local Utils               = require("scripts.ProceduralChatter.Shared.Utils")
local HTNActivityBridge   = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")

local NPCCommon           = require("scripts.ProceduralChatter.Local.NPCCommon")
local NPCNativeOrigin       = require("scripts.ProceduralChatter.Local.NPCNativeOrigin")
local NPCPositioning      = require("scripts.ProceduralChatter.Local.NPCPositioning")
local NPCActivityCleanup  = require("scripts.ProceduralChatter.Local.NPCActivityCleanup")
local NPCHostility        = require("scripts.ProceduralChatter.Local.NPCHostility")
local NPCHTNController    = require("scripts.ProceduralChatter.Local.NPCHTNController")
local NPCFurnitureBridges = require("scripts.ProceduralChatter.Local.NPCFurnitureBridges")
local NPCScheduleLocal    = require("scripts.ProceduralChatter.Local.NPCScheduleLocal")
local ExternalAiMonitor   = require("scripts.ProceduralChatter.Local.ExternalAiMonitor")
local PoseHold            = require("scripts.ProceduralChatter.Local.PoseHold")
local PCIntentStore       = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequencePoseAcks    = require("scripts.ProceduralChatter.Local.SequencePoseAcks")
local SequenceMeetSignals = require("scripts.ProceduralChatter.Local.SequenceMeetSignals")
local SeatStand           = require("scripts.ProceduralChatter.Local.SeatStand")
local SequenceRunQuery    = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local AudienceFocus       = require("scripts.ProceduralChatter.Local.AudienceFocus")
local FrameMemo           = require("scripts.ProceduralChatter.Shared.FrameMemo")
local SeatExitRunner      = require("scripts.ProceduralChatter.Local.SeatExitRunner")
local LeanPose            = require("scripts.ProceduralChatter.Local.LeanPose")
local JourneyStore        = require("scripts.ProceduralChatter.Schedule.Journeys.JourneyStore")
local Animate             = require("scripts.ProceduralChatter.HTN.Operators.Sequence.Actions.Animate")

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print("[ProceduralChatter] " .. string.format(fmt, ...))
    end
end

dbg("npc.lua LOADED")


NPCHTNController.setPreActivityRegistrar(NPCPositioning.registerPreActivityPosition)
NPCHTNController.setTargetedTravelRegistrars(NPCScheduleLocal.armTargetedTravel, NPCScheduleLocal.clearTargetedTravel,
    NPCScheduleLocal.getArmedTravelTarget)
HTNActivityBridge.setPostActivityWanderRestorer(NPCPositioning.resumePostActivityWander)

local followReportTimer      = Utils.stableOffset(self.id, 2.0)
local lastFollowReportState  = nil



local postWakeGreetingAt     = nil
local FOLLOW_REPORT_INTERVAL = 2.0
local poseHoldSweepTimer     = 0
local POSE_HOLD_SWEEP_INTERVAL = 0.5

local selfId = self.id

local PutBackLocal = require("scripts.ProceduralChatter.Local.PutBackLocal")

local function onUpdate(dt)
    if PutBackLocal.update() then return end
    FrameMemo.begin()
    EquipmentPresentation.recover()
    CompatibilityObserver.update()



    followReportTimer = followReportTimer + dt
    if followReportTimer >= FOLLOW_REPORT_INTERVAL then
        followReportTimer = 0
        local following, withPlayer = false, false
        if not types.Actor.isDead(self.object) then following, withPlayer = NPCCommon.followState() end
        CompatibilityObserver.onFollowReport(following)
        if following or following ~= lastFollowReportState then
            lastFollowReportState = following
            core.sendGlobalEvent("PC_CompanionFollowReport", {
                npcId = self.id,
                recordId = self.recordId,
                following = following,
                withPlayer = withPlayer,
            })
        end
    end


    NPCNativeOrigin.update()



    NPCCommon.tickHelloSuppression(dt)


    if not Block.isBlocked(selfId) then NPCPositioning.update(dt) end


    NPCActivityCleanup.update(dt)
    NPCActivityCleanup.runFirstUpdateMigrations()


    NPCHostility.update(dt)
    LeanPose.update(dt)


    ExternalAiMonitor.update(dt)



    local audience = AudienceFocus.loaded()
    if audience and not Block.isBlocked(selfId) then audience.update(dt) end





    if not Block.isBlocked(selfId) then
        SeatExitRunner.update(dt)
        NPCHTNController.tick(dt)
        NPCScheduleLocal.travelUnstuckUpdate(dt)
    end

    if PoseHold.isHeld() then
        if Block.isBlocked(selfId) or NPCState.isHostile(selfId) then
            PoseHold.releaseAll()
        else



            poseHoldSweepTimer = poseHoldSweepTimer + dt
            if poseHoldSweepTimer >= POSE_HOLD_SWEEP_INTERVAL then
                poseHoldSweepTimer = 0
                local state = NPCState.get(self.id)
                local intent = PCIntentStore.get(self.id)
                local hasHoldReason = intent and (
                    intent.assignedSeat ~= nil
                    or intent.assignedBed ~= nil
                    or intent.convPartner ~= nil
                    or intent.leanHold ~= nil
                )
                if not hasHoldReason then
                    dbg("npc=%s releasing stale pose hold (state=%s)", self.recordId, tostring(state))
                    PoseHold.releaseAll()
                end
            end
        end

        if PoseHold.isHeld() then
            PoseHold.applyControls(dt)
        end
    else
        poseHoldSweepTimer = 0
    end
    FrameMemo.finish()
end

local SleepBlind = require("scripts.ProceduralChatter.Local.SleepBlind")

local Timing = require("scripts.ProceduralChatter.Shared.FrameTiming").new(
    function() return "npc " .. tostring(self.recordId) end,
    ScheduleConfig.DEBUG_MODE == true or ScheduleConfig.FRAME_TIMING == true, 1.0)
if ScheduleConfig.FRAME_TIMING then Timing.traceEvent = "PC_RankSeatRoutes" end
require("scripts.ProceduralChatter.Shared.FrameTiming").setCurrent(Timing)
local function timedUpdate(dt)
    Timing:begin()
    local t = Timing:start()
    onUpdate(dt)
    Timing:stop("update", t)
end


local function resetIntentAndRunCaches()
    FrameMemo.finish()
    SequenceRunQuery.resetRuntimeCache()
    PCIntentStore.invalidateAll()
    require("scripts.ProceduralChatter.Shared.WorkSpots").resetRuntimeState()


    require("scripts.ProceduralChatter.Shared.RuntimeReset").run()
end

local scriptHandlers = {
    engineHandlers = {
        onInit = function()



            resetIntentAndRunCaches()






        end,
        onUpdate = Timing.on and timedUpdate or onUpdate,
        onSave = function()
            return { strippedOutfit = PropManager.outfitSaveState(), outfitKeptRun = PropManager.outfitKeptRun(),
                strippedHands = PropManager.handsSaveState(),
                sleepBlind = SleepBlind.saveState(), presentedEquipment = EquipmentPresentation.saveState(),
                bareHead = BareHead.saveState(), bedArmour = BedArmour.saveState() }
        end,
        onLoad = function(savedData)



            resetIntentAndRunCaches()
            PropManager.loadOutfitState(savedData and savedData.strippedOutfit, savedData and savedData.outfitKeptRun,
                savedData and savedData.strippedHands)
            EquipmentPresentation.loadState(savedData and savedData.presentedEquipment)
            BareHead.loadState(savedData and savedData.bareHead)
            BedArmour.loadState(savedData and savedData.bedArmour)
            SleepBlind.loadState(savedData and savedData.sleepBlind)
            CompatibilityObserver.onLoad()
            ExternalAiMonitor.resetRuntimeState()
            SequenceMeetSignals.reset()
            SeatStand.resetRuntimeState()
            LeanPose.resetRuntimeState()
            NPCHTNController.resetRuntimeState()
            followReportTimer = FOLLOW_REPORT_INTERVAL
            lastFollowReportState = nil












        end,
        onActive = function()
            NPCFurnitureBridges.primeOnArrival()
            core.sendGlobalEvent('PC_DoorEntitlementQuery', { npc = self.object })
            core.sendGlobalEvent('PC_WardrobeQuery', { npc = self.object })
            CompatibilityObserver.onActive()
            ExternalAiMonitor.onActive()
            followReportTimer = FOLLOW_REPORT_INTERVAL
            PropManager.reconcileSequenceProps()

            if not PCIntentStore.getKey(self.id, "assignedBed") then PropManager.restoreKeptOutfit() end
            BedArmour.check()
            BareHead.onActive()
        end,
        onInactive = function()
            NPCHostility.onInactive()
            core.sendGlobalEvent('PC_ActorInactive', { npc = self.object, at = core.getSimulationTime() })
            EquipmentPresentation.closeActive()
            BareHead.onInactive()
            local blocked = Block.isBlocked(self.id)
            CompatibilityObserver.onInactive()
            if not blocked then NPCScheduleLocal.onInactive() end
        end,
        onActivated = function(activator)
            if Block.isBlocked(self.id) then return end








            local gw = postWakeGreetingAt
            if gw and (core.getSimulationTime() - gw) < 1.0 then
                postWakeGreetingAt = nil
                return
            end





            local state = NPCState.get(self.id)
            if NPCState.isSleeping(self.id)
                or state == "pending_sleep" then

                core.sendGlobalEvent("PC_WakeForDialogue", { npc = self.object, activator = activator })
                return
            end
        end,
    },
    eventHandlers = {
        PC_DoorEntitlement = function(data)
            require("scripts.ProceduralChatter.Local.DoorEntitlement").set(data.entitled)
        end,







        GKD_InternalStartKnockdown = CompatibilityObserver.onKnockout,
        GKD_StartWeaponPickup = CompatibilityObserver.onWeaponPickup,
        GKD_LootPlayer = CompatibilityObserver.onPlayerLoot,
        BH_Init = CompatibilityObserver.onBhInit,
        BH_WaitForDeportation = CompatibilityObserver.onBhWait,
        BH_PlayRewardAnimation = CompatibilityObserver.onReward,
        PC_CompatibilityReleaseReason = CompatibilityObserver.onRelease,
        PC_TargetedTravelNudgeResult = NPCScheduleLocal.onTargetedTravelNudgeResult,
        PC_JourneySpread             = function(data)
            require("scripts.ProceduralChatter.Local.JourneySpreadLocal").onRequest(data)
        end,
        PC_RestoreHello              = NPCCommon.restoreHello,
        PC_SequenceUnaware           = SleepBlind.onSequenceUnaware,
        PC_SeatWalkFailed            = function(_data)
            NPCScheduleLocal.clearTargetedTravel()
            ai.removePackages("Travel")
            NPCCommon.restoreHello()
        end,
        PC_ActivateBy                = function(data)
            if data.activator then




                postWakeGreetingAt = core.getSimulationTime()
                self:activateBy(data.activator)
            end
        end,
        PC_Say                       = NPCCommon.onSay,
        PC_StopVoice                 = NPCCommon.onStopVoice,

        PropManager_EquipConfirm     = function(data)
            PropManager.onEquipConfirm(data)
        end,
        PC_Dress                     = function(data) PropManager.dress(data.recordIds) end,
        PC_MadePerson                = function(data)
            require("scripts.ProceduralChatter.Local.MadePerson").onSetup(data)
        end,
        PC_DefendAgainst             = function(data)
            require("scripts.ProceduralChatter.Local.MadePerson").onDefend(data)
        end,
        PC_NightClothes              = BedArmour.nightClothesCame,
        PC_PutBack                   = PutBackLocal.onRequest,
        PropManager_UnequipConfirm   = function(data)
            PropManager.onUnequipConfirm(data)
        end,



        PC_SequenceStripOutfit       = function(data)
            PropManager.stripOutfit(data and data.keepId)
        end,



        PC_SequenceCleanup           = function(data)
            if not data then return end
            if data.runId then EquipmentPresentation.closeActive(data.runId) end


            local owner = SequenceRunQuery.owningRunIdForNpc(self.id)
            if not data.visualsOnly and (not owner or tostring(owner) == tostring(data.runId)) then
                PropManager.endRun(data.runId, data.equipmentRecordIds)
            end

            local keep = data.runId and Animate.beginOutros(data.runId) or {}
            for _, vfxId in ipairs(data.vfxIds or {}) do
                if not keep[vfxId] then VfxPropManager.cleanup(vfxId) end
            end



            if data.runId then
                VfxPropManager.cleanupRun(data.runId, keep)
                SequenceKeptOverlay.release(data.runId)
            end
            if data.runId or data.sweepAllRunProps then
                SeatPosture.release(data.runId, PCIntentStore.getKey(self.id, "assignedSeat"))
            end
            if data.sweepAllRunProps then


                VfxPropManager.cleanupOtherRuns(nil)
            end
        end,
        PC_LeanPoseApplied           = LeanPose.onPoseApplied,
        PC_SequencePoseApplied       = function(data)
            SequencePoseAcks.onApplied(data)
        end,
        PC_SequenceMeetStart         = function(data) SequenceMeetSignals.onMeetStart(data) end,
        PC_AudienceFocus             = function(data) AudienceFocus.get().onFocus(data) end,
    PC_ReactionResponse          = function(data) AudienceFocus.get().onReactionResponse(data) end,
    PC_SequenceRoutinePropsClear = function() VfxPropManager.clearRoutineProps() end,


        PC_RankSeatRoutes            = function(data)
            require("scripts.ProceduralChatter.Local.SeatRouteRank").onRank(data)
        end,
        PC_VerifySitState            = NPCFurnitureBridges.onVerifySitState,
        PC_SeatClipExit              = SeatExitRunner.onRequest,
        PC_SeatClipExitCancel        = SeatExitRunner.onCancel,
        PC_SeatStandResult           = SeatStand.onResult,
        PC_SeatSleepAwake            = require("scripts.ProceduralChatter.Local.SeatSleep").onAwake,
        PC_SittingDisabled           = function(data)
            SeatExitRunner.onSittingStopped()
            NPCFurnitureBridges.onSittingDisabled(data)
            if data and data.resetHTN then
                NPCHTNController.resetPlan(data.reason or "sitting_disabled")
            end
        end,
        PC_ConversationDisabled       = function(data)
            NPCCommon.onStopVoice({})
            NPCCommon.restoreHello()
            if data and data.resetHTN then
                NPCHTNController.resetPlan(data.reason or "chatter_disabled")
            end
        end,
        PC_ActivitiesDisabled         = function(data)
            NPCPositioning.clearPreActivityAnchor()
            PoseHold.releaseAll()
            NPCCommon.restoreHello()
            if data and data.resetHTN then
                NPCHTNController.resetPlan(data.reason or "activities_disabled")
            end
        end,
        Died                         = function()
            CompatibilityObserver.onDied()
            NPCCommon.releaseTimedHelloSuppression()
            NPCFurnitureBridges.onDied()
            if JourneyStore.claim(self.id) or JourneyStore.placeOf(self.recordId) then
                core.sendGlobalEvent('PC_JourneyDeath', { npcId = self.id })
            end
        end,




        PC_StartWander               = NPCPositioning.onStartWander,
        PC_ClearWander               = NPCPositioning.onClearWander,
        PC_CaptureNativeWanderIntent = NPCPositioning.onCaptureNativeWanderIntent,


        PC_ClearForSchedule          = function(data)
            NPCScheduleLocal.onClearForSchedule(data)
            PropManager.restoreOutfit()
            BedArmour.putOn()
            BareHead.wearNow()
            PropManager.reconcileSequenceProps()
        end,
        PC_SetScheduleControlled     = NPCScheduleLocal.onSetScheduleControlled,
        PC_SuppressHello             = NPCScheduleLocal.onSuppressHello,
        PC_CombatStarted             = function(data)
            PropManager.restoreOutfit()
            BedArmour.putOn()
            BareHead.wearNow()
            NPCScheduleLocal.onCombatStarted(data)
        end,
        PC_ClearMovementState        = function(data)
            ExternalAiMonitor.onIntentDirty()
            local needsReset = NPCScheduleLocal.onClearMovementState(data)
            PropManager.reconcileSequenceProps()
            BedArmour.check()
            if needsReset and data and data.resetHTN then
                if Block.isBlocked(self.id) then
                    CompatibilityObserver.interrupt()
                else
                    NPCHTNController.resetPlan(data.reason or "clear_movement")
                end
            end
        end,


        PC_HTNIntentDirty = function(data)
            LeanPose.onIntentDirty()
            ExternalAiMonitor.onIntentDirty()
            NPCHTNController.onIntentDirty(data)
        end,


        PC_ExternalControlAccepted         = ExternalAiMonitor.onTakeoverAccepted,
        PC_ExternalControlReleasedAccepted = ExternalAiMonitor.onTakeoverReleased,


        PC_HTNActivityCleanupCommitted = NPCPositioning.onActivityCleanupCommitted,
    }
}
scriptHandlers.eventHandlers = Timing:wrap(scriptHandlers.eventHandlers)
return scriptHandlers
