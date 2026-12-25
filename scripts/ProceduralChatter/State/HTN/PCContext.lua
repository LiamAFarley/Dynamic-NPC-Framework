

local OdaiHTN = require("scripts.sb_htn.interface").interface
local mc = require("scripts.sb_htn.Utils.middleclass")
local core = require("openmw.core")
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local storage = require("openmw.storage")

local PCContext = mc.class("PCContext", OdaiHTN.Contexts.BaseContext)

local STALE_SEAT_DIST = 4096
local ArrivalIntent = require("scripts.ProceduralChatter.Shared.ArrivalIntent")

local function samePos(a, b)
    if a == nil and b == nil then return true end
    if not a or not b then return false end
    return tonumber(a.x) == tonumber(b.x)
        and tonumber(a.y) == tonumber(b.y)
        and tonumber(a.z) == tonumber(b.z)
end

local function sameScheduleDeparture(a, b)
    if not a or not b then return false end
    return tostring(a.mode or "") == tostring(b.mode or "")
        and tostring(a.destCellName or "") == tostring(b.destCellName or "")
        and tonumber(a.slotIndex or -1) == tonumber(b.slotIndex or -1)
        and samePos(a.doorPos, b.doorPos)
        and tostring(a.operationId or "") == tostring(b.operationId or "")
end

local function sameArrivalWalk(a, b)
    if not a or not b then return false end
    return samePos(a.slotPos, b.slotPos)
        and tonumber(a.yaw or 0) == tonumber(b.yaw or 0)
end

local function sameTransitionWalk(a, b)
    if not a or not b then return false end
    return samePos(a.doorPos, b.doorPos)
        and tostring(a.operationId or "") == tostring(b.operationId or "")
end

local function sameExteriorTravel(a, b)
    if not a or not b then return false end
    return tostring(a.targetCell or "") == tostring(b.targetCell or "")
        and samePos(a.targetPos, b.targetPos)
        and tonumber(a.targetYaw or 0) == tonumber(b.targetYaw or 0)
        and tostring(a.operationId or "") == tostring(b.operationId or "")
end

local function keepScheduleWalkPlan(currentTaskName, oldIntent, newIntent)
    if currentTaskName == "TearDownAndWalkToDoor" then
        return sameScheduleDeparture(oldIntent and oldIntent.scheduleDeparture,
            newIntent and newIntent.scheduleDeparture)
    end
    if currentTaskName == "WalkDoorToDoor" then
        return sameTransitionWalk(oldIntent and oldIntent.pendingTransitionWalk,
            newIntent and newIntent.pendingTransitionWalk)
    end
    if currentTaskName == "WalkToSlot" then
        return sameArrivalWalk(oldIntent and oldIntent.pendingArrivalWalk,
            newIntent and newIntent.pendingArrivalWalk)
    end
    if currentTaskName == "WalkToExteriorTarget" then
        return sameExteriorTravel(oldIntent and oldIntent.pendingExteriorTravel,
            newIntent and newIntent.pendingExteriorTravel)
    end
    return false
end





local ANSWERED_BY_TASK = {
    assignedSeat = { conversationAngle = true, conversationSessionId = true, setup = true, trackToken = true,
        sleep = true },
    floorSleep = { release = true },

    leanHold = { phase = true, entry = true, setup = true, leave = true, runId = true, roleId = true },
}

local function sameValue(a, b, skip)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k, v in pairs(a) do
        if not (skip and skip[k]) and not sameValue(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if not (skip and skip[k]) and a[k] == nil then return false end
    end
    return true
end



local function ownerIntentChanged(old, new)
    local seat = new.assignedSeat
    if seat and seat.setup and not sameValue(old.assignedSeat and old.assignedSeat.setup, seat.setup) then
        return true
    end
    local keys = PCIntentStore.OWNER_KEYS
    for i = 1, #keys do
        local key = keys[i]
        if not sameValue(old[key], new[key], ANSWERED_BY_TASK[key]) then
            return true
        end
    end
    return false
end

local function tablePos(pos)
    if not pos or pos.x == nil or pos.y == nil or pos.z == nil then return nil end
    return pos
end

local function dist(a, b)
    if not a or not b then return nil end
    local dx = a.x - b.x
    local dy = a.y - b.y
    local dz = a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local function reportStaleIntentOnce(npc, reported, key, reason, details, arrivalCreatedAt)
    if reported[key] then return end
    reported[key] = true
    PCLog.debug("[PCContext] suppressing stale %s npc=%s %s",
        tostring(key), tostring(npc and npc.recordId), tostring(details or ""))
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = npc.id,
        key = key,
        reason = reason,
        actor = npc,
        arrivalCreatedAt = arrivalCreatedAt,
    })
