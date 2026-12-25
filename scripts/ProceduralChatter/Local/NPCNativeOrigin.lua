
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")



local core           = require('openmw.core')
local self           = require('openmw.self')
local util           = require('openmw.util')
local ai             = require('openmw.interfaces').AI
local NPCState       = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore  = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local NPCCommon      = require("scripts.ProceduralChatter.Local.NPCCommon")
local DefaultHostility = require("scripts.ProceduralChatter.Shared.DefaultHostility")
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")

local Block          = require("scripts.ProceduralChatter.State.BehaviorBlock")

local STAND_HOURS = 5

local NPCNativeOrigin  = {}
local ProfileResolver = nil



local sleepOrigin = nil
local function offerSleepOrigin(origin)
    if not sleepOrigin then sleepOrigin = origin end
end

local function getProfileResolver()
    if not ProfileResolver then
        ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
    end
    return ProfileResolver
end

local nativeOrigin         = nil
local nativeOriginCaptured = false

local originalPosition   = nil
local originalRotation   = nil
local originalCellName   = nil

local function vectorFromNative(native)
    if type(native) ~= "table" or type(native.position) ~= "table" then return nil end
    local pos = native.position
    local x = tonumber(pos.x or pos[1])
    local y = tonumber(pos.y or pos[2])
    local z = tonumber(pos.z or pos[3])
    if not x or not y or not z then return nil end
    return util.vector3(x, y, z)
end

local function rotationFromYaw(yaw)
    if tonumber(yaw) == nil then return nil end
    return util.transform.rotateZ(tonumber(yaw))
end

local function currentProfileCellName()
    local name = NPCCommon.getCurrentCellName()
    if self.cell and self.cell.isExterior then
        name = string.format("Exterior: %d, %d", self.cell.gridX or 0, self.cell.gridY or 0)
    end
    return name or ""
end



local function wanderPackageFromNative(native, captured)
    if type(native.wanderPackage) ~= "table" then return nil end
    local wp = native.wanderPackage
    local kind = string.lower(tostring(wp.type or "wander"))
    if kind == "static" then
        return WanderPackage.captureNative({
            type = "Wander",
            distance = 0,
            durationHours = captured and captured.durationHours or STAND_HOURS,
            idle = captured and captured.idle,
            isRepeat = true,
        })
    end
    if kind ~= "wander" and kind ~= "idle" then return nil end
    local distance = tonumber(wp.radius or wp.distance)
    if not distance then
        distance = kind == "idle" and 0 or nil
    end
    return WanderPackage.captureNative({
        type = "Wander",
        distance = distance or 0,
        duration = tonumber(wp.durationHours or wp.duration) or 0,
        idle = wp.idle,
        isRepeat = wp.isRepeat ~= false,
    })
end



local function mayHaveProfileNative(recordId)
    local gate = SessionDataCache.getReadonly("profileNativeGate")
    return not gate or gate.any or gate.records[recordId] ~= nil
end



function NPCNativeOrigin.applyProfileNativeOverride()
    local recordId = string.lower(tostring(self.recordId or ""))
    if not mayHaveProfileNative(recordId) then return false end
    local native = getProfileResolver().getNativePositionOverride({
        actor = self.object,
        actorRecordId = recordId,
        cell = self.cell,
        cellName = currentProfileCellName(),
        isExterior = self.cell and self.cell.isExterior == true or false,
        gridX = self.cell and self.cell.gridX or nil,
        gridY = self.cell and self.cell.gridY or nil,
        subsystem = "schedule",
    })
    if type(native) ~= "table" then return false end

    local pos = vectorFromNative(native)
    if not pos then return false end
    local rot = rotationFromYaw(native.yaw) or originalRotation or self.rotation
    local cellName = native.cell or currentProfileCellName()

    nativeOrigin = nativeOrigin or {}
    nativeOrigin.position = pos
    nativeOrigin.rotation = rot
    nativeOrigin.cellName = cellName

    originalPosition = pos
    originalRotation = rot
    originalCellName = cellName
    offerSleepOrigin(nativeOrigin)
    return true, wanderPackageFromNative(native, nativeOrigin.wander)
end

function NPCNativeOrigin.loadStoredNativeOrigin()
    local stored = NPCState.loadStoredNativeOriginData(self.id)
    if not stored then return nil end

    local pos = util.vector3(stored.x, stored.y, stored.z)
    local rot = util.transform.rotateZ(stored.yaw or 0)
    local wander = nil
    if stored.wander and stored.wander.type == "Wander" then


        wander = WanderPackage.captureNative(stored.wander)
    end
    return {
        position = pos,
        rotation = rot,
        cellName = stored.cellName or "",
        wander = wander,
        raw = stored,
    }
end


function NPCNativeOrigin.syncCanonicalNativeOriginFromStore()
    local profileApplied = NPCNativeOrigin.applyProfileNativeOverride()
    local storedHome = NPCNativeOrigin.loadStoredNativeOrigin()
    if profileApplied then return true end
    if not storedHome then return false end

    originalPosition = storedHome.position
    originalRotation = storedHome.rotation
    if storedHome.cellName and storedHome.cellName ~= "" then
        originalCellName = storedHome.cellName
    end

    if nativeOrigin then
        nativeOrigin.position = storedHome.position
        nativeOrigin.rotation = storedHome.rotation
        if storedHome.cellName ~= "" then
            nativeOrigin.cellName = storedHome.cellName
        end
        if storedHome.wander and not nativeOrigin.wander then
            nativeOrigin.wander = storedHome.wander
        end
        offerSleepOrigin(nativeOrigin)
    end
    return true
