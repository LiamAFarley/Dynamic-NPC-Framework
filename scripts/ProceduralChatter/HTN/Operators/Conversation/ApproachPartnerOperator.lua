

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ConversationDistance = require("scripts.ProceduralChatter.Conversation.Distance")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local ExternalSittingDetector = require("scripts.ProceduralChatter.Shared.ExternalSittingDetector")

local ApproachPartnerOperator = mc.class("ApproachPartnerOperator", IOperator)

local WALK_TIMEOUT = 30
local STUCK_MULT = 2
local STUCK_SECONDS = 2.5
local PROGRESS_EPSILON = 5
local SeatedVisuals = require("scripts.ProceduralChatter.Conversation.SeatedVisuals")




local TRAVEL_RESTART_GRACE = 1.0

local function dbg(fmt, ...)
    local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
    if ScheduleConfig.DEBUG_MODE then
        print(string.format("[ApproachPartnerOperator] " .. fmt, ...))
    end
end

local function toVec3(t)
    if not t then return nil end
    if t.x and t.y and t.z then
        return util.vector3(t.x, t.y, t.z)
    end
    return t
end

local function conversationDist(a, b)
    return ConversationDistance.between(a, b)
end

local function resolveWalkingArrivalDist(cp)
    if cp and cp.stopDistance and cp.stopDistance > 0 then
        return cp.stopDistance
    end
    return ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST or 200
end

local function isSeatedByIntent(ctx)
    return ctx and ctx.intent and ctx.intent.assignedSeat ~= nil
end


function ApproachPartnerOperator:_resolvePartner(ctx)
    return Utils.resolveActorById(self.partnerId)
end

function ApproachPartnerOperator:_shouldCaptureReturnAnchor(ctx)
    if self.isStatic or self.returnMode == "stay" then return false end
    if not self.forceStand and isSeatedByIntent(ctx) then return false end
    return true
end

function ApproachPartnerOperator:_requestStand(ctx)
    dbg("npc=%s requesting stand for conversation", tostring(ctx.npc.recordId))
    local seatData = ctx.intent and ctx.intent.assignedSeat
    local standExitPos = seatData and seatData.entryAnchor or nil
    self.standTicket = require("scripts.ProceduralChatter.Local.SeatStand").request({
        reason = "conversation",
        standExitPos = standExitPos,
    })
end

function ApproachPartnerOperator:_captureReturnAnchor(ctx)
    HTNActivityBridge.captureReturnAnchor()
end

