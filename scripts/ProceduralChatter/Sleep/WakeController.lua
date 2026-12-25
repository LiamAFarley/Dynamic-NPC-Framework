




local core              = require('openmw.core')

local SleepState        = require("scripts.ProceduralChatter.Sleep.State")
local SleepConfig       = require("scripts.ProceduralChatter.Sleep.Config")
local BedExitStore      = require("scripts.ProceduralChatter.Sleep.BedExitStore")
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local TimeService       = require("scripts.ProceduralChatter.Shared.TimeService")
local Utils             = require("scripts.ProceduralChatter.Shared.Utils")
local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local Eligibility       = require("scripts.ProceduralChatter.Sleep.Eligibility")
local PCLog             = require("scripts.ProceduralChatter.Shared.PCLog")

local WakeStagger = require('scripts.ProceduralChatter.Sleep.WakeStagger')
local WakeController    = {}
local wakeSerial = 0

local function wakeToken()
    wakeSerial = wakeSerial + 1
    return tostring(core.getSimulationTime()) .. ':' .. tostring(wakeSerial)
end


local WakePolicy = require('scripts.ProceduralChatter.Sleep.WakePolicy')(WakeController)
local getWakeHourForNpc = WakePolicy.getWakeHourForNpc
local intervalCrossesNight = WakePolicy.intervalCrossesNight
local shouldSnapToHome = WakePolicy.shouldSnapToHome
WakeController.pruneAbandonedWakes = WakePolicy.pruneAbandonedWakes
WakeController.isWakeWindow = WakePolicy.isWakeWindow
WakeController.wakeOverdueSleepers = WakePolicy.wakeOverdueSleepers
WakeController.tickWakeWindow = WakePolicy.tickWakeWindow
function WakeController.resetRuntimeState()
    WakePolicy.resetRuntimeState()
    WakeStagger.resetRuntimeState()
end
function WakeController.tickStagger(cell)
    WakeStagger.tick(cell, function(npcId, npc, opts)
        WakeController.forceWake(npcId, false, false, { npc = npc, staggerDispatched = true,
            keepOutfit = opts.keepOutfit, toRoutine = opts.toRoutine, smoothUntil = opts.smoothUntil })
    end)
end
local WakeDialogue = require('scripts.ProceduralChatter.Sleep.WakeDialogue')(WakeController)
WakeController.installSleeperActivationGuard = WakeDialogue.installSleeperActivationGuard
WakeController.setDialogueMenuActive = WakeDialogue.setDialogueMenuActive
WakeController.onDialogueWindowClose = WakeDialogue.onDialogueWindowClose
WakeController.sweepDeferredReturns = WakeDialogue.sweepDeferredReturns

function WakeController.clearForScheduleRelocation(npcId, npc, opts)
    if not npcId then return end
    opts = opts or {}

    WakeStagger.cancel(npcId)
    FurnitureRegistry.releaseByNpc(npcId)
    SleepState.bedNpcs[npcId] = nil
    SleepState.wakingNpcs[npcId] = nil
    SleepState.dialogueQueue[npcId] = nil
    SleepState.deferredReturnNpcs[npcId] = nil
    SleepState.pendingStandClaims[npcId] = nil
    SleepState.pendingWakePoses[npcId] = nil
    SleepState.allowDialogueActivation[npcId] = nil




    if opts.cancelWake then
        PCIntentStore.clearKey(npcId, "wakeRequest")
    else
        local assignedBed = PCIntentStore.getKey(npcId, "assignedBed")
        local fallbackPos = assignedBed and (assignedBed.exitPos or assignedBed.preActivityPos)
        PCIntentStore.set(npcId, "wakeRequest", {
            immediate = true,
            token = wakeToken(),
            fallbackPos = fallbackPos,
        })
        if npc then
            npc:sendEvent("PC_HTNIntentDirty", {})
        end
    end

    NPCState.clear(npcId)
    PCLog.debug("[SleepManager] clearForScheduleRelocation npc=%s", tostring(npcId))
end





