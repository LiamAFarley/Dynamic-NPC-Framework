

local mc = require("scripts.sb_htn.Utils.middleclass")
local IOperator = require("scripts.sb_htn.Operators.IOperator")
local ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus")
local core = require('openmw.core')
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local NPCPositioning = require("scripts.ProceduralChatter.Local.NPCPositioning")
local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
local selfActor = require("openmw.self")
local Posture = require("scripts.ProceduralChatter.HTN.Utils.Posture")
local ConversationDistance = require("scripts.ProceduralChatter.Conversation.Distance")

local ConversationReturnOperator = mc.class("ConversationReturnOperator", IOperator)

local ARRIVE_THRESHOLD = 60





local HOME_ARRIVE_THRESHOLD = 24
local HOME_SNAP_FAIL_DISTANCE = 50
local WALK_TIMEOUT = 30
local STUCK_MULT = 2
local STUCK_SECONDS = 2.5
local PROGRESS_EPSILON = 5

local function conversationDist(a, b)
    return ConversationDistance.between(a, b)
end




local function teleportHorizontalDist(a, b)
    local dx = a.x - b.x
    local dy = a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end
local function dbg(fmt, ...)
    local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
    if ScheduleConfig.DEBUG_MODE then
        print(string.format("[ConversationReturnOperator] " .. fmt, ...))
    end
end



local function hasOwnershipConflict(ctx)
    if require("scripts.ProceduralChatter.State.HTN.PCIntentStore").firstOwnerKey(ctx.intent or {}, "convReturn", "waitWrapUp") then
        return true
    end
    local npcId = ctx.npc and ctx.npc.id
    if npcId then
        local state = NPCState.get(npcId)
        if state == "hostile" or state == "sleeping" then return true end
    end
    return false
end

function ConversationReturnOperator:_succeed(ctx)
    if self.completionReported then return ETaskStatus.Success end
    if self.returnYaw ~= nil and not Posture.isSeated(ctx) then
        if not self.turn then
            self.turn = ArrivalTurn.begin(self.returnYaw)
            return ETaskStatus.Continue
        end
        if not ArrivalTurn.update(self.turn) then return ETaskStatus.Continue end
        dbg("npc=%s return turn residual=%s timeout=%s", tostring(ctx.npc.recordId),
            tostring(self.turn.yawResidualDeg), tostring(self.turn.orientationTimedOut == true))
    end
    return self:_complete(ctx)
end

function ConversationReturnOperator:UpdateVisuals(ctx, dt)
    if self.turn then ArrivalTurn.visuals(ctx, self.owner, self.turn, dt) end
end



function ConversationReturnOperator:_queueRecovery(ctx, pos, reason)
    ai.removePackages("Travel")
    ai.removePackages("Wander")
    HTNActivityBridge.clearTargetedTravel()
    ArrivalTurn.stop()
    self.teleportPos = pos
    self.teleportQueuedAt = core.getSimulationTime()
    Utils.requestTeleport(ctx.npc, ctx.npc.cell, pos, {
        stopMovement = true,
        reason = reason,
        returnSessionId = self.sessionId,
        returnTimestamp = self.owner.value.timestamp,
        returnWaitResolved = self.waitResolved == true,
    })
    return ETaskStatus.Continue
end

function ConversationReturnOperator:_complete(ctx)
    self.completionReported = true
    ArrivalTurn.stop()

    if not self.waitResolved then
        ai.removePackages("Travel")
        HTNActivityBridge.clearTargetedTravel()
    end
    HTNActivityBridge.clearPreActivityPos()

    local seated = Posture.isSeated(ctx)
    local state = seated and "sitting" or "idle"




    if self.returningHome and self.returnPos and not seated then
        local dist = conversationDist(ctx.npc.position, self.returnPos)
        dbg("npc=%s home return arrival dist=%.1f", tostring(ctx.npc.recordId), dist)
    end
    if not self.waitResolved or not hasOwnershipConflict(ctx) then
        core.sendGlobalEvent("PC_StateChanged", { npcId = ctx.npc.id, state = state })
    end




    if not seated then
        core.sendGlobalEvent("PC_ConversationReset", { npc = ctx.npc })
    end

    core.sendGlobalEvent("PC_HTNIntentCompleted", {
        npcId = ctx.npc.id,
        key = "convReturn",
        reason = "completed",
        sessionId = self.sessionId,
        returnTimestamp = self.owner.value and self.owner.value.timestamp,
        restoreWander = not self.deferWaitRestore and state == "idle" and (not self.waitResolved or self.waitTeleported == true),
        deferWaitRestore = self.deferWaitRestore,
        waitToken = self.waitToken,
        waitAnchor = self.waitAnchor,
        instant = self.instant,
    })
    return ETaskStatus.Success
