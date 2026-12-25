




local RuntimeReset             = require("scripts.ProceduralChatter.Shared.RuntimeReset")



local SittingGlobal            = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local SleepManager             = require("scripts.ProceduralChatter.Managers.SleepManager")
local NPCState                 = require("scripts.ProceduralChatter.State.NPCState")
local Relocator                = require("scripts.ProceduralChatter.Schedule.Relocator")
local AdmissionPacer           = require("scripts.ProceduralChatter.Schedule.AdmissionPacer")
local BackgroundLane           = require("scripts.ProceduralChatter.Schedule.Background.BackgroundLane")
local TrackDirector            = require("scripts.ProceduralChatter.Schedule.Track.TrackDirector")
local OccupancyTracker         = require("scripts.ProceduralChatter.Schedule.OccupancyTracker")
local GeneratedScheduleManager = require("scripts.ProceduralChatter.Schedule.GeneratedScheduleManager")
local SequenceManager          = require("scripts.ProceduralChatter.Managers.SequenceManager")
local SequenceRunQuery         = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SequenceRunStore         = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local SequenceRoutineHold      = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local AudienceFocus            = require("scripts.ProceduralChatter.Managers.AudienceFocus")
local LibraryQuery             = require("scripts.ProceduralChatter.Conversation.LibraryQuery")
local ActivityManager          = require("scripts.ProceduralChatter.Managers.ActivityManager")
local ActivityLifecycle        = require("scripts.ProceduralChatter.Managers.ActivityLifecycle")
local Chooser                  = require("scripts.ProceduralChatter.Chooser.Chooser")
local TeleportQueue            = require("scripts.ProceduralChatter.Managers.TeleportQueue")
local PCIntentStore            = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local StaleStateCleanup        = require("scripts.ProceduralChatter.Managers.StaleStateCleanup")
local CompatibilityTakeover = require("scripts.ProceduralChatter.Managers.CompatibilityTakeover")
local JSONScheduleManager      = require("scripts.ProceduralChatter.Schedule.JSONScheduleManager")
local ScheduleRefRegistry      = require("scripts.ProceduralChatter.Schedule.Background.RefRegistry")
local IdleBakeCoordinator      = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
local SpatialBakeStore         = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local FurnitureBakeQueue       = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")
local BedExitStore             = require("scripts.ProceduralChatter.Sleep.BedExitStore")
local SermonAudience           = require("scripts.ProceduralChatter.Managers.SermonAudience")
local PostArrivalCoordinator = require("scripts.ProceduralChatter.Schedule.PostArrivalCoordinator")

local GlobalRuntimeReset = {}

function GlobalRuntimeReset.reset()

    require('scripts.ProceduralChatter.Shared.WorkCounters').resetRuntimeState()



    require('scripts.ProceduralChatter.Chooser.CellAccess').resetRuntimeState()



    require('scripts.ProceduralChatter.Spatial.RoomView').resetRuntimeState()



    require('scripts.ProceduralChatter.Profiles.ProfileResolver').resetRuntimeState()



    require('scripts.ProceduralChatter.Chooser.Views').resetRuntimeState()



    require('scripts.ProceduralChatter.Chooser.Gates').resetRuntimeState()



    require('scripts.ProceduralChatter.Shared.ActorIndex').resetRuntimeState()



    require('scripts.ProceduralChatter.Shared.ItemSearch').resetRuntimeState()



    require('scripts.ProceduralChatter.Shared.Utils').resetActorLookup()



    require('scripts.ProceduralChatter.Shared.TeleportRollover').resetRuntimeState()



    require('scripts.ProceduralChatter.Managers.TimeStepper').resetRuntimeState()



    require('scripts.ProceduralChatter.Managers.WaitCleanup').resetRuntimeState()



    require('scripts.ProceduralChatter.Managers.BarDoors').resetRuntimeState()



    require('scripts.ProceduralChatter.Schedule.DoorKeys').resetRuntimeState()



    require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').resetRuntimeState()



    CompatibilityTakeover.resetRuntimeState()



    require('scripts.ProceduralChatter.Managers.ExternalAiTakeover').resetRuntimeState()






    BackgroundLane.resetRuntimeState()



    AdmissionPacer.resetRuntimeState()



    Relocator.resetRuntimeState()



    require('scripts.ProceduralChatter.Schedule.Scheduler').resetRuntimeState()



    require('scripts.ProceduralChatter.Schedule.DestinationResolver').resetRuntimeState()



    OccupancyTracker.resetRuntimeState()



    require('scripts.ProceduralChatter.Schedule.modules.Reconcile.EvictionDispatch').resetRuntimeState()



    TrackDirector.resetRuntimeState()



    PostArrivalCoordinator.resetRuntimeState()



    FurnitureBakeQueue.resetRuntimeState()



    IdleBakeCoordinator.resetRuntimeState()



    SpatialBakeStore.resetRuntimeState()



    require('scripts.ProceduralChatter.Spatial.InteriorPreload').resetRuntimeState()



    BedExitStore.resetRuntimeState()



    SleepManager.resetRuntimeState()



    GeneratedScheduleManager.resetRuntimeCaches()



    JSONScheduleManager.invalidateEffectiveSchedules()



    ScheduleRefRegistry.resetRuntimeCache()



    require('scripts.ProceduralChatter.Schedule.ColdNpcResolver').resetRuntimeState()




    NPCState.resetForSaveLoad()



    PCIntentStore.invalidateAll()



    LibraryQuery.resetRuntimeState()



    ActivityManager.resetRuntimeState()



    TeleportQueue.resetRuntimeState()



    ActivityLifecycle.resetRuntimeState()



    Chooser.resetRuntimeState()



    StaleStateCleanup.resetRuntimeState()



    SittingGlobal.resetRuntimeState()



    require("scripts.ProceduralChatter.Managers.LeanGlobal").resetRuntimeState()



    require("scripts.ProceduralChatter.Chooser.Reach").resetRuntimeState()



    require("scripts.ProceduralChatter.Shared.WorkSpots").resetRuntimeState()



    require('scripts.ProceduralChatter.Managers.ExternalAnimationReservation').resetRuntimeState()



    SequenceRunQuery.resetRuntimeCache()



    SequenceRunStore.resetRuntimeCache()



    SequenceRoutineHold.reset()



    SequenceManager.resetRuntimeState()



    AudienceFocus.resetRuntimeState()



    SermonAudience.reset()



    RuntimeReset.run()
end

return GlobalRuntimeReset
