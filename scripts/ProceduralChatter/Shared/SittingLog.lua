





local SittingLog = {}

local originalPrint = print
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local ALWAYS = { error = true, warn = true }

function SittingLog.isEnabled(level)
    return ScheduleConfig.DEBUG_MODE or ALWAYS[level] == true
end

local function logAt(level, msg, ...)
    if not SittingLog.isEnabled(level) then return end
    if ArrivalDiagnostics.isQuietCaptureActive() then return end
    if select('#', ...) > 0 then
        originalPrint(string.format(msg, ...))
    else
        originalPrint(msg)
    end
end

function SittingLog.error(msg, ...)
    logAt("error", msg, ...)
end

function SittingLog.warn(msg, ...)
    logAt("warn", msg, ...)
end

function SittingLog.info(msg, ...)
    logAt("info", msg, ...)
end

function SittingLog.debug(msg, ...)
    logAt("debug", msg, ...)
end

return SittingLog