end

function ConversationReturnOperator:Start(ctx)
    local cr = ctx.intent.convReturn
    if not cr then

        cr = ctx.intent.convPartner or {}
    end

    self.returnMode = cr.returnMode or "native"
    self.sessionId = cr.sessionId
    self.instant = cr.instant == true
    self.waitResolved = cr.waitResolved == true
    self.waitTeleported = false
    self.completionReported = false
    self.returnPos = nil
    self.returnYaw = nil
    self.returningHome = false
    self.turn = nil
    self.teleportPos = nil
    self.owner = ArrivalTurn.captureOwner(ctx, "convReturn")
    self.startTime = core.getSimulationTime()
    self.deferWaitRestore, self.waitAnchor = false, nil
    self.waitToken = cr.waitToken
    if self.waitResolved and require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding() then
        self.deferWaitRestore = true
        ai.removePackages('Travel')
        ai.removePackages('Wander')
        HTNActivityBridge.clearTargetedTravel()
        local pos, yaw = HTNActivityBridge.resolveReturnAnchor(ctx.npc, ctx.intent)
        self.waitAnchor = pos and { x = pos.x, y = pos.y, z = pos.z, yaw = yaw,
            cellKey = NPCState.currentCellNameForProfile(ctx.npc) } or nil
        return self:_complete(ctx)
    end

    if self.returnMode == "stay" then
        dbg("npc=%s return mode stay (seated)", tostring(ctx.npc.recordId))
        return self:_succeed(ctx)
    end

    if self.returnMode == "wander" then
        dbg("npc=%s return mode wander (seated mover foreign cell)", tostring(ctx.npc.recordId))
        return self:_succeed(ctx)
    end






    if self.waitResolved then
        if not hasOwnershipConflict(ctx) then


            local pos, yaw
            if cr.waitAnchor then


                if cr.waitAnchor.cellKey == NPCState.currentCellNameForProfile(ctx.npc) then
                    pos = require('openmw.util').vector3(cr.waitAnchor.x, cr.waitAnchor.y, cr.waitAnchor.z)
                    yaw = cr.waitAnchor.yaw
                end
            else
                pos, yaw = HTNActivityBridge.resolveReturnAnchor(ctx.npc, ctx.intent)
            end
            if pos and conversationDist(ctx.npc.position, pos) >= 1 then
                self.returnPos, self.returnYaw = pos, yaw
                self.waitTeleported = true
                return self:_queueRecovery(ctx, pos, "wait_wrap_up")
            end
            local active = ai.getActivePackage()
            if not active then




                ai.removePackages("Travel")
                HTNActivityBridge.clearTargetedTravel()
                NPCPositioning.onStartWander({})
            elseif active.type == "Wander" then
                dbg("npc=%s wait-wrapped; Wander already live; keep", tostring(ctx.npc.recordId))
            else
                dbg("npc=%s wait-wrapped; active %s owner; no restore",
                    tostring(ctx.npc.recordId), tostring(active.type))
            end
        end
        return self:_succeed(ctx)
    end

    if not ArrivalTurn.owns(ctx, self.owner) then
        ArrivalTurn.stop()
        return ETaskStatus.Success
    end
    local pos, yaw, source = HTNActivityBridge.resolveReturnAnchor(ctx.npc, ctx.intent)
    if not pos then
        dbg("npc=%s no return anchor; going idle", tostring(ctx.npc.recordId))
        return self:_succeed(ctx)
    end
    self.returnPos, self.returnYaw = pos, yaw
    self.returningHome = source == "native"
    if self.instant then
        if (ctx.npc.position - pos):length() < 1 then return self:_succeed(ctx) end
        return self:_queueRecovery(ctx, pos, "chatter_disabled")
    end

    self.bestApproachDist = conversationDist(ctx.npc.position, pos)
    self.lastProgressTime = self.startTime
    local immediateArrival = self.returningHome and HOME_ARRIVE_THRESHOLD or ARRIVE_THRESHOLD
    if conversationDist(ctx.npc.position, pos) < immediateArrival then
        dbg("npc=%s already at return anchor", tostring(ctx.npc.recordId))
        return self:_succeed(ctx)
    end

    ai.removePackages("Wander")
    ai.startPackage({
        type = "Travel",
        destPosition = pos,
        cancelIfStuck = true,
    })
    HTNActivityBridge.pinHello()
    HTNActivityBridge.armTargetedTravel(pos, "conversation_return", ARRIVE_THRESHOLD)
    dbg("npc=%s returning to anchor %s", tostring(ctx.npc.recordId), tostring(pos))
    return ETaskStatus.Continue