function ApproachPartnerOperator:_startTravel()
    if not self.moveTarget then return end
    ai.startPackage({
        type = "Travel",
        destPosition = self.moveTarget,
        isRepeat = false,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(self.moveTarget, "conversation_approach", self.stopDistance)
    self._lastTravelStart = core.getSimulationTime()
end




function ApproachPartnerOperator:_ensureTravel()
    if not self.moveTarget then return end
    local active = ai.getActivePackage()
    if active and active.type == "Travel" then return end
    local now = core.getSimulationTime()
    if self._lastTravelStart and (now - self._lastTravelStart) < TRAVEL_RESTART_GRACE then
        return
    end
    self:_startTravel()
end

function ApproachPartnerOperator:_reportApproach(ctx)
    if self.approachReported then return end
    self.approachReported = true
    HTNActivityBridge.clearTargetedTravel()
    dbg("npc=%s approach complete session=%s", tostring(ctx.npc.recordId), tostring(self.sessionId))
    core.sendGlobalEvent("PC_ConversationApproachComplete", {
        npcId = ctx.npc.id,
        sessionId = self.sessionId,
    })
end

function ApproachPartnerOperator:_hasArrived(ctx)
    if not self.moveTarget then return true end

    local pos = ctx.npc.position
    local stopDist = self.stopDistance or resolveWalkingArrivalDist(ctx.intent and ctx.intent.convPartner)
    local distanceToTarget = conversationDist(pos, self.moveTarget)

    if distanceToTarget <= stopDist then
        return true
    end

    local expanded = stopDist * STUCK_MULT
    if distanceToTarget <= expanded then
        local now = core.getSimulationTime()
        if self.bestApproachDist and distanceToTarget >= self.bestApproachDist - PROGRESS_EPSILON then
            if now - (self.lastProgressTime or self.startTime) >= STUCK_SECONDS then
                return true
            end
        end
    end

    if self.partner and Utils.isObjValid(self.partner) then
        if conversationDist(pos, self.partner.position) <= stopDist + 30 then
            return true
        end
    end

    return false
end

function ApproachPartnerOperator:_updateSeatedVisuals(ctx, dt)
    SeatedVisuals.update(self, ctx, dt)
end

function ApproachPartnerOperator:UpdateVisuals(ctx, dt)
    if isSeatedByIntent(ctx) and not self.forceStand then
        self:_updateSeatedVisuals(ctx, dt)
    end
end

function ApproachPartnerOperator:Start(ctx)
    local cp = ctx.intent.convPartner
    if not cp then
        dbg("npc=%s missing convPartner intent", tostring(ctx.npc.recordId))
        return ETaskStatus.Failure
    end

    self.partnerId = cp.partnerId
    self.partnerRecordId = cp.partnerRecordId
    self.role = cp.role
    self.stopDistance = resolveWalkingArrivalDist(cp)
    self.isStatic = cp.isStatic == true
    self.moveTarget = toVec3(cp.moveTarget)
    self.forceStand = cp.forceStand == true
    self.returnMode = cp.returnMode or "native"
    self.sessionId = cp.sessionId
    self.failureReported = false
    self.approachReported = false
    self.startTime = core.getSimulationTime()
    self.lastProgressTime = self.startTime
    self.bestApproachDist = math.huge
    self.standRequested = false
    self.seatedVisualAngle = nil
    self._lastTravelStart = nil


    if not self.forceStand and isSeatedByIntent(ctx) then
        self.isStatic = true
    end



    if ScheduleConfig.SITTING_GLOBAL_ENABLED == false and ExternalSittingDetector.isSdpSittingNpc(ctx.npc) then
        self.isStatic = true
        self.returnMode = "stay"
        dbg("npc=%s SDP static sitting; treating as already arrived", tostring(ctx.npc.recordId))
        core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "conversation" })
        self:_reportApproach(ctx)
        return ETaskStatus.Success
    end


    self.partner = self:_resolvePartner(ctx)
    if not self.partner then
        dbg("npc=%s cannot resolve partner id=%s", tostring(ctx.npc.recordId), tostring(self.partnerId))
        self:ReportFailure(ctx, "partner_unresolved")
        return ETaskStatus.Failure
    end

    if not Utils.isObjValid(self.partner) then
        self:ReportFailure(ctx, "partner_invalid")
        return ETaskStatus.Failure
    end

    if self:_shouldCaptureReturnAnchor(ctx) then
        self:_captureReturnAnchor(ctx)
    end

    if self.isStatic then
        dbg("npc=%s static conversation approach", tostring(ctx.npc.recordId))
        core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "conversation" })
        self:_reportApproach(ctx)
        return ETaskStatus.Success
    end

    if self.forceStand and isSeatedByIntent(ctx) then
        self.standRequested = true
        self:_requestStand(ctx)
        core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "conversation" })
        return ETaskStatus.Continue
    end

    if self.moveTarget then
        self.bestApproachDist = conversationDist(ctx.npc.position, self.moveTarget)
        self:_startTravel()
        dbg("npc=%s traveling to partner target=%s", tostring(ctx.npc.recordId), tostring(self.moveTarget))
    end

    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "conversation" })
    return ETaskStatus.Continue
end

function ApproachPartnerOperator:Update(ctx)
    if self.isStatic then
        return ETaskStatus.Success
    end

    if not self.partner or not Utils.isObjValid(self.partner) then
        self.partner = self:_resolvePartner(ctx)
        if not self.partner then
            self:ReportFailure(ctx, "partner_lost")
            return ETaskStatus.Failure
        end
    end

    if self.standRequested then
        local ticket = self.standTicket
        if not ticket.done then return ETaskStatus.Continue end
        if not ticket.ok then
            dbg("npc=%s stand-up failed (%s); aborting conversation approach", tostring(ctx.npc.recordId),
                tostring(ticket.reason))
            self:ReportFailure(ctx, "stand_failed")
            return ETaskStatus.Failure
        end
    end

    if self.standRequested and self.moveTarget then
        self.standRequested = false
        self:_ensureTravel()
    end

    if not self.moveTarget then
        self:_reportApproach(ctx)
        return ETaskStatus.Success
    end

    local distanceToTarget = conversationDist(ctx.npc.position, self.moveTarget)
    if distanceToTarget < self.bestApproachDist - PROGRESS_EPSILON then
        self.bestApproachDist = distanceToTarget
        self.lastProgressTime = core.getSimulationTime()
    end

    if self:_hasArrived(ctx) then
        ai.removePackages("Travel")
        self:_reportApproach(ctx)
        return ETaskStatus.Success
    end

    if core.getSimulationTime() - self.startTime > WALK_TIMEOUT then
        dbg("npc=%s approach timeout dist=%.1f", tostring(ctx.npc.recordId), distanceToTarget)
        self:ReportFailure(ctx, "approach_timeout")
        return ETaskStatus.Failure
    end

    self:_ensureTravel()

    return ETaskStatus.Continue
end

function ApproachPartnerOperator:Stop(ctx)
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
end

function ApproachPartnerOperator:Abort(ctx)
    self:Stop(ctx)
    self:ReportFailure(ctx, "aborted")
end

function ApproachPartnerOperator:ReportFailure(ctx, reason)
    if self.failureReported then return end
    self.failureReported = true
    dbg("npc=%s approach failed reason=%s", tostring(ctx.npc.recordId), tostring(reason))
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "convPartner",
        reason = reason or "approach_failed",
        sessionId = self.sessionId,
    })
end

return ApproachPartnerOperator
