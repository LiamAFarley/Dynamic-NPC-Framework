

local Context = require("scripts.ProceduralChatter.Shared.Context")

return function(ConversationManager, C, S)
    local core = C.core
    local Blacklist = C.Blacklist
    local NPCState = C.NPCState
    local Free = C.Free
    local ActorClassifier = C.ActorClassifier
    local Requirements = C.Requirements
    local LibraryQuery = C.LibraryQuery
    local PCLog = C.PCLog
    local TimeService = C.TimeService
    local ProfileResolver = C.ProfileResolver
    local Relocator, SittingGlobal

    local function isSeatingInProgress(actor)
        if not actor or not actor.id then return false end
        if not SittingGlobal then
            SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        end
        return SittingGlobal.isSeatingInProgress(actor.id)
    end



    local function getRelocator()
        if not Context.isGlobal then return nil end
        Relocator = Relocator or require("scripts.ProceduralChatter.Schedule.Relocator")
        return Relocator
    end

    local function isActorValid(actor)
        if not actor then return false end
        return actor:isValid()
    end

    local function isActorEnabled(actor)
        if not isActorValid(actor) then return false end
        return actor.enabled == true
    end

    local function isRelocating(actor)
        if not isActorValid(actor) then return false end
        if NPCState.isInTransit(actor.id) then return true end
        local relocator = getRelocator()
        if not relocator then return false end
        if relocator.isInTransit(actor.id) then return true end
        if relocator.isQueued(actor.id) then return true end
        if relocator.isDeparting(actor.id) then return true end
        if relocator.hasPendingArrivalWalk(actor.id) then return true end
        if relocator.isFinishingArrival(actor.id) then return true end
        return false
    end


    local function releaseConversationNpcState(npcId, clearIntents, sessionId)
        if not npcId then return end
        core.sendGlobalEvent("PC_ClearConversationState", {
            npcId = npcId,
            clearIntents = clearIntents == true,
            sessionId = sessionId,
            reason = clearIntents and "disabled" or nil,
        })
    end

    local function buildProfileContext(actor)
        local cell = actor and actor.cell or nil
        local cellName = ""
        local isExterior, gridX, gridY = false, nil, nil
        if cell then
            cellName = cell.name or ""
            isExterior = cell.isExterior == true
            gridX = cell.gridX
            gridY = cell.gridY
        end
        return {
            actor = actor,
            actorRecordId = string.lower(tostring(actor and actor.recordId or "")),
            cell = cell,
            cellName = cellName,
            isExterior = isExterior,
            gridX = gridX,
            gridY = gridY,
            dayIndex = TimeService.getDayIndex(),
            hour = TimeService.getHour(),
            subsystem = "conversation",
        }
    end

    local function resolveActorConversationSnapshot(actor)
        local effective = ProfileResolver.resolve(buildProfileContext(actor))
        local policy = ProfileResolver.getConversationPolicyFromEffective(effective) or {}
        return { effective = effective, policy = policy }
    end



    local function canStartConversation(actor, snapshot)
        if not isActorValid(actor) or not isActorEnabled(actor) then return false, "invalid" end

        local free, owner = Free.check(actor)
        if not free then return false, owner end
        if isRelocating(actor) then return false, "relocating" end


        if Blacklist.isActorBlacklisted(actor, "conversation") then return false, "blacklist" end

        local snap = snapshot
        if not snap then
            snap = resolveActorConversationSnapshot(actor)
        end
        if not ProfileResolver.isSubsystemEnabledEffective(snap.effective, "conversation") then return false, "profile" end
        if snap.policy and snap.policy.enabled == false then return false, "policy" end

        return true, nil, snap
    end

    local abortIfHostile = function(conv, context)
        if not conv then return true end
        local initHostile = conv.initiatorId and NPCState.isHostile(conv.initiatorId)
        local targetHostile = conv.targetId and NPCState.isHostile(conv.targetId)
        if not initHostile and not targetHostile then return false end

        PCLog.warn(
            "[ConversationManager] Aborting %s conversation because participant became hostile (initiator=%s target=%s)",
            tostring(context or "active"), tostring(initHostile), tostring(targetHostile))
        local skipReturnIds = {}
        if initHostile and conv.initiatorId then skipReturnIds[conv.initiatorId] = true end
        if targetHostile and conv.targetId then skipReturnIds[conv.targetId] = true end
        ConversationManager.endConversation(conv, { skipReturnIds = skipReturnIds })
        return true
    end

    function ConversationManager.setDialogueMenuActive(active)
        S.dialogueMenuActive = active
    end

    function ConversationManager.canStartConversation(actor)
        return canStartConversation(actor)
    end

    function ConversationManager.consumeLastEndedWithoutPlayback()
        local ended = S.lastEndedWithoutPlayback
        S.lastEndedWithoutPlayback = nil
        return ended
    end

    local function canSendConversationCleanup(actor)
        return isActorValid(actor)
            and isActorEnabled(actor)
            and not isRelocating(actor)
            and not NPCState.isPendingSleep(actor.id)
            and not NPCState.isSleeping(actor.id)
    end


    function ConversationManager.isWalkBlacklisted(actor, policy)
        return ActorClassifier.isWalkBlacklisted(actor, policy)
    end

    function ConversationManager.checkRequirements(actor, target, reqs, debugId, forceLog)
        return Requirements.check(actor,
            target, reqs, debugId, forceLog)
    end

    local function isCellBlacklistedForConversation(actor)
        if not actor then return false end
        return Blacklist.isCellBlacklistedObj(actor.cell, "conversation")
    end
    C.isActorValid = isActorValid
    C.isActorEnabled = isActorEnabled
    C.isRelocating = isRelocating
    C.isSeatingInProgress = isSeatingInProgress
    C.resolveActorConversationSnapshot = resolveActorConversationSnapshot
    C.canStartConversation = canStartConversation
    C.abortIfHostile = abortIfHostile
    C.canSendConversationCleanup = canSendConversationCleanup
    C.isCellBlacklistedForConversation = isCellBlacklistedForConversation
    C.releaseConversationNpcState = releaseConversationNpcState
end
