
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")


local core           = require('openmw.core')
local self           = require('openmw.self')
local types          = require('openmw.types')
local ai             = require('openmw.interfaces').AI
local NPCState       = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore  = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local BehaviorBlock  = require("scripts.ProceduralChatter.State.BehaviorBlock")
local Utils          = require("scripts.ProceduralChatter.Shared.Utils")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local NPCCommon      = {}

local function dbg(fmt, ...)
    if ScheduleConfig.DEBUG_MODE then
        print("[NPCCommon] " .. string.format(fmt, ...))
    end
end


local helloState          = {}
local conversationHelloSession, conversationHelloOriginal




local helloSuppressTimers = {}
local poseSuppression     = { count = 0, stats = {} }


local _scheduleControlled = false

function NPCCommon.resetRuntimeState()
    helloState, helloSuppressTimers = {}, {}
    conversationHelloSession, conversationHelloOriginal = nil, nil
    poseSuppression = { count = 0, stats = {} }
    _scheduleControlled = false
end

function NPCCommon.getCurrentCellName()
    return self.cell and self.cell.name or ""
end

function NPCCommon.cellNamesMatch(a, b)
    if not a or not b or a == "" or b == "" then return false end
    return string.lower(a) == string.lower(b)
end

function NPCCommon.copyWanderPackage(pkg)
    if not pkg or pkg.type ~= "Wander" then return nil end
    local idle = nil
    if pkg.idle then
        idle = WanderPackage.copyIdle(pkg.idle)
    end
    return {
        type = "Wander",
        distance = pkg.distance,
        duration = pkg.duration,
        durationHours = pkg.durationHours,
        idle = idle,
        isRepeat = pkg.isRepeat ~= false,
    }
end

local function writeHelloBase(value)
    local helloStat = types.Actor.stats.ai.hello(self)
    if helloStat then
        helloStat.base = conversationHelloSession and 0 or value
    end
    return helloStat
end

function NPCCommon.suppressHello()
    local id = self.id
    local state = helloState[id]
    if not state then
        local helloStat = types.Actor.stats.ai.hello(self)
        local base = conversationHelloSession and conversationHelloOriginal or (helloStat and helloStat.base)
        helloState[id] = { count = 1, original = base }
    else
        state.count = state.count + 1
    end
    writeHelloBase(0)
end





function NPCCommon.pinHello()
    if conversationHelloSession then writeHelloBase(0); return false end
    local id = self.id
    if not helloState[id] then
        NPCCommon.suppressHello()
        return true
    end
    writeHelloBase(0)
    return false
end






function NPCCommon.maintainHello(latch)
    latch = latch or {}
    if conversationHelloSession then writeHelloBase(0); return latch end
    if helloState[self.id] then
        latch.saw = true
        writeHelloBase(0)
        return latch
    end
    if latch.saw and not latch.reheld then
        latch.reheld = true
        NPCCommon.suppressHello()
    end
    return latch
end

function NPCCommon.restoreHello()
    local id = self.id
    local state = helloState[id]
    if not state then return end
    state.count = state.count - 1
    if state.count <= 0 then
        if state.original ~= nil then
            local helloStat = types.Actor.stats.ai.hello(self)
            if helloStat then
                helloStat.base = conversationHelloSession and 0 or state.original
            end
        end
        helloState[id] = nil




        helloSuppressTimers[id] = nil
    end
end


function NPCCommon.restoreHelloNow()
    local state = helloState[self.id]
    if state then state.count = 1 end
    NPCCommon.restoreHello()
end





function NPCCommon.suppressHelloTimed(seconds)
    local id = self.id
    local deadline = core.getSimulationTime() + (tonumber(seconds) or 0)
    local existing = helloSuppressTimers[id]
    if existing then

        if deadline > existing then helloSuppressTimers[id] = deadline end
        return
    end
    NPCCommon.suppressHello()
    helloSuppressTimers[id] = deadline
end


function NPCCommon.releaseTimedHelloSuppression()
    local id = self.id
    if helloSuppressTimers[id] then
        helloSuppressTimers[id] = nil
        NPCCommon.restoreHello()
    end
end



function NPCCommon.syncConversationHello()
    local sessionId = PCIntentStore.conversationSession(self.id)
    if sessionId and (BehaviorBlock.isBlocked(self.id) or NPCState.isHostile(self.id)) then sessionId = nil end
    if sessionId then
        if not conversationHelloSession then
            local held = helloState[self.id]
            local stat = types.Actor.stats.ai.hello(self)
            conversationHelloOriginal = held and held.original or stat.base
        end
        conversationHelloSession = sessionId
        writeHelloBase(0)
    elseif conversationHelloSession then
        conversationHelloSession = nil
        local held = helloState[self.id]
        if held then
            writeHelloBase(0)
        elseif conversationHelloOriginal ~= nil then
            writeHelloBase(conversationHelloOriginal)
        end
        conversationHelloOriginal = nil
    end
end



local HELLO_SYNC_INTERVAL = 0.5
local selfId = self.id
local helloSyncTimer = Utils.stableOffset(selfId, HELLO_SYNC_INTERVAL)

