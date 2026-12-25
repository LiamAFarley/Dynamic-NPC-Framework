







local SleepConfig = require("scripts.ProceduralChatter.Sleep.Config")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local BedPreference = require("scripts.ProceduralChatter.Sleep.BedPreference")

local SleepWindow = {}


function SleepWindow.blockHour(block)
    return (SleepConfig.BEDTIME_FROM + block * SleepConfig.BEDTIME_BLOCK_MINUTES / 60) % 24
end

local function blockOf(npcId, cell)
    local reservation = BedPreference.get(npcId, cell)
    return reservation and tonumber(reservation.block)
end


function SleepWindow.bedHour(npcId, cell)
    local block = blockOf(npcId, cell)
    return block and SleepWindow.blockHour(block) or SleepConfig.BED_HOUR
end


function SleepWindow.wakeHour(npcId, cell)
    local block = blockOf(npcId, cell)
    return block and (SleepWindow.blockHour(block) + SleepConfig.SLEEP_HOURS) % 24 or SleepConfig.WAKE_HOUR
end


function SleepWindow.due(npcId, cell, hour)
    local block = blockOf(npcId, cell)
    if not block then return true end
    local bed = SleepWindow.blockHour(block)
    return TimeService.isInWindow(bed, (bed + SleepConfig.SLEEP_HOURS) % 24, hour)
end

return SleepWindow
