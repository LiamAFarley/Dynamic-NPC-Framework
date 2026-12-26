





local PCLog = {}
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")




local WARN = ScheduleConfig.LOG_LEVEL_WARN
local G = _G or _ENV or {}
local originalPrint = G.PC_ORIGINAL_PRINT or print

function PCLog.isEnabled(level)




    if ArrivalDiagnostics.isQuietCaptureActive() then
        return false
    end
    return ScheduleConfig.DEBUG_MODE or level <= WARN
end

function PCLog.log(level, fmt, ...)
    if not PCLog.isEnabled(level) then return end
    if ArrivalDiagnostics.isQuietCaptureActive() then return end
    if select('#', ...) > 0 then
        originalPrint(string.format(fmt, ...))
    else
        originalPrint(fmt)
    end
end


function PCLog.always(fmt, ...)
    if ArrivalDiagnostics.isQuietCaptureActive() then return end
    originalPrint(string.format(fmt, ...))
end

function PCLog.error(fmt, ...) PCLog.log(ScheduleConfig.LOG_LEVEL_ERROR or 1, fmt, ...) end
function PCLog.warn(fmt, ...) PCLog.log(ScheduleConfig.LOG_LEVEL_WARN or 2, fmt, ...) end
function PCLog.info(fmt, ...) PCLog.log(ScheduleConfig.LOG_LEVEL_INFO or 3, fmt, ...) end
function PCLog.debug(fmt, ...) PCLog.log(ScheduleConfig.LOG_LEVEL_DEBUG or 4, fmt, ...) end

return PCLog
