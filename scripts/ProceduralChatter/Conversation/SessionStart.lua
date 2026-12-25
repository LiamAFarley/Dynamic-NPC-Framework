

return function(ConversationManager, C, S)
    local Block = C.Block
    local core = C.core
    local types = C.types
    local Library = C.Library
    local PCIntentStore = C.PCIntentStore
    local HTNBridge = C.HTNBridge
    local LineResolver = C.LineResolver
    local SeatingRules = C.SeatingRules
    local ActorClassifier = C.ActorClassifier
    local MovementRules = C.MovementRules
    local LibraryQuery = C.LibraryQuery
    local PCLog = C.PCLog
    local ConversationDistance = C.ConversationDistance
    local ScheduleConfig = C.ScheduleConfig

    local executeConversationStart


    function ConversationManager.startConversation(initiator, target, stopDistance, opts)
        if not S.conversationsEnabled then return false end
        if S.dialogueMenuActive then return false end
        if not C.isActorValid(initiator) or not C.isActorValid(target) then return false end
        if initiator.id == target.id then return false end
        if S.activeConversations[initiator.id] or S.activeConversations[target.id] then return false end
        if Block.isBlocked(initiator.id) or Block.isBlocked(target.id) then return false end
        opts = opts or {}


        if C.isCellBlacklistedForConversation(initiator) or C.isCellBlacklistedForConversation(target) then
            PCLog.warn("[ConversationManager] BLOCKED: initiator=%s target=%s (conversation-blacklisted cell)",
                initiator.recordId, target.recordId)
            return false
        end

        local initiatorSnap = C.resolveActorConversationSnapshot(initiator)
        local targetSnap = C.resolveActorConversationSnapshot(target)
        local initiatorPolicy = initiatorSnap.policy
        local targetPolicy = targetSnap.policy
        if (initiatorPolicy and initiatorPolicy.enabled == false) or (targetPolicy and targetPolicy.enabled == false) then
            PCLog.warn("[ConversationManager] BLOCKED: initiator=%s target=%s (profile disabled conversation)",
                initiator.recordId, target.recordId)
            return false
        end


        if not C.canStartConversation(initiator, initiatorSnap) or not C.canStartConversation(target, targetSnap) then
            PCLog.warn("[ConversationManager] BLOCKED: initiator=%s target=%s (cannot converse)",
                initiator.recordId, target.recordId)
            return false
        end
        if C.isSeatingInProgress(initiator) or C.isSeatingInProgress(target) then
            PCLog.warn("[ConversationManager] BLOCKED: initiator=%s target=%s (seating in progress)",
                initiator.recordId, target.recordId)
            return false
        end
        local walkBanned = {
            [initiator.id] = ActorClassifier.isWalkBlacklisted(initiator, initiatorPolicy),
            [target.id] = ActorClassifier.isWalkBlacklisted(target, targetPolicy),
        }
        local forceStatic = opts.forceStatic == true or (walkBanned[initiator.id] and walkBanned[target.id])
        if forceStatic then stopDistance = nil end





        local guardNow = core.getSimulationTime()
        for _, guardActor in ipairs({ initiator, target }) do
            local foreign = PCIntentStore.getKey(guardActor.id, "convPartner")
            if foreign and foreign.sessionId
                and not (foreign.lineExpiry and guardNow >= foreign.lineExpiry) then
                PCLog.warn("[ConversationManager] BLOCKED: %s already owns conversation session %s",
                    tostring(guardActor.recordId), tostring(foreign.sessionId))
                return false
            end
        end



        local guardInvolved = ActorClassifier.isGuardActor(initiator) or ActorClassifier.isGuardActor(target)
        local selectedSmallTalk = LibraryQuery.findBestSnippet(initiator, target, "SmallTalk", {}, true)


        if guardInvolved and not selectedSmallTalk then
            selectedSmallTalk = LibraryQuery.findBestSnippet(target, initiator, "SmallTalk", {}, true)
            if selectedSmallTalk then
                initiator, target = target, initiator
                initiatorPolicy, targetPolicy = targetPolicy, initiatorPolicy
            end
        end
        local hasGuardSpecificConv = guardInvolved and selectedSmallTalk ~= nil
        if guardInvolved and not hasGuardSpecificConv then
            PCLog.warn("[ConversationManager] BLOCKED: initiator=%s target=%s (guard pair has no compatible dialogue)",
                initiator.recordId, target.recordId)
            return false
        end


        local conv = {
            initiator = initiator,
            target = target,
            initiatorId = initiator.id,
            targetId = target.id,
            initiatorRecordId = initiator.recordId,
            targetRecordId = target.recordId,
            sessionId = C.generateSessionId(),
            state = "Moving",
            snippet = nil,
            chunk = nil,
            startTime = core.getSimulationTime(),
            usedSnippets = {},
            stepIndex = 0,
            flow = nil,
            seatedConversationMovers = nil,
            approachComplete = {},
            currentLine = nil,
            currentLineId = nil,
            lineFinishedReceived = false,
            lineExpiry = nil,
            lineCounter = 0,
            walkBanned = walkBanned,
            conversationPolicy = {
                initiator = initiatorPolicy,
                target = targetPolicy,
            },
        }




        conv.snippet = selectedSmallTalk
        conv.preselectedSmallTalk = conv.snippet
        if guardInvolved and not conv.snippet then
            PCLog.warn("[ConversationManager] BLOCKED: initiator=%s target=%s (no guard-specific dialogue)",
                initiator.recordId, target.recordId)
            return false
        end



        if conv.snippet and conv.snippet.initiator then
            local expected = string.lower(tostring(conv.snippet.initiator))
            local actual = string.lower(initiator.recordId or "")
            if expected ~= actual then

                local temp = initiator
                initiator = target
                target = temp
                conv.initiator = initiator
                conv.target = target
                conv.initiatorId = initiator.id
                conv.targetId = target.id
                conv.initiatorRecordId = initiator.recordId
                conv.targetRecordId = target.recordId
                conv.conversationPolicy.initiator, conv.conversationPolicy.target =
                    conv.conversationPolicy.target, conv.conversationPolicy.initiator
                PCLog.debug("[ProceduralChatter] Unique conversation: swapped initiator to %s", initiator.recordId)
            end
        end



        local isUniqueConv = false
        if conv.snippet and conv.snippet.id and Library.UniqueConversations then
            local sId = string.lower(initiator.recordId or "")
            local lId = string.lower(target.recordId or "")
            if (Library.UniqueConversations[sId] and Library.UniqueConversations[sId][lId] == conv.snippet.id)
                or (Library.UniqueConversations[lId] and Library.UniqueConversations[lId][sId] == conv.snippet.id) then
                isUniqueConv = true
            end
        end

        if isUniqueConv or guardInvolved then
            conv.flow = { "SmallTalk" }
            if isUniqueConv then
                PCLog.debug("[ProceduralChatter] Selected Flow: UniqueExchange (self-contained)")
            else
                PCLog.debug("[ProceduralChatter] Selected Flow: GuardExchange (self-contained)")
            end
        else
            local availableFlows = {}
            for bind, flow in pairs(Library.Flows) do
                table.insert(availableFlows, flow)
            end
            if #availableFlows > 0 then
                conv.flow = availableFlows[math.random(#availableFlows)]
                PCLog.debug("[ProceduralChatter] Selected Flow: %s", tostring(conv.flow))
            else
                PCLog.warn("[ProceduralChatter] No flows found in Library! Fallback to Greeting only.")
                conv.flow = { "Greeting", "Goodbye" }
            end
        end
        conv.stepIndex = 0



        local bothSitting = SeatingRules.actorLooksSitting(initiator) and SeatingRules.actorLooksSitting(target)
        if bothSitting then
            local sitDist = ConversationDistance.between(initiator.position, target.position)
            local staticDistance = opts.staticDistance or ScheduleConfig.CONVERSATION_STATIC_ARRIVAL_DIST
            if (not stopDistance or stopDistance <= 0) and sitDist >= staticDistance then
                if opts.allowSeatedMover and not forceStatic then
                    stopDistance = ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST
                else
                    PCLog.warn("[ConversationManager] BLOCKED: seated static conversation too far (%s <-> %s dist=%.1f)",
                        initiator.recordId, target.recordId, sitDist)
                    return false
                end
            end
        end


        if stopDistance and stopDistance > 0 then
            local preSit1 = SeatingRules.actorLooksSitting(initiator)
            local preSit2 = SeatingRules.actorLooksSitting(target)
            local preDist = ConversationDistance.between(initiator.position, target.position)
            if preSit1 and preSit2 then
                if not opts.allowSeatedMover and preDist >= 800 then
                    PCLog.warn("[ProceduralChatter] Sitting Logic: Too Far to chat.")
                    return false
                end
            end
        end

        if (not stopDistance or stopDistance <= 0)
            and ConversationDistance.between(initiator.position, target.position)
                >= (opts.staticDistance or ScheduleConfig.CONVERSATION_STATIC_ARRIVAL_DIST) then
            return false
        end
        conv.stopDistance = stopDistance
        conv.opts = opts

        S.activeConversations[initiator.id] = conv
        S.activeConversations[target.id] = conv
        S.activeSessions[conv.sessionId] = conv




        core.sendGlobalEvent("PC_SetBusy", { npc = initiator, busy = true })
        core.sendGlobalEvent("PC_SetBusy", { npc = target, busy = true })


        for _, participant in ipairs({ initiator, target }) do
            local sr = PCIntentStore.getKey(participant.id, "sequenceReturn")
            if type(sr) == "table" and type(sr.seatReturn) == "table" then
                core.sendGlobalEvent("PC_SeatHoldRelease", {
                    npcId = participant.id,
                    reason = "conversation_preempt",
                    runId = sr.seatReturn.runId,
                })
            end
        end
        HTNBridge.requestIntentWrite(initiator.id, "sequenceReturn", nil, { actor = initiator })
        HTNBridge.requestIntentWrite(target.id, "sequenceReturn", nil, { actor = target })
        initiator:sendEvent("PC_HTNIntentDirty", {})
        target:sendEvent("PC_HTNIntentDirty", {})




        core.sendGlobalEvent("PC_StateChanged", { npcId = initiator.id, state = "conversation" })
        core.sendGlobalEvent("PC_StateChanged", { npcId = target.id, state = "conversation" })
        PCLog.info("[ConversationManager] Session %s registered; publishing convPartner intents.",
            tostring(conv.sessionId))
        executeConversationStart(conv)

        return S.activeSessions[conv.sessionId] ~= nil
    end

    executeConversationStart = function(conv)
        local initiator = conv.initiator
        local target = conv.target
        local opts = conv.opts or {}

        if conv.stopDistance and conv.stopDistance > 0 then
            if PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4) then
                PCLog.debug("[ProceduralChatter] Starting Walking Conversation: %s -> %s",
                    types.NPC.record(initiator).name, types.NPC.record(target).name)
            end
        else
            if PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4) then
                PCLog.debug("[ProceduralChatter] Starting Static Conversation: %s <-> %s",
                    types.NPC.record(initiator).name, types.NPC.record(target).name)
            end
        end

        if PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4) then
            local function dumpActor(actor, label)
                local rec = types.NPC.record(actor)
                PCLog.debug("[ProceduralChatter] START %s: ID='%s', Class='%s'", label, actor.recordId, rec.class)
            end
            dumpActor(initiator, "Initiator")
            dumpActor(target, "Target")
        end

        local movement = MovementRules.computeMovementRules(conv, ConversationManager.ServiceNPCsStatic)
        if not MovementRules.writeConvPartnerIntent(conv, movement) then
            PCLog.warn("[ConversationManager] Session %s failed to publish convPartner intents.",
                tostring(conv.sessionId))
            ConversationManager.endConversation(conv)
            return
        end

        conv.state = "Moving"
        C.sendConversationHeartbeat(conv, true)




        if movement.initiator.isStatic and not PCIntentStore.getKey(conv.initiatorId, "leanHold") then
            C.onApproachCompleteInternal(conv, conv.initiatorId)
        end
        if movement.target.isStatic and not PCIntentStore.getKey(conv.targetId, "leanHold") then
            C.onApproachCompleteInternal(conv, conv.targetId)
        end
    end
end
