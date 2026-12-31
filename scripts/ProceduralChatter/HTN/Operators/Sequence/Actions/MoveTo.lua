




local core = require('openmw.core')
local util = require('openmw.util')
local nearby = require('openmw.nearby')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local ai = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local selfActor = require('openmw.self')
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ArrivalTurn = require("scripts.ProceduralChatter.HTN.Utils.ArrivalTurn")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local NavPath = require("scripts.ProceduralChatter.Local.NavPath")
local BarDoorWalk = require("scripts.ProceduralChatter.Local.BarDoorWalk")
local EngineSimulation = require("scripts.ProceduralChatter.Local.EngineSimulation")
local SequenceKeptOverlay = require("scripts.ProceduralChatter.Local.SequenceKeptOverlay")
local SequencePoseAcks = require("scripts.ProceduralChatter.Local.SequencePoseAcks")
local WalkLerp = require("scripts.ProceduralChatter.Local.WalkLerp")
local SeatStand = require("scripts.ProceduralChatter.Local.SeatStand")

local WATCHDOG_LABEL = "sequence_move"




local ENGINE_TRAVEL_END_DIST = 48

local ACROSS_FLOOR = 64





local MEET_MAX_LERP = 96
local MEET_FROM = 64
local MEET_NAV_SLACK = 8
local MEET_RAY_HEIGHT = 40
local MEET_ACK_WAIT = 2.0


local DEPART_TURN_RATE = 3.5
local DEPART_TOLERANCE = math.rad(15)
local DEPART_MAX_SECONDS = 3



local function resolveNearbyActor(npcId)
    local wanted = tostring(npcId)
    for _, candidate in ipairs(nearby.actors) do
        if tostring(candidate.id) == wanted then
            return candidate
        end
    end
    return nil
end

local MoveTo = {}
MoveTo.__index = MoveTo

function MoveTo.new()
    return setmetatable({ finished = false }, MoveTo)
end

local function horizontalDist(posA, posB)
    local dx, dy = posA.x - posB.x, posA.y - posB.y
    return math.sqrt(dx * dx + dy * dy)
end

local function walkArrivalDist(fallback)
    return tonumber(fallback) or ScheduleConfig.CONVERSATION_WALKING_ARRIVAL_DIST or 200
end





local function standoffPoint(anchor, distance, exact)
    local to = anchor.position
    if not exact then distance = distance * (selfActor.scale + anchor.scale) / 2 end
    local status, path = nearby.findPath(selfActor.position, to, NavPath.options(selfActor))
    if status == nearby.FIND_PATH_STATUS.PartialPath then
        if BarDoorWalk.find(to) then return nil end
        local last = path[#path]
        local across = last and horizontalDist(last, to) <= walkArrivalDist() and math.abs(last.z - to.z) <= ACROSS_FLOOR
        return across and last or nil
    end
    if status ~= nearby.FIND_PATH_STATUS.Success or not path then return nil end
    for i = #path - 1, 1, -1 do
        local far, near = path[i], path[i + 1]
        local farDist = horizontalDist(far, to)
        if farDist >= distance then
            local t = (farDist - distance) / math.max(farDist - horizontalDist(near, to), 1)
            return far + (near - far) * t
        end
    end
    return nil
end


function MoveTo:_placeStandoff(anchor)
    self.anchorPos = anchor.position
    local point = standoffPoint(anchor, self.stopDistance, self.meetDistance ~= nil)
    self.standoff = point ~= nil
    self.dest = point or anchor.position
end

function MoveTo:_retargetTravel()
    self.travelDest = self.dest
    ai.startPackage({ type = "Travel", destPosition = self.dest, isRepeat = false })
    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)
    HTNActivityBridge.armTargetedTravel(self.dest, WATCHDOG_LABEL, self.arriveDistance, { retarget = true })
end




function MoveTo:_watchdogFailure()
    local status = HTNActivityBridge.getTargetedTravelStatus()
    if not (status and status.label == WATCHDOG_LABEL) then return nil end
    if status.retargeted and not self.recovered then
        self.recovered = true
        self.dest = status.target
        self.travelDest = status.target
    end
    if status.exhausted then return "move_stuck" end
    return nil
end

local function wrappedYawDelta(targetYaw)
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local current = math.atan2(fwd.x, fwd.y)
    local diff = targetYaw - current
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    return diff
end

