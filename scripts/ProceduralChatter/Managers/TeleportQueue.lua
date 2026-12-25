




local world = require('openmw.world')

local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local TeleportQueue = {}

local pending = {}


local DRIFT_STOPPING, DRIFT_STANDING = 128, 16


local function movedSince(npc, data)
    if Utils.teleportCellString(npc.cell) ~= data.cell then return true end
    return (npc.position - data.from):length() > (data.stopMovement and DRIFT_STOPPING or DRIFT_STANDING)
end


local function apply(data)
    if data and Block.isBlocked(data.npcId or (data.npc and data.npc.id)) then return true end
    local npc = Utils.resolveActorHandle(data and data.npc, data and data.npcId)
    if not npc or not (data and data.position) then return true end



    if data.returnSessionId ~= nil then
        local intent = PCIntentStore.get(npc.id)
        local cr = intent.convReturn
        if not cr or cr.sessionId ~= data.returnSessionId
            or cr.timestamp ~= data.returnTimestamp
            or (cr.waitResolved == true) ~= (data.returnWaitResolved == true)
            or intent.hostile or intent.waitWrapUp or intent.convPartner
            or intent.assignedSeat or intent.assignedBed or intent.wakeRequest
            or intent.scheduleDeparture or intent.pendingArrivalWalk
            or intent.pendingTransitionWalk or intent.pendingExteriorTravel
            or intent.sequenceAction or intent.seatedSequence or intent.sequenceReturn
            or NPCState.isHostile(npc.id) then
            return true
        end
    end

    local ok, err = Utils.tryTeleport(npc, data.cell, data.position, {
        rotation = data.rotation,
        forceClearConversation = data.forceClearConversation,
    })
    if not ok then
        if not Utils.isTeleportInFlight(err) then
            PCLog.warn("[ActivityManager] PC_Teleport failed npc=%s reason=%s err=%s",
                tostring(npc.id), tostring(data.reason), tostring(err))
            return true
        end
        return false
    end
    return true
end

function TeleportQueue.tick(dt)
    for npcId, request in pairs(pending) do
        request.delay = request.delay - dt
        if request.delay <= 0 then
            request.attempts = request.attempts + 1
            if apply(request.data) or request.attempts >= 20 then
                pending[npcId] = nil
            else
                request.delay = 0.1
            end
        end
    end
end

function TeleportQueue.onTeleport(data)
    if data and Block.isBlocked(data.npcId or (data.npc and data.npc.id)) then return end
    local npc = Utils.resolveActorHandle(data and data.npc, data and data.npcId)
    if not npc or not (data and data.position) then return end

    local player = world.players[1]
    if player and npc.id == player.id then
        ActivityNpcUtils.dbg("PC_Teleport ignored for player")
        return
    end
    if movedSince(npc, data) then
        PCLog.debug("[TeleportQueue] request void npc=%s reason=%s: moved since it was sent",
            tostring(npc.id), tostring(data.reason))
        return
    end

    if data.stopMovement then



        data.stopMovement = false
        pending[npc.id] = { data = data, delay = 0.25, attempts = 0 }
        return
    end

    apply(data)
end

function TeleportQueue.drop(npcId)
    pending[npcId] = nil
end

function TeleportQueue.resetRuntimeState()
    pending = {}
end

return TeleportQueue
