
local core = require('openmw.core')
local selfActor = require('openmw.self')
local anim = require('scripts.ProceduralChatter.Local.BehaviorControl').animation
local I = require('scripts.ProceduralChatter.Local.BehaviorControl').interfaces
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local SeatPose = require('scripts.ProceduralChatter.HTN.Utils.SeatPose')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local SeatedVisuals = {}
local SIT_ANIMATION_ID = 'pcdbssit5'
local function ensureSitAnimation(npc)
    if anim.isPlaying(npc, SIT_ANIMATION_ID) then return end
    I.AnimationController.playBlendedAnimation(SIT_ANIMATION_ID, {
        loops = 999, forceLoop = true, priority = anim.PRIORITY.Movement, blendDuration = 0,
    })
end
function SeatedVisuals.update(operator, ctx, dt)
    selfActor.controls.yawChange = 0
    local data = ctx.intent.assignedSeat
    if not data or not (data.finalPos or data.hitPos) then return end
    ensureSitAnimation(ctx.npc)

    if not operator.partner or not Utils.isObjValid(operator.partner) then
        operator.partner = operator:_resolvePartner(ctx, operator.partnerId)
    end
    if not operator.partner then return end

    local cp = ctx.intent.convPartner
    if not cp then return end
    local rotationMode = cp and cp.rotationMode

    local delta = operator.partner.position - ctx.npc.position
    local partnerAngle = math.atan2(delta.x, delta.y)

    local targetAngle = SeatPose.capConversationAngle(data, partnerAngle, rotationMode)

    if operator.seatedVisualAngle == nil then
        if data.conversationSessionId == cp.sessionId and data.conversationAngle then
            operator.seatedVisualAngle = SeatPose.capConversationAngle(data, data.conversationAngle, rotationMode)
        else



            operator.seatedVisualAngle = SeatPose.getVisualBaseYaw(data)
        end
    end

    if data.conversationSessionId ~= cp.sessionId
        or not data.conversationAngle
        or not SeatPose.angleNear(data.conversationAngle, targetAngle, 0.08) then
        data.conversationAngle = targetAngle
        data.conversationSessionId = cp.sessionId
        core.sendGlobalEvent("PC_ConversationRotate", {
            npc = ctx.npc,
            target = operator.partner,
            position = operator.partner.position,
            yaw = targetAngle,
            sessionId = cp.sessionId,
        })
    end

    operator.seatedVisualAngle = SeatPose.lerpAngle(operator.seatedVisualAngle, targetAngle, math.min(1.0, dt * 2.0))



    if PCLog.isEnabled(4) then
        local now = core.getSimulationTime()
        if operator.seatTraceSession ~= cp.sessionId or now >= (operator.nextSeatTraceAt or 0) then
            operator.seatTraceSession, operator.nextSeatTraceAt = cp.sessionId, now + 1
            PCLog.debug('[SeatedVisuals:assigned_pose_v2] npc=%s session=%s chair=%s type=%s mode=%s base=%.2f partner=%.2f target=%.2f emitted=%.2f live=%.2f delta=%.2f',
                tostring(ctx.npc.recordId), tostring(cp.sessionId), tostring(data.stoolRecordId),
                tostring(data.seatType), tostring(rotationMode),
                math.deg(SeatPose.getVisualBaseYaw(data)), math.deg(partnerAngle),
                math.deg(targetAngle), math.deg(operator.seatedVisualAngle),
                math.deg(ctx.npc.rotation:getYaw()),
                math.deg(SeatPose.angleDelta(SeatPose.getVisualBaseYaw(data), operator.seatedVisualAngle)))
        end
    end

    SeatPose.sendSeatedPose(ctx.npc.id, data, operator.seatedVisualAngle, "conversation")
end
return SeatedVisuals