function MoveTo:_playWalkOverlay()
    if not self.walkAnim then return end
    local spec = self.walkAnim



    local continued = SequenceKeptOverlay.claim(spec.group)
    if anim.isPlaying(selfActor, spec.group) then
        PCLog.debug("[SequenceMoveTo] overlay %s already playing; keeping pose", tostring(spec.group))
        if continued then self.walkAnimPlaying = true end
        return
    end
    local loops = tonumber(spec.loops) or 999
    local opts = {
        loops = loops,
        forceLoop = spec.forceLoop ~= false and loops > 1,
        blendDuration = spec.blendDuration or 0,
    }
    if spec.startKey then opts.startKey = spec.startKey end
    if spec.mask then
        opts.blendMask = spec.mask
        opts.priority = anim.PRIORITY.Scripted
    else
        opts.priority = anim.PRIORITY.Movement
    end
    I.AnimationController.playBlendedAnimation(spec.group, opts)
    PCLog.debug("[SequenceMoveTo] overlay group=%s mask=%s loops=%s", tostring(spec.group),
        tostring(spec.mask), tostring(loops))
    self.walkAnimPlaying = true
end

function MoveTo:_cancelWalkOverlay()
    if self.walkAnim and self.walkAnimPlaying then
        anim.cancel(selfActor, self.walkAnim.group)
    end
    self.walkAnimPlaying = false
end

local function yawToward(from, to)
    return math.atan2(to.x - from.x, to.y - from.y)
end


local function straightTo(point)
    local nav = nearby.castNavigationRay(selfActor.position, point, NavPath.options(selfActor))
    return nav ~= nil and horizontalDist(nav, point) <= MEET_NAV_SLACK
end



function MoveTo:_meetPoint(anchor)
    local from, at = selfActor.position, anchor.position
    local away = util.vector3(from.x - at.x, from.y - at.y, 0)
    local length = away:length()
    if length < 1 then
        away, length = selfActor.rotation * util.vector3(0, -1, 0), 1
    end
    away = util.vector3(away.x / length, away.y / length, 0)
    local point = util.vector3(at.x + away.x * self.meetDistance, at.y + away.y * self.meetDistance, from.z)
    if not straightTo(point) then return point, false end
    local lift = util.vector3(0, 0, MEET_RAY_HEIGHT * selfActor.scale)
    local hit = nearby.castRay(from + lift, at + lift,
        { ignore = selfActor, collisionType = nearby.COLLISION_TYPE.World })
    return point, not hit.hit
end


function MoveTo:_signalMeet(anchor, point, seconds)
    if self.meetSignalled or not (anchor and anchor:isValid()) then return end
    self.meetSignalled = true
    anchor:sendEvent("PC_SequenceMeetStart", {
        walkerId = selfActor.id, point = { x = point.x, y = point.y, z = point.z }, seconds = seconds,
    })
end



function MoveTo:_beginMeet(rolling)
    local anchor = resolveNearbyActor(self.anchorNpcId)
    if not (anchor and anchor:isValid()) then return false end
    local point, clear = self:_meetPoint(anchor)
    local from = selfActor.position
    if not clear and not rolling then
        PCLog.debug("[SequenceMoveTo] meet blocked npc=%s; kept the walk's end", tostring(selfActor.recordId))
    end
    if not clear or horizontalDist(from, anchor.position) <= self.meetDistance then return false end
    if not self:_walkOnto(util.vector3(point.x, point.y, from.z), yawToward(point, anchor.position), rolling) then
        return false
    end
    self:_signalMeet(anchor, point, self.meet.seconds)
    return true
end


function MoveTo:_walkOnto(point, yaw, rolling)
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local walk = WalkLerp.begin(selfActor.position, math.atan2(fwd.x, fwd.y), point, yaw,
        { maxDistance = MEET_MAX_LERP, rolling = rolling })
    if not walk then return false end
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    self.meetTried = true
    self.meet = { at = core.getSimulationTime(), walk = walk, seconds = walk.duration }
    return true
end

function MoveTo:_driveMeet()
    local m = self.meet
    local x, y, z, yaw, done = WalkLerp.drive(m.walk, core.getSimulationTime() - m.at)
    selfActor.controls.yawChange = 0
    core.sendGlobalEvent("PC_SequencePoseApply", {
        npcId = selfActor.id, runId = self.runId, actionId = self.poseAction,
        dispatchGeneration = self.dispatchGeneration,
        position = { x = x, y = y, z = z }, yaw = yaw, final = done,
    })
    if done then
        m.sentAt = core.getSimulationTime()
        m.walk = nil
    end
end

