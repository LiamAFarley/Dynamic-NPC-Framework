







local NPCState = require("scripts.ProceduralChatter.State.NPCState")

local Posture = {}

function Posture.hasSeatIntent(ctx)
    return ctx and ctx.intent and ctx.intent.assignedSeat ~= nil
end

function Posture.hasBedIntent(ctx)
    return ctx and ctx.intent and ctx.intent.assignedBed ~= nil
end

function Posture.isSeated(ctx)
    if not ctx then return false end
    if not Posture.hasSeatIntent(ctx) then return false end


    if ctx.intent.seatedSequence ~= nil then
        return true
    end
    if ctx.npc and ctx.npc.id then
        local state = NPCState.get(ctx.npc.id)
        if state == "sitting" or state == "sequence" then return true end



        if state == "conversation" or state == "pending_conversation" then
            return true
        end
    end
    return false
end


function Posture.isLeaning(ctx)
    local hold = ctx and ctx.intent and ctx.intent.leanHold
    if not hold or hold.phase ~= "settled" then return false end
    local pose = require("scripts.ProceduralChatter.Local.LeanPose")
    return pose.isApplied(hold.token) and pose.atFeet(hold)
end


function Posture.leanStepReady(ctx)
    local action = ctx and ctx.intent and ctx.intent.sequenceAction
    local lean = action and action.payload and action.payload.lean
    if not lean then return true end
    local hold = ctx.intent.leanHold
    return hold ~= nil and hold.token == lean.token and Posture.isLeaning(ctx)
end

function Posture.isSleeping(ctx)
    if not ctx then return false end
    if ctx.npc and ctx.npc.id and NPCState.isSleeping(ctx.npc.id) then return true end
    return false
end

return Posture
