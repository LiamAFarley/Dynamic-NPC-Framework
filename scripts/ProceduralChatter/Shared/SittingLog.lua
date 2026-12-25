







local SittingLog = {}

local originalPrint = print
local ArrivalDiagnostics = require("scripts.ProceduralChatter.Debug.ArrivalDiagnostics")

local LEVELS = {
    none = 0,
    error = 1,
    warn = 2,
    info = 3,
    debug = 4,
}

SittingLog.currentLevel = LEVELS.info

local function levelValue(level)
    return LEVELS[level] or LEVELS.info
end

function SittingLog.setLevel(level)
    SittingLog.currentLevel = levelValue(level)
end

function SittingLog.isEnabled(level)
    return levelValue(level) <= (SittingLog.currentLevel or LEVELS.info)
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