function WakeController.onWakePositionFound(ev)
    local npc = ev.npc
    if not npc or not Utils.isObjValid(npc) then return end
    local npcId = npc.id
    PCLog.debug("[SleepManager] onWakePositionFound: npc=%s immediate=%s skipLerp=%s fallbackPos=%s",
        npc.recordId, tostring(ev.immediate), tostring(ev.skipLerp), tostring(ev.fallbackPos))

    if SleepState.bedNpcs[npcId] then return end

    if ev.skipLerp then return end



    local exitPos             = ev.fallbackPos
    local exitRot             = ev.fallbackRot
    local preActivityPosition = ev.preActivityPosition
    local preActivityRotation = ev.preActivityRotation

    if not exitPos then
        PCLog.debug("[SleepManager] No wake destination for %s — skipping", npc.recordId)
        NPCState.clear(npcId)
        return
    end

    local startPos = npc.position

    if ev.immediate then

        SleepState.wakingNpcs[npcId] = {
            npc                 = npc,
            startedAt           = core.getSimulationTime(),
            startPos            = exitPos,
            targetPos           = exitPos,
            lerpTime            = SleepConfig.WAKE_LERP_DURATION,
            monitorTimer        = 0,
            fallbackPos         = exitPos,
            fallbackRot         = exitRot,
            preActivityPosition = preActivityPosition,
            preActivityRotation = preActivityRotation,
            wakeToWander        = ev.wakeToWander,
            lastPos             = exitPos,
        }

        local activator = SleepState.dialogueQueue[npcId]
        SleepState.dialogueQueue[npcId] = nil
        require('scripts.ProceduralChatter.Shared.TeleportRollover').place(npc, npc.cell, exitPos,
            { rotation = exitRot or npc.rotation }, {
                label = 'wakeExit',
                onLanded = function(placed)
                    if activator then placed:sendEvent("PC_ActivateBy", { activator = activator }) end
                end,

                onAbandoned = function()
                    local current = activator and Utils.resolveActorHandle(npc, npcId)
                    if current then current:sendEvent("PC_ActivateBy", { activator = activator }) end
                end,
            })
    else

        SleepState.wakingNpcs[npcId] = {
            npc                 = npc,
            startedAt           = core.getSimulationTime(),
            startPos            = startPos,
            targetPos           = exitPos,
            lerpTime            = 0,
            monitorTimer        = 0,
            fallbackPos         = exitPos,
            fallbackRot         = exitRot,
            preActivityPosition = preActivityPosition,
            preActivityRotation = preActivityRotation,
            wakeToWander        = ev.wakeToWander,
            lastPos             = nil,
        }
    end
end




function WakeController.onSleepWakeComplete(ev)
    local npc = ev.npc
    if not npc then return end


end

function WakeController.onHTNWakeFinished(ev)
    if not ev then return end
    local npcId = ev.npcId or (ev.npc and ev.npc.id)
    if not npcId then return end
    if ev.aborted then
        local req = PCIntentStore.getKey(npcId, 'wakeRequest')
        if not req or req.token ~= ev.wakeToken then return end
        PCIntentStore.clearKey(npcId, 'wakeRequest')
        PCIntentStore.clearKey(npcId, 'assignedBed')
        SleepState.bedNpcs[npcId] = nil
        SleepState.wakingNpcs[npcId] = nil
        SleepState.pendingStandClaims[npcId] = nil
        SleepState.dialogueQueue[npcId] = nil
        SleepState.allowDialogueActivation[npcId] = nil
        SleepState.deferredReturnNpcs[npcId] = nil
        FurnitureRegistry.releaseByNpc(npcId)
        if NPCState.get(npcId) == 'waking' then NPCState.clear(npcId) end
        local actor = Utils.resolveActorHandle(ev.npc, npcId)
        if actor then
            actor:sendEvent('PC_RestoreHello', {})
            actor:sendEvent('PC_HTNIntentDirty', {})
        end
        require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, 'woke')
        return
    end
    SleepState.wakingNpcs[npcId] = nil
    require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, 'woke')

    local activator = SleepState.dialogueQueue[npcId]
    if activator and ev.npc and Utils.isObjValid(ev.npc) then
        SleepState.dialogueQueue[npcId] = nil


        SleepState.allowDialogueActivation[npcId] = true
        ev.npc:sendEvent("PC_ActivateBy", { activator = activator })
    end