end


function NPCNativeOrigin.resolveNativeWanderPackage()
    local _, authored = NPCNativeOrigin.applyProfileNativeOverride()
    if authored then return authored end
    if nativeOrigin and nativeOrigin.wander then
        return nativeOrigin.wander
    end
    local storedHome = NPCNativeOrigin.loadStoredNativeOrigin()
    if storedHome and storedHome.wander then
        if nativeOrigin then
            nativeOrigin.wander = storedHome.wander
            offerSleepOrigin(nativeOrigin)
        end
        return storedHome.wander
    end
    return nil
end

function NPCNativeOrigin.persistNativeWander(wander)
    if not wander or wander.type ~= "Wander" then return end
    local storedHome = NPCNativeOrigin.loadStoredNativeOrigin()
    local currentCell = currentProfileCellName()
    local homeCell = storedHome and storedHome.cellName or (nativeOrigin and nativeOrigin.cellName)
    local intent = PCIntentStore.get(self.id) or {}
    local state = NPCState.get(self.id)
    local pcOwned = NPCCommon.isPcManaged(intent, state)
        or intent.nativeWander ~= nil or intent.scheduleWander ~= nil
    local scheduleOwned = NPCCommon.isScheduleRelocationActive("native_wander_capture")
    local sameNativeCell = not homeCell
        or NPCCommon.cellNamesMatch(currentCell, homeCell)
    if not WanderPackage.canPersistNativeWander({
        sameNativeCell = sameNativeCell,
        source = "engine_native_capture",
        pcOwned = pcOwned,
        scheduleOwned = scheduleOwned,
        hasCanonical = storedHome and storedHome.wander ~= nil or false,
    }) then
        return
    end
    local fwd = self.rotation * util.vector3(0, 1, 0)
    local yaw = math.atan2(fwd.x, fwd.y)
    core.sendGlobalEvent("PC_PersistNativeWander", {
        npc = self.object,
        npcId = self.id,
        position = self.position,
        yaw = yaw,
        cellName = currentCell,
        source = "engine_native_capture",
        pcOwned = false,
        scheduleOwned = false,
        wander = WanderPackage.captureNative(wander),
    })
end

function NPCNativeOrigin.getNativeOrigin()
    return nativeOrigin
end

function NPCNativeOrigin.getOriginalPosition()
    return originalPosition
end

function NPCNativeOrigin.getOriginalRotation()
    return originalRotation
end

function NPCNativeOrigin.getOriginalCellName()
    return originalCellName
end





local function hydrateFromStore(storedHome)
    nativeOrigin = {
        position = storedHome.position,
        rotation = storedHome.rotation,
        wander = storedHome.wander,
        cellName = storedHome.cellName,
    }
    nativeOriginCaptured = true
    offerSleepOrigin(nativeOrigin)
    NPCNativeOrigin.applyProfileNativeOverride()

    originalPosition = storedHome.position
    originalRotation = storedHome.rotation
    originalCellName = storedHome.cellName
end






local function offerEngineWander(storedHome)
    if NPCState.isSleeping(self.id) or NPCState.isSitting(self.id) then return end
    local intent = PCIntentStore.get(self.id) or {}
    local pcOwned = NPCCommon.isPcManaged(intent, NPCState.get(self.id))
        or intent.nativeWander ~= nil or intent.scheduleWander ~= nil
    local scheduleOwned = NPCState.isInTransit(self.id)
        or NPCCommon.isScheduleRelocationActive("native_home_capture")
    if pcOwned or scheduleOwned then return end

    local activeWander = WanderPackage.captureNative(ai.getActivePackage())
    if not activeWander then return end
    local sameNativeCell = not storedHome.cellName
        or NPCCommon.cellNamesMatch(currentProfileCellName(), storedHome.cellName)
    if WanderPackage.canPersistNativeWander({
        sameNativeCell = sameNativeCell,
        source = "engine_native_capture",
        pcOwned = pcOwned,
        scheduleOwned = scheduleOwned,
        hasCanonical = storedHome.wander ~= nil,
    }) then
        NPCNativeOrigin.persistNativeWander(activeWander)
    end
    if not nativeOrigin.wander and sameNativeCell then
        nativeOrigin.wander = activeWander
        offerSleepOrigin(nativeOrigin)
    end

    local _, authored = NPCNativeOrigin.applyProfileNativeOverride()
    if authored and not Block.isBlocked(self.id)
        and not WanderPackage.matchesActiveCanonical(ai.getActivePackage(), authored) then
        ai.startPackage(WanderPackage.toAiPackage(authored))
    end
end

function NPCNativeOrigin.update()
    if nativeOriginCaptured then return end
    if DefaultHostility.isHostileByDefault(self.object) then
        nativeOriginCaptured = true
        return
    end


    local storedHome = NPCNativeOrigin.loadStoredNativeOrigin()
    if not storedHome then return end
    hydrateFromStore(storedHome)
    offerEngineWander(storedHome)
end

return NPCNativeOrigin
