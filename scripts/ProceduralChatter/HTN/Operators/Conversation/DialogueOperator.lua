
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local util = require('openmw.util')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = I.AI
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local selfActor = require('openmw.self')
local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local DialogueOperator = mc.class("DialogueOperator", IOperator)

local LISTENER_TIMEOUT = 15
local FIRST_LINE_TIMEOUT = 60
local GESTURE_MASK = 14
local SeatedVisuals = require("scripts.ProceduralChatter.Conversation.SeatedVisuals")

local function dbg(fmt, ...)
    local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
    if ScheduleConfig.DEBUG_MODE then
        print(string.format("[DialogueOperator] " .. fmt, ...))
    end
end

local function isSeatedByIntent(ctx)
    return ctx and ctx.intent and ctx.intent.assignedSeat ~= nil
end


function DialogueOperator:_resolvePartner(ctx, partnerId)
    return Utils.resolveActorById(partnerId)
end

function DialogueOperator:_stopVoiceAndGesture()
    if self.gestureAnim then

        anim.cancel(selfActor, self.gestureAnim)
        self.gestureAnim = nil
    end

    if not Block.isBlocked(selfActor.id) and core.sound.isSayActive(selfActor) then
        core.sound.stopSay(selfActor)
    end
end

function DialogueOperator:_playGesture(ctx, animSpec)
    local animName = animSpec.anim
    if not animName then return end

    local activePkg = ai.getActivePackage()
    local isWandering = activePkg and activePkg.type == "Wander"
    local isTraveling = activePkg and activePkg.type == "Travel"
    local isSeated = isSeatedByIntent(ctx)

    local mask = animSpec.mask or GESTURE_MASK
    if isSeated or isWandering or isTraveling then
        mask = GESTURE_MASK
    end

    I.AnimationController.playBlendedAnimation(animName, {
        blendMask = mask,
        priority = animSpec.priority or 13,
        loops = animSpec.loops or 1,
        forceLoop = animSpec.forceLoop == true,
        blendDuration = animSpec.blendDuration,
    })
    self.gestureAnim = animName
end

function DialogueOperator:_playLine(ctx, line)
    dbg("npc=%s playing line id=%s", tostring(ctx.npc.recordId), tostring(line.lineId))




    if line.audioId then
        core.sendGlobalEvent("PC_PlayVoiceLine", {
            actorId = ctx.npc.id,
            sessionId = self.sessionId,
            lineId = line.lineId,
            recordId = ctx.npc.recordId,
            audioId = line.audioId,
            text = line.subtitleText or line.text,
            duration = line.duration,
            file = line.file,
            voicePathResolved = line.voicePathResolved == true,
        })
        if line.animation then
            self:_playGesture(ctx, line.animation)
        end
        return
    end

    if line.file then
        core.sound.say(line.file, ctx.npc, line.subtitleText or line.text)
    end
    if line.animation then
        self:_playGesture(ctx, line.animation)
    end
end

function DialogueOperator:_sendLineFinished(ctx)
    if self.lineFinishedSent then return end
    self.lineFinishedSent = true
    dbg("npc=%s line finished id=%s", tostring(ctx.npc.recordId), tostring(self.currentLine and self.currentLine.lineId))
    core.sendGlobalEvent("PC_ConversationLineFinished", {
        npcId = ctx.npc.id,
        sessionId = self.sessionId,
        lineId = self.currentLine and self.currentLine.lineId,
    })
end

function DialogueOperator:_finish(ctx)
    if self.completionReported then return ETaskStatus.Success end
    self.completionReported = true
    self:_stopVoiceAndGesture()
    dbg("npc=%s dialogue finished", tostring(ctx.npc.recordId))
    return ETaskStatus.Success
end

function DialogueOperator:_applyLine(ctx, line)
    if self.lastLineId and line.lineId == self.lastLineId then
        return
    end
    self.currentLine = line
    self.lineFinishedSent = false
    self.lineTimer = 0
    self.listenerTimer = 0

    if line.speakerRole == self.role then
        self:_playLine(ctx, line)
        self.lineTimer = (line.duration or 2) + 0.15
    else
        self:_stopVoiceAndGesture()
        self.listenerTimer = math.max(LISTENER_TIMEOUT, (tonumber(line.duration) or 2) + 5)
    end
end

function DialogueOperator:_updateSeatedVisuals(ctx, dt)
    SeatedVisuals.update(self, ctx, dt)
