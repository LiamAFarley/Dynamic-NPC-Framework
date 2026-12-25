













local core = require('openmw.core')
local storage = require('openmw.storage')
local types = require('openmw.types')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local Requirements = require("scripts.ProceduralChatter.Conversation.Requirements")
local SequenceSpeakResolver = require("scripts.ProceduralChatter.Sequences.SequenceSpeakResolver")
local ListenerActivity = require("scripts.ProceduralChatter.Managers.ListenerActivity")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")

local AudienceFocus = {}




local beatUntilByNpc = {}




local responseState = {}


function AudienceFocus.onBeatWindow(ev)
    if not (ev and ev.npcId) then return end
    local untilTime = tonumber(ev.untilTime) or 0
    local key = tostring(ev.npcId)
    if untilTime > (beatUntilByNpc[key] or 0) then
        beatUntilByNpc[key] = untilTime
    end
    if ev.actual == true then


        for stateKey, state in pairs(responseState) do
            if type(state) == "table" and state.pending
                and tostring(stateKey):sub(-#key - 1) == ":" .. key
                and (ev.sessionId == nil or ev.sessionId == stateKey) then
                state.pending = false
            end
        end
    end
end


function AudienceFocus.beatUntil(npcId)
    if npcId == nil then return nil end
    return beatUntilByNpc[tostring(npcId)]
end


function AudienceFocus.clearBeat(npcId)
    if npcId == nil then return end
    beatUntilByNpc[tostring(npcId)] = nil
end

local SECTION_KEY = "focus"
local DEFAULT_RADIUS = 1500

local section = storage.globalSection("PC_SequenceFocus")


local broadcastTo = {}
local lastBroadcastKey = nil

function AudienceFocus.hasPendingReaction(npcId)
    for listenerId, sent in pairs(broadcastTo) do
        if tostring(sent.speakerId) == tostring(npcId) and sent.hasResponseLine and NPCState.canConverse(listenerId) then
            return true
        end
    end
    return false
end




function AudienceFocus.isFreeForReaction(npcId)
    if npcId == nil then return false end
    if require("scripts.ProceduralChatter.State.BehaviorBlock").isBlocked(npcId)
        or not NPCState.canConverse(npcId) then return false end
    for _, key in ipairs({
        "convPartner", "convReturn", "hostile",
        "attend",
    }) do
        if PCIntentStore.hasKey(npcId, key) then return false end
    end
    if SequenceRunStore.playingCount(npcId) > 0 then return false end
    return not SequenceRoutineHold.isHeld(npcId)
end

local function log(fmt, ...)
    PCLog.info("[AudienceFocus] " .. string.format(fmt, ...))
end

local DEFAULT_Z_WEIGHT = 4.0
local DEFAULT_Z_BAND = 160





local function inRange(dx, dy, dz, radius, zWeight, zBand)
    dz = tonumber(dz) or 0
    if math.abs(dz) > (tonumber(zBand) or DEFAULT_Z_BAND) then return false end
    local zw = (tonumber(zWeight) or DEFAULT_Z_WEIGHT) * dz
    return math.sqrt(dx * dx + dy * dy + zw * zw) <= radius
end




local function sameCell(a, b)
    return require("scripts.ProceduralChatter.Shared.CellIdentity").same(a.cell, b.cell)
end

local function sessionIdOf(focus)
    return "audience:" .. tostring(focus.runId) .. ":" .. tostring(focus.actionId)
        .. ":" .. tostring(focus.dispatchGeneration or focus.updatedAt)
        .. ":" .. tostring(focus.speakerNpcId)
end

local function focusRecords()
    local records = section:getCopy(SECTION_KEY)
    if type(records) ~= "table" then records = {} end
    return records
end



local function selectFocus(records)
    local now = core.getSimulationTime()
    local changed = false
    local best = nil
    for key, record in pairs(records) do
        local expired = not record or now > (tonumber(record.expiresAt) or 0)
        local speaker = (not expired) and record.speakerNpcId
            and Utils.resolveActorHandle(nil, record.speakerNpcId) or nil
        local performs = type(record and record.reaction) == "table"
        local bestPerforms = best ~= nil and type(best.reaction) == "table"
        if expired or not (speaker and Utils.isObjValid(speaker)) then
            records[key] = nil
            changed = true
        elseif not best or (performs and not bestPerforms)
            or (performs == bestPerforms
                and (tonumber(record.updatedAt) or 0) > (tonumber(best.updatedAt) or 0)) then
            best = {
                key = key,
                runId = record.runId,
                actionId = record.actionId,
                dispatchGeneration = record.dispatchGeneration,
                speakerNpcId = record.speakerNpcId,
                radius = tonumber(record.radius) or DEFAULT_RADIUS,
                expiresAt = tonumber(record.expiresAt) or 0,
                updatedAt = tonumber(record.updatedAt) or 0,
                reaction = record.reaction,
                zWeight = tonumber(record.zWeight),
                zBand = tonumber(record.zBand),
                speakSeconds = tonumber(record.speakSeconds),
                endsAt = tonumber(record.endsAt),
            }
        end
    end
    return best, changed
end

local function pickWeighted(candidates)
    local total = 0
    for _, candidate in ipairs(candidates) do
        total = total + (tonumber(candidate.weight) or 1)
    end
    if total <= 0 then return candidates[1] end
    local roll = math.random() * total
    for _, candidate in ipairs(candidates) do
        roll = roll - (tonumber(candidate.weight) or 1)
        if roll <= 0 then return candidate end
    end
    return candidates[#candidates]
end




















function AudienceFocus.onReactionLine(actorId, lineSeconds, sessionId)
    if not actorId then return end
    local records = focusRecords()
    local focus
    for _, record in pairs(records) do
        if sessionId == sessionIdOf(record)
            and core.getSimulationTime() <= (record.expiresAt or 0) then focus = record break end
    end
    if not focus then return false end
    local reaction = type(focus.reaction) == "table" and focus.reaction or nil
    local spec = reaction and reaction.speakerResponse
    if type(spec) ~= "table" then return end
    local key = sessionIdOf(focus)
    local speaker = focus.speakerNpcId and Utils.resolveActorHandle(nil, focus.speakerNpcId) or nil
    if not (speaker and Utils.isObjValid(speaker)) then return false end
    local listener = Utils.resolveActorHandle(nil, actorId)
    if not (listener and Utils.isObjValid(listener)) or not sameCell(listener, speaker) then return false end
    local now = core.getSimulationTime()
    local lineEnd = now + (tonumber(lineSeconds) or 1.5)
    local state = responseState[key]
    if state == nil then
        state = { pending = true }
        responseState[key] = state

        AudienceFocus.onBeatWindow({ npcId = speaker.id, untilTime = lineEnd })
        local line, err = SequenceSpeakResolver.resolve(speaker, listener, {
            snippet = spec.snippet,
            chunk = spec.chunk,
            line = spec.line,
            cooldown = spec.cooldown,
        })
        if not line then
            log("speaker response unresolved (%s)", tostring(err))
            state.pending = false
            return true
        end
        state.delay = tonumber(spec.delay) or 0.4
        state.lineDuration = tonumber(line.duration) or 0
        state.startAt = lineEnd + state.delay
        state.line = line
        state.anim = spec.anim
        state.mask = spec.mask
        state.duration = spec.duration
        state.runId = focus.runId
    elseif state.pending then
        local pushed = lineEnd + (tonumber(state.delay) or 0.4)
        if pushed > (state.startAt or 0) then state.startAt = pushed end
    else
        return true
    end
    AudienceFocus.onBeatWindow({
        npcId = speaker.id, untilTime = state.startAt + (state.lineDuration or 0),
    })
    speaker:sendEvent("PC_ReactionResponse", {
        line = state.line,
        startAt = state.startAt,
        anim = state.anim,
        mask = state.mask,
        duration = state.duration,
        runId = state.runId,
        sessionId = key,
    })
    return true
end



function AudienceFocus.clearRun(runId)
    if runId == nil then return end
    for _, record in pairs(focusRecords()) do
        if tostring(record.runId) == tostring(runId) then
            local speaker = Utils.resolveActorHandle(nil, record.speakerNpcId)
            if speaker and Utils.isObjValid(speaker) then
                speaker:sendEvent("PC_ReactionResponse", { cancelRunId = runId })
            end
        end
    end
    local prefix = "audience:" .. tostring(runId) .. ":"
    for key in pairs(responseState) do
        if tostring(key):sub(1, #prefix) == prefix then
            responseState[key] = nil
        end
    end
end





local cycleBags = {}
local function sessionBagKey(focus, lineSpec)
    return sessionIdOf(focus) .. "|" .. tostring(lineSpec.snippet) .. "|"
        .. tostring(lineSpec.chunk or "default")
end
local function reactionLineSpec(focus, lineSpec)
    if lineSpec.pick ~= "cycle" then return lineSpec, nil end
    local key = sessionBagKey(focus, lineSpec)
    cycleBags[key] = cycleBags[key] or {}

    local derived = {
        snippet = lineSpec.snippet,
        chunk = lineSpec.chunk,
        line = lineSpec.line,
        cooldown = lineSpec.cooldown,
        say = lineSpec.say,
        pick = "cycle",
        cycleKey = key,
    }
    return derived, cycleBags[key]
end
local function purgeSessionBags()
    for key in pairs(cycleBags) do cycleBags[key] = nil end
end


local function eligible(listener, speaker, reaction)
    if type(reaction.listenerConditions) == "table"
        and not Requirements.check(listener, speaker, reaction.listenerConditions, "ReactionListener") then
        return false
    end
    return not ServicePolicy.barred(reaction.excludeService, listener)
end

local function resolveOutcome(focus, npcId, speaker, listener)
    local reaction = focus.reaction
    if type(reaction) ~= "table" or not eligible(listener, speaker, reaction) then return nil end

    local union, replaced = {}, {}
    for _, rule in ipairs(reaction.responses or {}) do
        local passes = true
        if type(rule.conditions) == "table" then
            passes = Requirements.check(listener, speaker, rule.conditions, "ReactionRule")
        end
        if passes then
            local bucket = rule.replace == true and replaced or union
            for _, outcome in ipairs(rule.outcomes or {}) do
                bucket[#bucket + 1] = outcome
            end
        end
    end

    local candidates = #replaced > 0 and replaced or union
    local chosen = nil
    if #candidates > 0 then
        chosen = pickWeighted(candidates)
    elseif type(reaction.outcomes) == "table" and #reaction.outcomes > 0 then
        chosen = pickWeighted(reaction.outcomes)
    elseif type(reaction.outcome) == "table" then
        chosen = reaction.outcome
    end
    if not chosen and (reaction.anim or reaction.lines) then
        chosen = reaction
    end
    if not chosen then

        chosen = { kind = reaction.kind or "cheer", anim = "spec4", mask = 14, duration = 1.5 }
    end

    local outcome = {
        kind = chosen.kind or reaction.kind or "cheer",
        anim = chosen.anim or reaction.anim,
        mask = tonumber(chosen.mask or reaction.mask),
        duration = tonumber(chosen.duration or reaction.duration) or 1.5,
    }



    outcome.listenerMinListenSeconds = tonumber(reaction.listenerMinListenSeconds) or 0
    local attend = PCIntentStore.getKey(npcId, "attend")
    if attend and attend.since then
        outcome.since = tonumber(attend.since)
    else
        local seat = SittingState.assignedNpcs and SittingState.assignedNpcs[npcId]
        if seat and seat.since then outcome.since = tonumber(seat.since) end
    end
    local lineSpec = chosen.lines or reaction.lines
    if chosen.say == false then lineSpec = nil end
    if lineSpec and lineSpec.say ~= false then
        local resolveSpec, cycleState = reactionLineSpec(focus, lineSpec)
        local line, err = SequenceSpeakResolver.resolve(listener, speaker, resolveSpec, cycleState)
        if line then
            outcome.line = line
        else
            log("reaction line unresolved (%s)", tostring(err))
        end
    end



    local override = ListenerActivity.resolve(npcId, reaction.listenerActivity)
    if type(override) == "table" then
        if override.animation ~= nil then outcome.anim = override.animation end
        if override.mask ~= nil then outcome.mask = tonumber(override.mask) end
        if override.duration ~= nil then outcome.duration = tonumber(override.duration) end
        if override.loops ~= nil then outcome.loops = tonumber(override.loops) end
    end
    return outcome
end





function AudienceFocus.countEligibleReactors(speakerActor, radius, reaction, limit)
    if not (speakerActor and Utils.isObjValid(speakerActor))
        or type(reaction) ~= "table" then
        return 0
    end

    local world = require('openmw.world')
    local speakerId = tostring(speakerActor.id)
    local speakerPos = speakerActor.position
    radius = tonumber(radius) or DEFAULT_RADIUS
    local zWeight = tonumber(reaction.zWeight) or DEFAULT_Z_WEIGHT
    local zBand = tonumber(reaction.zBand) or DEFAULT_Z_BAND
    local playerId = world.players[1] and tostring(world.players[1].id) or nil
    local seen = {}
    local count = 0

    local function consider(actor, npcId)
        if not (actor and Utils.isObjValid(actor)) then return end
        local id = tostring(npcId or actor.id)
        if id == speakerId or seen[id]
            or not types.NPC.objectIsInstance(actor)
            or not sameCell(actor, speakerActor) then
            return
        end
        local delta = actor.position - speakerPos
        if not inRange(delta.x, delta.y, delta.z, radius, zWeight, zBand)
            or not AudienceFocus.isFreeForReaction(id)
            or not eligible(actor, speakerActor, reaction) then
            return
        end
        seen[id] = true
        count = count + 1
    end

    for npcId in pairs(SittingState.assignedNpcs or {}) do
        consider(Utils.resolveActorHandle(nil, npcId), npcId)
        if limit and count >= limit then return count end
    end
    for _, actor in ipairs(world.activeActors) do
        if tostring(actor.id) ~= playerId then
            consider(actor, actor.id)
            if limit and count >= limit then return count end
        end
    end
    return count
end



function AudienceFocus.performanceLiveNear(actor)
    if not (actor and Utils.isObjValid(actor)) then return false end
    local now = core.getSimulationTime()
    for _, record in pairs(focusRecords()) do
        if type(record.reaction) == "table" and now <= (tonumber(record.expiresAt) or 0)
            and tostring(record.speakerNpcId) ~= tostring(actor.id) then
            local speaker = Utils.resolveActorHandle(nil, record.speakerNpcId)
            if speaker and Utils.isObjValid(speaker) and sameCell(speaker, actor) then
                return true
            end
        end
    end
    return false
end

local function sendFocus(npcId, focus, speaker)
    local actor = Utils.resolveActorHandle(nil, npcId)
    if not (actor and Utils.isObjValid(actor)) then
        broadcastTo[npcId] = nil
        return false
    end


    if focus and (not Utils.isObjValid(speaker) or not sameCell(actor, speaker)) then
        focus = nil
    end
    if focus then
        local outcome
        if tostring(npcId) ~= tostring(focus.speakerNpcId)
            and AudienceFocus.isFreeForReaction(npcId) then
            outcome = resolveOutcome(focus, npcId, speaker, actor)
        end
        actor:sendEvent("PC_AudienceFocus", {
            active = true,
            speakerId = focus.speakerNpcId,
            radius = focus.radius,
            zWeight = focus.zWeight,
            zBand = focus.zBand,
            sessionId = sessionIdOf(focus),
            expiresAt = focus.expiresAt,
            outcome = outcome,
            speakSeconds = focus.speakSeconds,
            endsAt = focus.endsAt,
        })
        broadcastTo[npcId] = {
            speakerId = focus.speakerNpcId,
            hasResponseLine = outcome and outcome.line ~= nil
                and focus.reaction and focus.reaction.speakerResponse ~= nil,
        }
    elseif broadcastTo[npcId] then
        actor:sendEvent("PC_AudienceFocus", { active = false })
        broadcastTo[npcId] = nil
    end
    return true
end



function AudienceFocus.wake()
    local records = focusRecords()
    local best, changed = selectFocus(records)
    if best then


        if lastBroadcastKey and lastBroadcastKey ~= sessionIdOf(best) then
            for npcId in pairs(broadcastTo) do sendFocus(npcId, nil) end

            purgeSessionBags()
        end
        lastBroadcastKey = sessionIdOf(best)
        local count = 0
        local seen = {}



        local globalSpeaker = Utils.resolveActorHandle(nil, best.speakerNpcId)
        local reaction = type(best.reaction) == "table" and best.reaction or nil
        local zWeight = reaction and (tonumber(reaction.zWeight) or DEFAULT_Z_WEIGHT) or nil
        local zBand = reaction and (tonumber(reaction.zBand) or DEFAULT_Z_BAND) or nil
        best.zWeight = zWeight
        best.zBand = zBand
        local speakerPos = globalSpeaker and Utils.isObjValid(globalSpeaker) and globalSpeaker.position or nil
        local seatedListeners = {}
        for npcId in pairs(SittingState.assignedNpcs or {}) do
            local sendable = true


            if reaction and speakerPos and zWeight then
                local seatedActor = Utils.resolveActorHandle(nil, npcId)
                if seatedActor and Utils.isObjValid(seatedActor) then
                    local delta = seatedActor.position - speakerPos
                    if not inRange(delta.x, delta.y, delta.z, best.radius, zWeight, zBand) then
                        sendable = false
                    end
                end
            end
            if sendable then seatedListeners[#seatedListeners + 1] = npcId end
        end


        table.sort(seatedListeners, function(a, b) return tostring(a) < tostring(b) end)
        for _, npcId in ipairs(seatedListeners) do
            if sendFocus(npcId, best, globalSpeaker) then
                count = count + 1
                seen[npcId] = true
            end
        end


        if type(best.reaction) == "table" then
            local world = require('openmw.world')
            local speaker = globalSpeaker
            local playerId = world.players[1] and tostring(world.players[1].id) or nil
            if speaker and Utils.isObjValid(speaker) and types.NPC.objectIsInstance(speaker) then
                local standingListeners = {}
                for _, actor in ipairs(world.activeActors) do
                    local id = actor.id



                    if not seen[id] and id ~= tostring(best.speakerNpcId)
                        and tostring(id) ~= playerId
                        and types.NPC.objectIsInstance(actor)
                        and sameCell(actor, speaker) then
                        local delta = actor.position - speaker.position
                        if inRange(delta.x, delta.y, delta.z, best.radius, zWeight, zBand) then
                            standingListeners[#standingListeners + 1] = id
                        end
                    end
                end

                table.sort(standingListeners, function(a, b) return tostring(a) < tostring(b) end)
                for _, id in ipairs(standingListeners) do
                    if sendFocus(id, best, speaker) then
                        count = count + 1
                        seen[id] = true
                    end
                end
            end
        end
        log("focus broadcast run=%s action=%s speaker=%s listeners=%d", tostring(best.runId),
            tostring(best.actionId), tostring(best.speakerNpcId), count)
    else
        local cleared = 0
        for npcId in pairs(broadcastTo) do
            if sendFocus(npcId, nil) then cleared = cleared + 1 end
        end
        purgeSessionBags()
        if cleared > 0 then
            log("focus cleared (%d)", cleared)
        end
    end
    if changed then
        section:set(SECTION_KEY, records)
    end
end


function AudienceFocus.notifySeated(npcId)
    if not npcId then return end
    local records = focusRecords()
    local best, changed = selectFocus(records)
    if best then
        sendFocus(npcId, best)
    end
    if changed then
        section:set(SECTION_KEY, records)
    end
end


function AudienceFocus.onQuery(ev)
    AudienceFocus.notifySeated(ev and ev.npcId)
end


function AudienceFocus.resetRuntimeState()
    for key in pairs(beatUntilByNpc) do beatUntilByNpc[key] = nil end
    for key in pairs(responseState) do responseState[key] = nil end
    for key in pairs(broadcastTo) do broadcastTo[key] = nil end
    lastBroadcastKey = nil
end

function AudienceFocus.recover()
    AudienceFocus.wake()
end

return AudienceFocus
