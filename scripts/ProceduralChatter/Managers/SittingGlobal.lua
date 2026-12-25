

local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingState = require("scripts.ProceduralChatter.Shared.SittingState")
local FramePlayer = require("scripts.ProceduralChatter.Shared.FramePlayer")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SittingSeatRecovery = require("scripts.ProceduralChatter.Managers.SittingSeatRecovery")
local SittingExternalTakeover = require("scripts.ProceduralChatter.Managers.SittingExternalTakeover")
local SeatRoutes = require("scripts.ProceduralChatter.Managers.SeatRoutes")
local SittingRoomUpkeep = require("scripts.ProceduralChatter.Managers.SittingRoomUpkeep")
local SittingConversationRotation = require("scripts.ProceduralChatter.Managers.SittingConversationRotation")
local ExternalAnimationReservation = require("scripts.ProceduralChatter.Managers.ExternalAnimationReservation")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local CellSnapshot = require("scripts.ProceduralChatter.Shared.CellSnapshot")
local world
local SittingGlobal = {}
local runtime = { heldSeats = {}, standAcceptedAt = {}, seatPoseRetryAt = {},
    clipExits = SittingState.clipExits, standWaiters = {} }
local heldSeats = runtime.heldSeats
local standAcceptedAt = runtime.standAcceptedAt
local seatPoseRetryAt = runtime.seatPoseRetryAt
local assignedNpcs = SittingState.assignedNpcs


local ROOM_LOOK_SECONDS = 12
local upkeepAsked = false
local disabledCleanupDone = false

local Holds = require("scripts.ProceduralChatter.Managers.SittingSeatHolds")(SittingGlobal, runtime)
require("scripts.ProceduralChatter.Managers.SittingBackgroundSeats")(SittingGlobal, runtime)
require("scripts.ProceduralChatter.Managers.SittingTrackSeats")(SittingGlobal, runtime)
require("scripts.ProceduralChatter.Managers.SittingSequenceSeats")(SittingGlobal, runtime)
require("scripts.ProceduralChatter.Managers.SittingDisplacement")(SittingGlobal)
local Release = require("scripts.ProceduralChatter.Managers.SittingSeatRelease")(SittingGlobal, runtime, Holds)
local ChairMotion = require("scripts.ProceduralChatter.Managers.SittingChairMotion")(SittingGlobal, runtime)
runtime.chairMotion = ChairMotion
require("scripts.ProceduralChatter.Managers.SittingSeatPose")(SittingGlobal, runtime)


local function readCellIdentity(cell)
    local isExterior = false
    local interiorName = ""
    local gridX, gridY = 0, 0
    if cell then
        if cell.isExterior then
            isExterior = true
            gridX = cell.gridX or 0
            gridY = cell.gridY or 0
        else
            interiorName = cell.name or ""
        end
    end
    return isExterior, interiorName, gridX, gridY
end

local function storeCellIdentity(isExterior, interiorName, gridX, gridY)
    SittingState.cellIsExterior = isExterior
    SittingState.cellInteriorName = interiorName
    SittingState.cellGridX = gridX
    SittingState.cellGridY = gridY
    SittingState.cellIdentityInitialized = true
end

function SittingGlobal.onCellChange()
    if not world then world = require('openmw.world') end
    local player = world.players[1]
    if not player then return end
    local cell = player.cell

    local isExterior, interiorName, gridX, gridY = readCellIdentity(cell)

    Release.interruptPendingStandTeleports()
    for key in pairs(standAcceptedAt) do standAcceptedAt[key] = nil end
    SittingState.clearAll()
    SittingRoomUpkeep.reset()
    SeatRoutes.reset()
    storeCellIdentity(isExterior, interiorName, gridX, gridY)



    NPCState.reset()

    local snap = CellSnapshot.build(cell, "SittingGlobal.onCellChange", { npcs = true, seats = true })



    for _, npc in ipairs(snap and snap.npcs or {}) do
        if NPCState.get(npc.id) == "traveling_to_seat"
            and not SittingSeatUtils.hasAssignedSeatIntent(npc.id) then
            NPCState.clear(npc.id)
        end
    end

    ExternalAnimationReservation.update(cell, snap)

    SittingSeatRecovery.recoverAllPersistedSeatSitters(cell, snap)
    SittingExternalTakeover.recoverPhysicallySeatedNpcs(cell, snap)
    for _, npc in ipairs(snap and snap.npcs or {}) do
        if NPCState.currentCellNameForProfile(npc) == NPCState.currentCellNameForProfile(player) then
            Release.resumeAuthoredSeatExit(npc)
        end
    end
    Holds.hydratePublishedSeatHolds()
    upkeepAsked = true
