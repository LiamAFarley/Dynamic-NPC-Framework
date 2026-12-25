






local selfActor = require('openmw.self')
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local anim = BehaviorControl.animation
local I = require("scripts.ProceduralChatter.Local.BehaviorControl").interfaces
local SeatEntryPlan = require("scripts.ProceduralChatter.Local.SeatEntryPlan")
local HTNActivityBridge = require("scripts.ProceduralChatter.State.HTN.HTNActivityBridge")
local SleepBlind = require("scripts.ProceduralChatter.Local.SleepBlind")
local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")

local SeatSleep = {}

local UPPER_BODY, WHOLE_BODY = 14, 15
local BLEND_SECONDS = 1.4
local PROPPED = "pcsitnap"
local LEAN = { { top = 30, group = "pcsitleanlo" }, { top = math.huge, group = "pcsitleanhi" } }
local SEAT_IDLE = "pcdbssit5"
local FIXED_LEAN = "pcsitlean"
local playing, awake = nil, false

local nappedFor = nil

local leanedOn = nil
local leanSeat, leanChoice = nil, nil




local function seatLean(npc, data, lean, atOnce)
    local loop = SeatEntryPlan.idleGroup(npc, data, FIXED_LEAN)
    local upright = SeatEntryPlan.idleGroup(npc, data)
    if not (loop and upright) then return false end
    local want = lean and loop or upright
    local transition = SeatEntryPlan.idleGroup(npc, data, FIXED_LEAN .. (lean and "_in" or "_out"))
    local current = BehaviorControl.seatIdleGroup()
    if current == want or (transition and current == transition) then return true end
    if transition and not atOnce and anim.isPlaying(selfActor, SEAT_IDLE) then
        BehaviorControl.setSeatIdleGroup(transition, want)
        I.AnimationController.playBlendedAnimation(SEAT_IDLE,
            { loops = 0, autoDisable = false, priority = anim.PRIORITY.Movement })
    else
        BehaviorControl.setSeatIdleGroup(want)
        if atOnce then
            I.AnimationController.playBlendedAnimation(SEAT_IDLE,
                { loops = 999, forceLoop = true, priority = anim.PRIORITY.Movement, blendDuration = 0 })
        end
    end
    return true
end


local function leanGroup(npc, data)
    if leanSeat ~= data.stoolId then
        leanSeat, leanChoice = data.stoolId, nil
        local tableTop = SurfaceFit.workTop(data)
        if tableTop then
            local top = (tableTop - npc.position.z) / npc.scale
            for _, variant in ipairs(LEAN) do
                if top < variant.top then leanChoice = variant.group; break end
            end
        end
    end
    return leanChoice
end


local function propped(npc, data)
    if data.seatType ~= "backed_chair" and data.seatType ~= "table_task_chair" then return nil end
    return SeatEntryPlan.idleGroup(npc, data, PROPPED)
end


local helloHeld = false
local function holdHello(hold)
    if hold == helloHeld then return end
    helloHeld = hold
    if hold then HTNActivityBridge.suppressHello() else HTNActivityBridge.restoreHello() end
    SleepBlind.set(hold)
end



local function stop(npc, data)
    if playing then anim.cancel(selfActor, playing) end
    playing = nil
    if leanedOn then
        if not (npc and data and seatLean(npc, data, false)) then
            local group = BehaviorControl.seatIdleGroup()
            if group and group:find(FIXED_LEAN, 1, true) == 1 then
                BehaviorControl.setSeatIdleGroup(SeatEntryPlan.idleGroup(npc or selfActor, leanedOn))
            end
        end
        leanedOn = nil
    end
    holdHello(false)
end


function SeatSleep.update(npc, data, busy)
    local asleep = data.sleep and not awake and not busy

    local atOnce = data.skipWalk == true and nappedFor ~= data.trackToken
    local lean = asleep and leanGroup(npc, data) or nil
    local group = lean or (asleep and propped(npc, data)) or nil
    if group and not anim.hasGroup(selfActor, group) then group = nil end
    if group ~= playing then stop(npc, data) end

    if group and lean and seatLean(npc, data, true, atOnce) then leanedOn = data end
    if group and not anim.isPlaying(npc, group) then
        I.AnimationController.playBlendedAnimation(group, {
            loops = 999, forceLoop = true, priority = anim.PRIORITY.Scripted,
            blendMask = lean and UPPER_BODY or WHOLE_BODY, blendDuration = atOnce and 0 or BLEND_SECONDS,
        })
        playing, nappedFor = group, data.trackToken
    end
    holdHello(playing ~= nil)
end

function SeatSleep.stop()
    stop()
    leanSeat = nil
end


function SeatSleep.onAwake(ev)
    awake = ev and ev.awake == true
end

function SeatSleep.isAwake()
    return awake
end

return SeatSleep
