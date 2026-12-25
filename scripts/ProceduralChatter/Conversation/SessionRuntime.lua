

return function(ConversationManager, C, S)
    local core = C.core
    local NPCState = C.NPCState
    local PCIntentStore = C.PCIntentStore
    local PCLog = C.PCLog

    local UPDATE_INTERVAL = 0.25

    function ConversationManager.update(dt)
        if not S.conversationsEnabled then
            ConversationManager.cancelAll("disabled")
            return
        end

        if next(S.activeSessions) == nil then return end
        S.updateAccum = (S.updateAccum or 0) + dt
        if S.updateAccum < UPDATE_INTERVAL then return end
        S.updateAccum = 0



        local now = core.getSimulationTime()




        local loadedActorIds = nil
        local function isActorLoaded(actor)
            if not actor then return false end
            if not loadedActorIds then
                loadedActorIds = {}
                local nearby = require('openmw.nearby')
                for _, loaded in ipairs(nearby.actors) do
                    loadedActorIds[loaded.id] = true
                end
            end
            return loadedActorIds[actor.id] == true
        end
        for _, conv in pairs(S.activeSessions) do
            if not C.refreshParticipants(conv) then goto continue end


            local isValidInit = conv.initiator and conv.initiator:isValid()
            local isValidTarget = conv.target and conv.target:isValid()
            local initLoaded = isValidInit and isActorLoaded(conv.initiator)
            local targetLoaded = isValidTarget and isActorLoaded(conv.target)

            local initEnabled = C.isActorEnabled(conv.initiator)
            local targetEnabled = C.isActorEnabled(conv.target)
            local initRelocating = isValidInit and C.isRelocating(conv.initiator)
            local targetRelocating = isValidTarget and C.isRelocating(conv.target)
            local initHostile = NPCState.isHostile(conv.initiatorId)
            local targetHostile = NPCState.isHostile(conv.targetId)

            if not isValidInit or not isValidTarget or not initLoaded or not targetLoaded
                or not initEnabled or not targetEnabled
                or initRelocating or targetRelocating
                or initHostile or targetHostile then
                PCLog.warn(
                    "[ProceduralChatter] Safety check failed: initiator valid=%s loaded=%s enabled=%s relocating=%s hostile=%s, target valid=%s loaded=%s relocating=%s hostile=%s. Cleaning up stale conversation.",
                    tostring(isValidInit), tostring(initLoaded), tostring(initEnabled), tostring(initRelocating), tostring(initHostile),
                    tostring(isValidTarget), tostring(targetLoaded), tostring(targetRelocating), tostring(targetHostile))
                local skipReturnIds = {}
                if initHostile then skipReturnIds[conv.initiatorId] = true end
                if targetHostile then skipReturnIds[conv.targetId] = true end
                ConversationManager.endConversation(conv, { skipReturnIds = skipReturnIds })
                goto continue
            end







            if conv.sessionId then
                local storedInit = PCIntentStore.getKey(conv.initiatorId, "convPartner")
                local storedTarget = PCIntentStore.getKey(conv.targetId, "convPartner")
                local foreignOwner = C.isForeignLiveConversationOwner(storedInit, conv.sessionId, now)
                    or C.isForeignLiveConversationOwner(storedTarget, conv.sessionId, now)
                if foreignOwner then
                    conv.ownershipConflictTicks = (conv.ownershipConflictTicks or 0) + 1
                    if conv.ownershipConflictTicks >= 2 then
                        PCLog.warn("[ConversationManager] Session %s lost intent ownership (stored=%s/%s); abandoning.",
                            tostring(conv.sessionId),
                            tostring(storedInit and storedInit.sessionId),
                            tostring(storedTarget and storedTarget.sessionId))
                        ConversationManager.endConversation(conv, { abandon = true })
                        goto continue
                    end
                else
                    conv.ownershipConflictTicks = 0
                end
            end

            C.sendConversationHeartbeat(conv, false)


            if conv.state == "Moving" and now - conv.startTime >= 45 then
                PCLog.warn("[ConversationManager] Session %s approach timed out; ending.", tostring(conv.sessionId))
                ConversationManager.endConversation(conv)
                goto continue
            end


            if conv.currentLineId and not conv.lineFinishedReceived and conv.lineExpiry and now >= conv.lineExpiry then



                PCLog.warn("[ConversationManager] Line '%s' timed out; advancing.", tostring(conv.currentLineId))
                C.advanceLine(conv, "line_timeout")
            end

            ::continue::
        end
    end
end
