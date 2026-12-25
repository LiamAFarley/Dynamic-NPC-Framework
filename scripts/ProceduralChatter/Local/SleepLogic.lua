





local anim = require("scripts.ProceduralChatter.Local.BehaviorControl").animation

local SleepLogic = {}

local LEFT_BED_DISTANCE = 200

function SleepLogic.getSleepAnimation(npc, bedData, _phase)
    local group = bedData and bedData.sleepGroup
    if group and anim.hasGroup(npc, group) then return group end
    return "slee8"
end


function SleepLogic.hasLeftBed(npc, bedData)
    local pose = bedData and (bedData.seatedPos or bedData.exitPos)
    if not pose then return false end
    local dx, dy = npc.position.x - pose.x, npc.position.y - pose.y
    return dx * dx + dy * dy > LEFT_BED_DISTANCE * LEFT_BED_DISTANCE
end

return SleepLogic
