


local storage = require("openmw.storage")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local DebugSwitch = {}

local SECTION = "PC_DebugMode"
local ALWAYS = ScheduleConfig.DEBUG_MODE

function DebugSwitch.set(on)
    ScheduleConfig.DEBUG_MODE = ALWAYS or on == true
end


function DebugSwitch.publish(on)
    DebugSwitch.set(on)
    storage.globalSection(SECTION):set("on", on == true)
end

function DebugSwitch.read()
    DebugSwitch.set(storage.globalSection(SECTION):get("on"))
end

return DebugSwitch