end








function WakeController.forceWake(npcId, immediate, snapToHome, opts)
    opts = opts or {}


    local hour = TimeService.getHour()
    local bed = PCIntentStore.getKey(npcId, 'assignedBed')
    local actor = Utils.resolveActorHandle(opts.npc, npcId)


    local smoothUntil = opts.smoothUntil or WakePolicy.smoothDeadline(actor)
    if not immediate and not opts.dialogue and shouldSnapToHome(actor, actor and actor.cell, hour, smoothUntil) then
        snapToHome = true
    end
    if not immediate and not snapToHome and not opts.dialogue and not opts.staggerDispatched
        and bed and actor and not PCIntentStore.hasKey(npcId, 'wakeRequest') and not require('scripts.ProceduralChatter.Sleep.SleepPoseGuard').movementOwns(npcId) then
        WakeStagger.enqueue(actor, bed, { keepOutfit = opts.keepOutfit, toRoutine = opts.toRoutine,
            smoothUntil = smoothUntil })
        return
    end
    WakeStagger.cancel(npcId)
    SleepState.pendingStandClaims[npcId] = nil
    local existingWakeRequest = PCIntentStore.getKey(npcId, "wakeRequest")
    if existingWakeRequest and not immediate and not snapToHome then







        return
    end
    if not opts.dialogue then
        SleepState.dialogueQueue[npcId] = nil
    end

    local data = SleepState.bedNpcs[npcId]
    if not data then
        local assignedBed = PCIntentStore.getKey(npcId, "assignedBed")
        if not assignedBed and existingWakeRequest and snapToHome
            and existingWakeRequest.clearAssignedBed ~= false and not existingWakeRequest.immediate then



            assignedBed = {
                exitPos = existingWakeRequest.fallbackPos,
                wakeToWander = not existingWakeRequest.returnToAnchor,
            }
        end
        if not assignedBed then return end
        data = {
            npc = opts.npc,
            preSleepPos = BedExitStore.tableToVec3(assignedBed.exitPos),
            preActivityPosition = BedExitStore.tableToVec3(assignedBed.preActivityPos),
            preSleepRot = assignedBed.exitPos and require("openmw.util").transform.rotateZ(assignedBed.exitPos.yaw or 0),
            wakeToWander = assignedBed.wakeToWander,
        }
    end



    local exitPos = data.preSleepPos
    local exitRot = data.preSleepRot
    if not exitPos and data.bed then
        exitPos, exitRot = BedExitStore.loadBedExit(data.bed)
    end





    local bedPos = data.bed and data.bed.position
    if not exitPos and bedPos then
        exitPos = { x = bedPos.x, y = bedPos.y, z = bedPos.z }
        exitRot = data.bed.rotation
    end
    local exitBesideBed = exitPos ~= nil
    local forcedInstant = false
    if not exitPos and data.npc then
        local homeCellName, homePos, homeRot = NPCState.loadNativeOrigin(data.npc)
        if homePos then
            exitPos, exitRot = homePos, homeRot
            forcedInstant = not (snapToHome or immediate)
            if forcedInstant then
                PCLog.warn("[SleepManager] forceWake: no bed-side exit for %s; "
                    .. "teleporting to the native anchor instead of lerping",
                    tostring(npcId))
            end
        end
    end

    local preActivityPosition = data.preActivityPosition
    local preActivityRotation = data.preActivityRotation
    local wakeToWander = data.wakeToWander
    local npc = Utils.resolveActorHandle(data.npc or opts.npc, npcId)


    if npc then
        local returnPos, returnRot
        returnPos, returnRot = BedExitStore.resolveWakeReturnTarget(npc)
        if returnPos then
            preActivityPosition, preActivityRotation, wakeToWander = returnPos, returnRot, false
        end
    end

    PCLog.debug(
        "[SleepManager] forceWake: npcId=%s immediate=%s snapToHome=%s exitPos=%s preActivity=%s",
        tostring(npcId), tostring(immediate), tostring(snapToHome), tostring(exitPos), tostring(preActivityPosition)
    )



    if opts.dialogue then
        local ab = PCIntentStore.getKey(npcId, "assignedBed")
        if ab then
            ab.teleport = false
            PCIntentStore.setSilent(npcId, "assignedBed", ab)
        end
    end

    if not opts.dialogue then
        FurnitureRegistry.releaseByNpc(npcId)
        SleepState.bedNpcs[npcId] = nil
    end

    NPCState.set(npcId, "waking")

    SleepState.wakingNpcs[npcId] = {
        npc = npc,
        startedAt = core.getSimulationTime(),
        wakeToWander = wakeToWander,
    }





    local wakeDestination = exitPos
    if snapToHome and preActivityPosition then
        wakeDestination = preActivityPosition
    end

    PCIntentStore.clearKey(npcId, "assignedSeat")


    if not opts.dialogue then
        PCIntentStore.clearKey(npcId, "assignedBed")





        if NPCState.get(npcId) == "pending_sleep" then
            NPCState.clear(npcId)
        end
    end


    local instant = (immediate and not opts.dialogue) or forcedInstant
    PCIntentStore.set(npcId, "wakeRequest", {
        immediate = instant,
        dialogue = opts.dialogue or nil,
        token = wakeToken(),
        snapToHome = snapToHome,
        fallbackPos = wakeDestination and { x = wakeDestination.x, y = wakeDestination.y, z = wakeDestination.z },
        fallbackRot = exitRot and { yaw = BedExitStore.yawFromRotation(exitRot) },
        clearAssignedBed = not opts.dialogue,



        returnToAnchor = not immediate and not forcedInstant and not snapToHome and not opts.dialogue
            and not opts.toRoutine,
        keepOutfit = opts.keepOutfit or nil,
        smoothUntil = smoothUntil,

        bedExit = bed and bed.bedGeo and not instant and not snapToHome and {
            seatedPos = bed.seatedPos, bedGeo = bed.bedGeo, sleepPose = bed.sleepPose,
            entry = bed.entry, exitPos = bed.exitPos,
        } or nil,
    })

    if Utils.isObjValid(npc) then
        npc:sendEvent("PC_HTNIntentDirty", {})
    end
