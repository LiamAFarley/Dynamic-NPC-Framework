








local core = require('openmw.core')
local types = require('openmw.types')
local util = require('openmw.util')
local nearby = require('openmw.nearby')
local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation
local selfActor = require('openmw.self')
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")
local SequenceKeptOverlay = require("scripts.ProceduralChatter.Local.SequenceKeptOverlay")
local EquipmentPresentation = require("scripts.ProceduralChatter.Local.EquipmentPresentation")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local SeatPose = require('scripts.ProceduralChatter.HTN.Utils.SeatPose')
local SurfaceProbe = require('scripts.ProceduralChatter.Local.SurfaceProbe')
local WeaponKind = require('scripts.ProceduralChatter.Local.WeaponKind')
local SequencePoseAcks = require('scripts.ProceduralChatter.Local.SequencePoseAcks')
local WalkLerp = require('scripts.ProceduralChatter.Local.WalkLerp')
local LeanPose = require('scripts.ProceduralChatter.Local.LeanPose')
local AnimKeys = require('scripts.ProceduralChatter.Local.AnimKeys')
local FrameTiming = require('scripts.ProceduralChatter.Shared.FrameTiming')
local function seatLean(ctx, lean)
    local handler = require('scripts.ProceduralChatter.HTN.Operators.Sequence.Actions.SeatPosture').new()
    handler:start(ctx, { lean = lean })
    return handler
end

local Animate = {}
Animate.__index = Animate

local NEVER_PLAYING_GRACE = 1.0
local NATURAL_END = 0.99



local EXIT_KEY_WAIT = 1.5
local EXIT_START_GRACE = 0.3


local FINISH_LOOP_WAIT = 10

local APPROACH_LERP = 0.4
local APPROACH_WAIT = 2.0



local WALK_CLEAR = 24
local WALK_SKIP = 16
local WALK_ARRIVE = 12
local MAX_LERP = 56
local APPROACH_WALK = { maxDistance = MAX_LERP }


local HOLD_TOLERANCE = math.rad(0.5)
local HOLD_RATE = math.rad(180)

local TRACK_LAND_FRAMES = 2
local TRACK_STRIDE = 4


local runFits = {}
local runFitCount = 0



local active = {}
local endedHandlerInstalled = false

local function installEndedHandler()
    if endedHandlerInstalled then return end
    endedHandlerInstalled = true
    I.AnimationController.addAnimationEndedHandler(function(group, info)
        local animate = active[group]
        if not animate then return end
        PCLog.debug("[SequenceAnimate] engine ended group=%s completion=%s", tostring(group), tostring(info and info.completion))
        if animate.staleEnd then
            animate.staleEnd = nil
            return
        end
        if animate.finished then return end
        if not (info and info.completion and info.completion >= NATURAL_END) then return end
        animate.endedNaturally = true
        if animate.onEnded then animate.onEnded(animate) end
    end)
end

local exitListeners = {}
local equipmentListeners = {}

