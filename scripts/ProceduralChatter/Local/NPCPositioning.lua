
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")


local core              = require('openmw.core')
local self              = require('openmw.self')
local util              = require('openmw.util')
local ai                = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces.AI
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local NPCCommon         = require("scripts.ProceduralChatter.Local.NPCCommon")
local NPCNativeOrigin     = require("scripts.ProceduralChatter.Local.NPCNativeOrigin")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local Utils             = require("scripts.ProceduralChatter.Shared.Utils")
local BarDoorWalk       = require("scripts.ProceduralChatter.Local.BarDoorWalk")
local WalkRoute         = require("scripts.ProceduralChatter.Local.WalkRoute")

local NPCPositioning    = {}

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print("[NPCPositioning] " .. string.format(fmt, ...))
    end
end



local preActivityPosition = nil
local preActivityRotation = nil
local preActivityCell = nil


local _anchorCaptured = false


local ANCHOR_PROBE_INTERVAL = 0.25
local anchorProbeTimer = Utils.stableOffset(self.id, ANCHOR_PROBE_INTERVAL)

local wanderCell = nil

function NPCPositioning.beginScheduleRelocation()
    wanderCell = nil
end






local STAND_WANDER_DURATION = 5 * 3600

local DEFAULT_FOREIGN_WANDER = {
    type = "Wander",
    distance = 512,
    duration = STAND_WANDER_DURATION,
    idle = WanderPackage.copyIdle({ min = 2, max = 6 }),
    isRepeat = true
}

local function makeDefaultForeignWander()
    return {
        type = "Wander",
        distance = DEFAULT_FOREIGN_WANDER.distance,
        duration = DEFAULT_FOREIGN_WANDER.duration,
        idle = WanderPackage.copyIdle(DEFAULT_FOREIGN_WANDER.idle),
        isRepeat = DEFAULT_FOREIGN_WANDER.isRepeat
    }
end

function NPCPositioning.registerPreActivityPosition(opts)
    opts = opts or {}
    if preActivityPosition and not opts.forceRefresh then return end

    NPCNativeOrigin.syncCanonicalNativeOriginFromStore()

    local fallbackPos = util.vector3(self.position.x, self.position.y, self.position.z)
    local fallbackRot = self.rotation
    local targetPos = fallbackPos
    local targetRot = fallbackRot
    local anchorSource = "capture"




    local isLargeWanderer = false
    local wanderPkg = NPCNativeOrigin.resolveNativeWanderPackage()
    if wanderPkg and wanderPkg.distance then
        isLargeWanderer = wanderPkg.distance > 256
    end

    if not isLargeWanderer and not opts.useCurrentPosition then
        local nativeOrigin = NPCNativeOrigin.getNativeOrigin()
        local canonPos = (nativeOrigin and nativeOrigin.position) or NPCNativeOrigin.getOriginalPosition()
        local canonRot = (nativeOrigin and nativeOrigin.rotation) or NPCNativeOrigin.getOriginalRotation()
        local canonCell = (nativeOrigin and nativeOrigin.cellName) or NPCNativeOrigin.getOriginalCellName()
        if canonPos and NPCCommon.cellNamesMatch(NPCState.currentCellNameForProfile(self), canonCell) then
            targetPos = canonPos
            targetRot = canonRot or fallbackRot
            anchorSource = "native"
        end
    end

    preActivityPosition = targetPos
    preActivityRotation = targetRot
    preActivityCell = NPCState.currentCellNameForProfile(self)
    _anchorCaptured = true


    local serial = { x = targetPos.x, y = targetPos.y, z = targetPos.z }
    local fwd = targetRot * util.vector3(0, 1, 0)
    local yaw = math.atan2(fwd.x, fwd.y)
    if serial then
        HTNActivityBridge.setPreActivityPos(serial, yaw, anchorSource)
        local ev = {
            npcId = self.id,
            position = serial,
            source = anchorSource,
            cellKey = preActivityCell,
        }
        if yaw then ev.yaw = yaw end
        core.sendGlobalEvent("PC_HTNStorePreActivityPos", ev)
    end
end

function NPCPositioning.clearPreActivityAnchor()
    preActivityPosition = nil
    preActivityRotation = nil
    preActivityCell = nil
    _anchorCaptured = false
    HTNActivityBridge.clearPreActivityPos()
