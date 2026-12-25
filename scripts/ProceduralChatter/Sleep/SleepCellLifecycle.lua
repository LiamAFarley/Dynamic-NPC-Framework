


local ScheduleConfig       = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local TimeService          = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState             = require("scripts.ProceduralChatter.State.NPCState")
local ProfileResolver      = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local Blacklist            = require("scripts.ProceduralChatter.Managers.Blacklist")
local WakeController       = require("scripts.ProceduralChatter.Sleep.WakeController")
local SleepState           = require("scripts.ProceduralChatter.Sleep.State")

return function(SleepManager)
    local SleepCellLifecycle = {}

    local BedRecovery = require('scripts.ProceduralChatter.Sleep.BedRecovery')

    function SleepCellLifecycle.reconcileSleepHour(cell)
        if SleepState.dialogueMenuActive then return end
        if not cell or cell.isExterior then return end

        local hour = math.floor(TimeService.getHour()) % 24
        local cellName = cell.name or ""
        local cellIsExterior = cell.isExterior
        local cellGridX = cell.gridX
        local cellGridY = cell.gridY
        if Blacklist.isCellBlacklisted(cellName, "sleep", cellIsExterior, cellGridX, cellGridY) then
            if ScheduleConfig.DEBUG_MODE then
                print(string.format("[SleepManager] reconcileSleepHour: skipped blacklisted cell '%s'", cellName))
            end
            return
        end

        if not ProfileResolver.isSubsystemEnabled({
            cell = cell,
            cellName = cellName,
            isExterior = cellIsExterior,
            gridX = cellGridX,
            gridY = cellGridY,
            dayIndex = TimeService.getDayIndex(),
            hour = TimeService.getHour(),
            subsystem = "sleep",
        }) then
            if ScheduleConfig.DEBUG_MODE then
                print(string.format("[SleepManager] reconcileSleepHour: skipped profile-disabled cell '%s'", cellName))
            end
            return
        end

        print(string.format("[SleepManager] reconcileSleepHour: hour=%d", hour))

        BedRecovery.recoverForCell(cell)
    end




    function SleepCellLifecycle.onCellChange(cell)


        require('scripts.ProceduralChatter.Sleep.BedQuestion').onCellChange()
        SleepState.clearStandClaims()

        NPCState.snapshotCell(cell)

        local period = TimeService.getPeriod()
        local hour   = TimeService.getHour()
        print(string.format("[SleepManager] onCellChange: period=%s hour=%.1f", period, hour))

        local cellName = cell.name or ""
        local cellIsExterior = cell.isExterior
        local cellGridX = cell.gridX
        local cellGridY = cell.gridY
        if Blacklist.isCellBlacklisted(cellName, "sleep", cellIsExterior, cellGridX, cellGridY) then
            if ScheduleConfig.DEBUG_MODE then
                print(string.format("[SleepManager] onCellChange: skipped blacklisted cell '%s'", cellName))
            end

            WakeController.wakeAll()
            return
        end

        if not ProfileResolver.isSubsystemEnabled({
            cell = cell,
            cellName = cellName,
            isExterior = cellIsExterior,
            gridX = cellGridX,
            gridY = cellGridY,
            dayIndex = TimeService.getDayIndex(),
            hour = TimeService.getHour(),
            subsystem = "sleep",
        }) then
            if ScheduleConfig.DEBUG_MODE then
                print(string.format("[SleepManager] onCellChange: skipped profile-disabled sleep cell '%s'", cellName))
            end
            WakeController.wakeAll()
            return
        end

        if period ~= "night" then

            WakeController.wakeAll(false, { respectProfileWakeHour = true, cell = cell, hour = hour })
            WakeController.wakeOverdueSleepers(cell, hour, "cell_change")
        else



            SleepState.bedNpcs = {}
        end
        SleepState.wakingNpcs             = {}
        SleepState.prevHour               = nil


        SleepState.lastNightReconcileHour = math.floor(TimeService.getHour()) % 24


        if period == "night" then
            BedRecovery.recoverForCell(cell)
        end
    end


    return SleepCellLifecycle
end
