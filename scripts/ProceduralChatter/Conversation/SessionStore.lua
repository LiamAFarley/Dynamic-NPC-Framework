

return function(ConversationManager, C, S)
    local core = C.core

    local function generateSessionId()
        S.sessionCounter = S.sessionCounter + 1
        return string.format("conv_%d_%d", math.floor(core.getSimulationTime() * 1000), S.sessionCounter)
    end
    local CONVERSATION_HEARTBEAT_INTERVAL = 5.0




    local function isForeignLiveConversationOwner(stored, sessionId, now)
        if not stored or not stored.sessionId then return false end
        if stored.sessionId == sessionId then return false end
        if stored.lineExpiry and now >= stored.lineExpiry then return false end
        return true
    end

    local function sendConversationHeartbeat(conv, force)
        if not conv or not conv.initiatorId or not conv.targetId then return end
        local now = core.getSimulationTime()
        if not force and conv.lastHeartbeatTime and (now - conv.lastHeartbeatTime) < CONVERSATION_HEARTBEAT_INTERVAL then
            return
        end
        conv.lastHeartbeatTime = now
        core.sendGlobalEvent("PC_ConversationHeartbeat", {
            initiatorId = conv.initiatorId,
            targetId = conv.targetId,
        })
    end
    C.sendConversationHeartbeat = sendConversationHeartbeat
    C.generateSessionId = generateSessionId
    C.isForeignLiveConversationOwner = isForeignLiveConversationOwner
end