end

function NPCPositioning.getPreActivityPosition()
    return preActivityPosition
end


function NPCPositioning.isInPreActivityCell()
    return preActivityCell == NPCState.currentCellNameForProfile(self)
end

function NPCPositioning.getPreActivityRotation()
    return preActivityRotation
end

function NPCPositioning.getPreActivityPositionExists()
    return preActivityPosition ~= nil
end

local function restoreWanderForCurrentCell()


    local intent = PCIntentStore.get(self.id)
    local scheduleWander = intent and intent.scheduleWander
    if scheduleWander then
        dbg("NPC %s restoring schedule anchor wander (instant).", self.recordId)
        local active = ai.getActivePackage()
        if active and active.type == "Wander" and active.distance == scheduleWander.distance then
            return
        end
        ai.startPackage(NPCCommon.copyWanderPackage(scheduleWander))
        return
    end

    local nativeOrigin = NPCNativeOrigin.getNativeOrigin()
    local inNativeCell = NPCState.nativeOriginMatchesCurrent(nativeOrigin and nativeOrigin.cellName, self)

    if inNativeCell then
        local pkg = NPCNativeOrigin.resolveNativeWanderPackage()
        if pkg then
            dbg("NPC %s in native cell; restoring native wander (instant).", self.recordId)
            ai.startPackage(WanderPackage.toAiPackage(pkg))
        else
            dbg("NPC %s in native cell; no native wander, staying idle (instant).", self.recordId)
        end
    else
        dbg("NPC %s in foreign cell; starting default wander (instant).", self.recordId)
        ai.startPackage(makeDefaultForeignWander())
    end
end

function NPCPositioning.resumePostActivityWander()
    if require('scripts.ProceduralChatter.Shared.WaitRuntime').isHolding(self.id) then return end
    local currentState = NPCState.get(self.id)
    if NPCState.isHostile(self.id)
        or currentState == "sleeping"
        or currentState == "waking"
        or currentState == "pending_sleep"
        or currentState == "sitting"
        or currentState == "traveling_to_seat"
        or NPCState.isInTransit(self.id)
        or NPCCommon.isScheduleRelocationActive("post_activity_wander") then
        return
    end



    if PCIntentStore.firstOwnerKey(PCIntentStore.get(self.id), "sequenceReturn", "waitWrapUp") then
        return
    end



    local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
    if SequenceRoutineHold.isHeld(self.id) then
        return
    end






    local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
    if SequenceRunQuery.playsIn(self.id) then
        return
    end

    HTNActivityBridge.clearTargetedTravel()
    restoreWanderForCurrentCell()
    NPCCommon.sendStateChanged("idle", currentState)
end





function NPCPositioning.onActivityCleanupCommitted(data)
    if data and data.restoreWander == true then
        NPCPositioning.resumePostActivityWander()
    end
end

