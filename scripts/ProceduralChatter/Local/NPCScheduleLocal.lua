


local core                  = require('openmw.core')
local self                  = require('openmw.self')
local util                  = require('openmw.util')
local BehaviorControl       = require("scripts.ProceduralChatter.Local.BehaviorControl")
local ai                    = BehaviorControl.interfaces.AI
local NPCState              = require("scripts.ProceduralChatter.State.NPCState")
local NPCCommon             = require("scripts.ProceduralChatter.Local.NPCCommon")
local NPCPositioning        = require("scripts.ProceduralChatter.Local.NPCPositioning")
local NPCNativeOrigin         = require("scripts.ProceduralChatter.Local.NPCNativeOrigin")
local WanderPackage         = require("scripts.ProceduralChatter.Shared.WanderPackage")
local NPCHostility          = require("scripts.ProceduralChatter.Local.NPCHostility")
local HTNActivityBridge     = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local ScheduleConfig        = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local Utils                 = require("scripts.ProceduralChatter.Shared.Utils")

local NPCScheduleLocal      = {}

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print("[NPCScheduleLocal] " .. string.format(fmt, ...))
    end
end


local travelUnstuck = nil

function NPCScheduleLocal.hasScheduleIntent()
    return NPCCommon.hasScheduleIntent()
end

function NPCScheduleLocal.isScheduleTransitState(state)
    return NPCCommon.isScheduleTransitState(state)
end

function NPCScheduleLocal.isScheduleRelocationActive(context)
    return NPCCommon.isScheduleRelocationActive(context)
end




local KEY_CHECK_REPEAT = 10
local lastKeyCheck = { cell = nil, at = -math.huge }
local FurnitureRouteScorer = nil

local function requestRouteKeys(target)
    local cell = string.format("%d:%d:%d", math.floor(target.x / 64), math.floor(target.y / 64), math.floor(target.z / 64))
    local now = core.getSimulationTime()
    if lastKeyCheck.cell == cell and now - lastKeyCheck.at < KEY_CHECK_REPEAT then return end
    lastKeyCheck.cell, lastKeyCheck.at = cell, now
    FurnitureRouteScorer = FurnitureRouteScorer or require("scripts.ProceduralChatter.Shared.FurnitureRouteScorer")
    FurnitureRouteScorer.requestDoorKeys(self, util.vector3(target.x, target.y, target.z))
end

function NPCScheduleLocal.armTargetedTravel(target, label, stopDist, opts)
    if target then requestRouteKeys(target) end
    if target then
        travelUnstuck = travelUnstuck or require("scripts.ProceduralChatter.Local.TargetedTravelUnstuck").create({
            actor = self,
            ai = ai,
            debug = dbg,
            requestKeys = function(dest) return FurnitureRouteScorer.requestDoorKeys(self, dest) end,
        })
        travelUnstuck.register(util.vector3(target.x, target.y, target.z), {
            label = label,
            stopDist = stopDist,
            retarget = opts and opts.retarget,
        })
    end
end

function NPCScheduleLocal.clearTargetedTravel()
    if travelUnstuck then travelUnstuck.clear() end
end



function NPCScheduleLocal.getArmedTravelTarget()
    if travelUnstuck and travelUnstuck.getArmedTarget then
        return travelUnstuck.getArmedTarget()
    end
    return nil
end


function NPCScheduleLocal.getArmedTravelPosition()
    return travelUnstuck and travelUnstuck.getArmedPosition()
end

function NPCScheduleLocal.travelUnstuckUpdate(dt)
    BehaviorControl.updateWalk(dt)
    if travelUnstuck then travelUnstuck.update(dt) end
end

function NPCScheduleLocal.onTargetedTravelNudgeResult(data)
    if travelUnstuck then travelUnstuck.onNudgeResult(data or {}) end
end

function NPCScheduleLocal.onClearForSchedule(_data)
    dbg("%s: PC_ClearForSchedule received", self.recordId)
    NPCPositioning.beginScheduleRelocation()
    NPCCommon.setScheduleControlled(true)

    local nativeOrigin = NPCNativeOrigin.getNativeOrigin()
    local wander = nativeOrigin and NPCNativeOrigin.resolveNativeWanderPackage()
    if wander then ai.startPackage(WanderPackage.toAiPackage(wander)) end

    if NPCPositioning.getPreActivityPositionExists() then
        dbg("%s: schedule takeover, clearing the return anchor", self.recordId)
        NPCPositioning.clearPreActivityAnchor()
    end
    NPCCommon.sendStateChanged("idle", NPCState.get(self.id))
end

function NPCScheduleLocal.onSetScheduleControlled(data)
    NPCCommon.setScheduleControlled(data and data.value ~= false)
end

function NPCScheduleLocal.onSuppressHello(data)
    local seconds = data and tonumber(data.seconds)
    if seconds and seconds > 0 then
        NPCCommon.suppressHelloTimed(seconds)
    else
        NPCCommon.suppressHello()
    end
end

function NPCScheduleLocal.onCombatStarted(_data)
    dbg("%s: PC_CombatStarted received — clearing movement state", self.recordId)
    NPCScheduleLocal.clearTargetedTravel()

    ai.removePackages("Travel")
    NPCCommon.restoreHello()
    local currentState = NPCState.get(self.id)
    if NPCHostility.wasHostile() or NPCHostility.isRuntimeHostileNow() or NPCState.isHostile(self.id) then
        NPCCommon.sendStateChanged("hostile", currentState)
    else
        NPCCommon.sendStateChanged("idle", currentState)
    end
end

function NPCScheduleLocal.onClearMovementState(data)
    if data and data.actor then
        local actorId = data.actor.id
        if actorId and actorId ~= self.id then return false end
    end
    local preserveSchedule = data and data.preserveSchedule
    local preserveAiPackages = data and data.preserveAiPackages
    local resetHTN = data and data.resetHTN
    dbg("%s: PC_ClearMovementState received — clearing movement state", self.recordId)
    NPCPositioning.clearPreActivityAnchor()
    if not preserveSchedule then
        NPCCommon.setScheduleControlled(false)
        NPCScheduleLocal.clearTargetedTravel()
        if not preserveAiPackages then
            ai.removePackages("Travel")
        end
        NPCCommon.restoreHello()
        local currentState = NPCState.get(self.id)
        if not NPCState.isHostile(self.id) then
            NPCCommon.sendStateChanged("idle", currentState)
        end
    end
    return resetHTN == true
end

function NPCScheduleLocal.onInactive()
    if NPCCommon.isScheduleControlled() then

        NPCCommon.setScheduleControlled(false)
        NPCPositioning.clearPreActivityAnchor()
        return
    end

    local returnPos = NPCPositioning.getPreActivityPosition() or HTNActivityBridge.getPreActivityPos()
    if returnPos then




        local active = ai.getActivePackage()
        if active and (active.type == "Travel" or active.type == "Wander")
            or not NPCPositioning.isInPreActivityCell() then
            NPCPositioning.clearPreActivityAnchor()
            return
        end
        dbg("NPC %s becoming inactive. Returning to pre-activity pos.", self.recordId)

        Utils.requestTeleport(self, self.cell, returnPos, { rotation = NPCPositioning.getPreActivityRotation() })
        NPCPositioning.clearPreActivityAnchor()
    end
end

return NPCScheduleLocal