end


function SittingGlobal.requestUpkeep()
    upkeepAsked = true
end




function SittingGlobal.resetRuntimeState()
    disabledCleanupDone = false
    SittingState.clearAll()
    SittingRoomUpkeep.reset()
    SeatRoutes.reset()
    upkeepAsked = false
    FurnitureRegistry.reset()
    ChairMotion.reset()
    for npcId in pairs(runtime.clipExits) do runtime.clipExits[npcId] = nil end
    for npcId in pairs(runtime.standWaiters) do runtime.standWaiters[npcId] = nil end
    for npcId in pairs(heldSeats) do heldSeats[npcId] = nil end
    for npcId in pairs(standAcceptedAt) do standAcceptedAt[npcId] = nil end
    for npcId in pairs(seatPoseRetryAt) do seatPoseRetryAt[npcId] = nil end
    require("scripts.ProceduralChatter.Shared.FurnitureClaimIndex").rebuild()
end

function SittingGlobal.isSitting(actor)
    if not actor or not actor.id then return false end
    return assignedNpcs[actor.id] ~= nil
        or SittingSeatUtils.hasAssignedSeatIntent(actor.id)
        or NPCState.isSitting(actor.id)
end

function SittingGlobal.isSeatingInProgress(actorOrId)
    local npcId = actorOrId
    if actorOrId and type(actorOrId) ~= "string" and type(actorOrId) ~= "number" then
        npcId = actorOrId.id
    end
    if not npcId then return false end

    local state = NPCState.get(npcId)
    if state == "traveling_to_seat" then return true end

    local data = assignedNpcs[npcId]
    if not data then return false end
    return not data.seatedLocked and state ~= "sitting"
end

function SittingGlobal.onHostilityStarted(ev)
    local npc = ev and ev.actor
    local npcId = npc and npc.id
    if not npcId then return end
    SittingGlobal.releaseSeatHold(npcId, "hostility")
    SittingGlobal.cancelSeatQuestion(npcId)
end


function SittingGlobal.onConversationRotate(ev)
    return SittingConversationRotation.onConversationRotate(ev)
end

function SittingGlobal.onConversationReset(ev)
    return SittingConversationRotation.onConversationReset(ev)
end

function SittingGlobal.onRequestSeatRotate(ev)
    return SittingConversationRotation.onRequestSeatRotate(ev)
end





local function playerCellIsExterior()
    if not world then world = require('openmw.world') end
    local player = world.players[1]
    local cell = player and player.cell
    return cell ~= nil and cell.isExterior == true
end

