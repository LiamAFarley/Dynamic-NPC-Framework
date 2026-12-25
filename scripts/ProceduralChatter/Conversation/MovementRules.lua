

local core = require("openmw.core")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SeatingRules = require("scripts.ProceduralChatter.Conversation.SeatingRules")
local ActorClassifier = require("scripts.ProceduralChatter.Conversation.ActorClassifier")
local HTNBridge = require("scripts.ProceduralChatter.Conversation.HTNBridge")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")

local MovementRules = {}

local function isSdpStaticSitting(actor)
    if ScheduleConfig.SITTING_GLOBAL_ENABLED ~= false then return false end
    return Blacklist.isSdpStaticSittingNpc(actor)
end

function MovementRules.computeMovementRules(conv, serviceNPCsStatic)
    local initiator = conv.initiator
    local target = conv.target
    local opts = conv.opts or {}
    local stopDistance = conv.stopDistance
    local allowSeatedMover = opts.allowSeatedMover == true
    local forceStatic = not stopDistance or stopDistance <= 0 or opts.forceStatic == true

    local p1 = initiator.position
    local p2 = target.position
    local midpoint = opts.meetAt or (p1 + p2) / 2
    local stopDist = (stopDistance and stopDistance > 0) and stopDistance or ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST

    local sit1 = SeatingRules.actorIsSeatedForConversation(initiator)
    local sit2 = SeatingRules.actorIsSeatedForConversation(target)
    local sdpStatic1 = isSdpStaticSitting(initiator)
    local sdpStatic2 = isSdpStaticSitting(target)

    local result = {
        initiator = { role = "initiator", returnMode = "native", isStatic = false },
        target = { role = "receiver", returnMode = "native", isStatic = false },
    }


    if sit1 or sdpStatic1 then
        result.initiator.rotationMode = SeatingRules.computeSeatedRotationMode(initiator, target)
    end
    if sit2 or sdpStatic2 then
        result.target.rotationMode = SeatingRules.computeSeatedRotationMode(target, initiator)
    end

    if forceStatic then
        result.initiator.isStatic = true
        result.target.isStatic = true
        result.initiator.returnMode = "stay"
        result.target.returnMode = "stay"
        return result
    end


    if sdpStatic1 then
        result.initiator.isStatic = true
        result.initiator.returnMode = "stay"
        result.initiator.forceStay = true
        sit1 = true
    end
    if sdpStatic2 then
        result.target.isStatic = true
        result.target.returnMode = "stay"
        result.target.forceStay = true
        sit2 = true
    end

    local banned1 = conv.walkBanned[initiator.id]
    local banned2 = conv.walkBanned[target.id]
    if allowSeatedMover and ((sit1 and (sit2 or banned2)) or (sit2 and banned1)) then
        local mover, other, actor, destination
        if sit1 and not banned1 and not sdpStatic1 then
            mover, other, actor, destination = result.initiator, result.target, initiator, p2
        elseif sit2 and not banned2 and not sdpStatic2 then
            mover, other, actor, destination = result.target, result.initiator, target, p1
        end
        if mover then
            mover.moveTarget, mover.forceStand, mover.stopDistance = destination, true, stopDist
            other.isStatic, other.returnMode = true, "stay"
            conv.seatedConversationMovers = { [actor.id] = true }
        else
            result.initiator.isStatic, result.target.isStatic = true, true
        end
    elseif sit1 and sit2 then
        result.initiator.isStatic, result.target.isStatic = true, true
    elseif sit1 and not sit2 then
        result.initiator.isStatic = true
        result.target.moveTarget = p1
        result.target.stopDistance = stopDist
        if banned2 then
            result.target.isStatic = true
        end
    elseif not sit1 and sit2 then
        result.target.isStatic = true
        result.initiator.moveTarget = p2
        result.initiator.stopDistance = stopDist
        if banned1 then
            result.initiator.isStatic = true
        end
    else
        if serviceNPCsStatic and not (banned1 or banned2) then
            if ActorClassifier.isServiceProvider(initiator) then result.initiator.isStatic = true end
            if ActorClassifier.isServiceProvider(target) then result.target.isStatic = true end
        end
        if banned1 then result.initiator.isStatic = true end
        if banned2 then result.target.isStatic = true end

        if not result.initiator.isStatic and not result.target.isStatic then
            result.initiator.moveTarget = midpoint
            result.target.moveTarget = midpoint
            result.initiator.stopDistance = stopDist
            result.target.stopDistance = stopDist
        elseif not result.initiator.isStatic then
            result.initiator.moveTarget = p2
            result.initiator.stopDistance = stopDist
        elseif not result.target.isStatic then
            result.target.moveTarget = p1
            result.target.stopDistance = stopDist
        end
    end

    if conv.snippet and conv.snippet.movement and not banned1 and not banned2 then
        local req1 = not sit1 and not result.initiator.forceStand
        local req2 = not sit2 and not result.target.forceStand
        if req1 then
            if conv.snippet.movement.initiator == "wait" then
                result.initiator.isStatic = true
                result.initiator.moveTarget = nil
            end
            if conv.snippet.movement.initiator == "walk" then
                result.initiator.isStatic = false
                result.initiator.moveTarget = result.initiator.moveTarget or midpoint
                result.initiator.stopDistance = stopDist
            end
        end
        if req2 then
            if conv.snippet.movement.target == "wait" then
                result.target.isStatic = true
                result.target.moveTarget = nil
            end
            if conv.snippet.movement.target == "walk" then
                result.target.isStatic = false
                result.target.moveTarget = result.target.moveTarget or midpoint
                result.target.stopDistance = stopDist
            end
        end
    end

    if banned1 then result.initiator.returnMode = "stay" end
    if banned2 then result.target.returnMode = "stay" end


    if sit1 and sit2 then
        if result.initiator.isStatic then result.initiator.returnMode = "stay" end
        if result.target.isStatic then result.target.returnMode = "stay" end
    end


    if sit1 and not sit2 and result.initiator.isStatic then
        result.initiator.returnMode = "stay"
    end
    if not sit1 and sit2 and result.target.isStatic then
        result.target.returnMode = "stay"
    end

    return result
