








local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local anim = BehaviorControl.animation
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local selfActor = require('openmw.self')

local M = {}

local kept = nil
local base = nil

function M.keep(group, runId)
    kept = { group = group, runId = runId }
end



function M.claim(group)
    if not kept then return false end
    local same = kept.group == group
    if not same then anim.cancel(selfActor, kept.group) end
    kept = nil
    return same
end

function M.keepBase(group, runId)
    if base and base.group ~= group then anim.cancel(selfActor, base.group) end
    base = { group = group, runId = runId }
end


function M.restoreBase(spec, runId)
    if type(spec) ~= "table" or type(spec.animation) ~= "string" then return end
    local group = string.lower(spec.animation)
    if base and base.group == group and anim.isPlaying(selfActor, group) then return end
    I.AnimationController.playBlendedAnimation(group, {
        loops = tonumber(spec.loops) or 1, forceLoop = spec.forceLoop == true, priority = anim.PRIORITY.Movement,
    })
    base = { group = group, runId = runId }
end

function M.releaseBase(runId)
    if not base then return end
    if runId ~= nil and tostring(base.runId) ~= tostring(runId) then return end
    anim.cancel(selfActor, base.group)
    base = nil
end

function M.release(runId)
    M.releaseBase(runId)
    if not kept then return end
    if runId ~= nil and tostring(kept.runId) ~= tostring(runId) then return end
    anim.cancel(selfActor, kept.group)
    kept = nil
end

return M