function SittingGlobal.onUpdate(dt, waitMenuPaused, dialogueMenuPaused)
    runtime.waitMenuPaused = waitMenuPaused
    Release.retryPendingStandTeleports()
    ChairMotion.tick()
    if not ScheduleConfig.SITTING_GLOBAL_ENABLED then


        if not disabledCleanupDone
            and require("scripts.ProceduralChatter.Core.Global.Settings").isSettingKnown("sittingEnabled") then
            for npcId in pairs(Holds.publishedRows()) do SittingGlobal.releaseSeatHold(npcId, "sitting_disabled") end
            disabledCleanupDone = true
        end
        SittingRoomUpkeep.reset()
        SeatRoutes.reset()
        for npcId in pairs(heldSeats) do
            heldSeats[npcId] = nil
            Holds.clearPublishedSeatHold(npcId)
            FurnitureRegistry.releaseByNpc(npcId, true)
        end
        return
    end
    disabledCleanupDone = false
    Holds.expireSeatHolds()
    SittingState.sittingTime = SittingState.sittingTime + dt
    if not world then world = require('openmw.world') end
    local player = FramePlayer.get()
    if not player then return end
    local playerCell = FramePlayer.cell()


    local isExterior, interiorName, gridX, gridY = readCellIdentity(playerCell)
    local identityMismatch = not SittingState.cellIdentityInitialized
        or SittingState.cellIsExterior ~= isExterior
        or SittingState.cellInteriorName ~= interiorName
        or SittingState.cellGridX ~= gridX
        or SittingState.cellGridY ~= gridY
    if identityMismatch then
        SittingGlobal.onCellChange()
    end


    local shouldVerifyDialogueSeats = false
    if dialogueMenuPaused then
        if not SittingState.dialogueMenuWasPaused then
            SittingState.dialogueSeatVerifyTimer = 0
            shouldVerifyDialogueSeats = true
        else
            SittingState.dialogueSeatVerifyTimer = SittingState.dialogueSeatVerifyTimer + dt
        end
        if not shouldVerifyDialogueSeats and SittingState.dialogueSeatVerifyTimer >= 0.35 then
            SittingState.dialogueSeatVerifyTimer = 0
            shouldVerifyDialogueSeats = true
        end
    else
        SittingState.dialogueSeatVerifyTimer = 0
    end
    SittingState.dialogueMenuWasPaused = dialogueMenuPaused == true

    for npcId, data in pairs(assignedNpcs) do
        local npc = data.npc
        if not Utils.isGameObjectValid(npc) then
            FurnitureRegistry.releaseByNpc(npcId)
            NPCState.clear(npcId)
            assignedNpcs[npcId] = nil
            PCIntentStore.clearKey(npcId, "assignedSeat")
        elseif NPCState.get(npcId) == "conversation"
            and not NPCState.isSitting(npcId) and not runtime.clipExits[npcId] then

            local keepsSeatPose = PCIntentStore.hasKey(npcId, "assignedSeat")
                and PCIntentStore.hasKey(npcId, "convPartner")
            if not keepsSeatPose then





                local stillAtSeat = false
                local seatPos = data.position or (data.stool and data.stool.position)
                if seatPos then
                    local dp = npc.position - seatPos
                    local horiz = math.sqrt(dp.x * dp.x + dp.y * dp.y)
                    local vert = math.abs(dp.z)
                    if horiz < SittingSeatUtils.RELOAD_SITTER_H_RADIUS and vert < SittingSeatUtils.RELOAD_SITTER_V_RADIUS then
                        stillAtSeat = true
                    end
                end
                if stillAtSeat then
                    SittingLog.debug("[SittingGlobal] Preserving seat for %s during %s handoff",
                        npc.recordId, NPCState.get(npcId))
                else
                    SittingLog.info(
                        "[SittingGlobal] Releasing unfinished seat assignment for %s (%s started mid-walk)",
                        npc.recordId, NPCState.get(npcId))
                    FurnitureRegistry.releaseByNpc(npcId)
                    assignedNpcs[npcId] = nil
                    PCIntentStore.clearKey(npcId, "assignedSeat")
                    npc:sendEvent("PC_HTNIntentDirty", { key = "assignedSeat" })
                end
            end
        elseif NPCState.isSitting(npcId) then
            if dialogueMenuPaused and shouldVerifyDialogueSeats then
                npc:sendEvent("PC_VerifySitState", {})
            end
        end
    end

    if not waitMenuPaused and not dialogueMenuPaused then
        SittingState.reservationTimer = SittingState.reservationTimer + dt
        SeatRoutes.expire()
        SittingRoomUpkeep.expireOrphans(playerCell)
        if upkeepAsked then
            upkeepAsked = false
            SittingRoomUpkeep.run(playerCell)
        end

        if playerCell and not isExterior and (next(assignedNpcs) or next(heldSeats)) then
            SittingRoomUpkeep.checkWindows(playerCell, heldSeats)
        end
        if SittingState.reservationTimer >= ROOM_LOOK_SECONDS and not playerCellIsExterior() then
            SittingState.reservationTimer = 0
            SittingRoomUpkeep.run(playerCell)
            if ScheduleConfig.EXTERNAL_ANIMATION_RESERVATION_ENABLED then
                ExternalAnimationReservation.update(playerCell,
                    CellSnapshot.build(playerCell, "SittingGlobal.reservationTick", { npcs = true, seats = true }))
            end
        end
    end
end

function SittingGlobal.isAssigned(npcId)
    return assignedNpcs[npcId] ~= nil
end


return SittingGlobal
