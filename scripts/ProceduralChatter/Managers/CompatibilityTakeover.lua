
local core = require('openmw.core')
local storage = require('openmw.storage')
local types = require('openmw.types')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local BehaviorRelease = require('scripts.ProceduralChatter.Managers.BehaviorRelease')
local FollowerTakeover = require('scripts.ProceduralChatter.Managers.FollowerTakeover')
local markers = storage.globalSection('PC_CompatibilityMarkers')
local Manager = {}
local reasons = {
    gko_knockout = true, gko_weapon_pickup = true, gko_player_loot = true,
    bh_reward_animation = true, bh_deportation = true,
}
local durable = { gko_knockout = true, bh_deportation = true }
local tracked = {}
local handles = {}
local tokens = {}
local sweepAt = 0

local function resolve(id, hint)
    local actor = hint or handles[id]
    if not Utils.isObjValid(actor) then


        actor = require('scripts.ProceduralChatter.Shared.ScheduleUtils').findNpcByFormId(id)
            or Utils.resolveActorHandle(nil, id)
    end
    handles[id] = actor
    return actor
end

local function forgetIfReleased(id)
    for reason in pairs(Block.getReasons(id)) do
        if reasons[reason] then return end
    end
    tracked[id], handles[id], tokens[id] = nil, nil, nil
end

local function writeMarker(id, reason, held)
    local row = markers:getCopy(tostring(id)) or {}
    row[reason] = held and true or nil
    markers:set(tostring(id), next(row) and row or nil)
end

function Manager.onControlStarted(ev)
    if not ev or not ev.npcId or not reasons[ev.reason] then return end
    local id = tostring(ev.npcId)
    tokens[id] = tokens[id] or {}
    tokens[id][ev.reason] = ev.token
    local wasBlocked = Block.isBlocked(id)
    local changed = Block.setReason(id, ev.reason, true)
    if durable[ev.reason] then writeMarker(id, ev.reason, true) end
    tracked[id] = true
    local actor = resolve(id, ev.actor)
    if changed and not wasBlocked then
        BehaviorRelease.releaseAll(id, actor, 'compatibility_takeover')
    end
end

function Manager.onControlEnded(ev)
    if not ev or not ev.npcId or not reasons[ev.reason] then return end
    local id = tostring(ev.npcId)
    local token = tokens[id] and tokens[id][ev.reason]
    if ev.token and token and ev.token ~= token then return end
    Block.setReason(id, ev.reason, false)
    require('scripts.ProceduralChatter.Chooser.Endings').ended(id, 'takeover_released')
    if durable[ev.reason] then writeMarker(id, ev.reason, false) end
    local actor = resolve(id, ev.actor)
    if actor then
        actor:sendEvent('PC_CompatibilityReleaseReason', { reason = ev.reason, token = token })
        actor:sendEvent('PC_HTNIntentDirty', {})
    end
    forgetIfReleased(id)
end

function Manager.onGkoRecovery(ev)
    local actor = ev and ev.npc
    if Utils.isObjValid(actor) then Manager.onControlEnded({ npcId = actor.id, actor = actor, reason = 'gko_knockout' }) end
end

function Manager.onRewardRemoval(actor)
    if Utils.isObjValid(actor) then Manager.onControlEnded({ npcId = actor.id, actor = actor, reason = 'bh_reward_animation' }) end
end



function Manager.onBhRemoval(actor)
    if Utils.isObjValid(actor) and Block.getReasons(actor.id).bh_deportation then
        tracked[tostring(actor.id)] = true
        handles[tostring(actor.id)] = actor
    end
end

function Manager.onBhDeport(ev)
    Manager.onBhRemoval(ev and ev.npc)
end

function Manager.reconcileActorActive(actor)
    local id = tostring(actor.id)
    local row = markers:getCopy(id) or {}
    for reason in pairs(row) do
        local keep = not types.Actor.isDead(actor)
        if reason == 'gko_knockout' then
            keep = keep and actor:hasScript('scripts/gko_npc.lua')
                and types.Actor.stats.dynamic.fatigue(actor).current <= 0
        elseif reason == 'bh_deportation' then
            keep = keep and actor:hasScript('scripts/bh_npc.lua')
        else
            keep = false
        end
        if keep then
            Block.setReason(id, reason, true)
            tracked[id] = true
        else
            Manager.onControlEnded({ npcId = id, actor = actor, reason = reason })
        end
    end
    if Block.isBlocked(id) then
        BehaviorRelease.releaseAll(id, actor, 'compatibility_takeover')
    end
end

function Manager.update()
    local now = core.getSimulationTime()
    if now < sweepAt then return end
    sweepAt = now + 0.5
    for id in pairs(tracked) do
        local actor = resolve(id)
        if actor then
            local held = Block.getReasons(id)
            local dead = types.Actor.isDead(actor)
            for reason in pairs(held) do
                if reasons[reason] and (dead
                    or (reason == 'bh_deportation' and not actor:hasScript('scripts/bh_npc.lua'))
                    or (reason == 'gko_knockout' and not actor:hasScript('scripts/gko_npc.lua'))) then
                    Manager.onControlEnded({ npcId = id, actor = actor, reason = reason })
                end
            end
            if dead then FollowerTakeover.onFollowReport({ npcId = id, following = false }) end
        end
    end
end

function Manager.resetRuntimeState()
    Block.resetGlobal()
    FollowerTakeover.resetRuntimeState()
    tracked, handles, tokens = {}, {}, {}
    sweepAt = 0


    for id, row in pairs(markers:asTable()) do
        for reason in pairs(row) do
            if durable[reason] then
                Block.setReason(id, reason, true)
                tracked[id] = true
            end
        end
    end
end

return Manager
