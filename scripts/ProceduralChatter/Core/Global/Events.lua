

local util                     = require('openmw.util')
local ScheduleConfig           = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local core                     = require("openmw.core")
local world                    = require("openmw.world")
local SittingGlobal            = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SeatRoutes               = require("scripts.ProceduralChatter.Managers.SeatRoutes")
local SleepManager             = require("scripts.ProceduralChatter.Managers.SleepManager")
local DoorKeys                 = require("scripts.ProceduralChatter.Schedule.DoorKeys")
local TimeService              = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState                 = require("scripts.ProceduralChatter.State.NPCState")
local Blacklist                = require("scripts.ProceduralChatter.Managers.Blacklist")
local Relocator                = require("scripts.ProceduralChatter.Schedule.Relocator")
local GeneratedScheduleManager = require("scripts.ProceduralChatter.Schedule.GeneratedScheduleManager")
local ActivityLifecycle        = require("scripts.ProceduralChatter.Managers.ActivityLifecycle")
local SequenceManager          = require("scripts.ProceduralChatter.Managers.SequenceManager")
local AudienceFocus            = require("scripts.ProceduralChatter.Managers.AudienceFocus")
local Utils                    = require("scripts.ProceduralChatter.Shared.Utils")
local ScheduleUtils            = require("scripts.ProceduralChatter.Shared.ScheduleUtils")
local PCIntentStore            = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local FurnitureProfiles        = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local ServicePolicy            = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local StaleStateCleanup        = require("scripts.ProceduralChatter.Managers.StaleStateCleanup")
local HostilityHandler         = require("scripts.ProceduralChatter.Managers.HostilityHandler")
local IntentBridge             = require("scripts.ProceduralChatter.HTN.IntentBridge")
local ExternalAiTakeover       = require("scripts.ProceduralChatter.Managers.ExternalAiTakeover")
local CompatibilityTakeover = require("scripts.ProceduralChatter.Managers.CompatibilityTakeover")
local FollowerTakeover         = require("scripts.ProceduralChatter.Managers.FollowerTakeover")
local SittingDiagnostics       = require("scripts.ProceduralChatter.Managers.SittingDiagnostics")
local ProfileResolver          = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ProfileDiagnostics       = require("scripts.ProceduralChatter.Profiles.ProfileDiagnostics")
local JSONScheduleManager      = require("scripts.ProceduralChatter.Schedule.JSONScheduleManager")
local PositionRecorder         = require("scripts.ProceduralChatter.Debug.PositionRecorder")
local IdleBakeCoordinator      = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
local FurnitureBakeQueue       = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")
local SpatialIdentity          = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialObservation       = require("scripts.ProceduralChatter.Spatial.SpatialObservation")
local PostArrivalCoordinator = require("scripts.ProceduralChatter.Schedule.PostArrivalCoordinator")
local JSONScheduleModule     = require("scripts.ProceduralChatter.Schedule.modules.JSONScheduleModule")
local GlobalSettings = require("scripts.ProceduralChatter.Core.Global.Settings")
local ScheduleQueryServer = require('scripts.ProceduralChatter.Schedule.QueryServer')
local IntentResults = require("scripts.ProceduralChatter.State.HTN.IntentResults")
local ActivityManager          = require("scripts.ProceduralChatter.Managers.ActivityManager")
local Company                  = require("scripts.ProceduralChatter.Chooser.Company")
local BarDoors                 = require("scripts.ProceduralChatter.Managers.BarDoors")
local Credit                   = require("scripts.ProceduralChatter.Chooser.Credit")
local Endings                  = require("scripts.ProceduralChatter.Chooser.Endings")
local TeleportQueue            = require("scripts.ProceduralChatter.Managers.TeleportQueue")
local WaitWrapUp               = require("scripts.ProceduralChatter.Managers.WaitWrapUp")


local function roomUpkeep() return require("scripts.ProceduralChatter.Managers.SittingRoomUpkeep") end