end



function WakeController.wakeAll(snapToHome, opts)
    opts = opts or {}
    local hour = opts.hour or TimeService.getHour()
    local count = 0
    for _ in pairs(SleepState.bedNpcs) do count = count + 1 end
    PCLog.debug("[SleepManager] wakeAll: sleepingCount=%d snapToHome=%s", count, tostring(snapToHome))
    for npcId, data in pairs(SleepState.bedNpcs) do
        if require('scripts.ProceduralChatter.Shared.TrackPolicy').sleeping(npcId) then

        elseif opts.respectProfileWakeHour and data and data.npc and hour < getWakeHourForNpc(data.npc, opts.cell) then

        else
            WakeController.forceWake(npcId, false, snapToHome, { npc = data and data.npc or nil })
        end
    end
end


function WakeController.isInBed(npcId)
    return SleepState.bedNpcs[npcId] ~= nil
end

function WakeController.clearResolvedIntent(npcId, reason, completion)
    if reason == 'wake' then
        local Cursor = require('scripts.ProceduralChatter.Schedule.Track.TrackCursor')
        local row = Cursor.get(npcId)
        if row and row.kind == 'sleep' and not PCIntentStore.hasKey(npcId, 'assignedBed') then
            row.stepState, row.reason = 'complete', 'wake_completed'; Cursor.put(npcId, row)
        end
    end
    if not npcId then return end
    if reason == "wake" and PCIntentStore.getKey(npcId, "assignedBed") then










        local retained = completion ~= nil and completion.clearAssignedBed == false
            and not NPCState.isHostile(npcId)
        if retained then










            PCLog.debug("[SleepManager] Finalized dialogue wake for npc=%s; bed assignment retained (return deferred to dialogue close)",
                tostring(npcId))
            PCIntentStore.clearKey(npcId, "wakeRequest")
            SleepState.bedNpcs[npcId] = nil
            SleepState.wakingNpcs[npcId] = nil
            SleepState.deferredReturnNpcs[npcId] = { t = core.getSimulationTime() }
            FurnitureRegistry.releaseByNpc(npcId)


            local npc = Utils.resolveActorHandle(nil, npcId)
            if npc then
                npc:sendEvent("PC_HTNIntentDirty", {})
            end
            return
        end
    end
    WakeStagger.cancel(npcId)
    SleepState.bedNpcs[npcId] = nil
    SleepState.wakingNpcs[npcId] = nil
    FurnitureRegistry.releaseByNpc(npcId)