function MoveTo:_updateMeet(now)
    local m = self.meet
    if not m.sentAt then
        if now - m.at > m.seconds + MEET_ACK_WAIT then
            if m.walk then WalkLerp.stop(m.walk) end
            self.meet = nil
            return "failed", "meet_timeout"
        end
        return "running"
    end
    local ok = SequencePoseAcks.consume(tostring(self.runId) .. ":" .. tostring(self.poseAction) .. ":"
        .. tostring(self.dispatchGeneration))
    if ok == nil and now - m.sentAt < MEET_ACK_WAIT then return "running" end
    self.meet = nil
    if ok == false then return "failed", "meet_pose_failed" end
    return self:_finish()
end

function MoveTo:_finish()
    if self.meetDistance and not self.meetTried then
        self.meetTried = true
        if self:_beginMeet() then return "running" end
    end
    if self.meetDistance then self:_signalMeet(resolveNearbyActor(self.anchorNpcId), selfActor.position, 0) end
    selfActor.controls.yawChange = 0
    self.finished = true
    self.facing = false
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
    if self.keepOverlay and self.walkAnimPlaying then


        SequenceKeptOverlay.keep(self.walkAnim.group, self.runId)
        self.walkAnimPlaying = false
    else
        self:_cancelWalkOverlay()
    end
    return "done"
end

function MoveTo:start(ctx, payload)
    self.ctx = ctx
    self.runId = payload.runId
    self.poseAction = payload.stepActionId or payload.actionId
    self.dispatchGeneration = payload.dispatchGeneration
    self.owner = ArrivalTurn.captureOwner(ctx, "sequenceAction")
    self.waitingForStandUp = false
    if payload.noop then



        self.finished = true
        return true
    end




    local liveSeat = PCIntentStore.hasKey(selfActor.id, "assignedSeat")
    local liveState = NPCState.get(selfActor.id)
    if liveSeat or liveState == "sitting" then
        self.waitingForStandUp = true
        self.pendingPayload = payload
        self.lastMovedAt = core.getSimulationTime()
        local seatData = liveSeat and PCIntentStore.getKey(selfActor.id, "assignedSeat") or nil
        local standExitPos = seatData and (seatData.entryAnchor or seatData.exitPos or seatData.approachPos) or nil
        self.standTicket = SeatStand.request({
            reason = "sequence_moveTo",
            standExitPos = standExitPos,
            holdSeat = payload.holdSeat == true,
            holdKind = "sequence",
            runId = payload.runId,
        })
        return true
    end
    return self:_resolveAndBegin(ctx, payload)
end



function MoveTo:_resolveAndBegin(ctx, payload)
    self.arriveDistance = tonumber(payload.arriveDistance) or 64
    self.zTolerance = tonumber(payload.zTolerance) or 64
    if payload.anchorNpcId then
        self.anchorNpcId = payload.anchorNpcId
        self.meetDistance = tonumber(payload.meetDistance)
        self.stopDistance = self.meetDistance or walkArrivalDist(payload.distance)
        local anchor = resolveNearbyActor(self.anchorNpcId)
        if not (anchor and anchor:isValid()) then
            return nil, "anchor_missing"
        end
        if self.meetDistance then


            local point, clear = self:_meetPoint(anchor)
            local near = horizontalDist(selfActor.position, point) <= MEET_MAX_LERP
            if (clear and near) or (not clear and payload.meetBlocked == "stay") then
                self:_captureWalkOverlay(payload)
                self:_playWalkOverlay()
                if not (clear and self:_beginMeet()) then
                    self.meetTried = true
                    self:_finish()
                end
                return true
            end
        end
        self:_placeStandoff(anchor)
    elseif type(payload.position) == "table" then
        self.dest = util.vector3(payload.position.x, payload.position.y, payload.position.z)
        if payload.standNear then



            local face = payload.facePoint
            if type(face) == "table" then
                self.facePoint = util.vector3(
                    tonumber(face.x) or self.dest.x,
                    tonumber(face.y) or self.dest.y,
                    tonumber(face.z) or self.dest.z)
            end
            local standing
            if payload.around then
                standing = NavPath.around(selfActor, self.dest, payload.around.min, payload.around.max)
            else
                standing = payload.closeUp and NavPath.closeTo(selfActor, self.dest)
                    or NavPath.nearestReachable(selfActor, self.dest,
                        { preferClosest = true, pointFirst = payload.standPoint == true })
            end
            if not standing then
                return nil, "destination_unreachable"
            end


            local rise = type(payload.rise) == "table" and self.facePoint and self.facePoint.z - standing.z
            if rise and ((payload.rise.min and rise < payload.rise.min)
                    or (payload.rise.max and rise > payload.rise.max)) then
                return nil, "stand_height"
            end
            if payload.maxShift and horizontalDist(standing, self.dest) > payload.maxShift then
                return nil, "stand_blocked"
            end
            self.dest = standing
        end


        if payload.faceYaw and not self.facePoint then
            self.faceYaw = tonumber(payload.faceYaw)
        end



        if payload.exactYaw then
            self.exactYaw, self.faceYaw = payload.exactYaw, payload.exactYaw
            if payload.standBack then
                local back = util.vector3(math.sin(self.exactYaw), math.cos(self.exactYaw), 0) * -payload.standBack
                self.dest = nearby.castNavigationRay(self.dest, self.dest + back, NavPath.options(selfActor))
                    or self.dest
            end
            local away = horizontalDist(selfActor.position, self.dest)
            if away <= MEET_FROM and straightTo(self.dest) and self:_walkOnto(self.dest, self.exactYaw) then
                return true
            end
            if away > WalkLerp.MIN_DISTANCE and not NavPath.length(selfActor, self.dest) then
                return nil, "destination_unreachable"
            end
        end
        if payload.snapToNavmesh then
            local snapped = NavPath.nearest(selfActor, self.dest, util.vector3(128, 128, 128))
            if snapped then self.dest = snapped end
        end
    else
        return nil, "missing_position"
    end
    self:_captureWalkOverlay(payload)
    if payload.departTurn and self:_beginDepartTurn() then
        self:_playWalkOverlay()
        return true
    end
    self:_retargetTravel()
    self:_playWalkOverlay()
    return true
