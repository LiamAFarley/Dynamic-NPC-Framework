


local world = require('openmw.world')
local core = require('openmw.core')
local types = require('openmw.types')
local Wait = require('scripts.ProceduralChatter.Shared.WaitRuntime')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Identity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local SequenceRunQuery = require('scripts.ProceduralChatter.Sequences.SequenceRunQuery')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Cleanup = {}
local token, pending, restores, finishRequest, finalizer
local NO_RESTORES = {}
local NEW_OWNER_KEYS = { 'assignedBed', 'wakeRequest', 'assignedSeat', 'hostile',
    'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk', 'pendingExteriorTravel',
    'journeyWalk', 'sequenceAction', 'seatedSequence', 'convPartner', 'leanHold' }



function Cleanup.begin(ev, warm)
    if token == ev.token then return end


    token, pending, finishRequest, finalizer = ev.token, {}, nil, nil
    restores = restores or {}
    Wait.begin(token)
    local player = world.players[1]

    if player then require('scripts.ProceduralChatter.Spatial.RoomView').preparePlayerCell(player.cell, "wait") end
    require('scripts.ProceduralChatter.Managers.WaitWrapUp').wrapUpInstantForWait()
    for _, npc in ipairs(world.activeActors) do
        if player and types.NPC.objectIsInstance(npc) and npc.id ~= player.id
            and player.cell:isInSameSpace(npc)
            and not Block.isBlocked(npc.id) and not NPCState.isHostile(npc.id) then
            local intent = Intents.get(npc.id)
            if intent.waitWrapUp or intent.convReturn or intent.sequenceReturn then
                pending[npc.id] = true
                if intent.convReturn then
                    local cr = Intents.getKey(npc.id, 'convReturn')
                    cr.waitResolved, cr.waitToken = true, token
                    Intents.set(npc.id, 'convReturn', cr)
                end
                if intent.sequenceReturn then
                    local sr = Intents.getKey(npc.id, 'sequenceReturn')
                    sr.waitResolved, sr.waitToken = true, token
                    Intents.set(npc.id, 'sequenceReturn', sr)
                end
                Intents.set(npc.id, 'waitWrapUp', { waitToken = token })
                npc:sendEvent('PC_HTNIntentDirty', { reason = 'wait_cleanup' })
            end
        end
    end
    if warm and player then require('scripts.ProceduralChatter.Chooser.Chooser').warmInterior(player.cell) end
    PCLog.debug('[WaitCleanup] begin token=%s', tostring(token))
end




function Cleanup.releaseEnded()
    local player = world.players[1]
    if not player then return end
    local Director = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
    local playerCell = Identity.normalizeCellKey(player.cell)
    for _, npc in ipairs(world.activeActors) do
        if types.NPC.objectIsInstance(npc) and npc.id ~= player.id
            and Identity.normalizeCellKey(npc.cell) == playerCell
            and not Block.isBlocked(npc.id) and not NPCState.isHostile(npc.id) then
            Director.releaseEndedForWait(npc)
        end
    end
end




function Cleanup.deferWanderRestore(npcId)
    restores = restores or {}
    restores[npcId] = restores[npcId] or { restoreWander = true }
    Wait.holdActor(npcId, true)
end




function Cleanup.dropReturn(npcId)
    local row = restores and restores[npcId]
    if not (row and row.key) then return end
    restores[npcId] = nil
    Wait.holdActor(npcId, false)
    PCLog.debug('[WaitCleanup] dropped deferred %s npc=%s (schedule owns)', tostring(row.key), tostring(npcId))
end

function Cleanup.onActivityCommitted(ev)
    if not ev or ev.waitToken ~= token then return end
    PCLog.debug('[WaitCleanup] activity ack npc=%s token=%s finishing=%s', tostring(ev.npcId), tostring(token), tostring(finishRequest ~= nil))
    if ev.restoreWander then Cleanup.deferWanderRestore(ev.npcId) end
end


function Cleanup.deferReturn(ev, value)
    if not ev.deferWaitRestore or ev.waitToken ~= token or not value then return end
    restores[ev.npcId] = { key = ev.key, value = value }
    if ev.waitAnchor then restores[ev.npcId].value.waitAnchor = ev.waitAnchor end
    Wait.holdActor(ev.npcId, true)
    PCLog.debug('[WaitCleanup] return ack npc=%s key=%s token=%s finishing=%s', tostring(ev.npcId), tostring(ev.key), tostring(token), tostring(finishRequest ~= nil))
end

function Cleanup.finish(ev, callback)
    if not token or token ~= ev.token then Cleanup.begin(ev) end

    Cleanup.releaseEnded()
    finishRequest, finalizer = ev, callback
    Cleanup.tick()
end

function Cleanup.tick()
    if pending then
        for id in pairs(pending) do
            local actor = Utils.resolveActorHandle(nil, id)
            local intent = Intents.get(id)
            if not actor or Block.isBlocked(id) or NPCState.isHostile(id)
                or not (intent.waitWrapUp or intent.convReturn or intent.sequenceReturn) then
                pending[id] = nil
            end
        end
    end
    if finishRequest and next(pending) == nil then
        local ev, callback = finishRequest, finalizer
        finishRequest, finalizer = nil, nil


        Wait.finish()
        callback(ev)


        require('scripts.ProceduralChatter.Chooser.Endings').everyone("wait")
        PCLog.debug('[WaitCleanup] final reconcile token=%s', tostring(token))
    end
    if Wait.isHolding() then return end
    for id, row in pairs(restores or NO_RESTORES) do
        local actor = Utils.resolveActorHandle(nil, id)
        local intent = Intents.get(id)

        local owned = Block.isBlocked(id) or NPCState.isHostile(id) or SequenceRunQuery.playsIn(id)
        for _, key in ipairs(NEW_OWNER_KEYS) do owned = owned or intent[key] ~= nil end
        if not actor or owned then
            restores[id] = nil
            Wait.holdActor(id, false)
        elseif not require('scripts.ProceduralChatter.Sleep.BedQuestion').waiting(id)
            and not intent.waitWrapUp and not intent.convReturn and not intent.sequenceReturn then
            restores[id] = nil
            if row.key then
                row.value.waitToken = nil
                row.value.waitResolved = true
                if row.key == 'convReturn' then row.value.timestamp = core.getSimulationTime()
                else row.value.createdAt = core.getSimulationTime() end
                Intents.set(id, row.key, row.value)
                actor:sendEvent('PC_HTNIntentDirty', { reason = 'wait_return_restore' })
            else
                actor:sendEvent('PC_HTNActivityCleanupCommitted', { restoreWander = true })
            end
            Wait.holdActor(id, false)
        end
    end
end

function Cleanup.resetRuntimeState()
    token, pending, restores, finishRequest, finalizer = nil, {}, {}, nil, nil
    Wait.resetRuntimeState()
end
return Cleanup