end

local function suppressStaleTransientIntent(npc, intent, reported)
    if not npc or not intent then return false end
    local changed = false
    reported = reported or {}

    local seat = intent.assignedSeat
    if seat then
        local seatPos = tablePos(seat.finalPos) or tablePos(seat.hitPos)
        local d = dist(npc.position, seatPos)
        if d and d > STALE_SEAT_DIST then
            reportStaleIntentOnce(npc, reported, "assignedSeat", "stale_local_seat_intent",
                string.format("dist=%.1f", d))
            intent.assignedSeat = nil
            changed = true
        end
    end

    local arrival = intent.pendingArrivalWalk
    if arrival then
        local createdAt = tonumber(arrival.createdAt)
        local now = core.getSimulationTime()
        local age = createdAt and (now - createdAt) or nil
        if not ArrivalIntent.isCurrent(arrival, npc) then
            reportStaleIntentOnce(npc, reported, "pendingArrivalWalk", "stale_local_arrival_intent",
                "age=" .. tostring(age), createdAt)
            intent.pendingArrivalWalk = nil
            changed = true
        end
    end

    return changed
end

function PCContext:initialize(npcObj, factory)
    OdaiHTN.Contexts.BaseContext.initialize(self, {
        IsDirty = false,
        ContextState = OdaiHTN.Contexts.IContext.EContextState.Executing,
        CurrentDecompositionDepth = 0,
        PlannerState = OdaiHTN.Planners.DefaultPlannerState:new(),
        MethodTraversalRecord = {},
        LastMTR = {},
        PartialPlanQueue = factory:CreateQueue(OdaiHTN.Contexts.IContext.PartialPlanEntry),
        HasPausedPartialPlan = false,
    })
    self.npc = npcObj
    self.Factory = factory
    self.WorldState = {}
    for i = 1, WS.COUNT do self.WorldState[i] = 0 end
    self.intent = {}
    self.intentVersion = -1
    self._cachedSeat = nil
    self._cachedBed = nil
    self._reportedStaleIntents = {}
end

function PCContext:Init()
    if not self.WorldStateChangeStack or #self.WorldStateChangeStack == 0 then
        self.WorldStateChangeStack = {}
        for i = 1, WS.COUNT do
            self.WorldStateChangeStack[i] = require("scripts.sb_htn.Utils.Stack"):new()
        end
    end
    self.IsInitialized = true
end