end

function ConversationReturnOperator:Update(ctx)
    if self.completionReported then return ETaskStatus.Success end
    if not ArrivalTurn.owns(ctx, self.owner) then
        ArrivalTurn.stop()
        return ETaskStatus.Success
    end
    if self.teleportPos then
        if selfActor:isValid() and core.getSimulationTime() > self.teleportQueuedAt
            and teleportHorizontalDist(selfActor.position, self.teleportPos) < 1
            and math.abs(selfActor.position.z - self.teleportPos.z) < 64 then
            self.teleportPos = nil
            ctx.npc = selfActor.object
            return self:_succeed(ctx)
        end
        if core.getSimulationTime() - self.teleportQueuedAt >= 10 then
            dbg("npc=%s return teleport not observed; skipping yaw", tostring(selfActor.recordId))
            self.teleportPos = nil
            self.returnYaw = nil
            return self:_complete(ctx)
        end
        return ETaskStatus.Continue
    end
    if self.turn or not self.returnPos then return self:_succeed(ctx) end

    local dist = conversationDist(ctx.npc.position, self.returnPos)
    if dist < self.bestApproachDist - PROGRESS_EPSILON then
        self.bestApproachDist = dist
        self.lastProgressTime = core.getSimulationTime()
    end

    local arriveAt = self.returningHome and HOME_ARRIVE_THRESHOLD or ARRIVE_THRESHOLD



    local stuckCeiling = self.returningHome and HOME_ARRIVE_THRESHOLD or (arriveAt * STUCK_MULT)
    local arrived = dist < arriveAt
    if not arrived and dist <= stuckCeiling then
        local now = core.getSimulationTime()
        if dist >= self.bestApproachDist - PROGRESS_EPSILON
            and now - (self.lastProgressTime or self.startTime) >= STUCK_SECONDS then
            arrived = true
        end
    end
    if arrived then
        return self:_succeed(ctx)
    end

    if core.getSimulationTime() - self.startTime > WALK_TIMEOUT then
        if self.returningHome and dist > HOME_SNAP_FAIL_DISTANCE then



            dbg("npc=%s home return timeout snap dist=%.1f", tostring(ctx.npc.recordId), dist)
            return self:_queueRecovery(ctx, self.returnPos, "conversation_home_timeout")
        end
        dbg("npc=%s return timeout dist=%.1f", tostring(ctx.npc.recordId), dist)
        return self:_succeed(ctx)
    end

    local active = ai.getActivePackage()
    if not active or active.type ~= "Travel" then
        ai.startPackage({
            type = "Travel",
            destPosition = self.returnPos,
            cancelIfStuck = true,
        })
        HTNActivityBridge.pinHello()
        HTNActivityBridge.armTargetedTravel(self.returnPos, "conversation_return", ARRIVE_THRESHOLD)
    end

    return ETaskStatus.Continue
end

function ConversationReturnOperator:Stop(ctx)
    if not self.waitResolved and ArrivalTurn.owns(ctx, self.owner) then ai.removePackages("Travel") end
    HTNActivityBridge.clearTargetedTravel()
    ArrivalTurn.stop()
    self.turn = nil
end

function ConversationReturnOperator:Abort(ctx)
    self:Stop(ctx)
    if not self.completionReported and ArrivalTurn.owns(ctx, self.owner) then
        self.completionReported = true
        core.sendGlobalEvent("PC_HTNIntentFailed", {
            npcId = ctx.npc.id,
            key = "convReturn",
            reason = "aborted",
            sessionId = self.sessionId,
            returnTimestamp = self.owner.value.timestamp,
        })
    end
end

return ConversationReturnOperator