end


function MoveTo:_beginDepartTurn()
    local from = selfActor.position
    local _, path = nearby.findPath(from, self.dest, NavPath.options(selfActor))
    local toward = self.dest
    for _, point in ipairs(path or {}) do
        if horizontalDist(from, point) > 16 then
            toward = point
            break
        end
    end
    local yaw = math.atan2(toward.x - from.x, toward.y - from.y)
    if math.abs(wrappedYawDelta(yaw)) <= DEPART_TOLERANCE then return false end
    self.departYaw, self.departing, self.departStartedAt = yaw, true, core.getSimulationTime()
    return true
end

function MoveTo:_captureWalkOverlay(payload)
    if payload.animation and not self.walkAnim then
        self.walkAnim = {
            group = payload.animation,
            mask = tonumber(payload.mask),
            loops = payload.loops,
            forceLoop = payload.forceLoop,
            speed = payload.speed,
            blendDuration = tonumber(payload.blendDuration),
            startKey = payload.startKey,
        }



        self.keepOverlay = payload.keepOverlay == true
    end
end

function MoveTo:update(now)



    if self.finished then return "done" end
    if self.meet then return self:_updateMeet(now) end


    self.helloLatch = HTNActivityBridge.maintainHello(self.helloLatch)

    if self.waitingForStandUp then
        local ticket = self.standTicket
        if not ticket.done then return "running" end
        self.waitingForStandUp = false
        self.standTicket = nil
        if not ticket.ok then

            PCLog.warn("[MoveTo] stand-up failed npc=%s reason=%s; failing step", tostring(selfActor.recordId),
                tostring(ticket.reason))
            return "failed", "stand_up_failed"
        end
        if self.ctx and self.ctx.intent then
            self.ctx.intent.assignedSeat = nil
        end
        if self.ctx and self.ctx.WorldState then
            local WS = require("scripts.ProceduralChatter.State.HTN.PCWorldState")
            self.ctx.WorldState[WS.HasAssignedSeat] = 0
        end


        local ok, err = self:_resolveAndBegin(self.ctx, self.pendingPayload)
        self.pendingPayload = nil
        if not ok then
            return "failed", err or "destination_unreachable"
        end
        return "running"
    end

    if self.departing then
        if math.abs(wrappedYawDelta(self.departYaw)) <= DEPART_TOLERANCE or EngineSimulation.isFrozen()
            or now - self.departStartedAt >= DEPART_MAX_SECONDS then
            self.departing = false
            selfActor.controls.yawChange = 0
            self:_retargetTravel()
        end
        return "running"
    end

    if self.facing then
        if not ArrivalTurn.owns(self.ctx, self.owner) then
            selfActor.controls.yawChange = 0
            self.facing = false
            return "failed", "preempted"
        end
        if math.abs(self:_faceDelta()) <= math.rad(10) then
            self.faced = true
            return self:_finish()
        end
        if EngineSimulation.isFrozen() then
            EngineSimulation.snapYaw(self:_faceTargetYaw())
            self.faced = true
            return self:_finish()
        end
        if now - self.facingStartedAt >= 5 then
            PCLog.debug("[SequenceMoveTo] orient timeout npc=%s residual=%.1fdeg",
                tostring(selfActor.recordId), math.deg(self:_faceDelta()))
            selfActor.controls.yawChange = 0
            self.facing = false
            return "failed", "orient_timeout"
        end
        return "running"
    end

    local failure = self:_watchdogFailure()
    if failure then return "failed", failure end

    local pos = selfActor.position

    if self.anchorNpcId then
        local anchor = resolveNearbyActor(self.anchorNpcId)
        if not (anchor and anchor:isValid()) then
            ai.removePackages("Travel")
            HTNActivityBridge.clearTargetedTravel()
            self:_cancelWalkOverlay()
            return "failed", "anchor_missing"
        end
        if self.standoff and not self.recovered
            and horizontalDist(anchor.position, self.anchorPos) > 64 then
            self:_placeStandoff(anchor)
            self:_retargetTravel()
        end
        if self.meetDistance and not self.meetTried
            and horizontalDist(pos, anchor.position) <= self.meetDistance + MEET_FROM and self:_beginMeet(true) then
            return "running"
        end
        if not self.standoff then
            if not self.recovered then
                self.dest = anchor.position
            end



            if horizontalDist(pos, self.dest) <= self.stopDistance
                and math.abs(pos.z - self.dest.z) <= self.zTolerance then
                return self:_finish()
            end
            local active = ai.getActivePackage()
            local destMoved = (not self.travelDest) or horizontalDist(self.travelDest, self.dest) > 64
            if (not active or active.type ~= "Travel") or destMoved then
                self:_retargetTravel()
            end
            return "running"
        end
    end

    if not self.dest then
        return "failed", "missing_dest"
    end
    local dist = horizontalDist(pos, self.dest)
    local zDiff = math.abs(pos.z - self.dest.z)
    if self.exactYaw and not self.meetTried and dist <= MEET_FROM and zDiff < self.zTolerance
        and straightTo(self.dest) and self:_walkOnto(self.dest, self.exactYaw, true) then
        return "running"
    end
    local active = ai.getActivePackage()
    local travelEnded = not active or active.type ~= "Travel"
    if (dist < self.arriveDistance or (travelEnded and dist < ENGINE_TRAVEL_END_DIST))
        and zDiff < self.zTolerance then
        if (self.facePoint or self.faceYaw) and not self.faced then



            if not self.facing then
                self.facing = true
                self.facingStartedAt = now
                ai.removePackages("Wander")
                ai.removePackages("Travel")
                HTNActivityBridge.clearTargetedTravel()
            end
            if math.abs(self:_faceDelta()) <= math.rad(10) then
                self.faced = true
                selfActor.controls.yawChange = 0
                return self:_finish()
            end
            return "running"
        end
        return self:_finish()
    end

    if travelEnded then
        self:_retargetTravel()
    end
    return "running"
