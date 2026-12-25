

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local SeatPose = require("scripts.ProceduralChatter.HTN.Utils.SeatPose")
local AudienceFocusLocal = require("scripts.ProceduralChatter.Local.AudienceFocus").get()
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local core = require('openmw.core')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local selfActor = require('openmw.self')
local SeatEntryPlan = require("scripts.ProceduralChatter.Local.SeatEntryPlan")
local SeatExitRunner = require("scripts.ProceduralChatter.Local.SeatExitRunner")
local SeatSleep = require("scripts.ProceduralChatter.Local.SeatSleep")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")

local SeatIdleOperator = mc.class("SeatIdleOperator", IOperator)
local DEFAULT_SIT_ANIMATION_ID = "pcdbssit5"
local AUTHORED_EXIT_DURATION = 1.0

local function sitAnimationId(data)
    return (data and data.animationId) or DEFAULT_SIT_ANIMATION_ID
end



local function attendIdles(ctx)
    local attend = ctx.intent and ctx.intent.attend
    if not (attend and attend.mode == "sit" and type(attend.seatedIdles) == "table") then return nil end
    return #attend.seatedIdles > 0 and attend.seatedIdles or nil
end

local function playAttendIdle(idle)
    I.AnimationController.playBlendedAnimation(idle.animation, {
        loops = 999,
        forceLoop = true,
        priority = anim.PRIORITY.Scripted,
        blendMask = idle.mask,
        blendDuration = 0.3,
    })
end

local function pickAttendIdle(idles, previous)
    local total = 0
    for _, idle in ipairs(idles) do
        if #idles == 1 or idle.animation ~= previous then total = total + (tonumber(idle.weight) or 1) end
    end
    local roll = math.random() * total
    for _, idle in ipairs(idles) do
        if #idles == 1 or idle.animation ~= previous then
            roll = roll - (tonumber(idle.weight) or 1)
            if roll <= 0 then return idle end
        end
    end
    return idles[#idles]
end

function SeatIdleOperator:_stopAttendIdle()
    if self.attendIdle then
        anim.cancel(selfActor, self.attendIdle.animation)
        self.attendIdle = nil
    end
end

function SeatIdleOperator:_updateAttendIdle(ctx, busy)
    local idles = attendIdles(ctx)
    local now = core.getSimulationTime()
    if not idles or busy or AudienceFocusLocal.isReacting(now) then
        if not idles then
            self:_stopAttendIdle()
        elseif self.attendIdle and anim.isPlaying(ctx.npc, self.attendIdle.animation) then
            anim.cancel(selfActor, self.attendIdle.animation)
        end
        return
    end
    local current = self.attendIdle
    if current and now < current.untilTime then
        if not anim.isPlaying(ctx.npc, current.animation) then playAttendIdle(current) end
        return
    end
    if current then anim.cancel(selfActor, current.animation) end
    local idle = pickAttendIdle(idles, current and current.animation)
    self.attendIdle = { animation = idle.animation, mask = tonumber(idle.mask) or 14,
        untilTime = now + (tonumber(idle.duration) or 8) }
    playAttendIdle(self.attendIdle)
end

local function cancelMovementPackages()
    ai.removePackages("Travel")
    ai.removePackages("Wander")
end

function SeatIdleOperator:_cleanup(ctx)
    self:_stopAttendIdle()
    SeatSleep.stop()
    if self.cleaned then return end


    if ctx.intent and ctx.intent.assignedSeat then
        return
    end




    local npcState = NPCState.get(ctx.npc.id)
    if npcState == "conversation" or npcState == "pending_conversation" then
        return
    end
    if ctx.intent and ctx.intent.convPartner then
        return
    end
    self.cleaned = true
    AudienceFocusLocal.clear()
    local data = ctx.intent and ctx.intent.assignedSeat
    local animationId = sitAnimationId(data)
    anim.cancel(selfActor, animationId)



    local label = NPCState.get(ctx.npc.id)
    if label ~= "pending_sleep" and label ~= "sleeping" then
        core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "idle" })
    end
    ctx.intent.assignedSeat = nil
    if ctx.WorldState then
        ctx.WorldState[WS.HasAssignedSeat] = 0
    end
    core.sendGlobalEvent("PC_HTNIntentCompleted", {
        npcId = ctx.npc.id,
        key = "assignedSeat",
        reason = "stood_up",
    })
end

function SeatIdleOperator:Start(ctx)
    cancelMovementPackages()
    local data = ctx.intent.assignedSeat
    if not data then return ETaskStatus.Failure end
    self.cleaned = false
    self.lastSeatData = data
    self.teleportFailed = false
    local animationId = sitAnimationId(data)



    AudienceFocusLocal.requestIfMissing()

    SeatEntryPlan.syncIdle(ctx.npc, data)
    local alreadyPlaying = anim.isPlaying(ctx.npc, animationId)
    if not alreadyPlaying then
        I.AnimationController.playBlendedAnimation(animationId, {
            loops = 999,
            forceLoop = true,
            priority = anim.PRIORITY.Movement,
            blendDuration = 0,
        })
    end




    local initialAngle = SeatPose.continuingAngle(ctx.npc.id, data)
    local cp = ctx.intent and ctx.intent.convPartner



    local rewrite = data.teleport ~= nil
    data.teleport = nil
    if cp and data.conversationAngle then
        initialAngle = data.conversationAngle
    elseif data.conversationAngle then
        data.conversationAngle = nil
        data.conversationSessionId = nil
        rewrite = true
    end
    if rewrite then
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = ctx.npc.id,
            key = "assignedSeat",
            value = data,
            silent = true,
        })
    end
    self.visualAngle = initialAngle
    core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = "sitting" })
    return ETaskStatus.Continue