end

function MovementRules.writeConvPartnerIntent(conv, movement)
    local sessionId = conv.sessionId
    local now = core.getSimulationTime()

    local function buildIntent(actor, otherActor, data)
        local pos = actor.position
        return {
            partnerId = otherActor.id,
            partnerRecordId = otherActor.recordId,
            role = data.role,
            stopDistance = data.isStatic and 0 or (data.stopDistance or ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST),
            flow = conv.flow and table.concat(conv.flow, ",") or "",
            allowSeatedMover = (conv.opts and conv.opts.allowSeatedMover) == true,
            staticDistance = conv.opts and conv.opts.staticDistance or ScheduleConfig.CONVERSATION_STATIC_ARRIVAL_DIST,
            isStatic = data.isStatic == true,
            moveTarget = data.moveTarget and { x = data.moveTarget.x, y = data.moveTarget.y, z = data.moveTarget.z },
            forceStand = data.forceStand == true,
            rotationMode = data.rotationMode,
            returnMode = data.returnMode or "native",
            currentLine = nil,
            createdAt = now,
            lineExpiry = now + 45,
            sessionId = sessionId,
        }
    end

    local initOk, initRoute = HTNBridge.requestIntentWrite(conv.initiatorId, "convPartner",
        buildIntent(conv.initiator, conv.target, movement.initiator),
        { actor = conv.initiator })
    local targetOk, targetRoute = HTNBridge.requestIntentWrite(conv.targetId, "convPartner",
        buildIntent(conv.target, conv.initiator, movement.target),
        { actor = conv.target })
    PCLog.info(
        "[ConversationManager] convPartner session=%s initiator=%s route=%s target=%s route=%s",
        tostring(sessionId), tostring(initOk), tostring(initRoute),
        tostring(targetOk), tostring(targetRoute))
    return initOk and targetOk
end

return MovementRules