local function onPlayVoiceLine(data)



    if not data or not data.actorId or not data.audioId then return end


    if data.source == "reaction" and AudienceFocus then
        if AudienceFocus.onReactionLine(data.actorId, data.duration, data.sessionId) == false then return end
    end
    local player = world.players[1]
    if player then
        player:sendEvent("PC_PlayVoiceLine", data)
    end
end

local function forwardToPlayer(eventName, ev)
    local player = world.players[1]
    if player then
        player:sendEvent(eventName, ev or {})
    end
end

local function acknowledgeSequencePose(ev, target, ok, err)
    target:sendEvent("PC_SequencePoseApplied", {
        npcId = ev.npcId,
        runId = ev.runId,
        actionId = ev.actionId,
        dispatchGeneration = ev.dispatchGeneration,
        ok = ok,
        err = err,
    })
end



local RESTORE_REACH = 96
local RESTORE_HEIGHT = 32

local function restoreSequenceStandPoint(ev, actor)
    local p = actor.position
    local dx, dy = ev.position.x - p.x, ev.position.y - p.y
    if dx * dx + dy * dy > RESTORE_REACH * RESTORE_REACH or math.abs(ev.position.z - p.z) > RESTORE_HEIGHT then
        return
    end
    if NPCState.isSitting(ev.npcId) or NPCState.isSleeping(ev.npcId) then return end
    local intents = PCIntentStore.get(ev.npcId)
    if intents.assignedSeat or intents.assignedBed or intents.sequenceAction or intents.seatedSequence then return end
    Utils.tryTeleport(actor, actor.cell, util.vector3(ev.position.x, ev.position.y, ev.position.z),
        { rotation = util.transform.rotateZ(tonumber(ev.yaw) or 0), onGround = false })
end


local heldPoseOpts = { onGround = false }
local heldPoseRotations = {}

local function notifyConversationScanReset(reason)
    forwardToPlayer("PC_ConversationScanReset", { reason = reason or "arrival" })
end

local GlobalEvents = {}