end

function DialogueOperator:Start(ctx)
    local cp = ctx.intent.convPartner
    if not cp then
        return self:_finish(ctx)
    end

    self.sessionId = cp.sessionId
    self.role = cp.role
    self.partnerId = cp.partnerId
    self.partner = self:_resolvePartner(ctx, cp.partnerId)
    self.currentLine = nil
    self.lineTimer = 0
    self.listenerTimer = LISTENER_TIMEOUT
    self.completionReported = false
    self.lineFinishedSent = false
    self.gestureAnim = nil
    self.lastLineId = nil
    self._lastUpdate = nil
    self.seatedVisualAngle = nil

    if cp.currentLine then
        self:_applyLine(ctx, cp.currentLine)
    else
        self.listenerTimer = FIRST_LINE_TIMEOUT
    end

    return ETaskStatus.Continue
end

function DialogueOperator:Update(ctx)
    local cp = ctx.intent.convPartner
    if not cp then
        return self:_finish(ctx)
    end

    local now = core.getSimulationTime()
    if not self._lastUpdate then self._lastUpdate = now end
    local dt = now - self._lastUpdate
    self._lastUpdate = now

    local newLine = cp.currentLine
    if newLine and self.lastLineId and newLine.lineId == self.lastLineId and not self.currentLine then
        newLine = nil
    end
    if newLine and (not self.currentLine or newLine.lineId ~= self.currentLine.lineId) then
        dbg("npc=%s received line id=%s role=%s myRole=%s",
            tostring(ctx.npc.recordId), tostring(newLine.lineId),
            tostring(newLine.speakerRole), tostring(self.role))
        self:_applyLine(ctx, newLine)
    end

    if not self.currentLine then
        self.listenerTimer = self.listenerTimer - dt
        if self.listenerTimer <= 0 then
            dbg("npc=%s line wait timeout", tostring(ctx.npc.recordId))
            self:ReportFailure(ctx, "line_wait_timeout")
            return ETaskStatus.Failure
        end
        return ETaskStatus.Continue
    end

    if self.currentLine.speakerRole == self.role then
        self.lineTimer = self.lineTimer - dt
        if self.lineTimer <= 0 then
            self:_sendLineFinished(ctx)
            self.lastLineId = self.currentLine and self.currentLine.lineId
            self.currentLine = nil
            self.listenerTimer = FIRST_LINE_TIMEOUT
        end
    else
        self.listenerTimer = self.listenerTimer - dt
        if self.listenerTimer <= 0 then
            dbg("npc=%s listener timeout for line id=%s",
                tostring(ctx.npc.recordId), tostring(self.currentLine.lineId))
            self:ReportFailure(ctx, "listener_timeout")
            return ETaskStatus.Failure
        end
    end

    return ETaskStatus.Continue
end

function DialogueOperator:UpdateVisuals(ctx, dt)
    if isSeatedByIntent(ctx) then
        self:_updateSeatedVisuals(ctx, dt)
        return
    end

    if not self.partner or not Utils.isObjValid(self.partner) then
        self.partner = self:_resolvePartner(ctx, self.partnerId)
    end
    if not self.partner then return end

    local selfPos = ctx.npc.position
    local targetPos = self.partner.position
    local delta = targetPos - selfPos
    local targetYaw = math.atan2(delta.x, delta.y)

    local forward = selfActor.rotation * util.vector3(0, 1, 0)
    local currentYaw = math.atan2(forward.x, forward.y)

    local diff = targetYaw - currentYaw
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end

    if math.abs(diff) > 0.05 then
        selfActor.controls.yawChange = diff * 5.0 * dt
    else
        selfActor.controls.yawChange = 0
    end
end

function DialogueOperator:Stop(ctx)
    self:_stopVoiceAndGesture()
end

function DialogueOperator:Abort(ctx)
    self:_stopVoiceAndGesture()
    self:ReportFailure(ctx, "aborted")
end

function DialogueOperator:ReportFailure(ctx, reason)
    if self.completionReported then return end
    self.completionReported = true
    dbg("npc=%s dialogue failed reason=%s", tostring(ctx.npc.recordId), tostring(reason))
    core.sendGlobalEvent("PC_HTNIntentFailed", {
        npcId = ctx.npc.id,
        key = "convPartner",
        reason = reason or "dialogue_failed",
        sessionId = self.sessionId,
    })
end

return DialogueOperator
