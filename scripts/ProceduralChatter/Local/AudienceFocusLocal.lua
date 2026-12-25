














local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local core = require('openmw.core')
local util = require('openmw.util')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local selfActor = require('openmw.self')
local interfaces = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SeatPose = require("scripts.ProceduralChatter.HTN.Utils.SeatPose")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local AudienceFocusLocal = {}

local state = nil
local reactionSession = nil
local reactionUntil = 0
local reactionAnim = nil
local reactionAnimPlaying = false
local reactionRestoreYaw = nil


local cachedSpeakerId = nil
local cachedSpeaker = nil



local AIM_REFRESH = 0.1
local aimSession, aimSeat, aimAt, aimAngle = nil, nil, -math.huge, nil

local function log(fmt, ...)
    PCLog.debug("[AudienceFocusLocal] " .. string.format(fmt, ...))
end

local lastLoggedSession = nil

local function stopReactionAnim()
    if reactionAnim and reactionAnimPlaying then
        anim.cancel(selfActor, reactionAnim)
    end
    reactionAnim = nil
    reactionAnimPlaying = false
    reactionUntil = 0
    reactionSession = nil
end

local function wrappedYawDelta(fromYaw, toYaw)
    local diff = toYaw - fromYaw
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end




local function restoreStandingYaw(dt)
    if reactionRestoreYaw == nil then return end
    if Block.isBlocked(selfActor.id) or not NPCState.canConverse(selfActor.id)
        or PCIntentStore.getKey(selfActor.id, "sequenceAction")
        or PCIntentStore.getKey(selfActor.id, "seatedSequence") then
        reactionRestoreYaw = nil
        return
    end
    if PCIntentStore.getKey(selfActor.id, "assignedSeat") ~= nil then
        reactionRestoreYaw = nil
        return
    end
    local forward = selfActor.rotation * util.vector3(0, 1, 0)
    local currentYaw = math.atan2(forward.x, forward.y)
    local diff = wrappedYawDelta(currentYaw, reactionRestoreYaw)
    if math.abs(diff) <= 0.05 then
        selfActor.controls.yawChange = 0
        reactionRestoreYaw = nil
    else
        selfActor.controls.yawChange = util.clamp(diff, -5.0 * dt, 5.0 * dt)
    end
end

function AudienceFocusLocal.onFocus(data)
    if not data or not data.active then
        if state then
            PCLog.info("[AudienceFocusLocal] focus cleared")
        end
        stopReactionAnim()
        state = nil
        cachedSpeakerId = nil
        cachedSpeaker = nil
        aimAt = -math.huge
        lastLoggedSession = nil
        return
    end
    if state and data.sessionId ~= state.sessionId then


        stopReactionAnim()
    end
    state = {
        speakerId = data.speakerId,
        radius = tonumber(data.radius) or 1500,
        sessionId = data.sessionId,
        expiresAt = tonumber(data.expiresAt) or 0,
        zWeight = tonumber(data.zWeight),
        zBand = tonumber(data.zBand),
        outcome = data.outcome,










        startAt = (tonumber(data.endsAt)
            or (core.getSimulationTime() + (tonumber(data.speakSeconds) or 1.6)))
            + (((tonumber(tostring(selfActor.id):sub(-3), 16) or 0) % 4) * 0.18),
    }
    if data.sessionId ~= lastLoggedSession then
        lastLoggedSession = data.sessionId
        PCLog.info("[AudienceFocusLocal] focus active speaker=%s radius=%.0f",
            tostring(state.speakerId), state.radius)
    end
end

function AudienceFocusLocal.resetRuntimeState()
    state, reactionSession, reactionAnim = nil, nil, nil
    reactionUntil, reactionAnimPlaying, reactionRestoreYaw = 0, false, nil
    cachedSpeakerId, cachedSpeaker, lastLoggedSession = nil, nil, nil
    aimSession, aimSeat, aimAt, aimAngle = nil, nil, -math.huge, nil
end

function AudienceFocusLocal.clear()
    stopReactionAnim()
    reactionRestoreYaw = nil
    state = nil
    cachedSpeakerId = nil
    cachedSpeaker = nil
    aimAt = -math.huge
end




function AudienceFocusLocal.requestIfMissing()
    if state then return end
    core.sendGlobalEvent("PC_AudienceFocusQuery", { npcId = selfActor.id })
end

function AudienceFocusLocal.isReacting(now)
    return now < reactionUntil
end

function AudienceFocusLocal.isActive(now)
    if not state then return nil end
    if now > (state.expiresAt or 0) then
        stopReactionAnim()
        state = nil
        cachedSpeakerId = nil
        cachedSpeaker = nil
        return nil
    end
    return state
