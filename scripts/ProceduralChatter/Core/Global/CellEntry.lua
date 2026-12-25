

local world = require("openmw.world")
local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local Relocator = require("scripts.ProceduralChatter.Schedule.Relocator")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local ScheduleUtils = require("scripts.ProceduralChatter.Shared.ScheduleUtils")
local StaleStateCleanup = require("scripts.ProceduralChatter.Managers.StaleStateCleanup")
local IdleBakeCoordinator = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
local FurnitureBakeEnumerator = require("scripts.ProceduralChatter.Spatial.FurnitureBakeEnumerator")
local Endings = require("scripts.ProceduralChatter.Chooser.Endings")

local CellEntry = {}

function CellEntry.create(menus, reconcileCellIfNeeded)
    return function(cell, prevCellName)
        local t = FrameTiming.mark()
        local isExterior = cell.isExterior
        local routeIdentity = ScheduleUtils.cellIdentity(cell)
        Endings.everyone("entered_cell")

        local player = world.players[1]
        if player then player:sendEvent("PC_PlayerCellEntered", { cellName = cell.name or "" }) end
        SittingGlobal.flushClipExits()
        SittingGlobal.restoreMovedChairs()
        t = FrameTiming.part("entry.sitting", t)
        require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').onPlayerCrossed(menus)
        t = FrameTiming.part("entry.journeys", t)
        Utils.log("[global] cell entry cell='%s' identity='%s' prev='%s' exterior=%s",
            tostring(cell.name), tostring(routeIdentity), tostring(prevCellName), tostring(isExterior))









        require('scripts.ProceduralChatter.Spatial.RoomView').preparePlayerCell(cell, "entered_cell")
        t = FrameTiming.part("entry.room", t)


        FurnitureBakeEnumerator.enqueueForCell(cell)
        t = FrameTiming.part("entry.furniture", t)
        local hour     = TimeService.getHour()
        local hourInt  = math.floor(hour) % 24
        local dayIndex = TimeService.getDayIndex()
        Relocator.notePlayerCell(routeIdentity)
        Relocator.dematerialiseActiveAwayFromCell(routeIdentity, isExterior)
        Relocator.materialiseActiveForCell(routeIdentity)
        t = FrameTiming.part("entry.active", t)
        reconcileCellIfNeeded(cell, dayIndex, hour, hourInt, true, false)
        t = FrameTiming.part("entry.reconcile", t)
        require('scripts.ProceduralChatter.Schedule.Background.BackgroundLane').crossover('cell')
        t = FrameTiming.part("entry.background", t)
        Relocator.onPlayerEnteredCell(routeIdentity, prevCellName, isExterior)
        t = FrameTiming.part("entry.relocator", t)
        StaleStateCleanup.resetForCellChange()
        StaleStateCleanup.cleanupStaleStates(cell, menus.dialogueMenuActive)
        t = FrameTiming.part("entry.cleanup", t)


        IdleBakeCoordinator.onPlayerEnteredCell(cell)
        t = FrameTiming.part("entry.idle", t)
        require('scripts.ProceduralChatter.Spatial.InteriorPreload').onPlayerEnteredCell(cell)
        t = FrameTiming.part("entry.preload", t)
        SequenceManager.restockWares()
        SequenceManager.onPlayerCell()
        require('scripts.ProceduralChatter.Schedule.DoorKeys').onPlayerCell()
        require('scripts.ProceduralChatter.Schedule.ReturnHome').sweep()
        FrameTiming.part("entry.restock", t)
    end
end

return CellEntry
