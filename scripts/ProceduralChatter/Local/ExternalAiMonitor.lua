


local core = require('openmw.core')
local self = require('openmw.self')
local ai = require('openmw.interfaces').AI
local storage = require('openmw.storage')
local async = require('openmw.async')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Control = require('scripts.ProceduralChatter.Local.BehaviorControl')
local Observer = require('scripts.ProceduralChatter.Local.CompatibilityObserver')
local Schedule = require('scripts.ProceduralChatter.Local.NPCScheduleLocal')
local Hostility = require('scripts.ProceduralChatter.Local.NPCHostility')
local Journeys = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Monitor = {}
local settings = storage.globalSection('PC_ExternalAiSettings')
local enabled, managed, refresh, held = false, false, true, false
local observedOwnership = false
local token = 0
local timer = Utils.stableOffset(self.id, 1)
local expected, baseline, candidate
local writeAt = -math.huge
local streak = 0
local interruptPending = false
local OWNED_KEYS = {
    'assignedSeat', 'assignedBed', 'wakeRequest', 'waitWrapUp',
    'convPartner', 'convReturn',
    'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk',
    'pendingExteriorTravel', 'scheduleWander', 'nativeWander',
    'sequenceAction', 'seatedSequence', 'sequenceReturn', 'attend', 'floorSleep', 'leanHold',
}

local function same(a, b)
    if not a or not b then return a == b end
    if a.type ~= b.type then return false end
    if a.type == 'Travel' then
        if not a.destPosition or not b.destPosition then return false end
        local dx = a.destPosition.x - b.destPosition.x
        local dy = a.destPosition.y - b.destPosition.y
        local dz = a.destPosition.z - b.destPosition.z
        return dx * dx + dy * dy + dz * dz <= 1
    end
    if a.type == 'Wander' then
        if (a.distance or 0) ~= (b.distance or 0)
            or (a.isRepeat == true) ~= (b.isRepeat == true) then return false end
        for i = 2, 9 do
            local key = 'idle' .. i
            if ((a.idle or {})[key] or 0) ~= ((b.idle or {})[key] or 0) then return false end
        end
        return true
    end
    return a.target == b.target
end

local function release(reason)
    if not held then return end
    held = false
    interruptPending = false
    Block.setImmediate(self.id, 'external_ai', false)
    core.sendGlobalEvent('PC_ExternalControlReleased', {
        npcId = self.id, actor = self.object, token = token, reason = reason,
    })
    candidate, streak = nil, 0
    refresh = true
end

local function acquire(active)
    if held then return end
    token = token + 1
    held = true
    candidate, streak = nil, 0
    Block.setImmediate(self.id, 'external_ai', true)


    interruptPending = true
    core.sendGlobalEvent('PC_ExternalControlDetected', {
        npcId = self.id, actor = self.object, token = token,
        reason = 'external_' .. string.lower(active.type),
    })
end

local function isForeign(active)
    if not active then return false end
    if active.type ~= 'Travel' and active.type ~= 'Wander' then return false end
    if same(active, expected) or same(active, baseline) then return false end

    if active.type == 'Travel' then
        local armed = Schedule.getArmedTravelTarget()
        if armed and same(active, { type = 'Travel', destPosition = armed.target }) then return false end
    end
    return true
end

local function refreshOwnership()
    local intent = Intents.get(self.id)
    managed = false
    for _, key in ipairs(OWNED_KEYS) do
        if intent[key] ~= nil then managed = true; break end
    end
    if managed then observedOwnership = true end
    refresh = false
end

local function settingsChanged()
    local nextEnabled = settings:get('enabled') == true
    if enabled == nextEnabled then return end
    enabled = nextEnabled
    Config.EXTERNAL_AI_TAKEOVER_ENABLED = enabled
    if not enabled then
        release('disabled')
        expected, baseline = nil, nil
        observedOwnership = false
    else
        refresh = true

        local active = ai.getActivePackage()
        baseline = active and active.type == 'Wander' and active or nil
    end
end
settings:subscribe(async:callback(settingsChanged))
settingsChanged()

function Monitor.onIntentDirty()
    refresh = true
end

function Monitor.update(dt)
    if not enabled then return end
    if not held and not managed and not refresh and not interruptPending then return end
    if Journeys.owns(self.id) then release('journey_owned'); return end
    if interruptPending then
        interruptPending = false
        Observer.interrupt()
    end
    if held and Hostility.wasHostile() then release('hostility_preempted'); return end
    if refresh then refreshOwnership() end
    if not managed and not held then return end
    if Block.isBlocked(self.id) and not held then return end
    timer = timer + dt
    if timer < 1 then return end
    timer = timer % 1
    local active = ai.getActivePackage()
    if active and (active.type == 'Combat' or active.type == 'Pursue'
        or active.type == 'Follow' or active.type == 'Escort') then
        release('higher_priority')
        return
    end
    if held then
        if not isForeign(active) then release('package_finished') end
        return
    end
    if core.getSimulationTime() - writeAt < 0.25 then return end
    if isForeign(active) then
        streak = same(active, candidate) and streak + 1 or 1
        candidate = active
        if streak >= Config.EXTERNAL_DETECT_STREAK then acquire(active) end
    else
        candidate, streak = nil, 0
    end
end


Control.setAiObserver(function()
    if Journeys.owns(self.id) then release('journey_owned'); return true end
    if not enabled or held then return not held end
    if refresh then refreshOwnership() end



    if not managed and not observedOwnership then return true end
    local active = ai.getActivePackage()
    if core.getSimulationTime() - writeAt >= 0.25 and isForeign(active) then
        acquire(active)
        return false
    end
    return true
end, function(options)
    if not enabled then return end
    expected = {
        type = options.type, destPosition = options.destPosition,
        target = options.target, distance = options.distance or 0,
        idle = options.idle, isRepeat = options.isRepeat == true,
    }
    writeAt = core.getSimulationTime()
    candidate, streak = nil, 0
end)

function Monitor.onTakeoverAccepted(ev)
    if not ev or ev.token ~= token or not held then return end

end

function Monitor.onTakeoverReleased(ev)
    if not ev or ev.token ~= token then return end
    held = false
    interruptPending = false
    Block.setImmediate(self.id, 'external_ai', false)
    refresh = true
    candidate, streak = nil, 0
end

function Monitor.onActive()
    refresh = true
    settingsChanged()
end

function Monitor.resetRuntimeState()
    held, managed, refresh = false, false, true
    observedOwnership = false
    expected, baseline, candidate = nil, nil, nil
    streak = 0
    interruptPending = false
    writeAt = -math.huge
    timer = Utils.stableOffset(self.id, 1)
    Block.setImmediate(self.id, 'external_ai', false)
    token = token + 1
    enabled = false
    settingsChanged()
end

return Monitor