function PCContext:UpdateWorldState()
    local npcId = self.npc.id
    local intent, currentVersion = PCIntentStore.getSnapshot(npcId)
    currentVersion = currentVersion or 0
    local hasIntent = (self.intent ~= nil and self.intentVersion == currentVersion)
    local staleIntentSuppressed = false

    if hasIntent then
        staleIntentSuppressed = suppressStaleTransientIntent(self.npc, self.intent, self._reportedStaleIntents)
        if staleIntentSuppressed then
            self.IsDirty = true
        end
        if not staleIntentSuppressed and currentVersion == self.intentVersion and not self.IsDirty then
            return
        end
    end

    if suppressStaleTransientIntent(self.npc, intent, self._reportedStaleIntents) then
        staleIntentSuppressed = true
        self.IsDirty = true
    end
    local newVersion = intent.version or currentVersion or 0
    if newVersion == self.intentVersion and not self.IsDirty and not staleIntentSuppressed then
        return
    end
    local currentTask = self.PlannerState and self.PlannerState.CurrentTask
    local currentTaskName = currentTask and currentTask.Name
    local oldConvPartner = self.intent and self.intent.convPartner
    local newConvPartner = intent and intent.convPartner
    local keepDialoguePlan = currentTaskName == "ExecuteDialogue"
        and oldConvPartner
        and newConvPartner
        and oldConvPartner.sessionId == newConvPartner.sessionId
    local keepSchedulePlan = keepScheduleWalkPlan(currentTaskName, self.intent, intent)
    if self.intentVersion >= 0 and newVersion ~= self.intentVersion then
        if currentTask
            and not keepDialoguePlan
            and not keepSchedulePlan
            and ownerIntentChanged(self.intent, intent) then
            self:ForceReplan()
        else
            self.IsDirty = true
        end
    end
    self.intent = intent
    self.intentVersion = newVersion











    if self._completingWake then
        self._completingWake = nil
        self.intent.wakeRequest = nil
        if not self._completingWakeKeepBed then
            self.intent.assignedBed = nil
        end
        self._completingWakeKeepBed = nil

        self.IsDirty = true
    end

    local function setWS(idx, val)
        local newVal = val and 1 or 0
        if self.WorldState[idx] ~= newVal then
            self.WorldState[idx] = newVal
            self.IsDirty = true
        end
    end

    setWS(WS.IsHostile, NPCState.isHostile(self.npc.id))
    setWS(WS.WaitWrapUp, intent.waitWrapUp)
    setWS(WS.HasScheduleDeparture, intent.scheduleDeparture)
    setWS(WS.HasPendingTransitionWalk, intent.pendingTransitionWalk)
    setWS(WS.HasPendingArrivalWalk, intent.pendingArrivalWalk)
    setWS(WS.HasWakeRequest, intent.wakeRequest)
    setWS(WS.HasAssignedBed, intent.assignedBed)








    local sleepLabel = NPCState.get(self.npc.id)
    setWS(WS.SleepReturnArmed, sleepLabel == "pending_sleep" or sleepLabel == "sleeping")
    setWS(WS.HasConvPartner, intent.convPartner)
    setWS(WS.HasAssignedSeat, intent.assignedSeat)
    setWS(WS.HasConvReturn, intent.convReturn)
    setWS(WS.HasPendingExteriorTravel, intent.pendingExteriorTravel)
    setWS(WS.HasJourneyWalk, intent.journeyWalk)
    setWS(WS.HasSequenceAction, intent.sequenceAction)
    setWS(WS.HasSeatedSequenceAction, intent.seatedSequence)
    setWS(WS.HasSequenceReturn, intent.sequenceReturn)
    setWS(WS.HasAttend, intent.attend)
    setWS(WS.HasAttendPose, intent.attend and intent.attend.mode ~= "sit")
    setWS(WS.HasFloorSleep, intent.floorSleep)
    setWS(WS.HasLeanHold, intent.leanHold and intent.leanHold.phase ~= "leave")
    setWS(WS.LeanLeave, intent.leanHold and intent.leanHold.phase == "leave")

    if newConvPartner
        and (not oldConvPartner or oldConvPartner.sessionId ~= newConvPartner.sessionId) then
        local free, owner = require("scripts.ProceduralChatter.Chooser.Free").check(self.npc, "conversation")
        PCLog.info(
            "[PCContext] convPartner observed npc=%s session=%s version=%s state=%s blockers=%s",
            tostring(self.npc.recordId), tostring(newConvPartner.sessionId),
            tostring(newVersion), tostring(NPCState.get(self.npc.id)),
            free and "none" or tostring(owner))
    end
end

function PCContext:ForceReplan()
    self.LastMTR = {}
    self.IsDirty = true
end




function PCContext:markIntentDirty()
    self.IsDirty = true
end


function PCContext:canConverseNow()
    local cp = (self.intent or {}).convPartner
    if not cp or not cp.partnerId then return false end
    return (require("scripts.ProceduralChatter.Chooser.Free").check(self.npc, "conversation"))
end

function PCContext:canRestoreNativeWander()
    local intent = self.intent or {}
    if NPCState.isHostile(self.npc.id) or PCIntentStore.firstOwnerKey(intent) then
        return false
    end



    local seatHolds = storage.globalSection("PC_SeatHolds")
    if seatHolds and seatHolds:get(tostring(self.npc.id)) ~= nil then
        return false
    end




    local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
    if SequenceRoutineHold.isHeld(self.npc.id) then
        return false
    end






    local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
    if SequenceRunQuery.playsIn(self.npc.id) then
        return false
    end

    local state = NPCState.get(self.npc.id)
    if state and (state == "sequence" or state == "sitting" or state == "sleeping") then
        return false
    end
    if state and state ~= "idle"
        and not (state == "at_destination" and intent.scheduleWander ~= nil) then
        return false
    end

    local ai = require('openmw.interfaces').AI
    local active = ai.getActivePackage()
    local target = intent.scheduleWander or intent.nativeWander
    if not target then
        return false
    end

    if active and active.type == "Travel" then
        return false
    end
    if active and active.type == "Wander" then

        local expectedDuration = target.durationHours ~= nil
            and tonumber(target.durationHours)
            or (target.duration ~= nil and tonumber(target.duration) / 3600 or nil)
        if active.distance == target.distance
            and (expectedDuration == nil or active.duration == expectedDuration) then
            return false
        end
    end

    return true
end

return PCContext