function NPCPositioning.onStartWander(data)
    dbg("Received PC_StartWander event for %s", self.recordId)
    NPCCommon.setScheduleControlled(false)
    local currentState = NPCState.get(self.id)
    if NPCState.isHostile(self.id) then
        dbg("NPC %s is hostile; ignoring wander start", self.recordId)
        return
    end
    if currentState == "sleeping" or currentState == "waking" or currentState == "pending_sleep" then
        dbg("NPC %s is sleeping/waking; ignoring wander start", self.recordId)
        return
    end



    local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
    if SequenceRoutineHold.isHeld(self.id) then
        dbg("NPC %s is in a routine chain hold; ignoring wander start", self.recordId)
        return
    end


    HTNActivityBridge.clearTargetedTravel()



    if currentState == "sitting" or currentState == "traveling_to_seat" then
        dbg("NPC %s is seating/sitting; deferring wander start", self.recordId)
        return
    end

    local pkg = nil

    if data and data.static == true then



        pkg = {
            type = "Wander",
            distance = 0,
            duration = STAND_WANDER_DURATION,
            idle = WanderPackage.copyIdle(),
            isRepeat = true,
        }
    elseif data and type(data.wanderPackage) == "table" then

        pkg = data.wanderPackage
    elseif data and (data.distance ~= nil or data.duration ~= nil or data.idle ~= nil) then

        pkg = {
            type = 'Wander',
            distance = data.distance,
            duration = data.duration or STAND_WANDER_DURATION,
            idle = WanderPackage.copyIdle(data.idle),
            isRepeat = true,
        }
    else


        local storedScheduleWander = PCIntentStore.getKey(self.id, "scheduleWander")
        if storedScheduleWander then
            pkg = storedScheduleWander
        else
            NPCNativeOrigin.syncCanonicalNativeOriginFromStore()



            local nativeOrigin = NPCNativeOrigin.getNativeOrigin()
            local home = nativeOrigin or NPCNativeOrigin.loadStoredNativeOrigin()
            local inNativeCell = NPCState.nativeOriginMatchesCurrent(home and home.cellName, self)

            if inNativeCell then

                pkg = NPCNativeOrigin.resolveNativeWanderPackage()
            else

                pkg = makeDefaultForeignWander()
            end
        end
    end

    HTNActivityBridge.clearTargetedTravel()
    if pkg then
        local active = ai.getActivePackage()
        local currentCell = NPCState.currentCellNameForProfile(self)
        local reuseActive = false
        if wanderCell == currentCell and active and active.type == "Wander" then
            if pkg.durationHours ~= nil then



                reuseActive = WanderPackage.matchesActiveCanonical(active, pkg)
            else
                reuseActive = active.distance == pkg.distance
            end
        end
        if reuseActive then
            dbg("NPC %s already has matching Wander package; skipping restart.", self.recordId)
        else
            local authoredPackage = NPCCommon.copyWanderPackage(pkg)
            ai.startPackage(WanderPackage.selectStartPackage(pkg, authoredPackage))
            wanderCell = currentCell
            dbg("Starting Wander package for %s", self.recordId)
        end
    else
        dbg("NPC %s has no wander source for this cell; staying idle.", self.recordId)
    end
    local active = ai.getActivePackage()
    if active then
        dbg("Active Package: Type=%s, Dist=%s", active.type, tostring(active.distance))
    else
        dbg("Active Package: None (Failed to start?)")
    end
    NPCCommon.sendStateChanged("idle", currentState)
end

function NPCPositioning.onClearWander(_data)
    ai.removePackages("Wander")
end

function NPCPositioning.onCaptureNativeWanderIntent(_data)
    local active = ai.getActivePackage()
    local intent = PCIntentStore.get(self.id) or {}
    if active and active.type == "Wander" and not intent.nativeWander then
        local wander = WanderPackage.captureNative(active)
        core.sendGlobalEvent("PC_HTNIntentWrite", {
            npcId = self.id,
            key = "nativeWander",
            value = wander,
            silent = true,
        })
    end
end

function NPCPositioning.update(dt)

    if _anchorCaptured then return end
    anchorProbeTimer = anchorProbeTimer + dt
    if anchorProbeTimer < ANCHOR_PROBE_INTERVAL then return end
    anchorProbeTimer = 0





    local globalNpcState = NPCState.get(self.id)
    local scheduleStationary = globalNpcState == "at_destination" or globalNpcState == "at_home"

    if not preActivityPosition
        and not NPCCommon.isScheduleRelocationActive("auto_capture")
        and not scheduleStationary
        and not NPCState.isInTransit(self.id) then
        local cp = PCIntentStore.getKey(self.id, "convPartner")
        local convStayPut = cp and (cp.isStatic == true or cp.returnMode == "stay")
        local pkg = ai.getActivePackage()
        if pkg and pkg.type == "Travel" and not convStayPut then


            local armed = require('scripts.ProceduralChatter.Local.NPCScheduleLocal').getArmedTravelPosition()
            local dest = armed and pkg.destPosition
            if dest then
                local dx, dy, dz = dest.x - armed.x, dest.y - armed.y, dest.z - armed.z
                if dx * dx + dy * dy + dz * dz <= 1 or BarDoorWalk.isPart(dest) or WalkRoute.isGiven(dest) then
                    return
                end
            end
            NPCPositioning.registerPreActivityPosition()
            dbg("NPC %s auto-captured pre-activity position for external Travel", self.recordId)
        end
    end
end

return NPCPositioning
