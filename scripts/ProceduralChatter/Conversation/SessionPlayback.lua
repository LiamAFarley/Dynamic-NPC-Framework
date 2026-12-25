

return function(ConversationManager, C, S)
    local core = C.core
    local Library = C.Library
    local HTNBridge = C.HTNBridge
    local LineResolver = C.LineResolver
    local Requirements = C.Requirements
    local LibraryQuery = C.LibraryQuery
    local PCLog = C.PCLog

    local function buildConversationLineData(conv, speaker, line, lineId)
        return LineResolver.buildConversationLineData(conv, speaker, line, lineId)
    end

    local function playChunkLine(conv)
        local snippet = conv.snippet
        local chunkId = conv.chunk
        local chunk = snippet and snippet.chunks[chunkId]
        if not chunk then
            conv.chunk = nil
            conv.snippet = nil
            return nil
        end

        local speaker = (chunk.speaker == 1) and conv.initiator or conv.target
        local listener = (chunk.speaker == 1) and conv.target or conv.initiator
        local line = LibraryQuery.selectLine(chunk.lines, speaker, listener)

        if line then
            conv.snippetLinePlayed = true
            conv.lineCounter = (conv.lineCounter or 0) + 1
            local lineId = string.format("%s_%s_%d", tostring(conv.sessionId), tostring(chunkId), conv.lineCounter)

            local nextStep = line.next or chunk.next
            if nextStep ~= "End" and conv.snippet and not conv.snippet.chunks[nextStep] then
                PCLog.warn("[ConversationManager] Chunk '%s' missing in snippet '%s'. Defaulting to End.",
                    tostring(nextStep), conv.snippet.id or "Unknown")
                nextStep = "End"
            end
            if nextStep == "End" then
                conv.chunk = nil
                conv.snippet = nil
            else
                conv.chunk = nextStep
            end
            return buildConversationLineData(conv, speaker, line, lineId)
        else
            if not conv.snippetLinePlayed then





                PCLog.debug("[ConversationManager] Snippet '%s' unplayable (no available start line); skipping.",
                    tostring(snippet and snippet.id))
                conv.chunk = nil
                conv.snippet = nil
                return nil
            end
            local nextStep = chunk.next
            if nextStep and nextStep ~= "End" and conv.snippet and conv.snippet.chunks[nextStep] then
                conv.chunk = nextStep
            else
                conv.chunk = nil
                conv.snippet = nil
            end
            return nil
        end
    end

    local function refreshParticipants(conv)
        conv.initiator = C.HTNBridge.resolveActorHandle(conv.initiator, conv.initiatorId)
        conv.target = C.HTNBridge.resolveActorHandle(conv.target, conv.targetId)
        if C.isActorEnabled(conv.initiator) and C.isActorEnabled(conv.target) then return true end
        local skipReturnIds = {}
        if not C.isActorEnabled(conv.initiator) then skipReturnIds[conv.initiatorId] = true end
        if not C.isActorEnabled(conv.target) then skipReturnIds[conv.targetId] = true end
        ConversationManager.endConversation(conv, { skipReturnIds = skipReturnIds })
        return false
    end

    local function selectNextLine(conv)
        if not refreshParticipants(conv) then return nil, true end
        if C.abortIfHostile(conv, "playback") then return nil, true end

        if not conv.chunk and not conv.greetingStage and not conv.goodbyeStage then
            conv.stepIndex = conv.stepIndex + 1
            local step = conv.flow[conv.stepIndex]
            if not step then
                return nil, true
            end
            conv.state = step
        end

        if conv.state == "Greeting" then
            if not conv.greetingStage then
                local candidates = {}
                for id, g in pairs(Library.Greetings) do
                    if (g.type == "Initiator" or g.type == "Both") and Requirements.check(conv.initiator, conv.target, g.requirements) then
                        table.insert(candidates, g)
                    end
                end
                if #candidates > 0 then
                    local greeting = candidates[math.random(#candidates)]
                    conv.greetingStage = 2
                    conv.lineCounter = (conv.lineCounter or 0) + 1
                    local lineId = string.format("%s_greeting_%d", tostring(conv.sessionId), conv.lineCounter)
                    return buildConversationLineData(conv, conv.initiator, greeting, lineId), false
                else
                    conv.greetingStage = 2
                    return nil, false
                end
            elseif conv.greetingStage == 2 then
                local candidates = {}
                for id, g in pairs(Library.Greetings) do
                    if (g.type == "Responder" or g.type == "Both") and Requirements.check(conv.target, conv.initiator, g.requirements) then
                        table.insert(candidates, g)
                    end
                end
                if #candidates > 0 then
                    local greeting = candidates[math.random(#candidates)]
                    conv.greetingStage = nil
                    conv.lineCounter = (conv.lineCounter or 0) + 1
                    local lineId = string.format("%s_greeting_%d", tostring(conv.sessionId), conv.lineCounter)
                    return buildConversationLineData(conv, conv.target, greeting, lineId), false
                else
                    conv.greetingStage = nil
                    return nil, false
                end
            end
        elseif conv.state == "Rumor" or conv.state == "Rumors" or conv.state == "SmallTalk"
            or conv.state == "Tidbits" or conv.state == "Django" or conv.state == "DjangoRumors"
            or conv.state == "GenericRumors" then
            if conv.chunk then
                return playChunkLine(conv), false
            else


                if conv.state == "SmallTalk" and conv.preselectedSmallTalk then
                    conv.snippet = conv.preselectedSmallTalk
                    conv.preselectedSmallTalk = nil
                    conv.snippetLinePlayed = nil
                    if conv.snippet.id then conv.usedSnippets[conv.snippet.id] = true end
                    local _, startChunk = LibraryQuery.getSnippetStartChunk(conv.snippet)
                    conv.chunk = startChunk
                    return playChunkLine(conv), false
                end
                conv.snippet = LibraryQuery.findBestSnippet(conv.initiator, conv.target, conv.state, conv.usedSnippets, true)
                if conv.snippet then
                    conv.snippetLinePlayed = nil
                    if conv.snippet.id then conv.usedSnippets[conv.snippet.id] = true end
                    local _, startChunk = LibraryQuery.getSnippetStartChunk(conv.snippet)
                    conv.chunk = startChunk
                    return playChunkLine(conv), false
                else
                    return nil, false
                end
            end
        elseif conv.state == "Goodbye" then
            if not conv.goodbyeStage then
                local candidates = {}
                for id, g in pairs(Library.Goodbyes) do
                    if (g.type == "Initiator" or g.type == "Both") and Requirements.check(conv.initiator, conv.target, g.requirements) then
                        table.insert(candidates, g)
                    end
                end
                if #candidates > 0 then
                    local goodbye = candidates[math.random(#candidates)]
                    conv.goodbyeStage = 2
                    conv.lineCounter = (conv.lineCounter or 0) + 1
                    local lineId = string.format("%s_goodbye_%d", tostring(conv.sessionId), conv.lineCounter)
                    return buildConversationLineData(conv, conv.initiator, goodbye, lineId), false
                else
                    conv.goodbyeStage = 2
                    return nil, false
                end
            elseif conv.goodbyeStage == 2 then
                local candidates = {}
                for id, g in pairs(Library.Goodbyes) do
                    if (g.type == "Responder" or g.type == "Both") and Requirements.check(conv.target, conv.initiator, g.requirements) then
                        table.insert(candidates, g)
                    end
                end
                if #candidates > 0 then
                    local goodbye = candidates[math.random(#candidates)]
                    conv.goodbyeStage = nil
                    conv.lineCounter = (conv.lineCounter or 0) + 1
                    local lineId = string.format("%s_goodbye_%d", tostring(conv.sessionId), conv.lineCounter)
                    return buildConversationLineData(conv, conv.target, goodbye, lineId), false
                else
                    conv.goodbyeStage = nil
                    return nil, true
                end
            end
        end

        return nil, true
    end

    local function publishLine(conv, lineData)
        if not lineData then return end
        conv.currentLine = lineData
        conv.currentLineId = lineData.lineId
        conv.lineFinishedReceived = false
        conv.lineExpiry = core.getSimulationTime() + lineData.duration + 0.5

        local function writeFor(npcId, actor)
            HTNBridge.requestIntentWrite(npcId, "convPartner", {
                sessionId = conv.sessionId,
                currentLine = lineData,
                lineExpiry = conv.lineExpiry,
            }, { merge = true, actor = actor })
        end

        writeFor(conv.initiatorId, conv.initiator)
        writeFor(conv.targetId, conv.target)




        PCLog.debug("[ConversationManager] Published line '%s' speaker=%s duration=%.2f",
            tostring(lineData.lineId), tostring(lineData.speakerRole), lineData.duration)
    end

    local function advanceLine(conv, reason)
        if not conv or conv.ended then return end
        conv.currentLine = nil
        conv.currentLineId = nil
        conv.lineFinishedReceived = false
        conv.lineExpiry = nil

        local lineData, done = selectNextLine(conv)
        if done then



            PCLog.debug("[ConversationManager] End of flow. Stopping.")
            ConversationManager.endConversation(conv)
            return
        end
        if lineData then
            publishLine(conv, lineData)
        else
            advanceLine(conv, reason)
        end
    end

    local function onApproachCompleteInternal(conv, npcId)
        if not conv or not conv.sessionId then return end
        conv.approachComplete = conv.approachComplete or {}
        conv.approachComplete[npcId] = true

        local bothComplete = conv.approachComplete[conv.initiatorId] and conv.approachComplete[conv.targetId]
        if bothComplete and conv.state == "Moving" then
            PCLog.debug("[ConversationManager] Both participants approached. Starting dialogue.")
            conv.state = conv.flow[1] or "Greeting"
            advanceLine(conv, "approach_complete")
        end
    end

    function ConversationManager.onConversationApproachComplete(ev)
        if not ev or not ev.npcId or not ev.sessionId then return end
        local conv = S.activeConversations[ev.npcId]
        if not conv or conv.sessionId ~= ev.sessionId then return end
        onApproachCompleteInternal(conv, ev.npcId)
    end

    function ConversationManager.onConversationLineStarted(ev)
        local conv = S.activeConversations[ev.actorId]
        if not conv or conv.sessionId ~= ev.sessionId or conv.currentLineId ~= ev.lineId or not conv.currentLine then
            return false
        end
        local speakerId = conv.currentLine.speakerRole == "initiator" and conv.initiatorId or conv.targetId
        if speakerId ~= ev.actorId then return false end
        conv.hasPlayback = true
        return true
    end

    function ConversationManager.onConversationLineFinished(ev)
        if not ev or not ev.npcId or not ev.sessionId or not ev.lineId then return end
        local conv = S.activeConversations[ev.npcId]
        if not conv or conv.sessionId ~= ev.sessionId then return end
        if conv.currentLineId ~= ev.lineId then

            return
        end
        conv.lineFinishedReceived = true



        C.advanceLine(conv, "line_finished")
    end

    C.refreshParticipants = refreshParticipants
    C.advanceLine = advanceLine
    C.onApproachCompleteInternal = onApproachCompleteInternal
end