function NPCCommon.tickHelloSuppression(dt)
    helloSyncTimer = helloSyncTimer + dt
    if conversationHelloSession or helloSyncTimer >= HELLO_SYNC_INTERVAL then
        helloSyncTimer = 0
        NPCCommon.syncConversationHello()
    end
    local deadline = helloSuppressTimers[selfId]
    if deadline and core.getSimulationTime() >= deadline then
        NPCCommon.releaseTimedHelloSuppression()
    end
end

local function adjustAiModifier(statName, delta)
    local stat = types.Actor.stats.ai[statName](self)
    if not stat or stat.modifier == nil then return false end
    stat.modifier = stat.modifier + delta
    return true
end

local function acquireSuppressedStat(statName)
    local state = poseSuppression.stats[statName]
    if state then
        state.count = state.count + 1
        return
    end
    if adjustAiModifier(statName, -10000) then
        poseSuppression.stats[statName] = { count = 1, delta = -10000 }
    end
end

local function releaseSuppressedStat(statName)
    local state = poseSuppression.stats[statName]
    if not state then return end
    state.count = state.count - 1
    if state.count <= 0 then
        adjustAiModifier(statName, -(state.delta or 0))
        poseSuppression.stats[statName] = nil
    end
end

function NPCCommon.acquirePoseSuppression(mode)
    poseSuppression.count = poseSuppression.count + 1
    if poseSuppression.count ~= 1 then return end

    NPCCommon.suppressHello()
    acquireSuppressedStat("alarm")
    if mode == "sleep" then
        acquireSuppressedStat("fight")
    end
end

function NPCCommon.releasePoseSuppression()
    if poseSuppression.count <= 0 then return end
    poseSuppression.count = poseSuppression.count - 1
    if poseSuppression.count > 0 then return end

    NPCCommon.restoreHello()
    releaseSuppressedStat("alarm")
    releaseSuppressedStat("fight")
    poseSuppression.count = 0
end

function NPCCommon.releaseAllPoseSuppression()
    if poseSuppression.count > 0 then
        NPCCommon.restoreHello()
    end
    for statName, state in pairs(poseSuppression.stats) do
        adjustAiModifier(statName, -(state.delta or 0))
        poseSuppression.stats[statName] = nil
    end
    poseSuppression.count = 0
end

function NPCCommon.sendStateChanged(newState, prevState)
    core.sendGlobalEvent("PC_StateChanged", {
        npcId = self.id,
        state = newState,
        prevState = prevState,
    })
end


function NPCCommon.followState()
    local following, withPlayer = false, false
    ai.forEachPackage(function(pkg)
        if pkg.type ~= "Follow" and pkg.type ~= "Escort" then return end
        following = true
        local target = pkg.target
        if target and types.Player.objectIsInstance(target) then withPlayer = true end
    end)
    return following, withPlayer
end





function NPCCommon.isPcManaged(intent, state)
    if not intent then return false end
    if intent.assignedSeat or intent.assignedBed or intent.wakeRequest
        or intent.convPartner or intent.convReturn
        or intent.waitWrapUp
        or intent.scheduleDeparture or intent.pendingArrivalWalk
        or intent.pendingTransitionWalk or intent.pendingExteriorTravel or intent.journeyWalk
        or intent.leanHold then
        return true
    end
    if state == "sitting" or state == "traveling_to_seat" or state == "leaning"
        or state == "sleeping" or state == "waking" or state == "pending_sleep"
        or state == "conversation" or state == "pending_conversation"
        or state == "hostile" then
        return true
    end
    return false
end

function NPCCommon.hasScheduleIntent()
    local intent = PCIntentStore.get(self.id)
    return intent.scheduleDeparture
        or intent.pendingTransitionWalk
        or intent.pendingArrivalWalk
        or intent.pendingExteriorTravel
        or intent.journeyWalk
end

function NPCCommon.isScheduleTransitState(state)
    return state == "departing"
        or state == "transitioning"
        or state == "arriving"
        or state == "traveling_to_destination"
        or state == "traveling_home"
end

function NPCCommon.isScheduleRelocationActive(context)
    if NPCCommon.hasScheduleIntent() then
        return true
    end
    local state = NPCState.get(self.id)
    if NPCCommon.isScheduleTransitState(state) then
        local newlyControlled = not NPCCommon.isScheduleControlled()
        NPCCommon.setScheduleControlled(true)
        if newlyControlled then
            dbg("NPC %s %s: preserving schedule state while awaiting intent (state=%s)",
                self.recordId, tostring(context or "schedule_guard"), tostring(state))
        end
        return true
    end
    if NPCCommon.isScheduleControlled() then
        NPCCommon.setScheduleControlled(false)
        dbg("NPC %s %s: cleared stale schedule relocation flag (state=%s)",
            self.recordId, tostring(context or "schedule_guard"), tostring(state))
    end
    return false
end

function NPCCommon.isScheduleControlled()
    return _scheduleControlled
end

function NPCCommon.setScheduleControlled(value)
    _scheduleControlled = (value ~= false)
end


function NPCCommon.onSay(data)
    if data and data.file then
        core.sound.say(data.file, self, data.text)
    end
end

function NPCCommon.onStopVoice(_data)
    if require("scripts.ProceduralChatter.State.BehaviorBlock").isBlocked(self.id) then return end
    if core.sound.isSayActive(self) then
        core.sound.stopSay(self)
    end
end

return NPCCommon