end



local function rotationModeFor(seat, speakerSeated)
    local seatType = seat.seatType
        or require("scripts.ProceduralChatter.Shared.FurnitureProfileFallbacks").seatTypeFromName(seat.stoolRecordId)
    if seatType == "stool" or seatType == "barstool" then
        return "free"
    end
    return "cap10"
end

local function resolveSpeaker(current, actor)
    if cachedSpeakerId == current.speakerId and cachedSpeaker and Utils.isObjValid(cachedSpeaker) then
        return cachedSpeaker
    end
    local speaker = Utils.resolveActorById(current.speakerId)
    cachedSpeakerId = current.speakerId
    cachedSpeaker = speaker
    return speaker
end

local function aimAngleFor(current, npc, seat)

    if tostring(current.speakerId) == tostring(npc.id) then return nil end
    local speaker = resolveSpeaker(current, npc)
    if not speaker then return nil end
    if NPCState.currentCellNameForProfile(speaker) ~= NPCState.currentCellNameForProfile(npc) then return nil end
    local delta = speaker.position - npc.position



    local zWeight = tonumber(current.zWeight) or 4.0
    local zBand = tonumber(current.zBand) or 160
    if math.abs(delta.z) > zBand then return nil end
    local zw = zWeight * delta.z
    if math.sqrt(delta.x * delta.x + delta.y * delta.y + zw * zw) > current.radius then return nil end
    local speakerSeated = PCIntentStore.getKey(speaker.id, "assignedSeat") ~= nil
    local mode = rotationModeFor(seat, speakerSeated)
    local baseAngle = SeatPose.getVisualBaseYaw(seat)
    local speakerAngle = math.atan2(delta.x, delta.y)
    return SeatPose.computeCappedConversationAngle(baseAngle, speakerAngle, mode)
end



function AudienceFocusLocal.resolveAngle(ctx, seat, now)
    local current = AudienceFocusLocal.isActive(now)
    if not current or Block.isBlocked(selfActor.id) or NPCState.isHostile(selfActor.id) then return nil end
    if aimSession ~= current.sessionId or aimSeat ~= seat or now - aimAt >= AIM_REFRESH then
        aimSession, aimSeat, aimAt = current.sessionId, seat, now
        aimAngle = aimAngleFor(current, ctx.npc, seat)
    end
    return aimAngle
end








local pendingResponse = nil

function AudienceFocusLocal.onReactionResponse(data)
    if type(data) == "table" and data.cancelRunId then
        if pendingResponse and tostring(pendingResponse.runId) == tostring(data.cancelRunId) then
            pendingResponse = nil
        end
        return
    end
    if type(data) ~= "table" or type(data.line) ~= "table" then return end
    pendingResponse = {
        runId = data.runId,
        sessionId = data.sessionId,
        line = data.line,
        startAt = tonumber(data.startAt) or 0,
        anim = data.anim,
        mask = data.mask,
    }
end

local function playPendingResponse(now)
    if not pendingResponse or now < (pendingResponse.startAt or 0) then return end
    local resp = pendingResponse
    pendingResponse = nil
    local intent = PCIntentStore.get(selfActor.id)
    if Block.isBlocked(selfActor.id) or not NPCState.canConverse(selfActor.id) then return end


    if not SequenceRunQuery.isRunActive(resp.runId) then return end
    local owner = SequenceRunQuery.owningRunIdForNpc(selfActor.id)
    if owner and owner ~= tostring(resp.runId) then return end
    for _, key in ipairs({ "sequenceAction", "seatedSequence" }) do
        if intent[key] and tostring(intent[key].runId) ~= tostring(resp.runId) then return end
    end
    if intent.hostile or intent.waitWrapUp or intent.assignedBed or intent.convPartner
        or intent.scheduleDeparture or intent.pendingArrivalWalk
        or intent.pendingTransitionWalk or intent.pendingExteriorTravel then return end
    local line = resp.line
    if type(line) == "table" and line.audioId then
        core.sendGlobalEvent("PC_PlayVoiceLine", {
            actorId = selfActor.id,
            recordId = selfActor.recordId,
            audioId = line.audioId,
            text = line.text,
            duration = line.duration,
            file = line.file,
            voicePathResolved = line.voicePathResolved == true,
            source = "reaction_response",
        })





        core.sendGlobalEvent("PC_SequenceBeatWindow", {
            npcId = selfActor.id,
            untilTime = core.getSimulationTime() + (tonumber(line.duration) or 0),
            actual = true,
            sessionId = resp.sessionId,
        })
    end
    if resp.anim then
        local opts = {
            loops = 1,
            blendDuration = 0.15,
            priority = anim.PRIORITY.Scripted,
        }
        if resp.mask then opts.blendMask = tonumber(resp.mask) end
        interfaces.AnimationController.playBlendedAnimation(resp.anim, opts)
    end
    log("response start say=%s anim=%s", tostring(type(line) == "table"), tostring(resp.anim))