function GlobalEvents.create(context)
    local menus = context.menus
    local reconcileCellIfNeeded = context.reconcileCellIfNeeded
    GlobalEvents.enterCell = require("scripts.ProceduralChatter.Core.Global.CellEntry").create(menus, reconcileCellIfNeeded)

    return {



        PC_UIScheduleQuery = function(ev)
            if type(ev) ~= 'table' or type(ev.nonce) ~= 'string' or type(ev.kind) ~= 'string' then return end
            local payload, err = ScheduleQueryServer.query(ev.kind, ev.args)
            local player = world.players[1]
            if player then
                player:sendEvent('PC_UIScheduleQueryResult', {
                    nonce = ev.nonce, kind = ev.kind, ok = payload ~= nil, payload = payload, error = err,
                })
            end
        end,
        PC_PlayVoiceLine                    = onPlayVoiceLine,
        PC_HTNStorePreActivityPos           = function(ev)
            if not ev or not ev.npcId or not ev.position then return end
            local stored = {
                x = ev.position.x,
                y = ev.position.y,
                z = ev.position.z,
                source = ev.source,
                cellKey = ev.cellKey,
            }
            if ev.yaw then
                stored.yaw = ev.yaw
            end
            PCIntentStore.set(ev.npcId, "preActivityPos", stored)
        end,
        PC_HTNIntentWrite                   = IntentBridge.onHTNIntentWrite,
        PC_CompatibilityControlStarted = CompatibilityTakeover.onControlStarted,
        PC_CompatibilityControlEnded = CompatibilityTakeover.onControlEnded,
        GKD_Recovery = CompatibilityTakeover.onGkoRecovery,
        GKD_FastRecoverInactive = CompatibilityTakeover.onGkoRecovery,
        BH_RequestRewardScriptRemoval = CompatibilityTakeover.onRewardRemoval,
        BH_RequestRemoval = CompatibilityTakeover.onBhRemoval,
        BH_DeportPrisoner = CompatibilityTakeover.onBhDeport,
        PC_CompanionFollowReport            = FollowerTakeover.onFollowReport,


        PC_ClearNativeOrigins                 = function(_) NPCState.clearAllNativeOrigins() end,
        PC_ClearGeneratedSchedules          = function(_) GeneratedScheduleManager.clearGeneratedSchedules(); ScheduleQueryServer.invalidateRoster() end,
        PC_ClearGeneratedScheduleRejections = function(_) GeneratedScheduleManager.clearRejectedCache() end,
        PC_DumpGeneratedSchedules           = function(_) GeneratedScheduleManager.dumpAllSchedulesToLog() end,
        PC_RecordPosition                   = function(ev) PositionRecorder.record(ev and ev.name) end,
        PC_DumpRecordedPositions            = function(_) PositionRecorder.dump() end,
        PC_ClearRecordedPositions           = function(_) PositionRecorder.clear() end,
        PC_GeneratedScheduleAdded           = function(ev)
            ScheduleQueryServer.invalidateRoster()
            local recordId = ev and ev.recordId
            if recordId and tostring(recordId) ~= "" then
                JSONScheduleManager.invalidateEffectiveSchedules(recordId)
            else
                JSONScheduleManager.invalidateEffectiveSchedules()
            end
        end,
        PC_PersistNativeWander              = function(ev)
            if ev and ev.npc and (Blacklist.isHostileByDefault(ev.npc)
                or require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').isSpawned(ev.npc.id)) then return end
            NPCState.persistNativeWander(ev)
        end,
        PC_TargetedTravelNudge              = function(ev)
            if not ev or not ev.position then return end
            local actor = Utils.resolveActorHandle(ev.actor, ev.npcId)
            local ok, err = false, "invalid_actor"
            local npcId = ev.npcId or (actor and actor.id)
            if actor then
                local cell = actor.cell
                local rotation = actor.rotation
                ok, err = Utils.tryTeleport(actor, cell, ev.position, { rotation = rotation })
            end
            actor = Utils.resolveActorHandle(actor, npcId)
            if actor then
                actor:sendEvent("PC_TargetedTravelNudgeResult", {
                    requestId = ev.requestId,
                    ok = ok == true,
                    reason = ok and nil or tostring(err),
                    target = ev.target,
                    label = ev.label,
                })
            end
        end,


        PC_SeatRoutesRanked                 = SeatRoutes.onRanked,
        PC_CancelSittingForNpc              = SittingGlobal.onCancelSittingForNpc,
        PC_SeatStandRequest                 = SittingGlobal.onStandRequest,
        PC_ConversationRotate               = SittingGlobal.onConversationRotate,
        PC_ConversationReset                = SittingGlobal.onConversationReset,
        PC_ConversationHeartbeat            = StaleStateCleanup.onConversationHeartbeat,
        PC_ConversationEnded                = function(ev)
            StaleStateCleanup.onConversationEnded(ev)
            if ev then
                require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onTalkEnded({ ev.initiatorId, ev.targetId })
                Credit.onConversationEnded(ev)



                if ev.initiatorId and not (ev.initiatorWalksBack or ev.initiatorScheduled)
                    and not roomUpkeep().recheckAfterConversation(ev.initiatorId) then
                    Endings.ended(ev.initiatorId, "conversation_ended")
                end
                if ev.targetId and not (ev.targetWalksBack or ev.targetScheduled)
                    and not roomUpkeep().recheckAfterConversation(ev.targetId) then
                    Endings.ended(ev.targetId, "conversation_ended")
                end
            end
        end,
        PC_CompanyWanted                    = Company.onWanted,
        PC_BarDoorPass                      = BarDoors.onPass,
        PC_ConversationApproachComplete     = function(ev)
            forwardToPlayer("PC_ConversationApproachComplete", ev)
        end,
        PC_ConversationLineFinished         = function(ev)
            forwardToPlayer("PC_ConversationLineFinished", ev)
        end,
        PC_ClearConversationState           = function(ev)
            if not ev or not ev.npcId then return end
            local partner = PCIntentStore.getKey(ev.npcId, "convPartner")
            if ev.sessionId and partner and partner.sessionId ~= ev.sessionId then return end
            local s = NPCState.get(ev.npcId)
            if s == "conversation" or s == "pending_conversation" then



                if not ev.clearIntents and PCIntentStore.getKey(ev.npcId, "assignedSeat") then
                    NPCState.set(ev.npcId, "sitting")
                else
                    NPCState.clear(ev.npcId)
                end
            end
            StaleStateCleanup.clearConversationHeartbeat(ev.npcId)
            if ev.clearIntents or ev.reason == "disabled" then


                PCIntentStore.clearKeys(ev.npcId, {
                    "convPartner",
                    "convReturn",
                    "preActivityPos",
                    "waitWrapUp",
                })


                require("scripts.ProceduralChatter.Managers.SermonAudience").releaseListener(ev.npcId,
                    ev.reason or "chatter_reset")
                local actor = Utils.resolveActorHandle(ev.npc, ev.npcId)
                if actor then
                    actor:sendEvent("PC_ConversationDisabled", {
                        resetHTN = true,
                        reason = ev.reason or "chatter_disabled",
                    })
                    SittingGlobal.onConversationReset({ npc = actor })
                end
            end
        end,
        PC_ScheduleInterruptComplete        = function(ev)
            JSONScheduleModule.onScheduleInterruptComplete(ev)
        end,
        PC_WaitMenuState                    = function(ev)
            menus.waitMenuActive = ev and ev.active == true
        end,
        PC_DialogueMenuState                = function(ev)
            local wasActive = menus.dialogueMenuActive
            menus.dialogueMenuActive = ev and ev.active == true
            SleepManager.setDialogueMenuActive(menus.dialogueMenuActive)



            if wasActive and not menus.dialogueMenuActive then
                SleepManager.onDialogueWindowClose()
            end
        end,
        PC_WaitProgress = function(ev)
            local waitCleanup = require('scripts.ProceduralChatter.Managers.WaitCleanup')
            waitCleanup.begin(ev, true)
            waitCleanup.releaseEnded()
            require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').crossover('wait_progress')
        end,
        PC_WaitCleanupCommitted = function(ev)
            require('scripts.ProceduralChatter.Managers.WaitCleanup').onActivityCommitted(ev)
        end,
        PC_WaitTimeElapsed                  = function(ev)
            SittingGlobal.flushClipExits()
            SittingGlobal.restoreMovedChairs()
            ev = ev or {}
            ev.token = ev.token or (tostring(ev.endGameTime or core.getGameTime()) .. ':legacy_wait')
            require('scripts.ProceduralChatter.Managers.WaitCleanup').finish(ev, function(finalWait)
                ev = finalWait
                require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').tick(menus, ev or true)
                local player = world.players[1]
                if player and player.cell then
                    local hour     = TimeService.getHour()
                    local hourInt  = math.floor(hour) % 24
                    local dayIndex = TimeService.getDayIndex()
                    Relocator.prepareForWaitReconcile(ScheduleUtils.cellIdentity(player.cell))
                    Utils.log("[global] PC_WaitTimeElapsed reconcile cell hour=%.1f day=%d", hour, dayIndex)
                    SleepManager.onWaitTimeElapsed(player.cell)
                    local waitContext = nil
                    if ev and tonumber(ev.startGameTime) and tonumber(ev.endGameTime)
                        and tonumber(ev.endGameTime) > tonumber(ev.startGameTime) then
                        waitContext = {
                            startGameTime = tonumber(ev.startGameTime),
                            endGameTime = tonumber(ev.endGameTime),
                            endDayIndex = dayIndex,
                        }
                    end
                    reconcileCellIfNeeded(player.cell, dayIndex, hour, hourInt, true, true, waitContext)
                    require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').crossover('wait')
                    require('scripts.ProceduralChatter.Managers.LeanGlobal').reconcileAfterWait()
                    StaleStateCleanup.cleanupStaleStates(player.cell, menus.dialogueMenuActive)

                end
            end)
        end,
        PC_TimeStepperRequest               = function(ev)
            local TimeStepper = require('scripts.ProceduralChatter.Managers.TimeStepper')
            if TimeStepper.start(ev) then return end

            local player = world.players[1]
            if player then player:sendEvent('PC_TimeStepperFinished', { rejected = true }) end
        end,
        PC_HTNSeatPose                      = SittingGlobal.onHTNSeatPose,
        PC_SeatChairRelease                 = SittingGlobal.onSeatChairRelease,
        PC_SeatClipExitComplete             = SittingGlobal.onSeatClipExitComplete,
        PC_AuthoredSeatExitComplete          = SittingGlobal.onAuthoredSeatExitComplete,


        PC_BedWalks                         = function(ev)
            require("scripts.ProceduralChatter.Sleep.BedQuestion").onAnswer(ev)
        end,
        PC_RequestDoorKey                   = DoorKeys.onRequest,
        PC_ShutDoor                         = DoorKeys.onShut,
        PC_DoorEntitlementQuery             = DoorKeys.onEntitlementQuery,
        PC_WardrobeQuery                    = require('scripts.ProceduralChatter.Managers.Wardrobe').onQuery,
        PC_NightClothesQuery                = require('scripts.ProceduralChatter.Managers.Wardrobe').onNightClothes,
        PC_HTNBedPose                       = SleepManager.onHTNBedPose,
        PC_HTNWakePose                      = SleepManager.onHTNWakePose,
        PC_BedWalkStalled                   = require('scripts.ProceduralChatter.Sleep.BedWalkPlacement').onWalkStalled,
        PC_CombatStarted                    = function(ev)
            SleepManager.onCombatStarted(ev)
            forwardToPlayer("PC_CombatStarted", ev)
            HostilityHandler.onHostilityStarted(ev)
        end,
        PC_HostilityStarted                 = function(ev)
            if ev and ev.animal then return HostilityHandler.onHostilityStarted(ev) end
            if ev and ev.actor then
                SittingGlobal.onHostilityStarted(ev)
            end
            forwardToPlayer("PC_HostilityStarted", ev)
            HostilityHandler.onHostilityStarted(ev)
        end,
        PC_HostilityCleared                 = HostilityHandler.onHostilityCleared,
        PC_SequenceFocusChanged             = function()
            AudienceFocus.wake()
        end,
        PC_AudienceFocusQuery              = AudienceFocus.onQuery,
        PC_SequenceBeatWindow              = AudienceFocus.onBeatWindow,
        PC_ScheduleRoutineSeatReleased = function(ev)
            local actor = ev and Utils.resolveActorHandle(nil, ev.npcId)
            if actor and Utils.isObjValid(actor) then
                PostArrivalCoordinator.tryScheduleRoutine(actor, "stand_up_committed")
            end
        end,
        PC_ExternalControlDetected          = ExternalAiTakeover.onExternalControlDetected,
        PC_ExternalControlReleased          = ExternalAiTakeover.onExternalControlReleased,
        PC_AuditSittingCell                 = function(ev)
            if not ev or not ev.cell then
                local p = world.players[1]
                ev = { cell = p and p.cell }
            end
            if ev and ev.cell then
                SittingDiagnostics.dumpCellAudit(ev.cell)
            end
        end,
        PC_WakeForDialogue                  = SleepManager.onWakeForDialogue,
        PC_HTNWakeFinished                  = SleepManager.onHTNWakeFinished,

        PC_JourneySpreadResolved            = function(ev)
            if not require('scripts.ProceduralChatter.Schedule.Background.DoorSpread').onResolved(ev) then
                require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onSpreadResolved(ev)
            end
        end,
        PC_NavmeshSnapResolved              = function(ev)
            Relocator.onNavmeshSnapResolved(ev)
        end,
        PC_IdleBakeResult                   = function(ev)
            IdleBakeCoordinator.onResult(ev)
        end,
        PC_SpatialBakeResult                = function(ev)



            local _, entered = FurnitureBakeQueue.onBakeResult(ev)

            require("scripts.ProceduralChatter.Sleep.BedQuestion").onBakeResult(ev)

            if entered then
                require("scripts.ProceduralChatter.Chooser.Chooser").warmInterior(world.players[1].cell)

                require("scripts.ProceduralChatter.Schedule.Track.TrackDirector").poke()
            end
        end,
        PC_SpatialBakeAgain                 = function(ev)
            local cell = world.players[1].cell
            if SpatialIdentity.normalizeCellKey(cell) ~= ev.cellKey then return end
            FurnitureBakeQueue.onBakeAgain(ev)
            IdleBakeCoordinator.requestBake(ev.cellKey, cell.name, "late_surface")
        end,
        PC_SpatialLerpObservation           = function(ev)




            if ScheduleConfig.SPATIAL_OBSERVATION_ENABLED ~= true then return end
            SpatialObservation.onLerpObservation(ev)
        end,
        PC_ProfileArrivalSampleResolved     = function(ev)
            PostArrivalCoordinator.onRandomArrivalSampleResolved(ev)
        end,


        PC_DepartureReachedDoor             = function(ev)
            Relocator.onDepartureReachedDoor(ev)
        end,
        PC_DepartureRouteMeasured           = function(ev)
            Relocator.onDepartureRouteMeasured(ev)
        end,
        PC_TransitionRouteMeasured          = function(ev)
            Relocator.onTransitionRouteMeasured(ev)
        end,




        PC_ArrivalComplete                  = function(ev)
            Relocator.onArrivalComplete(ev)


            IdleBakeCoordinator.onArrivalComplete(ev)
            notifyConversationScanReset("arrival_complete")
        end,
        PC_ArrivalRouteMeasured             = function(ev)
            Relocator.onArrivalRouteMeasured(ev)
        end,
        PC_ArrivalFailed                    = function(ev)
            Relocator.onArrivalFailed(ev)
            notifyConversationScanReset("arrival_failed")
        end,
        PC_TransitionComplete               = function(ev)
            Relocator.onTransitionComplete(ev)
            notifyConversationScanReset("transition_complete")
        end,
        PC_ExteriorTravelArrived            = function(ev)
            Relocator.onExteriorTravelArrived(ev)
            notifyConversationScanReset("exterior_arrival")
        end,
        PC_ExteriorTravelFailed             = function(ev)
            Relocator.onExteriorTravelFailed(ev)
            notifyConversationScanReset("exterior_arrival_failed")
        end,
        PC_ArrivalWalkComplete              = function(ev)
            Relocator.onArrivalWalkComplete(ev)
            notifyConversationScanReset("arrival_walk_complete")


        end,


        PC_UpdateSettings                   = GlobalSettings.onChatterSettings,
        PC_UpdateDebugToggles = GlobalSettings.onUpdated,




        PC_BlacklistSettingsChanged         = function(data)
            local changed = false
            if data ~= nil then
                changed = Blacklist.applyUserListStrings(data.npcBlacklist, data.furnitureBlacklist,
                    data.cellBlacklist)
                if data.verifiedLocationsOnly ~= nil
                    and FurnitureProfiles.applyVerifiedLocationsOnly(data.verifiedLocationsOnly) then
                    changed = true
                end
                ServicePolicy.applyAllowModMerchants(data.allowModMerchants)
            end




            if changed then FurnitureProfiles.invalidateProfileCache() end
            FurnitureProfiles.refreshSettingsCache()
        end,
        PC_DumpBlacklistPolicy              = Blacklist.onDumpPolicyEvent,
        PC_DumpProfilePolicy                = function(ev)
            local player = world.players[1]
            local actor = ev and ev.npc or nil
            ProfileDiagnostics.dumpForContext({
                actor = actor,
                actorRecordId = actor and actor.recordId or (ev and ev.actorRecordId),
                cell = (ev and ev.cell) or (player and player.cell),
                subsystem = ev and ev.subsystem or nil,
            })
        end,

        PC_PutBackDone                      = function(ev)
            require('scripts.ProceduralChatter.Managers.PutBack').onAnswer(ev)
        end,
        PC_JourneySpawnResolved             = function(ev)
            require('scripts.ProceduralChatter.Schedule.Journeys.RoamingParties').onSpot(ev)
        end,
        PC_PitchProbed                      = function(ev)
            require('scripts.ProceduralChatter.Schedule.Journeys.PitchCheck').onProbed(ev)
        end,
        PC_JourneyDeath                     = function(ev)
            require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').cancel(ev.npcId, 'dead')
            require('scripts.ProceduralChatter.Schedule.Journeys.MadePeople').onDeath(ev.npcId)
        end,
        PC_ActorInactive                    = function(ev)
            if ev and ev.animal then
                require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').noteInactive(ev.npc.id, ev.npc.recordId)
                return
            end
            require('scripts.ProceduralChatter.Shared.ActorIndex').onInactive(ev and ev.npc, ev and ev.at)
            if ev and ev.npc then
                SequenceManager.onActorPresence(ev.npc.id)
                require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').noteInactive(ev.npc.id)
                require('scripts.ProceduralChatter.Schedule.QuestLives').onActorInactive(ev.npc)
            end
        end,


        PC_QuestUpdated                     = function(ev)
            if ev and ev.npcId then
                Blacklist.invalidateQuestLock(ev.npcId)
            else
                Blacklist.invalidateAllQuestLocks()
            end
            JSONScheduleManager.revalidateEffectiveSchedules()
            ProfileResolver.invalidateQuestCache()
            require('scripts.ProceduralChatter.Schedule.QuestLives').onQuestUpdated(ev and ev.questId)
            require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onQuestUpdated()
        end,

        PC_HTNIntentCompleted = IntentResults.onCompleted,
        PC_HTNIntentFailed = IntentResults.onFailed,

        PC_SequenceActionCompleted          = function(ev)
            SequenceManager.onActionCompleted(ev)
        end,
        PC_SequenceHoldProp                = function(ev)
            SequenceManager.onHoldProp(ev)
        end,
        PC_SeatHoldRelease                  = function(ev)
            if ev and ev.npcId then
                SittingGlobal.releaseSeatHold(ev.npcId, ev.reason or "run_end", ev.runId)
            end
        end,
        PC_SequenceActionFailed             = function(ev)
            SequenceManager.onActionFailed(ev)
        end,
        PC_SequenceRunFinished              = function(ev)
            if ev and ev.source == 'schedule' then
                local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
                for _, participant in ipairs(ev.participants or {}) do
                    Track.onSegmentComplete(participant.npcId, ev.sourceToken, ev.reason or 'run_completed')
                end
            end
        end,
        PC_SetBusy                          = function(ev)
            if ev and ev.busy then ActivityManager.clearForNpc(ev.npc or ev.npcId, "conversation") end
            ActivityLifecycle.onSetBusy(ev)
        end,
        PC_HTNActivityCleanupRequest        = WaitWrapUp.onCleanupRequest,
        PC_Teleport                         = TeleportQueue.onTeleport,
        PC_SequenceSeatRequest              = function(ev)


            if ev and (ev.held or ev.mode == "sequenceReturn") then
                local npc = Utils.resolveActorHandle(nil, ev.npcId)
                if npc and Utils.isObjValid(npc) and roomUpkeep().sitRefused(npc, npc.cell) then
                    local SittingEviction = require("scripts.ProceduralChatter.Managers.SittingEviction")
                    SittingEviction.giveUpHeldSeat(npc, "sit_policy_off")
                    return
                end
            end
            SittingGlobal.requestSequenceSeat(ev)
        end,
        PC_LeanPoseApply                    = function(ev)
            require("scripts.ProceduralChatter.Managers.LeanGlobal").onPoseApply(ev)
        end,
        PC_PoseSetupSeated                  = function(ev)
            require("scripts.ProceduralChatter.Managers.PoseSetup").onSeated(ev)
        end,
        PC_SequenceSeatRelease              = function(ev)
            if SequenceManager.isCurrentSeatRelease(ev) then
                SittingGlobal.releaseSequenceSeat(ev)
            end
        end,
        PC_SequenceSeatClaimed              = function(ev)
            SequenceManager.onSeatClaimed(ev)
        end,
        PC_SequenceSeatOccupied             = function(ev)
            SequenceManager.onSeatOccupied(ev)
        end,
        PC_SequenceSeatFailed               = function(ev)
            SequenceManager.onSeatFailed(ev)
        end,
        PC_SequenceSeatReleased             = function(ev)
            SequenceManager.onSeatReleased(ev)
        end,
        PC_SequencePoseApply                = function(ev)
            if not ev or not ev.npcId or not ev.position then return end
            local actor = Utils.resolveActorHandle(ev.npc, ev.npcId)
            if not actor or not Utils.isObjValid(actor) then return end


            local intent = PCIntentStore.getKey(ev.npcId, "sequenceAction")
            local live = intent
                and tostring(intent.runId) == tostring(ev.runId)
                and tostring(intent.actionId) == tostring(ev.actionId)
                and tonumber(intent.dispatchGeneration) == tonumber(ev.dispatchGeneration)
            if not live then
                if ev.restore and ev.final then
                    restoreSequenceStandPoint(ev, actor)
                elseif ev.final then
                    acknowledgeSequencePose(ev, actor, false, "stale_dispatch")
                end
                return
            end
            local pos = util.vector3(ev.position.x, ev.position.y, ev.position.z)
            local yaw = tonumber(ev.yaw) or 0
            if not ev.final then

                local held = heldPoseRotations[ev.npcId]
                if not held then
                    held = {}
                    heldPoseRotations[ev.npcId] = held
                end
                if held.yaw ~= yaw then
                    held.yaw, held.rotation = yaw, util.transform.rotateZ(yaw)
                end
                heldPoseOpts.rotation = held.rotation
                Utils.tryTeleport(actor, actor.cell, pos, heldPoseOpts)
                return
            end
            heldPoseRotations[ev.npcId] = nil

            local opts = { rotation = util.transform.rotateZ(yaw), onGround = false }
            local result, err = require('scripts.ProceduralChatter.Shared.TeleportRollover').place(
                actor, actor.cell, pos, opts, {
                    label = 'sequencePose',
                    onLanded = function(placed) acknowledgeSequencePose(ev, placed, true) end,
                    onAbandoned = function(reason)
                        local current = Utils.resolveActorHandle(actor, ev.npcId)
                        if current then acknowledgeSequencePose(ev, current, false, reason) end
                    end,
                })
            if result == 'failed' then acknowledgeSequencePose(ev, actor, false, err) end
        end,


        PC_StateChanged                     = function(data)
            if data and data.npcId and data.state then
                local current = NPCState.get(data.npcId)
                if NPCState.isHostile(data.npcId) and data.state ~= "hostile" then
                    Utils.log("[global] Ignoring PC_StateChanged(%s) for npcId=%s because currently hostile",
                        data.state, tostring(data.npcId))
                    return
                end



                if current == "sleeping" and data.state ~= "sleeping" and data.state ~= "waking" then
                    Utils.log("[global] Ignoring PC_StateChanged(%s) for npcId=%s because currently sleeping",
                        data.state, tostring(data.npcId))
                    return
                end


                if current == "pending_sleep" and data.state == "idle"
                    and PCIntentStore.hasKey(data.npcId, "assignedBed") then
                    Utils.log("[global] Ignoring PC_StateChanged(idle) for npcId=%s (bed claimed)",
                        tostring(data.npcId))
                    return
                end



                local scheduleTransit = current == "departing" or current == "transitioning"
                    or current == "arriving" or current == "returning"
                    or current == "traveling_to_destination" or current == "traveling_home"
                local chatterOverwrite = data.state == "idle" or data.state == "pending_conversation"
                    or data.state == "conversation"
                if chatterOverwrite and ((scheduleTransit and Relocator.isInTransit(data.npcId))
                    or require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').travelling(data.npcId)) then
                    Utils.log("[global] Ignoring PC_StateChanged(%s) for npcId=%s (schedule transit, was %s)",
                        data.state, tostring(data.npcId), current)
                    return
                end





                local scheduleStationary = current == "at_destination" or current == "at_home"
                if scheduleStationary and data.state == "idle" then
                    Utils.log("[global] Ignoring PC_StateChanged(idle) for npcId=%s (schedule stationary, was %s)",
                        tostring(data.npcId), current)
                    return
                end
                NPCState.set(data.npcId, data.state)
            end
        end,
    }
end

return GlobalEvents
