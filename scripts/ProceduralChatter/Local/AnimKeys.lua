







local types = require('openmw.types')
local animation = require('openmw.animation')
local selfActor = require('openmw.self')
local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local AnimKeys = {}



local DEFAULT_MODELS = {
    ["meshes/"] = true,
    ["meshes/base_anim.nif"] = true,
    ["meshes/base_anim_female.nif"] = true,
    ["meshes/base_animkna.nif"] = true,
}

local actor, view
local reported = {}


function AnimKeys.skeleton(npc)
    local record = types.NPC.record(npc)
    local race = types.NPC.races.record(record.race)
    return race.isBeast and "kna" or (record.isMale and "base" or "female")
end

local function groupKeys(group)
    if actor == nil then
        actor = {
            family = AnimKeys.skeleton(selfActor),
            custom = not DEFAULT_MODELS[types.NPC.record(selfActor).model],
        }
    end
    if actor.custom or types.NPC.isWerewolf(selfActor) then return nil, false end
    if view == nil then view = SessionDataCache.getReadonly("animKeys") end
    if view == nil then return nil, false end
    return view[actor.family][group] or view.base[group], true
end


function AnimKeys.time(group, key)
    group, key = string.lower(group), string.lower(key)
    local keys, ready = groupKeys(group)
    if keys then return keys[key] end
    if ready and ScheduleConfig.DEBUG_MODE and not reported[group] then
        reported[group] = true
        require("scripts.ProceduralChatter.Shared.PCLog").info(
            "[AnimKeys] %s is not in the key data; the engine looks it up", group)
    end
    return animation.getTextKeyTime(selfActor, group .. ": " .. key)
end


function AnimKeys.span(group, startKey, stopKey)
    local start, stop = AnimKeys.time(group, startKey), AnimKeys.time(group, stopKey)
    if start == nil or stop == nil then return nil end
    return stop - start
end

function AnimKeys.resetRuntimeState()
    actor, view = nil, nil
    reported = {}
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register("AnimKeys.resetRuntimeState",
    AnimKeys.resetRuntimeState)

return AnimKeys
