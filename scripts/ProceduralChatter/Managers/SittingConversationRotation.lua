

local util = require('openmw.util')
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")

local SittingConversationRotation = {}

function SittingConversationRotation.onConversationRotate(ev)
    if not ev or not ev.npc then return end
    local targetAngle = ev.yaw
    if not targetAngle and ev.position then
        local delta = ev.position - ev.npc.position
        targetAngle = math.atan2(delta.x, delta.y)
    end
    if targetAngle then


        local seat = PCIntentStore.getKey(ev.npc.id, "assignedSeat")
        if seat then
            seat.conversationAngle = targetAngle
            seat.conversationSessionId = ev.sessionId
            PCIntentStore.setSilent(ev.npc.id, "assignedSeat", seat)
        end
    end
end

function SittingConversationRotation.onConversationReset(ev)
    if not ev or not ev.npc then return end
    if SittingState.conversationOverrides[ev.npc.id] then
        SittingState.conversationOverrides[ev.npc.id] = nil
        print(string.format("[SittingGlobal] Cleared Override Angle for %s", ev.npc.recordId))
    end

    local seat = PCIntentStore.getKey(ev.npc.id, "assignedSeat")
    if seat and seat.conversationAngle then
        seat.conversationAngle = nil
        seat.conversationSessionId = nil
        PCIntentStore.setSilent(ev.npc.id, "assignedSeat", seat)
    end
end

function SittingConversationRotation.onRequestSeatRotate(ev)
    if not ev then return end
    local npc = ev.npc
    if not npc or not npc.id then return end

    local data = SittingState.assignedNpcs[npc.id]
    if not data then return end

    local newTarget = nil

    if ev.reset then

        newTarget = data.facingDirection
    elseif ev.targetPosition then

        local dir = (ev.targetPosition - data.position):normalize()
        newTarget = util.vector3(dir.x, dir.y, 0)
    end

    if newTarget then

        local dot = data.targetFacing:dot(newTarget)
        if dot < 0.99 then

            data.startFacing = data.currentFacing
            data.targetFacing = newTarget
            data.rotationLerpTime = 0
        end
    end
end

return SittingConversationRotation
