

local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local ExternalSittingDetector = require("scripts.ProceduralChatter.Shared.ExternalSittingDetector")
local SeatPostureLimits = require("scripts.ProceduralChatter.Shared.SeatPostureLimits")

local Posture = {}



function Posture.read(npc)
    local id = npc.id
    local isSitting = NPCState.isSitting(id)
        and SeatPostureLimits.nearPose(npc.position, PCIntentStore.getKey(id, "assignedSeat"))
    local isSdpSitting = false
    if ScheduleConfig.SITTING_GLOBAL_ENABLED == false then
        isSdpSitting = ExternalSittingDetector.isSdpSittingNpc(npc) == true
        if isSdpSitting then isSitting = true end
    end
    return isSitting, isSdpSitting
end

return Posture
