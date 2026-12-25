

return function(ConversationManager, C, S)
    local Block = C.Block
    local core = C.core
    local Blacklist = C.Blacklist
    local NPCState = C.NPCState
    local PCIntentStore = C.PCIntentStore
    local Utils = C.Utils
    local HTNBridge = C.HTNBridge
    local PCLog = C.PCLog
    local ScheduleConfig = C.ScheduleConfig

    function ConversationManager.abortHostile(actorOrId, npcId)
        if not actorOrId and not npcId then return end
        local actor = type(actorOrId) == "table" and actorOrId or nil
        local hostileId = npcId or (actor and actor.id) or actorOrId
        if not hostileId then return end
        local label = actor and actor.recordId or tostring(hostileId)
        PCLog.warn("[ProceduralChatter] Aborting conversation for hostile actor: %s", tostring(label))

        local conv = S.activeConversations[hostileId]
        if not conv then return end
        PCLog.warn("[ProceduralChatter] Interrupted conversation ID: %s", tostring(conv))
        ConversationManager.endConversation(conv, { skipReturnIds = { [hostileId] = true } })
    end



    function ConversationManager.interruptForSchedule(npcId, requestId)
        if not npcId or not requestId then return false end
        local conv = S.activeConversations[npcId]
        if not conv then return false end

        if conv.scheduleInterrupt and conv.scheduleInterrupt.requestId == requestId then
            return true
        end

        conv.scheduleInterrupt = {
            requestId = requestId,
            relocatingNpcIds = { [npcId] = true },
        }

        PCLog.debug("[ConversationManager] Schedule interrupt: ending conversation for npc=%s request=%s",
            tostring(npcId), tostring(requestId))
        ConversationManager.endConversation(conv, { scheduleInterrupt = conv.scheduleInterrupt })
        return true
    end

    function ConversationManager.endConversation(conv, opts)
        if not conv or conv.ended then return end
        opts = opts or {}


        local now = core.getSimulationTime()
        if C.isForeignLiveConversationOwner(PCIntentStore.getKey(conv.initiatorId, "convPartner"), conv.sessionId, now)
            or C.isForeignLiveConversationOwner(PCIntentStore.getKey(conv.targetId, "convPartner"), conv.sessionId, now) then
            opts.abandon = true
        end
        conv.ended = true



        if conv.initiatorId and S.activeConversations[conv.initiatorId] == conv then
            S.activeConversations[conv.initiatorId] = nil
        end
        if conv.targetId and S.activeConversations[conv.targetId] == conv then
            S.activeConversations[conv.targetId] = nil
        end
        if conv.sessionId and S.activeSessions[conv.sessionId] == conv then
            S.activeSessions[conv.sessionId] = nil
        end





        if opts.abandon then
            PCLog.warn("[ConversationManager] Abandoning session %s (intent ownership lost)",
                tostring(conv.sessionId))



            return
        end

        local scheduleInterrupt = opts.scheduleInterrupt or conv.scheduleInterrupt

        local initName = conv.initiatorRecordId or "Unknown"
        local targetName = conv.targetRecordId or "Unknown"
        PCLog.debug("[ProceduralChatter] Conversation Ended: %s <-> %s", initName, targetName)


        local initiatorId = conv.initiatorId
        local targetId = conv.targetId
        if conv.hasPlayback then
            S.lastEndedWithoutPlayback = nil
        else
            S.lastEndedWithoutPlayback = {
                initiatorId = initiatorId,
                targetId = targetId,
            }
        end

        if initiatorId then
            local isValidInit = conv.initiator and conv.initiator:isValid()
            core.sendGlobalEvent("PC_SetBusy", {
                npc = isValidInit and conv.initiator or nil,
                npcId = initiatorId,
                busy = false
            })
            C.releaseConversationNpcState(initiatorId, opts.clearIntents, conv.sessionId)
        end
        if targetId then
            local isValidTarget = conv.target and conv.target:isValid()
            core.sendGlobalEvent("PC_SetBusy", {
                npc = isValidTarget and conv.target or nil,
                npcId = targetId,
                busy = false
            })
            C.releaseConversationNpcState(targetId, opts.clearIntents, conv.sessionId)
        end

        local skipReturnIds = {}
        for id in pairs(opts.skipReturnIds or {}) do skipReturnIds[id] = true end
        if scheduleInterrupt and scheduleInterrupt.relocatingNpcIds then
            for rid in pairs(scheduleInterrupt.relocatingNpcIds) do
                skipReturnIds[rid] = true
            end
        end

        local function clearConversationSeatAngle(actorId, actor)
            local intent = PCIntentStore.get(actorId)
            local seat = intent and intent.assignedSeat
            if seat and seat.conversationAngle then
                seat.conversationAngle = nil
                seat.conversationSessionId = nil
                HTNBridge.requestIntentWrite(actorId, "assignedSeat", seat, { actor = actor })
            end
        end

        local walksBack = {}
        local function clearParticipant(actor, actorId)
            if not actorId then return end

            local existing = PCIntentStore.get(actorId)
            local returnMode = "native"
            if existing and existing.convPartner and existing.convPartner.returnMode then
                returnMode = existing.convPartner.returnMode
            end
            local resolved = HTNBridge.resolveActorHandle(actor, actorId)
            local seatedStay = returnMode == "stay" and existing and existing.assignedSeat
            if not seatedStay and returnMode == "stay" and ScheduleConfig.SITTING_GLOBAL_ENABLED == false
                and resolved and Utils.isObjValid(resolved) and Blacklist.isSdpStaticSittingNpc(resolved) then
                seatedStay = true
            end



            if not seatedStay and not opts.clearIntents then
                clearConversationSeatAngle(actorId, actor)
            end



            if not skipReturnIds[actorId] and not Block.isBlocked(actorId) and not opts.clearIntents then
                if returnMode ~= "stay" then
                    walksBack[actorId] = true
                    HTNBridge.requestIntentWrite(actorId, "convReturn", {
                        sessionId = conv.sessionId,
                        returnMode = returnMode,
                        instant = opts.instant == true,
                        waitResolved = opts.waitResolved == true,
                        timestamp = core.getSimulationTime(),
                    }, { actor = actor })
                else


                    HTNBridge.requestIntentWrite(actorId, "preActivityPos", nil, { actor = actor })
                end
            elseif opts.clearIntents then



            end

            if not opts.clearIntents then
                HTNBridge.requestIntentWrite(actorId, "convPartner", nil, { actor = actor })
            end
            if resolved and Utils.isObjValid(resolved) then
                if not opts.skipActorEvents and not Block.isBlocked(actorId) and not seatedStay then
                    core.sendGlobalEvent("PC_ConversationReset", { npc = resolved })
                end
                if not opts.clearIntents then
                    resolved:sendEvent("PC_HTNIntentDirty", {})
                end
            end
        end

        clearParticipant(conv.initiator, initiatorId)
        clearParticipant(conv.target, targetId)

        local scheduleRequestId = scheduleInterrupt and scheduleInterrupt.requestId
        local scheduleTakes = scheduleInterrupt and scheduleInterrupt.relocatingNpcIds or {}

        core.sendGlobalEvent("PC_ConversationEnded", {
            initiatorId = initiatorId,
            targetId = targetId,
            scheduleRequestId = scheduleRequestId,


            initiatorWalksBack = walksBack[initiatorId] == true,
            targetWalksBack = walksBack[targetId] == true,
            initiatorScheduled = scheduleTakes[initiatorId] == true,
            targetScheduled = scheduleTakes[targetId] == true,

            played = conv.hasPlayback == true,
        })

        if scheduleRequestId then
            core.sendGlobalEvent("PC_ScheduleInterruptComplete", {
                requestId = scheduleRequestId,
                npcId = initiatorId,
                targetId = targetId,
            })
        end



    end

    function ConversationManager.setEnabled(enabled)
        local nextEnabled = enabled ~= false
        if S.conversationsEnabled == nextEnabled then return end
        S.conversationsEnabled = nextEnabled
        if not S.conversationsEnabled then




            ConversationManager.wrapUpInstant("disabled")
        end
    end

    function ConversationManager.isActive(npc)
        return S.activeConversations[npc.id] ~= nil
    end

    function ConversationManager.hasActive()
        return next(S.activeSessions) ~= nil
    end




    function ConversationManager.resetRuntimeState()



        S.activeConversations = {}
        S.activeSessions = {}
        S.lastEndedWithoutPlayback = nil
        S.dialogueMenuActive = false
        S.updateAccum = 0
        C.LibraryQuery.resetRuntimeState()
    end

    function ConversationManager.cancelAll(reason)
        if reason == "disabled" then
            return ConversationManager.wrapUpInstant("disabled")
        end

        for _, conv in pairs(S.activeSessions) do
            PCLog.debug("[ConversationManager] Cancelling conversation for %s",
                tostring(reason or "cancel_all"))
            if reason == "cell_change" then
                ConversationManager.endConversation(conv, { instant = true })
            else
                ConversationManager.endConversation(conv, { skipActorEvents = true })
            end
        end
    end


    function ConversationManager.wrapUpInstant(reason)
        local count = 0
        for _, conv in pairs(S.activeSessions) do
            count = count + 1
            local initName = conv.initiatorRecordId or "Unknown"
            local targetName = conv.targetRecordId or "Unknown"
            PCLog.debug("[ConversationManager] Instant wrap-up (%s): %s <-> %s",
                tostring(reason or "instant"), initName, targetName)


            if conv.initiatorId then
                HTNBridge.requestIntentWrite(conv.initiatorId, "waitWrapUp", true, { actor = conv.initiator })
            end
            if conv.targetId then
                HTNBridge.requestIntentWrite(conv.targetId, "waitWrapUp", true, { actor = conv.target })
            end

            for _, id in ipairs({ conv.initiatorId, conv.targetId }) do
                local actor = HTNBridge.resolveActorHandle(nil, id)
                if actor and not Block.isBlocked(id) then
                    actor:sendEvent("PC_StopVoice")
                    actor:sendEvent("PC_HTNIntentDirty", {})
                end
            end




            ConversationManager.endConversation(conv, { instant = true, waitResolved = (reason == "wait") })
        end
        if count > 0 then
            PCLog.debug("[ConversationManager] wrapUpInstant done: %d conversation(s)", count)
        end
        return count
    end





    function ConversationManager.forceEndForNpcId(npcId, npc, reason, opts)
        if not npcId then return end
        local conv = S.activeConversations[npcId]
        if conv and (not opts or not opts.sessionId or opts.sessionId == conv.sessionId) then
            local label = C.isActorValid(npc) and npc.recordId or tostring(npcId)
            PCLog.debug("[ConversationManager] Force-ending conversation for %s (%s)", label,
                tostring(reason or "cleanup"))
            local skipReturnIds = nil
            if reason == "eviction" or reason == "schedule_eviction" or reason == "sequence_admission"
                or reason == "seat_eviction" or reason == "compatibility_takeover" or reason == "follower_takeover"
                or reason == "external_ai_takeover" or reason == "journey_departure" then




                skipReturnIds = { [npcId] = true }
            end
            if opts and opts.skipReturnIds then
                local merged = {}
                if skipReturnIds then
                    for id in pairs(skipReturnIds) do merged[id] = true end
                end
                for id in pairs(opts.skipReturnIds) do merged[id] = true end
                skipReturnIds = merged
            end
            ConversationManager.endConversation(conv, {
                skipActorEvents = reason == "disabled"
                    or reason == "stale_handle",
                clearIntents = reason == "disabled",
                skipReturnIds = skipReturnIds,
            })
        end
    end
end
