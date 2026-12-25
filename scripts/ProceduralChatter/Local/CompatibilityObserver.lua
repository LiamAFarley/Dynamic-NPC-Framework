



local core = require('openmw.core')
local self = require('openmw.self')
local selfId = self.id
local types = require('openmw.types')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Control = require('scripts.ProceduralChatter.Local.BehaviorControl')
local Controller = require('scripts.ProceduralChatter.Local.NPCHTNController')
local PoseHold = require('scripts.ProceduralChatter.Local.PoseHold')
local Schedule = require('scripts.ProceduralChatter.Local.NPCScheduleLocal')
local Positioning = require('scripts.ProceduralChatter.Local.NPCPositioning')
local AudienceFocus = require('scripts.ProceduralChatter.Local.AudienceFocus')
local NPCCommon = require('scripts.ProceduralChatter.Local.NPCCommon')
local Observer = {}
local held = {}
local interrupted = false
local pollAt = 0
local positiveFatigue = 0
local checkFollower = true
local tokens = {}
local serial = 0
local deadReported = false
local observedGlobal = {}

local function report(event, reason)
    core.sendGlobalEvent(event, { npcId = self.id, actor = self.object, reason = reason, token = tokens[reason] })
end

function Observer.interrupt()
    Controller.abortCurrentPlan('compatibility_takeover')
    Control.releaseAnimations()
    PoseHold.releaseAll()
    Schedule.clearTargetedTravel()
    Positioning.clearPreActivityAnchor()
    local audience = AudienceFocus.loaded()
    if audience then audience.clear() end
    interrupted = true
end

local function acquire(reason, seconds)
    serial = serial + 1
    tokens[reason] = serial
    observedGlobal[reason] = nil
    held[reason] = seconds and (core.getSimulationTime() + seconds) or true
    Block.setImmediate(self.id, reason, true)
    if not interrupted then Observer.interrupt() end
    report('PC_CompatibilityControlStarted', reason)
end

local function release(reason, notify)
    held[reason] = nil
    Block.setImmediate(self.id, reason, false)
    if notify then report('PC_CompatibilityControlEnded', reason) end
end

function Observer.onRelease(ev)
    if not ev or not ev.reason then return end
    if ev.token and tokens[ev.reason] and ev.token ~= tokens[ev.reason] then return end
    release(ev.reason, false)
end

function Observer.onKnockout()
    positiveFatigue = 0
    acquire('gko_knockout')
end

function Observer.onWeaponPickup()
    acquire('gko_weapon_pickup', 3.0)
end

function Observer.onPlayerLoot(ev)
    acquire('gko_player_loot', ev and ev.hasDroppedWeapon and 6.5 or 4.5)
end

function Observer.onReward()

    acquire('bh_reward_animation', 24.0)
end

function Observer.onBhInit()
    Block.setImmediate(self.id, 'follower_takeover', true)
    Observer.interrupt()
    core.sendGlobalEvent('PC_CompanionFollowReport', {
        npcId = self.id, actor = self.object, recordId = self.recordId,
        following = true, source = 'lua_bounty_hunter',
    })
end

function Observer.onBhWait()
    acquire('bh_deportation')
    Block.setImmediate(self.id, 'follower_takeover', false)
    core.sendGlobalEvent('PC_CompanionFollowReport', {
        npcId = self.id, recordId = self.recordId, following = false,
        source = 'lua_bounty_hunter_delivery',
    })
end

function Observer.onFollowReport(following)
    Block.setImmediate(self.id, 'follower_takeover', following)
    if following and not interrupted then Observer.interrupt() end
end

function Observer.update()


    if checkFollower then
        checkFollower = false
        Observer.onFollowReport(not types.Actor.isDead(self.object) and (NPCCommon.followState()))
    end
    if Block.isBlocked(selfId) then
        if not interrupted then Observer.interrupt() end
    else
        interrupted = false
    end
    if not Block.isBlocked(selfId) and next(held) == nil then return end
    local now = core.getSimulationTime()
    if now < pollAt then return end
    pollAt = now + 0.5
    local published = Block.getReasons(self.id)



    for _, reason in ipairs({ 'gko_knockout', 'bh_deportation' }) do
        if published[reason] then
            observedGlobal[reason] = true
            held[reason] = held[reason] or true
        elseif observedGlobal[reason] then
            release(reason, false)
            observedGlobal[reason] = nil
        end
    end
    if types.Actor.isDead(self.object) then Observer.onDied(); return end
    if held.gko_knockout then
        if types.Actor.stats.dynamic.fatigue(self).current > 0 then
            positiveFatigue = positiveFatigue + 1
        else
            positiveFatigue = 0
        end
        if positiveFatigue >= 2 then release('gko_knockout', true) end
    end
    for reason, deadline in pairs(held) do
        if type(deadline) == 'number' and now >= deadline then release(reason, true) end
    end
end

function Observer.onInactive()
    for reason in pairs(held) do
        if reason == 'gko_knockout' or reason == 'bh_deportation' then



            release(reason, false)
        else
            release(reason, true)
        end
    end
end

function Observer.onDied()
    if deadReported then return end
    deadReported = true
    for reason in pairs(held) do release(reason, true) end
    core.sendGlobalEvent('PC_CompanionFollowReport', { npcId = self.id, following = false })
    Block.setImmediate(self.id, 'follower_takeover', false)
end

function Observer.onLoad()
    Block.resetLocal()



    held = {}
    tokens = {}
    observedGlobal = {}
    serial = 0
    deadReported = false
    interrupted = false
    pollAt = 0
    positiveFatigue = 0
    checkFollower = true
    Controller.resetRuntimeState()



    Control.resetRuntimeState()



    PoseHold.resetRuntimeState()



    NPCCommon.resetRuntimeState()



    local audience = AudienceFocus.loaded()
    if audience then audience.resetRuntimeState() end



    Schedule.clearTargetedTravel()



    Positioning.clearPreActivityAnchor()



end

function Observer.onActive()
    checkFollower = true
    deadReported = false
end

return Observer
