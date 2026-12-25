

local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local PCDomainBuilder = require("scripts.ProceduralChatter.State.HTN.PCDomainBuilder")
local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")





local LazyOperator = mc.class("LazyOperator", IOperator)

function LazyOperator:initialize(path, arg)
    self._lazyPath, self._lazyArg = path, arg
end

local function become(self)
    local class, arg = require(self._lazyPath), self._lazyArg
    self._lazyPath, self._lazyArg = nil, nil
    self.class = class
    setmetatable(self, class.__instanceDict)
    self:initialize(arg)
    return self
end

function LazyOperator:Start(ctx) return become(self):Start(ctx) end
function LazyOperator:Update(ctx) return become(self):Update(ctx) end
function LazyOperator:Stop(ctx) return become(self):Stop(ctx) end
function LazyOperator:Abort(ctx) return become(self):Abort(ctx) end
function LazyOperator:UpdateVisuals(ctx, dt)
    become(self)
    if self.UpdateVisuals then return self:UpdateVisuals(ctx, dt) end
end

local function operator(module, arg)
    return LazyOperator:new("scripts.ProceduralChatter.HTN.Operators." .. module, arg)
end

local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")

local function buildDomain(T, factory)
    local db = PCDomainBuilder:new(T, "ProceduralChatterRoot", factory)

    db:Select("Main")
        :Sequence("Combat")
        :Condition("IsHostile", function(ctx) return ctx:HasState(WS.IsHostile, 1) end)
        :Action("CombatIdle")
        :Operator(operator("Core.CombatIdleOperator"))
        :End()
        :End()

        :Sequence("WaitWrapUp")
        :Condition("WaitWrapUpRequested", function(ctx) return ctx:HasState(WS.WaitWrapUp, 1) end)
        :Action("CleanupActivity")
        :Operator(operator("Activity.ActivityCleanupOperator"))
        :End()
        :End()


        :Sequence("LeanLeave")
        :Condition("LeanLeaveRequested", function(ctx) return ctx:HasState(WS.LeanLeave, 1) end)
        :Action("LeaveLean")
        :Operator(operator("Furniture.LeanLeaveOperator"))
        :End()
        :End()

        :Sequence("WakeUp")
        :Condition("HasWakeRequest", function(ctx) return ctx:HasState(WS.HasWakeRequest, 1) end)
        :Action("WakeFromBed")
        :Operator(operator("Furniture.WakeUpOperator"))
        :End()
        :End()

        :Sequence("AuthoredJourney")
        :Condition("HasJourneyWalk", function(ctx) return ctx:HasState(WS.HasJourneyWalk, 1) end)
        :Action("WalkJourneyLeg")
        :Operator(operator("Schedule.JourneyWalkOperator"))
        :End()
        :End()

        :Sequence("ScheduleDeparture")
        :Condition("HasScheduleDeparture", function(ctx) return ctx:HasState(WS.HasScheduleDeparture, 1) end)
        :Action("TearDownAndWalkToDoor")
        :Operator(operator("Schedule.WalkToDoorOperator"))
        :End()
        :Action("QueueRelocation")
        :Operator(operator("Core.QueueRelocationOperator"))
        :End()
        :End()

        :Sequence("ScheduleTransitionWalk")
        :Condition("HasPendingTransitionWalk", function(ctx) return ctx:HasState(WS.HasPendingTransitionWalk, 1) end)
        :Action("WalkDoorToDoor")
        :Operator(operator("Core.TransitionWalkOperator"))
        :End()
        :End()

        :Sequence("ScheduleArrivalWalk")
        :Condition("HasPendingArrivalWalk", function(ctx) return ctx:HasState(WS.HasPendingArrivalWalk, 1) end)
        :Action("WalkToSlot")
        :Operator(operator("Core.ArrivalWalkOperator"))
        :End()
        :Action("CompleteArrival")
        :Operator(operator("Core.CompleteArrivalOperator"))
        :End()
        :End()

        :Sequence("ScheduleExteriorTravel")
        :Condition("HasPendingExteriorTravel", function(ctx) return ctx:HasState(WS.HasPendingExteriorTravel, 1) end)
        :Action("WalkToExteriorTarget")
        :Operator(operator("Schedule.ExteriorTravelOperator"))
        :End()
        :End()

        :Sequence("InstantSleep")
        :Condition("HasAssignedBed", function(ctx) return ctx:HasState(WS.HasAssignedBed, 1) end)
        :Condition("NoWakeRequest", function(ctx) return ctx:HasState(WS.HasWakeRequest, 0) end)
        :Condition("SleepReturnArmed", function(ctx) return ctx:HasState(WS.SleepReturnArmed, 1) end)
        :Condition("BedAllowsTeleport", function(ctx)
            return ctx.intent and ctx.intent.assignedBed and ctx.intent.assignedBed.teleport == true
        end)
        :Action("SnapOntoBed")
        :Operator(operator("Furniture.BedLerpOperator"))
        :End()
        :Action("SleepIdle")
        :Operator(operator("Furniture.SleepIdleOperator"))
        :End()
        :End()

        :Sequence("Sleep")
        :Condition("HasAssignedBed", function(ctx) return ctx:HasState(WS.HasAssignedBed, 1) end)
        :Condition("NoWakeRequest", function(ctx) return ctx:HasState(WS.HasWakeRequest, 0) end)
        :Condition("SleepReturnArmed", function(ctx) return ctx:HasState(WS.SleepReturnArmed, 1) end)
        :Condition("BedRequiresWalk", function(ctx)
            return not (ctx.intent and ctx.intent.assignedBed and ctx.intent.assignedBed.teleport == true)
        end)
        :Action("WalkToBed")
        :Operator(operator("Furniture.WalkToFurnitureOperator", "bed"))
        :End()
        :Action("EnterBed")
        :Operator(operator("Furniture.BedEntryOperator"))
        :End()
        :Action("LerpOntoBed")
        :Operator(operator("Furniture.BedLerpOperator"))
        :End()
        :Action("SleepIdle")
        :Operator(operator("Furniture.SleepIdleOperator"))
        :End()
        :End()

        :Sequence("SequenceAction")
        :Condition("HasSequenceAction", function(ctx) return ctx:HasState(WS.HasSequenceAction, 1) end)

        :Condition("LeanStepReady", function(ctx) return Posture.leanStepReady(ctx) end)
        :Action("ExecuteSequenceAction")
        :Operator(operator("Sequence.ExecuteSequenceActionOperator"))
        :End()
        :End()

        :Sequence("Conversation")
        :Condition("HasConversationPartner", function(ctx) return ctx:HasState(WS.HasConvPartner, 1) end)
        :Condition("CanConverseNow", function(ctx) return ctx:canConverseNow() end)
        :Action("ApproachPartner")
        :Operator(operator("Conversation.ApproachPartnerOperator"))
        :End()
        :Action("ExecuteDialogue")
        :Operator(operator("Conversation.DialogueOperator"))
        :End()
        :End()

        :Sequence("ConversationReturn")
        :Condition("HasConversationReturn", function(ctx) return ctx:HasState(WS.HasConvReturn, 1) end)
        :Action("ExecuteConversationReturn")
        :Operator(operator("Conversation.ConversationReturnOperator"))
        :End()
        :End()





        :Sequence("SequenceReturn")
        :Condition("HasSequenceReturn", function(ctx) return ctx:HasState(WS.HasSequenceReturn, 1) end)
        :Action("ExecuteSequenceReturn")
        :Operator(operator("Sequence.SequenceReturnOperator"))
        :End()
        :End()

        :Sequence("SeatedSequenceAction")
        :Condition("HasSeatedSequenceAction", function(ctx) return ctx:HasState(WS.HasSeatedSequenceAction, 1) end)
        :Condition("AlreadySeated", function(ctx) return Posture.isSeated(ctx) end)
        :Action("ExecuteSeatedSequenceAction")
        :Operator(operator("Sequence.SeatedSequenceActionOperator"))
        :End()
        :End()

        :Sequence("FloorSleep")
        :Condition("HasFloorSleep", function(ctx) return ctx:HasState(WS.HasFloorSleep, 1) end)
        :Action("SleepOnFloor")
        :Operator(operator("Furniture.FloorSleepOperator"))
        :End()
        :End()

        :Sequence("MaintainSeat")
        :Condition("HasAssignedSeat", function(ctx) return ctx:HasState(WS.HasAssignedSeat, 1) end)
        :Condition("AlreadySeated", function(ctx) return Posture.isSeated(ctx) end)
        :Action("SeatIdle")
        :Operator(operator("Furniture.SeatIdleOperator"))
        :End()
        :End()


        :Sequence("PlacedSeat")
        :Condition("HasAssignedSeat", function(ctx) return ctx:HasState(WS.HasAssignedSeat, 1) end)
        :Condition("NeedsSeatApproach", function(ctx) return not Posture.isSeated(ctx) end)
        :Condition("SeatAllowsTeleport", function(ctx)
            local seat = ctx.intent.assignedSeat

            return seat and seat.teleport == true and seat.entryOverlay == nil
        end)
        :Action("LerpOntoSeat")
        :Operator(operator("Furniture.SeatLerpOperator"))
        :End()
        :Action("SeatIdle")
        :Operator(operator("Furniture.SeatIdleOperator"))
        :End()
        :End()

        :Sequence("Sit")
        :Condition("HasAssignedSeat", function(ctx) return ctx:HasState(WS.HasAssignedSeat, 1) end)
        :Condition("NeedsSeatApproach", function(ctx) return not Posture.isSeated(ctx) end)
        :Action("WalkToSeat")
        :Operator(operator("Furniture.WalkToFurnitureOperator", "seat"))
        :End()
        :Action("EnterSeat")
        :Operator(operator("Furniture.SeatEntryOperator"))
        :End()
        :Action("LerpOntoSeat")
        :Operator(operator("Furniture.SeatLerpOperator"))
        :End()
        :Action("SeatIdle")
        :Operator(operator("Furniture.SeatIdleOperator"))
        :End()
        :End()

        :Sequence("Lean")
        :Condition("HasLeanHold", function(ctx) return ctx:HasState(WS.HasLeanHold, 1) end)
        :Action("HoldLean")
        :Operator(operator("Furniture.LeanHoldOperator"))
        :End()
        :End()

        :Sequence("Attend")
        :Condition("HasAttendPose", function(ctx) return ctx:HasState(WS.HasAttendPose, 1) end)
        :Action("Attend")
        :Operator(operator("Sermon.SermonAttendOperator"))
        :End()
        :End()

        :Sequence("EnsureNativeWander")
        :Condition("CanRestoreNativeWander", function(ctx)
            return ctx.canRestoreNativeWander and ctx:canRestoreNativeWander()
        end)
        :Action("RestoreNativeWander")
        :Operator(operator("Core.NativeWanderOperator"))
        :End()
        :End()
        :End()

    return db:Build()
end

return buildDomain