end

function AudienceFocusLocal.update(dt)
    if not pendingResponse and not state and not reactionSession and reactionRestoreYaw == nil then return end
    local now = core.getSimulationTime()
    playPendingResponse(now)
    if not state and not reactionSession and reactionRestoreYaw == nil then return end
    local intent = PCIntentStore.get(selfActor.id)
    if Block.isBlocked(selfActor.id) or not NPCState.canConverse(selfActor.id)
        or intent.sequenceAction or intent.seatedSequence then
        if reactionSession then stopReactionAnim() end
        reactionRestoreYaw = nil
        return
    end
    local current = AudienceFocusLocal.isActive(now)
    if not current or type(current.outcome) ~= "table" then
        if reactionSession then stopReactionAnim() end
        restoreStandingYaw(dt)
        return
    end
    if current.startAt and now < current.startAt then


        return
    end

    if reactionSession ~= current.sessionId then



        local busyTalking = PCIntentStore.getKey(selfActor.id, "convPartner") ~= nil

        if busyTalking or not NPCState.canConverse(selfActor.id) then
            if reactionSession then stopReactionAnim() end
            restoreStandingYaw(dt)
            return
        end



        local minListen = tonumber(current.outcome.listenerMinListenSeconds) or 0
        if minListen > 0 then
            local since = tonumber(current.outcome.since)
            if not since or (now - since) < minListen then
                reactionSession = current.sessionId
                log("reaction gated (min-listen) since=%s min=%s", tostring(since), tostring(minListen))
                return
            end
        end

        if PCIntentStore.getKey(selfActor.id, "pendingArrivalWalk")
            or PCIntentStore.getKey(selfActor.id, "pendingTransitionWalk")
            or PCIntentStore.getKey(selfActor.id, "convReturn")
            or PCIntentStore.getKey(selfActor.id, "scheduleDeparture")
            or NPCState.isInTransit(selfActor.id) then
            reactionSession = current.sessionId
            return
        end
        reactionSession = current.sessionId
        reactionUntil = now + (tonumber(current.outcome.duration) or 1.5)
        reactionAnim = current.outcome.anim
        reactionAnimPlaying = false
        if reactionAnim then
            local opts = {
                loops = tonumber(current.outcome.loops) or 1,
                blendDuration = 0.15,
                priority = anim.PRIORITY.Scripted,
            }
            if current.outcome.mask then opts.blendMask = tonumber(current.outcome.mask) end
            interfaces.AnimationController.playBlendedAnimation(reactionAnim, opts)
            reactionAnimPlaying = true
        end
        local line = current.outcome.line
        if type(line) == "table" and line.audioId then
            core.sendGlobalEvent("PC_PlayVoiceLine", {
                actorId = selfActor.id,
                recordId = selfActor.recordId,
                audioId = line.audioId,
                text = line.text,
                duration = line.duration,
                file = line.file,
                voicePathResolved = line.voicePathResolved == true,
                source = "reaction",
                sessionId = current.sessionId,
            })
        end
        log("reaction start kind=%s anim=%s say=%s", tostring(current.outcome.kind),
            tostring(reactionAnim), tostring(type(line) == "table"))
    end





    local seated = PCIntentStore.getKey(selfActor.id, "assignedSeat") ~= nil
    local busyTalking = PCIntentStore.getKey(selfActor.id, "convPartner") ~= nil
        or PCIntentStore.getKey(selfActor.id, "convReturn") ~= nil
    if now < reactionUntil and not seated and not busyTalking then
        local speaker = resolveSpeaker(current, selfActor)
        if speaker then
            local delta = speaker.position - selfActor.position
            local target = math.atan2(delta.x, delta.y)
            local forward = selfActor.rotation * util.vector3(0, 1, 0)
            local currentYaw = math.atan2(forward.x, forward.y)
            if reactionRestoreYaw == nil then
                reactionRestoreYaw = currentYaw
            end
            local diff = target - currentYaw
            while diff > math.pi do diff = diff - 2 * math.pi end
            while diff < -math.pi do diff = diff + 2 * math.pi end
            selfActor.controls.yawChange = util.clamp(diff, -5.0 * dt, 5.0 * dt)
        end
    elseif reactionRestoreYaw ~= nil and not seated and not busyTalking then
        restoreStandingYaw(dt)
    end
end

return AudienceFocusLocal
