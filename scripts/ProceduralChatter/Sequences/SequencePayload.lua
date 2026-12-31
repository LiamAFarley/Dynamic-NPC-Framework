


local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local SequenceSpeakResolver = require("scripts.ProceduralChatter.Sequences.SequenceSpeakResolver")
local SequenceTeardown = require("scripts.ProceduralChatter.Sequences.SequenceTeardown")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local ScalePolicy = require("scripts.ProceduralChatter.Shared.ScalePolicy")
local SequenceHeightRatio = require("scripts.ProceduralChatter.Sequences.SequenceHeightRatio")
local SoundResolver = require("scripts.ProceduralChatter.Shared.SoundResolver")
local storage = require('openmw.storage')
local util = require('openmw.util')
local vfs = require('openmw.vfs')
local PropAlignment = require("scripts.ProceduralChatter.Shared.PropAlignment")
local EquipmentFit = require("scripts.ProceduralChatter.Shared.EquipmentFit")
local LeanShape = require("scripts.ProceduralChatter.Shared.LeanShape")


local FACE_PARTNER_DEGREES = 0.01

local BAR_REACH_SITTER, BAR_REACH_SERVER = 49, 73

local M = {}

function M.new(deps)
    local ACTION_TIMEOUTS = deps.ACTION_TIMEOUTS
    local actorFor = deps.actorFor
    local cueVfxIdFor = deps.cueVfxIdFor
    local log = deps.log
    local vfxIdFor = deps.vfxIdFor
    local runtime = {}






    local function boundsFit(spec, target, placed)
        local refs = spec.boundsFit.refs
        local ref = refs[1]
        for _, candidate in ipairs(refs) do
            if candidate.type and target and candidate.type == target.itemType then ref = candidate break end
        end
        local fit = PropAlignment.resolve({ mesh = ref.from, meshTransforms = spec.meshTransforms,
            transform = spec.transform })
        if ref.rule == "origin" or not (target and target.centre) then
            local out = {}
            for key, value in pairs(fit) do out[key] = value end
            out.scale = (out.scale or 1) * placed
            return out
        end
        local rc, rs, c, sz = ref.centre, ref.size, target.centre, target.size
        local side = ref.rule == "top" and 1 or -1
        local refAnchor = { rc[1], rc[2], rc[3] + side * rs[3] }
        local anchor = { c[1], c[2], c[3] + side * (sz and sz[3] or rs[3]) }
        local quarter = false
        if sz then
            local refLong, long = rs[1] > rs[2] * 1.5 and 1 or rs[2] > rs[1] * 1.5 and 2 or nil,
                sz[1] > sz[2] * 1.5 and 1 or sz[2] > sz[1] * 1.5 and 2 or nil
            quarter = refLong ~= nil and long ~= nil and refLong ~= long
        end
        return PropAlignment.refit(fit, refAnchor, anchor, quarter, placed)
    end

    local function selectMesh(run, spec, ref, actor)
        if not (spec and (spec.pickMeshOnce or spec.meshFromTarget)) then return spec end
        run.propMeshes = run.propMeshes or {}
        local selected = run.propMeshes[ref]
        local target = spec.meshFromTarget and run.targets and run.targets[spec.meshFromTarget]
        local preferred = target and target.model and PropAlignment.meshKey(target.model)

        if selected and preferred and PropAlignment.meshKey(selected) ~= preferred then selected = nil end
        if not selected then

            local shared = spec.meshFromTarget and run.targetMeshes and run.targetMeshes[spec.meshFromTarget]
            preferred = preferred or (shared and PropAlignment.meshKey(shared))
            local available = {}
            for _, mesh in ipairs(spec.meshes or {}) do
                if vfs.fileExists(mesh) then
                    if preferred and PropAlignment.meshKey(mesh) == preferred then
                        selected = mesh
                        break
                    end
                    available[#available + 1] = mesh
                end
            end

            if not selected and preferred and spec.boundsFit and target and target.centre and target.model
                and vfs.fileExists(target.model) then
                selected = target.model
            end
            selected = selected or (#available > 0 and available[math.random(#available)] or nil)
            if not selected then return nil end
            run.propMeshes[ref] = selected
            if spec.meshFromTarget then
                run.targetMeshes = run.targetMeshes or {}
                run.targetMeshes[spec.meshFromTarget] = run.targetMeshes[spec.meshFromTarget] or selected
            end
            SequenceRunStore.update(run.runId, { propMeshes = run.propMeshes, targetMeshes = run.targetMeshes })
        end
        local resolved = {}
        for key, value in pairs(spec) do resolved[key] = value end
        resolved.mesh = selected
        if spec.boundsFit and not PropAlignment.resolve(resolved) then

            local placed = spec.worldScale and 1 or tonumber(target and target.scale) or 1
            resolved.meshTransforms = { [selected] = boundsFit(spec, target, placed) }
        end
        resolved.boundsFit = nil
        if spec.fixedScale and actor then
            local fit = PropAlignment.resolve(resolved)
            local transform = {}
            for key, value in pairs(fit or {}) do transform[key] = value end
            local scale = ScalePolicy.getObjectScale(actor)
            transform.scale = (transform.scale or 1) / scale
            if transform.translation then
                local p = transform.translation
                transform.translation = { p[1] / scale, p[2] / scale, p[3] / scale }
            end
            resolved.transform, resolved.meshTransforms = transform, nil
        elseif type(spec.worldScale) == "table" and actor then
            local transform = {}
            for key, value in pairs(PropAlignment.resolve(resolved) or {}) do transform[key] = value end

            local placed = target and preferred and PropAlignment.meshKey(selected) == preferred
                and tonumber(target.scale) or 1
            transform.scale = (transform.scale or 1) * placed
            local body = PropAlignment.bodyScale(actor)

            for _, axis in ipairs(spec.worldScale.keep or {}) do
                body[({ x = 1, y = 2, z = 3 })[axis]] = 1
            end
            transform.bodyScale = body
            transform.bodyBasis = spec.worldScale.basis
            resolved.transform, resolved.meshTransforms = transform, nil
        end
        return resolved
    end

    local function stepTargetPoint(run, step)
        if not step.target then return nil, "missing_target" end
        local tname, slot = tostring(step.target):match("^([^%.]+)%.(.+)$")
        tname = tname or tostring(step.target)
        local descriptor = run.targets and run.targets[tname]
        if not descriptor then return nil, "unresolved_target:" .. tostring(tname) end
        slot = slot or "approach"
        local point = descriptor.slots and descriptor.slots[slot]
        if not point then return nil, "unknown_slot:" .. tostring(slot) end

        local share = tonumber(point.reachScale)
        local participant = share and step.role and run.participants and run.participants[tostring(step.role)]
        local actor = participant and actorFor(participant.npcId)
        if actor and point.anchorX then
            local k = 1 + share * (ScalePolicy.bodyReachScale(actor) - 1)
            local scaled = {}
            for key, value in pairs(point) do scaled[key] = value end
            scaled.x = point.anchorX + (point.x - point.anchorX) * k
            scaled.y = point.anchorY + (point.y - point.anchorY) * k
            return scaled
        end
        return point
    end




    local function effectivePropSpec(def, step)
        local spec = def.props and step.ref and def.props[step.ref] or nil
        if step.mesh or step.meshList or step.meshes or step.boneName or step.bone or step.loop ~= nil then
            local copy = {}
            for k, v in pairs(spec or {}) do copy[k] = v end
            copy.mesh = copy.mesh or step.mesh
            copy.meshes = copy.meshes or step.meshList or step.meshes
            copy.bone = step.boneName or step.bone or copy.bone
            if step.loop ~= nil then copy.loop = step.loop end
            spec = copy
        end
        return spec
    end




    local function heldSeatFor(npcId)
        if not npcId then return nil end


        local entry = storage.globalSection("PC_SeatHolds"):getCopy(tostring(npcId))
        if type(entry) ~= "table" or not entry.objectId then return nil end
        return entry
    end

    local function participantActor(run, roleId)
        local participant = roleId and run.participants and run.participants[tostring(roleId)]
        local actor = participant and actorFor(participant.npcId)
        if actor and Utils.isObjValid(actor) then return actor end
        return nil
    end


    local function stepRatio(run, step, roleId)
        local actor = participantActor(run, roleId)
        local partner = participantActor(run, step.heightRatio.partner)
        return SequenceHeightRatio.forStep(step, actor, partner)
    end

    local function buildPayload(run, def, step, depth, roleId)
        depth = tonumber(depth) or 0
        roleId = step.role or roleId
        local payload = { timeout = step.timeout or ACTION_TIMEOUTS[step.action] or 30,
            whilePosture = step['while'] or (run.trackLayers and run.trackLayers['while']) }
        local action = step.action
        if action == "parallel" or action == "group" then



            if depth > 4 then
                return nil, "composite_too_deep"
            end
            local subs = step.steps
            if type(subs) ~= "table" or #subs == 0 then
                return nil, "composite_requires_steps"
            end
            local items = {}
            local maxChildTimeout = 0
            local sumChildTimeout = 0
            for i, sub in ipairs(subs) do
                local subPayload, subErr = buildPayload(run, def, sub, depth + 1, roleId)
                if not subPayload then
                    return nil, "composite_child_" .. tostring(i) .. ":" .. tostring(subErr)
                end
                local childTimeout = tonumber(subPayload.timeout) or 0
                if childTimeout > maxChildTimeout then maxChildTimeout = childTimeout end
                sumChildTimeout = sumChildTimeout + childTimeout
                items[#items + 1] = {
                    action = sub.action,
                    id = sub.id or ("item" .. tostring(i)),
                    payload = subPayload,
                }
            end
            payload[action] = { items = items }


            if step.completion == "first" then
                payload.completion = "first"
            end



            local siblingLineSeconds = nil
            for _, item in ipairs(items) do
                local line = item.payload and item.payload.line
                if type(line) == "table" and tonumber(line.duration) then
                    siblingLineSeconds = tonumber(line.duration)
                    break
                end
            end
            if siblingLineSeconds then
                for i, sub in ipairs(subs) do
                    if sub.durationFrom == "line" and items[i] and items[i].payload then
                        items[i].payload.duration = siblingLineSeconds
                        items[i].payload.timeout = siblingLineSeconds + 5
                        if (tonumber(items[i].payload.timeout) or 0) > maxChildTimeout then
                            maxChildTimeout = tonumber(items[i].payload.timeout)
                        end
                    end
                end
            end
            if step.timeout == nil then


                local budget = (action == "group") and sumChildTimeout or maxChildTimeout
                payload.timeout = math.max(tonumber(payload.timeout) or 0, budget + 5)
            end
        elseif action == "animate" then
            if step.animation == "$routine" then
                payload.animation = run.routinePolicy and run.routinePolicy.animation
                if type(payload.animation) ~= "string" or payload.animation == "" then
                    return nil, "routine_animation_missing"
                end
            else
                payload.animation = step.animation
            end

            local choice = type(step.animationChoices) == "table"
                and step.animationChoices[math.random(#step.animationChoices)] or nil
            if choice then payload.animation = choice.animation end
            local choiceMeshes = choice and choice.propMeshes or nil
            payload.loops = step.loops or 1

            local loopsMax = tonumber(step.loopsMax)
            if loopsMax and tonumber(step.loops) then payload.loops = math.random(step.loops, loopsMax) end
            payload.mask = step.mask
            payload.speed = step.speed
            payload.forceLoop = step.forceLoop
            payload.duration = step.duration
            local durationMax = tonumber(step.durationMax)
            if durationMax and tonumber(step.duration) then
                payload.duration = step.duration + math.random() * (durationMax - step.duration)
            end
            payload.exits = step.exits
            payload.finishLoop = step.finishLoop
            payload.priority = step.priority
            payload.keepPlaying = step.keepPlaying
            payload.startKey = step.startKey
            payload.stopKey = step.stopKey
            payload.rootTrack = step.rootTrack
            payload.rootTrackScale = step.rootTrackScale
            if step.lean then


                local participant = run.participants and run.participants[roleId]
                local hold = participant and PCIntentStore.getKey(participant.npcId, "leanHold")
                if not (hold and hold.phase == "settled" and tostring(hold.runId) == tostring(run.runId)) then
                    return nil, "lean_not_held"
                end
                local variant = LeanShape.variantAt(step.fitVariants, hold.height)
                if not variant then return nil, "lean_height_unsupported:" .. tostring(hold.height) end
                local work = type(step.lean) == "table" and step.lean.work or nil
                local pieces
                if type(step.lean) == "table" and step.lean.pieces then

                    pieces = {}
                    for _, piece in ipairs(step.lean.pieces) do
                        local suffix, cycles = piece, nil
                        if type(piece) == "table" then
                            suffix, cycles = piece.loop, math.random(piece.loops, piece.loopsMax or piece.loops)
                        end
                        pieces[#pieces + 1] = { name = suffix, group = variant.animation .. "_" .. suffix,
                            cycles = cycles }
                    end
                end
                payload.animation = variant.animation
                payload.lean = { token = hold.token, height = hold.height, group = variant.animation,
                    upright = type(step.lean) == "table" and step.lean.upright or nil,
                    work = work and (variant.animation .. work) or variant.animation, keyed = work == nil,
                    pieces = pieces }
            elseif step.fitVariants then
                local surface = run.seatedRoles and run.seatedRoles[roleId]
                    and run.seatSurfaces and run.seatSurfaces[roleId]
                local animation, resolved = require("scripts.ProceduralChatter.Shared.SurfaceFit")
                    .tableClip(surface, step.fitVariants)
                if resolved then
                    payload.animation, payload.tableFit = animation, resolved
                elseif depth == 0 and run.definitionId and def.stepById and def.stepById[step.id] == step then
                    payload.fitRef = run.definitionId
                else
                    payload.fitVariants = step.fitVariants
                end
            end
            payload.weaponVariants = step.weaponVariants
            if step.equipmentPresentation then
                local spec, why = EquipmentFit.forActor(step.equipmentPresentation, participantActor(run, roleId))
                if not spec then return nil, why end
                payload.equipmentPresentation = spec
            end
            payload.baseLayer = step.baseLayer
            payload.seatLean = step.seatLean
            if step.standAt then
                local point, err = stepTargetPoint(run, { target = step.standAt, role = roleId })
                if not point then return nil, "stand_at:" .. tostring(err) end
                payload.standAt = { x = point.x, y = point.y, yaw = tonumber(point.yaw) or 0 }
            end



            if type(step.cues) == "table" and #step.cues > 0 then
                local cues = {}
                local animationMesh

                local rep = run.repeats and run.repeats[step.id]
                local lastPass = rep == nil or (rep.remaining ~= nil and rep.remaining <= 0)
                for _, cue in ipairs(step.cues) do
                    local cueAction = tostring(cue.action or "")
                    if cue.lastPass == true and not lastPass then cueAction = "" end
                    if cueAction == "prop.attach" or cueAction == "prop.clear" then
                        local entry = {
                            at = tonumber(cue.at),
                            atKey = cue.atKey,
                            piece = cue.piece,
                            action = cueAction,
                            ref = cue.ref,
                            persist = cue.persist == true,
                            vfxId = cueVfxIdFor(run.runId, step, cue),
                        }
                        if cueAction == "prop.attach" then
                            local spec = def.props and cue.ref and def.props[cue.ref] or nil


                            local mount = type(step.propBones) == "table" and step.propBones[cue.ref] or nil
                            local chosenMesh = choiceMeshes and choiceMeshes[cue.ref] or nil
                            if cue.mesh or cue.meshList or cue.bone or cue.loop ~= nil or mount or chosenMesh then
                                local copy = {}
                                for k, v in pairs(spec or {}) do copy[k] = v end
                                copy.mesh = chosenMesh or cue.mesh or copy.mesh
                                copy.meshes = copy.meshes or cue.meshList
                                copy.bone = mount or copy.bone or cue.bone
                                if cue.loop ~= nil then copy.loop = cue.loop end
                                spec = copy
                            end
                            if spec and (spec.pickMeshOnce or spec.meshFromTarget) then
                                spec = selectMesh(run, spec, cue.ref, participantActor(run, roleId))
                                if not spec then return nil, "prop_mesh_unavailable:" .. tostring(cue.ref) end
                                animationMesh = animationMesh or spec.mesh
                            end
                            if spec then entry.spec = spec end
                        end
                        cues[#cues + 1] = entry
                    elseif cueAction == "sound" then
                        local entry = {
                            at = tonumber(cue.at),
                            atKey = cue.atKey,
                            piece = cue.piece,
                            every = tonumber(cue.every),
                            chance = tonumber(cue.chance),
                            action = "sound",
                            file = cue.file,
                            options = cue.options,
                        }



                        if cue.sound then
                            local resolved = SoundResolver.get(cue.sound)
                            if resolved then
                                entry.registryId = resolved.id
                                entry.playback = resolved.playback
                                entry.file = resolved.file
                                if not entry.options and resolved.duration then
                                    entry.options = { duration = resolved.duration }
                                end
                            else
                                entry.file = cue.sound
                            end
                        end
                        cues[#cues + 1] = entry
                    elseif cueAction == "speak" then




                        local participant = step.role and run.participants and run.participants[tostring(step.role)]
                        local speaker = participant and actorFor(participant.npcId) or nil
                        if tonumber(cue.chance) and math.random() * 100 >= tonumber(cue.chance) then
                            speaker = nil
                        end
                        if speaker and Utils.isObjValid(speaker) then
                            local listener = nil
                            for _, other in pairs(run.participants or {}) do
                                if tostring(other.npcId) ~= tostring(participant.npcId) then
                                    local candidate = actorFor(other.npcId)
                                    if candidate and Utils.isObjValid(candidate) then
                                        listener = candidate
                                        break
                                    end
                                end
                            end
                            local cueCycleState = nil
                            if cue.pick == "cycle" then
                                run.speakBags = run.speakBags or {}
                                cueCycleState = run.speakBags
                            end
                            local linePayload, reason = SequenceSpeakResolver.resolve(speaker, listener, cue, cueCycleState)
                            if cueCycleState then
                                SequenceRunStore.update(run.runId, { speakBags = run.speakBags })
                            end
                            if linePayload then
                                cues[#cues + 1] = {
                                    at = tonumber(cue.at),
                                    atKey = cue.atKey,
                                    piece = cue.piece,
                                    action = "speak",
                                    line = linePayload,
                                }
                            else
                                log("cue speak unresolved (%s) step=%s", tostring(reason), tostring(step.id))
                            end
                        end
                    elseif cueAction == "orient" then


                        local entry = {
                            at = tonumber(cue.at),
                            atKey = cue.atKey,
                            piece = cue.piece,
                            action = "orient",
                            yaw = tonumber(cue.yaw),
                            thresholdDegrees = tonumber(cue.thresholdDegrees) or 15,
                        }
                        if cue.toward then
                            local targetParticipant = run.participants and run.participants[tostring(cue.toward)]
                            if targetParticipant then
                                entry.targetNpcId = targetParticipant.npcId
                            end
                        end
                        cues[#cues + 1] = entry
                    elseif cueAction == "vfx" then
                        cues[#cues + 1] = {
                            at = tonumber(cue.at),
                            atKey = cue.atKey,
                            piece = cue.piece,
                            every = tonumber(cue.every),
                            chance = tonumber(cue.chance),
                            action = "vfx",
                            model = cue.model,
                            static = cue.static,
                            bone = cue.bone,
                            particle = cue.particle,
                            file = cue.file,
                            options = cue.options,
                        }
                    end
                end
                payload.cues = cues
                if type(payload.animation) == "string" and payload.animation:find("{mesh}", 1, true) then
                    local stem = animationMesh and animationMesh:match("([^/]+)%.nif$")
                    if not stem then return nil, "animation_mesh_unresolved" end
                    payload.animation = payload.animation:gsub("{mesh}", function() return stem end)
                end
            end
        elseif action == "wait" then
            payload.seconds = step.seconds
            local secondsMax = tonumber(step.secondsMax)
            if secondsMax and tonumber(step.seconds) then
                payload.seconds = step.seconds + math.random() * (secondsMax - step.seconds)
            end
            payload.timeout = math.max(tonumber(payload.timeout) or 60, (tonumber(payload.seconds) or 0) + 3)
            payload["until"] = step["until"]
        elseif action == "wander" then
            payload.seconds = step.seconds
            payload.distance = step.distance
            payload.timeout = math.max(tonumber(payload.timeout) or 60, (tonumber(step.seconds) or 0) + 3)
        elseif action == "moveTo" then
            payload.holdSeat = SequenceTeardown.reclaimsSeat(def, step.role)
            if type(step.target) == "table" and step.target.heldSeat == true then




                payload.noop = true
            elseif step["return"] == true then







                local heldParticipant = run.participants and run.participants[step.role]
                local held = heldParticipant and heldSeatFor(heldParticipant.npcId) or nil
                if held then
                    local point = held.approachPos or held.exitPos or held.pos
                    if type(point) == "table" then
                        payload.position = { x = point.x, y = point.y, z = point.z }
                        payload.snapToNavmesh = true
                    else


                        payload.noop = true
                    end
                else
                    local anchor = run.returnAnchors and run.returnAnchors[step.role]
                    if anchor then
                        payload.position = { x = anchor.x, y = anchor.y, z = anchor.z }


                        if tonumber(anchor.yaw) then
                            payload.faceYaw = tonumber(anchor.yaw)
                        end


                        payload.snapToNavmesh = true
                    else

                        return nil, "return_anchor_missing:" .. tostring(step.role)
                    end
                end
            elseif step.anchor then



                local anchorParticipant = run.participants and run.participants[tostring(step.anchor)]
                if not anchorParticipant then
                    return nil, "anchor_role_missing:" .. tostring(step.anchor)
                end
                if step.across == true then

                    local seat = PCIntentStore.getKey(anchorParticipant.npcId, "assignedSeat")
                    local at = seat and seat.serveAt
                    if not at then return nil, "no_place_across:" .. tostring(step.anchor) end
                    local server, sitter = participantActor(run, roleId), participantActor(run, step.anchor)
                    if not (server and sitter) then return nil, "partner_unloaded:" .. tostring(step.anchor) end
                    payload.position = { x = at.x, y = at.y, z = at.z }
                    payload.exactYaw = math.atan2(seat.finalPos.x - at.x, seat.finalPos.y - at.y)

                    local apart = math.sqrt((sitter.position.x - at.x) ^ 2 + (sitter.position.y - at.y) ^ 2)
                    payload.standBack = BAR_REACH_SITTER * ScalePolicy.bodyReachScale(sitter)
                        + BAR_REACH_SERVER * ScalePolicy.bodyReachScale(server) - apart
                else
                    payload.anchorNpcId = anchorParticipant.npcId
                end


                payload.distance = tonumber(step.distance)
                if type(step.meet) == "table" then

                    local walker = participantActor(run, roleId)
                    local partner = participantActor(run, step.anchor)
                    if not (walker and partner) then return nil, "meet_partner_unloaded:" .. tostring(step.anchor) end
                    payload.meetDistance = (tonumber(step.meet.spacing) or 24)
                        * (ScalePolicy.bodyReachScale(walker) + ScalePolicy.bodyReachScale(partner))
                    payload.meetBlocked = step.meet.blocked
                end
            else
                local point, err = stepTargetPoint(run, step)
                if not point then return nil, err end
                payload.position = { x = point.x, y = point.y, z = point.z }


                if step.standNear == true or point.standNear then
                    payload.standNear = true
                    local face = point.face
                    if type(face) == "table" then
                        payload.facePoint = { x = face.x, y = face.y, z = face.z }
                    end
                    if type(point.rise) == "table" then
                        payload.rise = { min = point.rise.min, max = point.rise.max }
                    end
                    payload.maxShift = tonumber(point.maxShift)
                    payload.standPoint = point.keepHeight == true
                    payload.closeUp = step.closeUp == true or nil
                    payload.around = step.around
                end
                if point.snapToNavmesh then payload.snapToNavmesh = true end



                if point.yaw then payload.faceYaw = tonumber(point.yaw) end
            end
            payload.arriveDistance = tonumber(step.arriveDistance) or 64
            payload.zTolerance = tonumber(step.zTolerance) or 64


            payload.animation = step.animation
            payload.mask = step.mask
            payload.loops = step.loops
            payload.forceLoop = step.forceLoop
            payload.speed = step.speed
            payload.blendDuration = step.blendDuration
            payload.startKey = step.startKey
            payload.keepOverlay = step.keepOverlay
            payload.departTurn = step.departTurn == true
        elseif action == "orient" then
            if step.restore == true then

                local selfParticipant = step.role and run.participants and run.participants[step.role] or nil
                local seat = selfParticipant and PCIntentStore.getKey(selfParticipant.npcId, "assignedSeat") or nil
                local yaw = nil
                if type(seat) == "table" then
                    yaw = seat.finalYaw
                end
                if yaw == nil then
                    yaw = run.orientFrom and run.orientFrom[step.role] or nil
                end
                if yaw == nil then
                    local anchor = run.returnAnchors and run.returnAnchors[step.role]
                    yaw = anchor and anchor.yaw or nil
                end
                if yaw == nil then
                    return nil, "restore_yaw_missing:" .. tostring(step.role)
                end
                payload.yaw = yaw
                payload.thresholdDegrees = tonumber(step.thresholdDegrees) or 15
            elseif step.toward then


                local targetParticipant = run.participants and run.participants[step.toward]
                local targetActor = targetParticipant and actorFor(targetParticipant.npcId)
                local selfParticipant = step.role and run.participants and run.participants[step.role]
                local selfActor = selfParticipant and actorFor(selfParticipant.npcId)
                if not (targetActor and selfActor and Utils.isObjValid(targetActor) and Utils.isObjValid(selfActor)) then
                    return nil, "orient_toward_unloaded:" .. tostring(step.toward)
                end
                local delta = targetActor.position - selfActor.position
                payload.yaw = math.atan2(delta.x, delta.y)
                payload.thresholdDegrees = tonumber(step.thresholdDegrees) or FACE_PARTNER_DEGREES
                if step.onMeet == true then
                    payload.onMeet = true
                    payload.towardNpcId = targetParticipant.npcId
                end
            elseif step.target then
                local point, err = stepTargetPoint(run, step)
                if not point then return nil, err end
                payload.yaw = point.yaw
                payload.thresholdDegrees = tonumber(step.thresholdDegrees)
            else
                payload.yaw = tonumber(step.yaw) or 0
                payload.thresholdDegrees = tonumber(step.thresholdDegrees)
            end



            if step.restore ~= true and step.role then
                local selfParticipant = run.participants and run.participants[step.role] or nil
                local selfActor = selfParticipant and actorFor(selfParticipant.npcId) or nil
                if selfActor and Utils.isObjValid(selfActor) then
                    local fwd = selfActor.rotation * util.vector3(0, 1, 0)
                    run.orientFrom = run.orientFrom or {}
                    run.orientFrom[step.role] = math.atan2(fwd.x, fwd.y)
                    SequenceRunStore.update(run.runId, { orientFrom = run.orientFrom })
                end
            end
        elseif action == "pose" then
            local point, err = stepTargetPoint(run, step)
            if not point then return nil, err end
            payload.position = { x = point.x, y = point.y, z = point.z }
            payload.yaw = point.yaw
            payload.posture = step.posture or step.pose or point.posture
            payload.lerpSeconds = tonumber(step.lerpSeconds) or tonumber(point.lerpSeconds) or 0
            payload.keepHeight = point.keepHeight == true
            payload.lockPose = step.lockPose == true


            payload.animation = step.animation or point.animation
            payload.loops = step.loops or point.loops
            payload.duration = step.duration or point.duration
            payload.timeout = math.max(tonumber(payload.timeout) or 8,
                payload.lerpSeconds + (tonumber(payload.duration) or 0) + 3)
            payload.mask = step.mask or point.mask
            payload.speed = step.speed or point.speed
            payload.priority = step.priority or point.priority
            payload.forceLoop = step.forceLoop
            if payload.forceLoop == nil then payload.forceLoop = point.forceLoop end
        elseif action == "prop.attach" then
            payload.ref = step.ref
            payload.vfxId = vfxIdFor(run.runId, step, run)
            local spec = effectivePropSpec(def, step)
            if spec and (spec.pickMeshOnce or spec.meshFromTarget) then
                spec = selectMesh(run, spec, step.ref, participantActor(run, roleId))
                if not spec then return nil, "prop_mesh_unavailable:" .. tostring(step.ref) end
            end
            if spec then payload.spec = spec end
        elseif action == "prop.clear" then
            payload.ref = step.ref



            local targetStep = step
            if step.clearStep then
                for _, candidate in ipairs(def.steps) do
                    if candidate.id == step.clearStep then
                        targetStep = candidate
                        break
                    end
                end
            end
            payload.vfxId = vfxIdFor(run.runId, targetStep, run)
        elseif action == "seatLean" then
            payload.lean = step.lean
        elseif action == "stance" then
            payload.stance = step.stance
            payload.equipBest = step.equipBest
        elseif action == "prop.equip" or action == "prop.unequip" then
            payload.recordId = step.recordId
            payload.count = step.count or 1
            payload.keepAfterRun = step.keepAfterRun == true or nil
        elseif action == "speak" and tonumber(step.chance) and math.random() * 100 >= tonumber(step.chance) then
            payload.skipped = true
        elseif action == "speak" then
            local participant = step.role and run.participants and run.participants[step.role]
            local speaker = participant and actorFor(participant.npcId) or nil
            if not speaker or not Utils.isObjValid(speaker) then
                return nil, "speaker_not_loaded"
            end
            local listener = nil
            for _, other in pairs(run.participants or {}) do
                if tostring(other.npcId) ~= tostring(participant.npcId) then
                    local candidate = actorFor(other.npcId)
                    if candidate and Utils.isObjValid(candidate) then
                        listener = candidate
                        break
                    end
                end
            end
            local speakCycleState = nil
            if step.pick == "cycle" then
                run.speakBags = run.speakBags or {}
                speakCycleState = run.speakBags
            end
            local linePayload, reason = SequenceSpeakResolver.resolve(speaker, listener, step, speakCycleState)
            if speakCycleState then
                SequenceRunStore.update(run.runId, { speakBags = run.speakBags })
            end
            if not linePayload then
                return nil, "speak_unresolved:" .. tostring(reason)
            end
            payload.line = linePayload


            local baseTimeout = tonumber(step.timeout) or ACTION_TIMEOUTS.speak or 12
            payload.timeout = math.max(baseTimeout, (tonumber(linePayload.duration) or 2.0) + 2)
        end


        if action == "animate" and step.baseLayer ~= nil and roleId then
            run.baseLayers = run.baseLayers or {}
            run.baseLayers[tostring(roleId)] = step.baseLayer == "keep"
                and { animation = payload.animation, loops = payload.loops, forceLoop = payload.forceLoop } or nil
            SequenceRunStore.update(run.runId, { baseLayers = run.baseLayers })
        elseif depth == 0 and roleId and type(run.baseLayers) == "table" then
            payload.restoreBase = run.baseLayers[tostring(roleId)]
        end

        if type(step.heightRatio) == "table" and payload.animation then
            local ratio, why = stepRatio(run, step, roleId)
            if not ratio then return nil, why or "height_ratio_unresolved" end
            payload.animation = SequenceHeightRatio.expand(payload.animation, ratio)
        end




        do


            local all = run.heldProps
            local held = nil
            if type(all) == 'table' then
                local byRole = all[tostring(step.role or "")]
                if type(byRole) == 'table' then
                    held = byRole
                elseif next(all) ~= nil then
                    local sample = next(all)
                    if type(sample) ~= 'table' then held = all end
                end
            end
            if type(held) == 'table' and next(held) ~= nil then
                local clearingRef = nil
                if action == 'prop.clear' then
                    clearingRef = step.ref
                    if step.clearStep then
                        for _, candidate in ipairs(def.steps) do
                            if candidate.id == step.clearStep then
                                clearingRef = candidate.ref or clearingRef
                                break
                            end
                        end
                    end
                end
                local restore = {}
                for ref, entry in pairs(held) do
                    if tostring(ref) ~= tostring(clearingRef) then
                        local vfxId = type(entry) == 'table' and entry.vfxId or entry
                        local spec = type(entry) == 'table' and entry.spec
                            or (def.props and def.props[ref] or nil)
                        if type(vfxId) == 'string' and type(spec) == 'table' then
                            restore[#restore + 1] = { ref = ref, vfxId = vfxId, spec = spec }
                        end
                    end
                end
                if #restore > 0 then payload.restoreProps = restore end
            end
        end

        return payload
    end


    runtime.buildPayload = buildPayload
    runtime.effectivePropSpec = effectivePropSpec
    runtime.heldSeatFor = heldSeatFor
    return runtime
end

return M