end

function WakeController.onWaitTimeElapsed(cell)
    if not ScheduleConfig.SLEEP_MANAGER_ENABLED then return end
    local hour = TimeService.getHour()
    local prevHour = SleepState.prevHour or hour
    local hourInt = math.floor(hour) % 24
    PCLog.debug("[SleepManager] onWaitTimeElapsed: prev=%.2f hour=%.2f wakeHour=%d",
        prevHour, hour, SleepConfig.WAKE_HOUR)


    if TimeService.getPeriod() == 'night' and TimeService.isDeepNight() then
        for _, npc in ipairs(Eligibility.collectCellNpcs(cell)) do
            local bed = PCIntentStore.getKey(npc.id, 'assignedBed')
            if bed and bed.teleport ~= true and not PCIntentStore.hasKey(npc.id, 'wakeRequest')
                and not require('scripts.ProceduralChatter.Sleep.SleepPoseGuard').movementOwns(npc.id)
                and require('scripts.ProceduralChatter.Shared.TrackPolicy').snapAllowed(npc.id) ~= false then
                bed.teleport = true
                PCIntentStore.set(npc.id, 'assignedBed', bed)
                SleepState.pendingStandClaims[npc.id] = nil
                npc:sendEvent('PC_HTNIntentDirty', {})
            end

            local seat = PCIntentStore.getKey(npc.id, 'assignedSeat')
            if seat and seat.sleep and seat.teleport ~= true and not NPCState.isSitting(npc.id)
                and require('scripts.ProceduralChatter.Shared.TrackPolicy').snapAllowed(npc.id) ~= false then
                seat.teleport, seat.skipWalk = true, true
                PCIntentStore.set(npc.id, 'assignedSeat', seat)
                npc:sendEvent('PC_HTNIntentDirty', {})
            end
        end
    end


    local transition = TimeService.getPeriodTransition(prevHour, hour)
    if transition ~= "night" and not intervalCrossesNight(prevHour, hour) then
        if TimeService.justCrossed(prevHour, hour, SleepConfig.WAKE_HOUR) then
            WakeController.wakeAll(false, { respectProfileWakeHour = true, cell = cell, hour = hour })
            WakeController.wakeOverdueSleepers(cell, hour, "wait_time_elapsed_wake_hour")
        else
            WakeController.wakeOverdueSleepers(cell, hour, "wait_time_elapsed")
        end
    end



    if TimeService.getPeriod() == "night" then
        if SleepState.lastNightReconcileHour ~= hourInt then
            SleepState.lastNightReconcileHour = hourInt
            local SleepManager = require("scripts.ProceduralChatter.Managers.SleepManager")
            SleepManager.reconcileSleepHour(cell)
        end
    else
        SleepState.lastNightReconcileHour = nil
    end



    for _, npc in ipairs(Eligibility.collectCellNpcs(cell)) do
        local wake = PCIntentStore.getKey(npc.id, 'wakeRequest')
        local pending = WakeStagger.isPending(npc.id)
        local deadline = pending and WakeStagger.smoothUntil(npc.id) or nil
        if shouldSnapToHome(npc, cell, hour, deadline) and (pending
            or (wake and wake.returnToAnchor and not wake.snapToHome)) then
            WakeController.forceWake(npc.id, false, true, { npc = npc })
        end
    end
    SleepState.prevHour = hour
end

return WakeController