local function listenForEquipment(group)
    if equipmentListeners[group] then return end
    equipmentListeners[group] = true
    I.AnimationController.addTextKeyHandler(group, function(groupName, key)
        local animate = active[groupName]
        local presentation = animate and animate.equipmentPresentation
        if not presentation or presentation.closed then return end
        local prefix = groupName .. ": "
        if key:sub(1, #prefix) == prefix then key = key:sub(#prefix + 1) end
        if key == presentation.takeKey then
            local ok, reason = EquipmentPresentation.take(presentation)
            if not ok then animate.equipmentError = reason end
        elseif key == presentation.restoreKey then
            EquipmentPresentation.close(presentation)
        end
    end)
end



local function listenForExits(group)
    if exitListeners[group] then return end
    exitListeners[group] = true
    I.AnimationController.addTextKeyHandler(group, function(groupname, key)
        local animate = active[groupname]
        if not (animate and animate.exitPending) then return end
        local n = tostring(key):match("^exit(%d+)$")
        if n then animate:_playExit(n) end
    end)
end


local function sampleTrack(track, t)
    local n = #track
    if t <= track[1] then return track[2], track[3], track[4] end
    for i = TRACK_STRIDE + 1, n, TRACK_STRIDE do
        if t <= track[i] then
            local a = i - TRACK_STRIDE
            local f = (t - track[a]) / (track[i] - track[a])
            return track[a + 1] + (track[i + 1] - track[a + 1]) * f,
                track[a + 2] + (track[i + 2] - track[a + 2]) * f,
                track[a + 3] + (track[i + 3] - track[a + 3]) * f
        end
    end
    return track[n - 2], track[n - 1], track[n]
end


local function worldSeatOffset(offset)
    if not (offset and (offset.lift > 0 or offset.forward > 0)) then return nil end
    local sxy, sz = SurfaceProbe.bodyScale(selfActor)
    return { lift = offset.lift * sz, forward = offset.forward * sxy }
end

function Animate.new()
    return setmetatable({ finished = false }, Animate)
end



function Animate:_planApproach(ctx, payload, to, yaw, stay)

    local stepAction = payload.stepActionId or payload.actionId
    self.approachPlan = {
        to = to, toYaw = yaw, stay = stay,
        runId = payload.runId, actionId = stepAction,
        dispatchGeneration = payload.dispatchGeneration,
    }
    self.approachKey = tostring(payload.runId) .. ":" .. tostring(stepAction) .. ":"
        .. tostring(payload.dispatchGeneration)
    local face = util.vector3(math.sin(yaw), math.cos(yaw), 0)
    local from = selfActor.position
    local walkTo = to - face * WALK_CLEAR
    if (walkTo - from):length() <= WALK_SKIP then
        self:_beginApproach(core.getSimulationTime())
        return true
    end
    local walk = require('scripts.ProceduralChatter.HTN.Operators.Sequence.Actions.MoveTo').new()
    local ok = walk:start(ctx, {
        runId = payload.runId, arriveDistance = WALK_ARRIVE, faceYaw = yaw,
        position = { x = walkTo.x, y = walkTo.y, z = walkTo.z },
    })
    if not ok then return nil, "approach_unreachable" end
    self.walk = walk
    return true
end

function Animate:start(ctx, payload, link)
    local group = payload.animation
    local lean = type(payload.lean) == "table" and payload.lean or nil
    if lean then

        local current = LeanPose.current()
        if not (current and current.token == lean.token and current.height == lean.height) then
            return nil, "lean_pose_missing"
        end
        local hold = ctx.intent.leanHold
        if not LeanPose.atFeet(hold) or not LeanPose.counterValid(hold, current.object) then
            core.sendGlobalEvent("PC_HTNIntentFailed", { npcId = selfActor.id, key = "leanHold",
                token = lean.token, operation = "hold", reason = "lean_pose_lost" })
            return nil, "lean_pose_lost"
        end
        self.leanHold = hold
        self.leanCheckAt = core.getSimulationTime() + 1
    end
    local fit = payload.fitVariants
    if payload.fitRef then
        fit = SurfaceProbe.authoredFit(payload.fitRef, payload.actionId)
        if not fit then return nil, "missing_fit_spec" end
    end
    local remembered = type(fit) == "table" and fit.sameAs
        and runFits[tostring(payload.runId) .. ":" .. tostring(fit.sameAs)] or nil
    if remembered then
        local variant, seatOffset = SurfaceProbe.pick(fit.variants or {},
            { fit = remembered.fit, tableFit = remembered.tableFit, step = 0, edge = remembered.edge,
                reach = remembered.reach }, fit)
        if not variant then return nil, "no_fit" end
        group = variant.animation
        self.pickedLean = variant.lean == true
        self.seatOffset = worldSeatOffset(seatOffset)
    elseif payload.tableFit or type(fit) == "table" then
        local seat = ctx.intent and ctx.intent.assignedSeat
        local variant, why, measured
        if payload.tableFit then
            measured = payload.tableFit
            if not seat or seat.stoolId ~= measured.stoolId or seat.slotIndex ~= measured.slotIndex then
                return nil, "table_seat_changed"
            end
            variant = { animation = group, lean = measured.lean }
        else
            variant, why, measured = SurfaceProbe.chooseVariant(selfActor, fit, seat)
        end
        local picked = variant and variant.animation
        if not picked then
            PCLog.debug("[SequenceAnimate] fitVariants no fit run=%s action=%s reason=%s",
                tostring(payload.runId), tostring(payload.actionId), tostring(why))
            return nil, "no_fit"
        end
        local seatOffset = measured.seatOffset
        PCLog.debug("[SequenceAnimate] fitVariants picked=%s fit=%.1f step=%.1f edge=%s object=%s source=%s move=%.1f lift=%.2f forward=%.2f",
            tostring(picked), measured.fit, measured.step or 0, tostring(measured.edge), tostring(measured.recordId),
            tostring(measured.source or "seat"), measured.shift or 0,
            seatOffset and seatOffset.lift or 0, seatOffset and seatOffset.forward or 0)
        group = picked
        self.pickedLean = variant.lean == true
        self.seatOffset = worldSeatOffset(seatOffset)
        self.holdYaw = measured.yaw
        self.holdAction = payload.stepActionId or payload.actionId
        if runFitCount >= 64 then runFits, runFitCount = {}, 0 end

        local ownId = tostring(payload.actionId):match("([^:]+)$")

        runFits[tostring(payload.runId) .. ":" .. tostring(ownId)] = { fit = measured.fit,
            tableFit = measured.tableFit, edge = measured.edge, reach = measured.reach }
        runFitCount = runFitCount + 1
        if measured.shift and math.abs(measured.shift) > 0.5 then
            local face = util.vector3(math.sin(measured.yaw), math.cos(measured.yaw), 0)
            local from = selfActor.position

            local to = measured.to and util.vector3(measured.to.x, measured.to.y, from.z)
                or from + face * measured.shift
            local ok, err = self:_planApproach(ctx, payload, to, measured.yaw, fit.stay == true)
            if not ok then return nil, err end
        else

            self.orientCue = measured.yaw and { yaw = measured.yaw, thresholdRad = math.rad(4) } or nil
        end
    elseif type(payload.standAt) == "table" then
        local at = payload.standAt
        self.holdYaw = at.yaw
        self.holdAction = payload.stepActionId or payload.actionId
        local ok, err = self:_planApproach(ctx, payload, util.vector3(at.x, at.y, selfActor.position.z), at.yaw, true)
        if not ok then return nil, err end
    end
    if type(payload.weaponVariants) == "table" then
        group = payload.weaponVariants[WeaponKind.held(selfActor)] or group
    end
    if payload.equipmentPresentation then
        local presentation, reason = EquipmentPresentation.select(payload.equipmentPresentation, payload.runId)
        if not presentation then return nil, reason end
        group = presentation.animation:lower()
        local takeAt = AnimKeys.time(group, presentation.takeKey)
        local restoreAt = AnimKeys.time(group, presentation.restoreKey)
        if not (takeAt and takeAt >= 0 and restoreAt and restoreAt > takeAt) then
            return nil, "equipment_animation_unavailable"
        end
        self.equipmentPresentation = presentation
    end
    if type(group) ~= "string" or group == "" then
        return nil, "missing_animation"
    end

    group = string.lower(group)
    self.group = group
    self.startedAt = core.getSimulationTime()
    self.observedPlaying = false

    self.runId = payload.runId
    self.roleId = payload.roleId
    self.actionId = payload.actionId
    self.dispatchGeneration = payload.dispatchGeneration


    self.duration = tonumber(payload.duration)
    self.completedByDuration = false



    self.keepPlaying = payload.keepPlaying == true
    self.exits = payload.exits == true
    self.finishLoop = payload.finishLoop == true
    self.finishDeadline = nil
    self.exitPending = false
    self.exitGroup = nil



    self.bridgeToAnimate = (self.keepPlaying and link ~= nil and link.next == "animate")
        or payload.holdForNext == true
    local opts = {
        loops = tonumber(payload.loops) or 1,
        priority = anim.PRIORITY.Movement,
    }
    if self.bridgeToAnimate then
        opts.autoDisable = false
    end
    if payload.forceLoop ~= nil then
        opts.forceLoop = payload.forceLoop == true
    end


    if payload.mask ~= nil then
        opts.blendMask = tonumber(payload.mask)
    end





    if payload.priority ~= nil then
        opts.priority = payload.priority
    elseif opts.blendMask ~= nil then
        opts.priority = anim.PRIORITY.Scripted
    end
    if payload.speed ~= nil then
        opts.speed = tonumber(payload.speed)
    end

    if payload.startKey ~= nil then opts.startKey = payload.startKey end
    if payload.stopKey ~= nil then opts.stopKey = payload.stopKey end

    self.cueHandles = {}
    self.cueSounds = {}
    self.cues = nil
    if type(payload.cues) == "table" and #payload.cues > 0 then
        local cues = {}
        for _, cue in ipairs(payload.cues) do
            local at = tonumber(cue.at)
            if at and at >= 0 then
                local every = tonumber(cue.every)
                local model = cue.model
                if not model and cue.static then
                    local rec = types.Static.records[cue.static]
                    model = rec and rec.model or nil
                end
                cues[#cues + 1] = {
                    at = at,
                    atKey = cue.atKey,
                    piece = cue.piece,
                    every = every and every > 0 and every or nil,
                    chance = tonumber(cue.chance),
                    model = model,
                    bone = cue.bone,
                    particle = cue.particle,
                    action = cue.action,
                    ref = cue.ref,
                    vfxId = cue.vfxId,
                    spec = cue.spec,
                    file = cue.file,
                    options = cue.options,
                    persist = cue.persist == true,
                    line = cue.line,
                    registryId = cue.registryId,
                    playback = cue.playback,
                    targetNpcId = cue.targetNpcId,
                    yaw = cue.yaw,
                    thresholdDegrees = cue.thresholdDegrees,
                    fired = false,
                }
            end
        end
        if #cues > 0 then self.cues = cues end
    end
    if self.cues then
        PCLog.debug("[SequenceAnimate] cues=%d firstAt=%s", #self.cues, tostring(self.cues[1].at))
    end
    if (opts.startKey or opts.stopKey)
        and PCLog.isEnabled(require("scripts.ProceduralChatter.Data.Config.ScheduleConfig").LOG_LEVEL_DEBUG) then
        PCLog.debug("[SequenceAnimate] keys group=%s start=%s@%s stop=%s@%s", tostring(group),
            tostring(opts.startKey), tostring(AnimKeys.time(group, tostring(opts.startKey))),
            tostring(opts.stopKey), tostring(AnimKeys.time(group, tostring(opts.stopKey))))
    end
    self.playOpts = opts
    local track = payload.rootTrack
    if type(track) == "table" and #track >= 2 * TRACK_STRIDE and #track % TRACK_STRIDE == 0 then
        self.rootTrack = track
        self.trackAction = payload.stepActionId or payload.actionId

        self.trackScale = payload.rootTrackScale == "body" and (SurfaceProbe.bodyScale(selfActor)) or 1
    end
    self.baseLayer = payload.baseLayer
    installEndedHandler()
    if self.exits then listenForExits(group) end
    if self.equipmentPresentation then listenForEquipment(group) end
    active[group] = self



    self.leanStep, self.leanOut = nil, nil
    local with = payload.seatLean == "with"
    local into, outOf = payload.seatLean == "in" or payload.seatLean == "around",
        payload.seatLean == "out" or payload.seatLean == "around"
    if self.pickedLean and with then
        seatLean(ctx, true)
    elseif self.pickedLean and not into then

        require('scripts.ProceduralChatter.HTN.Operators.Sequence.Actions.SeatPosture').restore(ctx)
    end
    if self.pickedLean and into then
        local lean = seatLean(ctx, true)
        if not lean.finished then self.leanStep = lean end
    end
    if self.pickedLean and outOf then self.leanOut = ctx end
    if lean then
        local t = FrameTiming.mark()
        local ok, why = self:_planLean(lean)
        FrameTiming.part("lean.plan", t)
        if not ok then return nil, why end
        self:_leanPhase(1)
        return true
    end
    if not self.approachKey and not self.leanStep then self:_play() end
    return true
end

local LEAN_WHOLE_BODY = 15






function Animate:_planLean(lean)
    local base = string.lower(lean.group)
    local plan = {
        from = { name = "from", group = base .. "_fromlean", startKey = "start", stopKey = "stop", bridge = true },
        to = { name = "to", group = base .. "_tolean", startKey = "start", stopKey = "stop", bridge = true },
    }
    if lean.upright then
        local into, _, out = LeanPose.groups(lean.height)
        plan.from.group, plan.to.group = out, into
    end
    local order = { plan.from }
    if lean.pieces then
        for i, piece in ipairs(lean.pieces) do

            order[#order + 1] = { name = piece.name, group = string.lower(piece.group),
                startKey = (i == 1 and not lean.upright) and "work start" or "start",
                stopKey = (i == #lean.pieces and not lean.upright) and "work stop" or "stop",
                cycles = piece.cycles, putAway = i == #lean.pieces }
        end
    else
        local work = string.lower(lean.work)
        plan.work = lean.keyed and not lean.upright and { group = work, startKey = "work start", stopKey = "work stop" }
            or { group = work, startKey = "start", stopKey = "stop", loop = not lean.keyed }
        plan.work.name = "work"
        order[#order + 1] = plan.work
    end
    order[#order + 1] = plan.to
    plan.order = order
    for _, phase in ipairs(order) do
        phase.start = AnimKeys.time(phase.group, phase.startKey)
        phase.stop = AnimKeys.time(phase.group, phase.stopKey)
        if not (phase.start and phase.start >= 0 and phase.stop and phase.stop > phase.start) then
            return nil, "lean_clip_missing:" .. phase.group
        end
        phase.cues = {}
    end
    for _, cue in ipairs(self.cues or {}) do
        local placed = false
        if cue.atKey then
            for _, phase in ipairs(order) do
                if (cue.piece == nil or cue.piece == phase.name) and not (lean.upright and phase.bridge) then
                    local keyTime = AnimKeys.time(phase.group, cue.atKey)
                    if keyTime and keyTime >= phase.start and keyTime <= phase.stop then
                        cue.at = (keyTime - phase.start) / (self.playOpts.speed or 1)
                        phase.cues[#phase.cues + 1] = cue
                        placed = true
                        break
                    end
                end
            end
            if not placed then return nil, "lean_cue_key:" .. tostring(cue.atKey) end
        else
            local into = order[2]
            for _, phase in ipairs(order) do
                if cue.piece == phase.name then into = phase; break end
            end
            into.cues[#into.cues + 1] = cue
        end
    end
    self.lean = plan
    LeanPose.cutOutro()
    LeanPose.cancelClips()
    LeanPose.setStage("work")
    return true
end

function Animate:_leanPhase(index)
    local phase = self.lean.order[index]
    self.lean.index = index
    self.lean.phase = phase.name
    self.lean.current = phase
    phase.startedAt = core.getSimulationTime()
    phase.observed = false
    local opts = { loops = 0, priority = anim.PRIORITY.Scripted, blendMask = LEAN_WHOLE_BODY, autoDisable = false,
        speed = self.playOpts.speed }
    if not phase.bridge then
        opts.blendMask = self.playOpts.blendMask or LEAN_WHOLE_BODY
        if phase.loop then

            opts.loops, opts.forceLoop = self.duration and 999 or (self.playOpts.loops or 1), true
        else
            opts.startKey, opts.stopKey = phase.startKey, phase.stopKey

            if phase.cycles then opts.loops = phase.cycles - 1 end
        end
    end
    active[phase.group] = self
    I.AnimationController.playBlendedAnimation(phase.group, opts)
    for _, cue in ipairs(phase.cues) do
        if cue.at == 0 and not cue.fired then
            cue.fired = true
            self:_fireCue(cue)
        end
    end
end



function Animate:_updateLean(now)
    if now >= self.leanCheckAt and not self.winding then
        self.leanCheckAt = now + 1
        local hold = self.leanHold
        local current = LeanPose.current()
        if not (current and current.token == hold.token and LeanPose.atFeet(hold)
            and LeanPose.counterValid(hold, current.object)) then
            self.leanFailed = true
            core.sendGlobalEvent("PC_HTNIntentFailed", { npcId = selfActor.id, key = "leanHold",
                token = hold.token, operation = "hold", reason = "lean_pose_lost" })
            return "failed", "lean_pose_lost"
        end
    end
    local lean = self.lean
    local phase = lean.current
    local elapsed = now - phase.startedAt
    for _, cue in ipairs(phase.cues) do
        if not cue.fired and elapsed >= cue.at then
            cue.fired = true
            if not cue.chance or math.random(100) <= cue.chance then self:_fireCue(cue) end
        end
    end
    local playing = anim.isPlaying(selfActor, phase.group)
    if playing then phase.observed = true end
    if phase.loop and self.duration and elapsed >= self.duration and not phase.cut then
        phase.cut = true
        anim.setLoopingEnabled(selfActor, phase.group, false)
    end
    if playing or (not phase.observed and elapsed < NEVER_PLAYING_GRACE) then return "running" end
    if not phase.observed then
        self.finished = true
        return "failed", "lean_clip_never_played:" .. phase.group
    end
    for _, cue in ipairs(phase.cues) do
        if not cue.fired then
            cue.fired = true
            self:_fireCue(cue)
        end
    end
    if active[phase.group] == self then active[phase.group] = nil end
    if lean.index < #lean.order then
        if not phase.bridge then anim.cancel(selfActor, phase.group) end
        self:_leanPhase(self.winding and self:_outroNext(lean.index) or lean.index + 1)
        return "running"
    end
    LeanPose.setStage("hold")
    LeanPose.playHold()
    self.finished = true
    self.completedByDuration = true
    return "done"
end



function Animate:_outroNext(index)
    local order = self.lean.order
    if index == 1 then return #order end
    if index < #order - 1 and order[#order - 1].putAway then return #order - 1 end
    return index + 1
end





function Animate:_beginOutro(now)
    local lean = self.lean
    local phase = lean.current
    self.winding = true
    if phase.name == "work" and not phase.loop then
        anim.cancel(selfActor, phase.group)
        for _, cue in ipairs(phase.cues) do
            cue.fired = true
            if cue.vfxId and self.cueHandles[cue.vfxId] then
                VfxPropManager.cleanup(cue.vfxId)
                self.cueHandles[cue.vfxId] = nil
            end
        end
        if active[phase.group] == self then active[phase.group] = nil end
        self:_leanPhase(#lean.order)
    elseif phase.loop or phase.cycles then
        anim.setLoopingEnabled(selfActor, phase.group, false)
    end
    local left, index = 0, lean.index
    while true do
        local step = lean.order[index]
        left = left + (step.stop - step.start) / (self.playOpts.speed or 1)
        if index >= #lean.order then break end
        index = self:_outroNext(index)
    end
    self.outroDeadline = now + left + 1
    LeanPose.setOutro(self)
end

function Animate:_updateOutro(now)
    if now > self.outroDeadline then return self:_cutOutro() end
    local status = self:_updateLean(now)
    if status == "running" then return end
    if status ~= "done" then return self:_cutOutro() end
    self:_releaseCueEffects()
    self.lean = nil
    LeanPose.setOutro(nil)
end



function Animate:_cutOutro()
    for _, phase in ipairs(self.lean.order) do
        if active[phase.group] == self then active[phase.group] = nil end
        anim.cancel(selfActor, phase.group)
    end
    self:_releaseCueEffects()
    self.lean = nil
    LeanPose.setOutro(nil)
    LeanPose.setStage("work")
end

function Animate:_releaseCueEffects()
    for vfxId in pairs(self.cueHandles or {}) do VfxPropManager.cleanup(vfxId) end
    self.cueHandles = {}
    for file in pairs(self.cueSounds or {}) do
        if not (self.cueSaySounds and self.cueSaySounds[file]) then core.sound.stopSoundFile3d(file, selfActor) end
    end
    self.cueSounds = {}
end


function Animate:_canWindDown()
    local current = LeanPose.current()
    return self.lean ~= nil and not self.winding and not self.finished and not self.leanFailed
        and current ~= nil and current.token == self.leanHold.token
        and anim.hasAnimation(selfActor)
end




function Animate.beginOutros(runId)
    local keep, handlers = {}, {}

    for _, handler in pairs(active) do
        if handler.lean and tostring(handler.runId) == tostring(runId) then handlers[handler] = true end
    end
    for handler in pairs(handlers) do
        if handler:_canWindDown() then handler:_beginOutro(core.getSimulationTime()) end
        if handler.winding then
            for vfxId in pairs(handler.cueHandles) do keep[vfxId] = true end
        end
    end
    return keep
end

function Animate:_play()
    local group, opts = self.group, self.playOpts
    local armBefore = anim.getActiveGroup(selfActor, anim.BONE_GROUP.RightArm)



    if not self.duration and anim.getCompletion(selfActor, group) then
        anim.cancel(selfActor, group)

        self.staleEnd = true
    end


    I.AnimationController.playBlendedAnimation(group, opts)
    SequenceKeptOverlay.claim(group)
    if self.baseLayer == "keep" then
        SequenceKeptOverlay.keepBase(group, self.runId)
    elseif self.baseLayer == "clear" then
        SequenceKeptOverlay.releaseBase()
    end


    if self.cues then
        local start
        for _, cue in ipairs(self.cues) do
            if cue.atKey then
                start = start or AnimKeys.time(group, opts.startKey or "start")
                local keyTime = AnimKeys.time(group, cue.atKey)
                if start and keyTime and keyTime >= start then
                    cue.at = (keyTime - start) / (opts.speed or 1)
                end
                PCLog.debug("[SequenceAnimate] cue key=%s group=%s keyTime=%s at=%.2f",
                    tostring(cue.atKey), tostring(group), tostring(keyTime), cue.at)
            end
        end
    end


    if self.cues then
        for _, cue in ipairs(self.cues) do
            if cue.at == 0 and not cue.fired and not cue.every and not cue.chance then
                cue.fired = true
                self:_fireCue(cue)
            end
        end
    end
    if self.rootTrack then
        local fwd = selfActor.rotation * util.vector3(0, 1, 0)
        local yaw = math.atan2(fwd.x, fwd.y)
        self.trackOrigin = { pos = selfActor.position, yaw = yaw, sin = math.sin(yaw), cos = math.cos(yaw) }
        self.trackStartKey = AnimKeys.time(group, "start") or 0
    end
    PCLog.debug("[SequenceAnimate] play group=%s loops=%s mask=%s speed=%s bridge=%s armBefore=%s", tostring(group),
        tostring(opts.loops), tostring(opts.blendMask), tostring(opts.speed), tostring(self.bridgeToAnimate),
        tostring(armBefore))
end

function Animate:_fireCue(cue)
    if cue.action == "prop.attach" then
        local spec = {}
        if type(cue.spec) == "table" then
            for k, v in pairs(cue.spec) do spec[k] = v end
        end
        spec.ref = spec.ref or cue.ref
        spec.id = spec.id or cue.ref or cue.vfxId
        spec.vfxId = cue.vfxId
        local handle, attachErr = VfxPropManager.attach(spec)
        if handle then
            if cue.persist then



                core.sendGlobalEvent("PC_SequenceHoldProp", {
                    runId = self.runId,
                    roleId = self.roleId,
                    actionId = self.actionId,
                    dispatchGeneration = self.dispatchGeneration,
                    ref = cue.ref,
                    vfxId = cue.vfxId,
                    spec = handle.restoreSpec or cue.spec,
                })
            else
                self.cueHandles[cue.vfxId] = handle
            end
        else
            PCLog.warn("[SequenceAnimate] cue attach failed ref=%s vfxId=%s err=%s",
                tostring(cue.ref), tostring(cue.vfxId), tostring(attachErr))
        end
    elseif cue.action == "prop.clear" then
        VfxPropManager.cleanup(cue.vfxId)
        self.cueHandles[cue.vfxId] = nil
        if self.runId and self.roleId then
            local cleared = VfxPropManager.cleanupRunRef(self.runId, cue.ref)
            cleared[#cleared + 1] = cue.vfxId
            for _, removedId in ipairs(cleared) do
                core.sendGlobalEvent("PC_SequenceHoldProp", {
                    runId = self.runId,
                    roleId = self.roleId,
                    actionId = self.actionId,
                    dispatchGeneration = self.dispatchGeneration,
                    vfxId = removedId,
                    clear = true,
                })
            end
        end
    elseif cue.action == "sound" and cue.file then
        if cue.registryId and cue.playback == "say" then


            core.sendGlobalEvent("PC_PlayVoiceLine", {
                actorId = selfActor.id,
                recordId = selfActor.recordId,
                audioId = cue.registryId,
                file = cue.file,
                voicePathResolved = true,
                duration = cue.options and cue.options.duration or nil,
                source = "sequence",
                runId = self.runId,
                roleId = self.roleId,
                actionId = self.actionId,
                dispatchGeneration = self.dispatchGeneration,
            })
            self.cueSounds[cue.registryId] = true
            self.cueSaySounds = self.cueSaySounds or {}
            self.cueSaySounds[cue.registryId] = true
        else
            core.sound.playSoundFile3d(cue.file, selfActor, cue.options or {})
            self.cueSounds[cue.file] = true
        end
        PCLog.debug("[SequenceAnimate] sound cue file=%s registry=%s loop=%s", tostring(cue.file),
            tostring(cue.registryId), tostring(cue.options and cue.options.loop == true))
    elseif cue.action == "vfx" then
        if cue.file then
            core.sound.playSoundFile3d(cue.file, selfActor, cue.options or {})
            self.cueSounds[cue.file] = true
        end
        if cue.model then
            anim.addVfx(selfActor, cue.model, { boneName = cue.bone, particleTextureOverride = cue.particle })
            PCLog.debug("[SequenceAnimate] vfx cue model=%s particle=%s file=%s", tostring(cue.model),
                tostring(cue.particle), tostring(cue.file))
        else
            PCLog.warn("[SequenceAnimate] vfx cue has no model run=%s action=%s",
                tostring(self.runId), tostring(self.actionId))
        end
    elseif cue.action == "speak" and type(cue.line) == "table" and cue.line.audioId then


        core.sendGlobalEvent("PC_PlayVoiceLine", {
            actorId = selfActor.id,
            recordId = selfActor.recordId,
            audioId = cue.line.audioId,
            text = cue.line.text,
            duration = cue.line.duration,
            file = cue.line.file,
            voicePathResolved = cue.line.voicePathResolved == true,
            source = "sequence",
            runId = self.runId,
            roleId = self.roleId,
            actionId = self.actionId,
            dispatchGeneration = self.dispatchGeneration,
        })
    elseif cue.action == "orient" then
        self.orientCue = {
            targetNpcId = cue.targetNpcId,
            yaw = tonumber(cue.yaw),
            thresholdRad = math.rad(tonumber(cue.thresholdDegrees) or 15),
        }
    end
end




function Animate:_playExit(n)
    self.exitPending = false
    local exitGroup = self.group .. "x" .. n
    local opts = self.playOpts or {}
    anim.cancel(selfActor, self.group)
    I.AnimationController.playBlendedAnimation(exitGroup, {
        loops = 0, priority = opts.priority, blendMask = opts.blendMask, speed = opts.speed,
    })
    self.exitGroup = exitGroup
    self.exitStartedAt = core.getSimulationTime()
    active[exitGroup] = self
    PCLog.debug("[SequenceAnimate] exit group=%s run=%s", exitGroup, tostring(self.runId))
end





function Animate:_beginApproach(now)
    local plan = self.approachPlan
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local from = selfActor.position
    self.approach = {
        from = from, to = util.vector3(plan.to.x, plan.to.y, from.z),
        fromYaw = math.atan2(fwd.x, fwd.y), toYaw = plan.toYaw,
        runId = plan.runId, actionId = plan.actionId, dispatchGeneration = plan.dispatchGeneration,
    }
    self.approachAt = now
    local walk = WalkLerp.begin(from, self.approach.fromYaw, self.approach.to, plan.toYaw, APPROACH_WALK)
    self.approach.walk = walk
    self.approachWait = APPROACH_WAIT + (walk and walk.duration or 0)
    if not plan.stay then
        self.stoodAt = { pos = from, yaw = self.approach.fromYaw, runId = plan.runId,
            actionId = plan.actionId, dispatchGeneration = plan.dispatchGeneration }
    end
end

function Animate:_lerpApproach()
    local a = self.approach
    if a.walk then
        local x, y, _, yaw, done = WalkLerp.drive(a.walk, core.getSimulationTime() - self.approachAt)
        selfActor.controls.yawChange = 0
        core.sendGlobalEvent("PC_SequencePoseApply", {
            npcId = selfActor.id, runId = a.runId, actionId = a.actionId, dispatchGeneration = a.dispatchGeneration,
            position = { x = x, y = y, z = a.from.z }, yaw = yaw, final = done,
        })
        if done then self.approach = nil end
        return
    end
    local alpha = math.min(1, (core.getSimulationTime() - self.approachAt) / APPROACH_LERP)
    local diff = a.toYaw - a.fromYaw
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    local pos = a.from + (a.to - a.from) * alpha
    selfActor.controls.yawChange = 0
    core.sendGlobalEvent("PC_SequencePoseApply", {
        npcId = selfActor.id, runId = a.runId, actionId = a.actionId, dispatchGeneration = a.dispatchGeneration,
        position = { x = pos.x, y = pos.y, z = a.from.z }, yaw = a.fromYaw + diff * alpha, final = alpha >= 1,
    })
    if alpha >= 1 then self.approach = nil end
end



function Animate:_followTrack(dt)
    local clipTime = anim.getCurrentTime(selfActor, self.group)
    if not clipTime then return end
    local o = self.trackOrigin
    local t = clipTime - self.trackStartKey + TRACK_LAND_FRAMES * (dt or 0) * (self.playOpts.speed or 1)
    local x, y, yaw = sampleTrack(self.rootTrack, t)
    x, y = x * self.trackScale, y * self.trackScale
    selfActor.controls.yawChange = 0
    core.sendGlobalEvent("PC_SequencePoseApply", {
        npcId = selfActor.id, runId = self.runId, actionId = self.trackAction,
        dispatchGeneration = self.dispatchGeneration,
        position = { x = o.pos.x + o.cos * x + o.sin * y, y = o.pos.y - o.sin * x + o.cos * y, z = o.pos.z },
        yaw = o.yaw + yaw, final = false,
    })
end

function Animate:updateVisuals(ctx, dt)
    if self.walk then
        self.walk:updateVisuals(ctx, dt)
        return
    end
    if self.approach then
        self:_lerpApproach()
        return
    end
    if self.trackOrigin then
        self:_followTrack(dt)
        return
    end
    local cue = self.orientCue
    if not cue then
        self:_holdFacing(ctx, dt)
        return
    end
    local targetYaw = cue.yaw
    if cue.targetNpcId then
        local target = nil
        local wanted = tostring(cue.targetNpcId)
        for _, candidate in ipairs(nearby.actors) do
            if tostring(candidate.id) == wanted then
                target = candidate
                break
            end
        end
        if not target then return end
        local delta = target.position - selfActor.position
        targetYaw = math.atan2(delta.x, delta.y)
    end
    if targetYaw == nil then return end
    if ctx.intent and ctx.intent.seatedSequence and ctx.intent.assignedSeat then
        targetYaw = SeatPose.capSequenceAngle(ctx.intent.assignedSeat, targetYaw)
    end
    self.orientTargetYaw = targetYaw
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local current = math.atan2(fwd.x, fwd.y)
    local diff = targetYaw - current
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    if math.abs(diff) <= cue.thresholdRad then
        selfActor.controls.yawChange = 0
        self.orientCue = nil
        self.orientTargetYaw = nil
        return
    end
    local maxDelta = 5.0 * (dt or 0)
    selfActor.controls.yawChange = util.clamp(diff, -maxDelta, maxDelta)
end

function Animate:_holdFacing(ctx, dt)
    if not self.holdYaw or not self.observedPlaying or (ctx.intent and ctx.intent.seatedSequence) then return end
    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
    local current = math.atan2(fwd.x, fwd.y)
    local diff = self.holdYaw - current
    while diff > math.pi do diff = diff - 2 * math.pi end
    while diff < -math.pi do diff = diff + 2 * math.pi end
    selfActor.controls.yawChange = 0
    if math.abs(diff) <= HOLD_TOLERANCE then return end
    local step = HOLD_RATE * (dt or 0)
    core.sendGlobalEvent("PC_SequencePoseApply", {
        npcId = selfActor.id, runId = self.runId, actionId = self.holdAction,
        dispatchGeneration = self.dispatchGeneration,
        position = { x = selfActor.position.x, y = selfActor.position.y, z = selfActor.position.z },
        yaw = current + util.clamp(diff, -step, step), final = false,
    })
end

function Animate:update(now)

    if self.winding then return "running" end
    if self.lean then return self:_updateLean(now) end
    if self.leanStep then
        local status, why = self.leanStep:update(now)
        if status ~= "done" then return status, why end
        self.leanStep = nil
        if self.leanAfter then
            self.leanAfter = nil
            return "done"
        end
        self.startedAt = now
        if not self.approachKey then self:_play() end
        return "running"
    end
    if self.retreatKey then
        local ok = SequencePoseAcks.consume(self.retreatKey)
        if ok == nil and now - self.approachAt <= (self.approachWait or APPROACH_WAIT) then return "running" end
        self.retreatKey = nil
        if ok then self.stoodAt = nil end
        return "done"
    end
    local status, why = self:_updateClip(now)
    local back = self.stoodAt
    if status == "done" and back then
        local fwd = selfActor.rotation * util.vector3(0, 1, 0)
        self.approach = {
            from = selfActor.position, to = back.pos,
            fromYaw = math.atan2(fwd.x, fwd.y), toYaw = back.yaw,
            runId = back.runId, actionId = back.actionId, dispatchGeneration = back.dispatchGeneration,
        }
        local walk = WalkLerp.begin(self.approach.from, self.approach.fromYaw, back.pos, back.yaw, APPROACH_WALK)
        self.approach.walk = walk
        self.approachWait = APPROACH_WAIT + (walk and walk.duration or 0)
        self.approachAt = now
        self.retreatKey = tostring(back.runId) .. ":" .. tostring(back.actionId) .. ":"
            .. tostring(back.dispatchGeneration)
        return "running"
    end
    if status == "done" and self.leanOut then
        local lean = seatLean(self.leanOut, false)
        self.leanOut = nil
        if not lean.finished then
            self.leanStep, self.leanAfter = lean, true
            return "running"
        end
    end
    return status, why
end

function Animate:_updateClip(now)
    if self.equipmentError then return "failed", self.equipmentError end
    if self.walk then
        local status, why = self.walk:update(now)
        if status == "running" then return "running" end
        self.walk:stop()
        self.walk = nil
        local short = self.approachPlan.to - selfActor.position
        if status ~= "done" or math.sqrt(short.x * short.x + short.y * short.y) > MAX_LERP then
            self.finished = true
            return "failed", status == "done" and "approach_short" or (why or "approach_unreachable")
        end
        self:_beginApproach(now)
        return "running"
    end
    if self.approachKey then
        local ok = SequencePoseAcks.consume(self.approachKey)
        if ok == false then
            self.finished = true
            return "failed", "approach_failed"
        end
        if ok == nil then
            if now - self.approachAt > (self.approachWait or APPROACH_WAIT) then
                self.finished = true
                return "failed", "approach_timeout"
            end
            return "running"
        end
        self.approachKey = nil
        self.startedAt = now
        self:_play()
        return "running"
    end
    local elapsed = now - self.startedAt


    if self.cues then
        for _, cue in ipairs(self.cues) do
            if not cue.fired and elapsed >= cue.at then
                if cue.every then
                    repeat cue.at = cue.at + cue.every until cue.at > elapsed
                else
                    cue.fired = true
                end
                if not cue.chance or math.random(100) <= cue.chance then
                    self:_fireCue(cue)
                end
            end
        end
    end
    if self.exitGroup then
        if anim.isPlaying(selfActor, self.exitGroup) then
            self.exitObserved = true
            return "running"
        end
        if self.exitObserved or now - self.exitStartedAt > EXIT_START_GRACE then
            self.finished = true
            self.completedByDuration = true
            return "done"
        end
        return "running"
    end
    if self.exitPending then
        if now < self.exitDeadline then return "running" end
        self.exitPending = false
        self.finished = true
        self.completedByDuration = true
        return "done"
    end





    local playing = anim.isPlaying(selfActor, self.group)
    if playing then self.observedPlaying = true end
    local equipment = self.equipmentPresentation
    if equipment and not playing and (self.observedPlaying or self.endedNaturally)
        and (not equipment.handle or not equipment.closed) then
        return "failed", "equipment_presentation_interrupted"
    end
    if self.baseLayer == "keep" and playing then
        self.finished = true
        self.completedByDuration = true
        return "done"
    end
    if self.finishDeadline then
        if playing and now < self.finishDeadline then return "running" end
        self.finished = true
        self.completedByDuration = true
        return "done"
    end
    if not self.observedPlaying and not self.duration and elapsed > NEVER_PLAYING_GRACE then
        self.finished = true
        return "failed", "animation_never_played"
    end
    if self.duration and self.duration > 0 and elapsed >= self.duration then
        if self.finishLoop and playing then
            anim.setLoopingEnabled(selfActor, self.group, false)
            self.finishDeadline = now + FINISH_LOOP_WAIT
            return "running"
        end
        if self.exits and self.observedPlaying and not self.exitAttempted then
            self.exitAttempted = true
            self.exitPending = true
            self.exitDeadline = now + EXIT_KEY_WAIT
            return "running"
        end
        if not self.observedPlaying and not self.warnedUnobserved then
            self.warnedUnobserved = true
            PCLog.warn("[SequenceAnimate] duration completed without observing group=%s run=%s action=%s",
                tostring(self.group), tostring(self.runId), tostring(self.actionId))
        end
        self.finished = true
        self.completedByDuration = true
        return "done"
    end
    if self.endedNaturally and not self.duration then
        self.finished = true
        return "done"
    end
    if playing then return "running" end
    if self.observedPlaying then
        PCLog.debug("[SequenceAnimate] ended group=%s elapsed=%.2f", tostring(self.group), elapsed)
        self.finished = true
        return "done"
    end
    return "running"
end

function Animate:stop()

    if self:_canWindDown() then self:_beginOutro(core.getSimulationTime()) end
    if self.winding then return end
    if self.lean then

        for _, phase in ipairs(self.lean.order) do
            local group = phase.group
            if active[group] == self then active[group] = nil end
            if not self.finished then anim.cancel(selfActor, group) end
        end
        for vfxId in pairs(self.cueHandles or {}) do VfxPropManager.cleanup(vfxId) end
        self.cueHandles = {}
        for file in pairs(self.cueSounds or {}) do
            if not (self.cueSaySounds and self.cueSaySounds[file]) then core.sound.stopSoundFile3d(file, selfActor) end
        end
        self.cueSounds = {}
        self.lean = nil
        return
    end
    if self.leanStep then
        self.leanStep:stop()
        self.leanStep = nil
    end
    EquipmentPresentation.close(self.equipmentPresentation)
    if self.walk then
        self.walk:stop()
        self.walk = nil
    end
    if self.approach and self.approach.walk then WalkLerp.stop(self.approach.walk) end
    if self.stoodAt then


        local back = self.stoodAt
        self.stoodAt, self.approach, self.retreatKey = nil, nil, nil
        core.sendGlobalEvent("PC_SequencePoseApply", {
            npcId = selfActor.id, runId = back.runId, actionId = back.actionId,
            dispatchGeneration = back.dispatchGeneration,
            position = { x = back.pos.x, y = back.pos.y, z = back.pos.z }, yaw = back.yaw,
            final = true, restore = true,
        })
    end
    if self.group and active[self.group] == self then active[self.group] = nil end
    self.exitPending = false
    if self.exitGroup then
        if active[self.exitGroup] == self then active[self.exitGroup] = nil end
        if not self.finished then anim.cancel(selfActor, self.exitGroup) end
    end
    if self.orientCue then
        selfActor.controls.yawChange = 0
        self.orientCue = nil
    end
    self.orientTargetYaw = nil
    self.seatOffset = nil

    for vfxId in pairs(self.cueHandles or {}) do
        VfxPropManager.cleanup(vfxId)
    end
    self.cueHandles = {}
    for file in pairs(self.cueSounds or {}) do
        if self.cueSaySounds and self.cueSaySounds[file] then


        else
            core.sound.stopSoundFile3d(file, selfActor)
        end
    end
    self.cueSounds = {}

    if self.baseLayer == "keep" and self.observedPlaying then return end
    if self.bridgeToAnimate and self.finished and (self.completedByDuration or self.observedPlaying) then
        SequenceKeptOverlay.keep(self.group, self.runId)
        return
    end
    if self.finished and not self.completedByDuration then return end
    if self.keepPlaying and self.completedByDuration then return end
    if self.group then
        anim.cancel(selfActor, self.group)
    end
end

return Animate