end

function MoveTo:_faceTargetYaw()
    if self.facePoint then
        local delta = self.facePoint - selfActor.position
        return math.atan2(delta.x, delta.y)
    end
    return self.faceYaw
end



function MoveTo:_faceDelta()
    if self.facePoint then
        local delta = self.facePoint - selfActor.position
        return wrappedYawDelta(math.atan2(delta.x, delta.y))
    end
    if self.faceYaw then
        return wrappedYawDelta(self.faceYaw)
    end
    return 0
end




function MoveTo:updateVisuals(ctx, dt)
    if self.meet and not self.meet.sentAt and not self.finished then
        self:_driveMeet()
        return
    end
    if self.departing and not self.finished then

        local maxDelta = DEPART_TURN_RATE * (dt or 0)
        selfActor.controls.yawChange = util.clamp(wrappedYawDelta(self.departYaw) * 0.5, -maxDelta, maxDelta)
        return
    end
    if self.finished or self.faced or not self.facing then return end
    if not ArrivalTurn.owns(ctx, self.owner) then
        selfActor.controls.yawChange = 0
        return
    end
    local diff = self:_faceDelta()
    local maxDelta = 5.0 * (dt or 0)
    selfActor.controls.yawChange = util.clamp(diff, -maxDelta, maxDelta)
end

function MoveTo:stop()
    selfActor.controls.yawChange = 0
    if self.meet and self.meet.walk then WalkLerp.stop(self.meet.walk) end
    self.meet = nil
    self:_cancelWalkOverlay()
    self.facing = false
    self.departing = false
    if self.finished then return end
    ai.removePackages("Travel")
    HTNActivityBridge.clearTargetedTravel()
end

return MoveTo