end

local function resolveSeatedTargetAngle(op, ctx, data, visualAngle)
    local cp = ctx.intent and ctx.intent.convPartner
    if cp and cp.partnerId then
        local partner = op.convPartner
        if op.convPartnerId ~= cp.partnerId or not (partner and Utils.isObjValid(partner)) then
            partner = Utils.resolveActorById(cp.partnerId)
            op.convPartner, op.convPartnerId = partner, cp.partnerId
        end
        if partner then
            local delta = partner.position - ctx.npc.position
            local partnerAngle = math.atan2(delta.x, delta.y)
            local targetAngle = SeatPose.capConversationAngle(data, partnerAngle, cp.rotationMode)
            if data.conversationSessionId ~= cp.sessionId
                or not data.conversationAngle
                or not SeatPose.angleNear(data.conversationAngle, targetAngle, 0.08) then
                data.conversationAngle = targetAngle
                data.conversationSessionId = cp.sessionId
                core.sendGlobalEvent("PC_ConversationRotate", {
                    npc = ctx.npc,
                    target = partner,
                    position = partner.position,
                    yaw = targetAngle,
                    sessionId = cp.sessionId,
                })
            end
            return targetAngle
        end
    end



    local audienceAngle = AudienceFocusLocal.resolveAngle(ctx, data, core.getSimulationTime())

    if audienceAngle and not (data.tableTop and SequenceRunQuery.playsIn(selfActor.id)) then
        return audienceAngle
    end

    return SeatPose.getVisualBaseYaw(data)
end
function SeatIdleOperator:UpdateVisuals(ctx, dt)
    selfActor.controls.yawChange = 0



    local data = ctx.intent.assignedSeat
    if not data or SeatExitRunner.isActive() then SeatSleep.stop(); return end
    self.lastSeatData = data
    if data.authoredTrackToken and data.exitRequested then
        if not self.authoredExit or self.authoredExit.token ~= data.exitRequestToken then
            self.authoredExit = {
                token = data.exitRequestToken,
                from = ctx.npc.position,
                yaw = self.visualAngle or SeatPose.getVisualBaseYaw(data),
                elapsed = 0,
            }
            anim.cancel(selfActor, sitAnimationId(data))
        end
        if self.authoredExit.sent then return end
        local exit = self.authoredExit
        exit.elapsed = math.min(AUTHORED_EXIT_DURATION, exit.elapsed + dt)
        local t = exit.elapsed / AUTHORED_EXIT_DURATION
        local target = data.exitPos
        local pos = {
            x = exit.from.x + (target.x - exit.from.x) * t,
            y = exit.from.y + (target.y - exit.from.y) * t,
            z = exit.from.z + (target.z - exit.from.z) * t,
        }
        local targetYaw = data.exitYaw or data.finalYaw or exit.yaw
        local delta = (targetYaw - exit.yaw + math.pi) % (2 * math.pi) - math.pi
        core.sendGlobalEvent("PC_HTNSeatPose", {
            npcId = ctx.npc.id, position = pos,
            yaw = exit.yaw + delta * t, reason = "exit_lerp", token = exit.token,
        })
        if t >= 1 then
            exit.sent = true
            core.sendGlobalEvent("PC_AuthoredSeatExitComplete", {
                npcId = ctx.npc.id, trackToken = data.authoredTrackToken, requestToken = exit.token,
            })
        end
        return
    end
    self.authoredExit = nil
    local animationId = sitAnimationId(data)

    local isPlaying = anim.isPlaying(ctx.npc, animationId)
    if not isPlaying then
        SeatEntryPlan.syncIdle(ctx.npc, data)
        I.AnimationController.playBlendedAnimation(animationId, {
            loops = 999,
            forceLoop = true,
            priority = anim.PRIORITY.Movement,
            blendDuration = 0,
        })
    end

    local cp = ctx.intent and ctx.intent.convPartner
    self:_updateAttendIdle(ctx, cp ~= nil)
    SeatSleep.update(ctx.npc, data, cp ~= nil)
    local targetAngle = resolveSeatedTargetAngle(self, ctx, data, self.visualAngle)
    self.visualAngle = SeatPose.lerpAngle(self.visualAngle, targetAngle, math.min(1.0, dt * 2.0))


    if data.conversationAngle and not cp then
        local baseYaw = SeatPose.getVisualBaseYaw(data)
        if SeatPose.angleNear(self.visualAngle, baseYaw, 0.08) then
            self.visualAngle = baseYaw
            data.conversationAngle = nil
            data.conversationSessionId = nil
            core.sendGlobalEvent("PC_HTNIntentWrite", {
                npcId = ctx.npc.id,
                key = "assignedSeat",
                value = data,
                silent = true,
            })
        end
    end

    SeatPose.sendSeatedPose(ctx.npc.id, data, self.visualAngle, cp and "conversation" or "idle")
end

function SeatIdleOperator:Update(ctx)
    if not ctx.intent.assignedSeat then


        self:_cleanup(ctx)
        return ETaskStatus.Success
    end
    return ETaskStatus.Continue
end

function SeatIdleOperator:Stop(ctx)
    self:_cleanup(ctx)
end

function SeatIdleOperator:Abort(ctx)
    self:_cleanup(ctx)
end

return SeatIdleOperator
