



local self = require('openmw.self')
local interfaces = require('openmw.interfaces')
local animation = require('openmw.animation')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local BarDoorWalk = require('scripts.ProceduralChatter.Local.BarDoorWalk')
local WalkRoute = require('scripts.ProceduralChatter.Local.WalkRoute')
local played = {}
local beforeAiMutation, afterAiStart


local sharedGroups = {
    loot01 = true, loot02 = true, give01 = true, pickprobe = true,
    handtohand = true, attack1 = true,
}

local function guarded(fn)
    return function(...)
        if Block.isBlocked(self.id) then return end
        return fn(...)
    end
end

local function startNow(options)
    interfaces.AI.startPackage(options)
    if afterAiStart then afterAiStart(options) end
end

local function startTravel(options)
    startNow(WalkRoute.begin(options))
end

local ai = setmetatable({
    startPackage = function(options)
        if Block.isBlocked(self.id) then return end
        if beforeAiMutation and not beforeAiMutation() then return end
        if options.type == 'Travel' then
            startTravel(BarDoorWalk.begin(options))
            return
        end
        BarDoorWalk.clear()
        WalkRoute.clear()
        startNow(options)
    end,
    removePackages = function(packageType)
        if Block.isBlocked(self.id) then return end
        if beforeAiMutation and not beforeAiMutation() then return end
        if packageType == nil or packageType == 'Travel' then
            BarDoorWalk.clear()
            WalkRoute.clear()
        end
        return interfaces.AI.removePackages(packageType)
    end,
    filterPackages = function(filter)
        if Block.isBlocked(self.id) then return end
        if beforeAiMutation and not beforeAiMutation() then return end
        return interfaces.AI.filterPackages(filter)
    end,
}, { __index = interfaces.AI })


local SEAT_IDLE = "pcdbssit5"
local seatIdleGroup

local seatIdleSettle
local settleHandlerInstalled = false




local ALL_BODY = animation.BLEND_MASK.All
local LOWER_BODY = animation.BLEND_MASK.LowerBody
local BODY_PARTS = { animation.BLEND_MASK.Torso, animation.BLEND_MASK.LeftArm, animation.BLEND_MASK.RightArm }
local overlays = {}

local function maskUnderOverlays()
    local free = LOWER_BODY
    for _, part in ipairs(BODY_PARTS) do
        local taken = false
        for group, options in pairs(overlays) do
            if not animation.isPlaying(self, group) then
                overlays[group] = nil
            elseif options.blendMask % (part * 2) >= part then
                taken = true
            end
        end
        if not taken then free = free + part end
    end
    return free
end

local controller = setmetatable({
    playBlendedAnimation = function(group, options)
        if Block.isBlocked(self.id) then return end
        if group == SEAT_IDLE and seatIdleGroup then group = seatIdleGroup end
        played[group] = true
        local mask = options and options.blendMask
        overlays[group] = (mask and mask ~= ALL_BODY) and options or nil
        return interfaces.AnimationController.playBlendedAnimation(group, options)
    end,
}, { __index = interfaces.AnimationController })





local SEAT_CLIP_PRIORITY = {
    [animation.BONE_GROUP.LowerBody] = animation.PRIORITY.Scripted,
    [animation.BONE_GROUP.Torso] = animation.PRIORITY.Scripted - 1,
    [animation.BONE_GROUP.LeftArm] = animation.PRIORITY.Scripted - 1,
    [animation.BONE_GROUP.RightArm] = animation.PRIORITY.Scripted - 1,
}

local function playUnderOverlays(group, options)
    local mask = maskUnderOverlays()
    options.blendMask = mask
    options.priority = SEAT_CLIP_PRIORITY
    controller.playBlendedAnimation(group, options)
    overlays[group] = nil
    return mask
end


local function playLowerBody(group, options)
    options.blendMask = LOWER_BODY
    options.priority = SEAT_CLIP_PRIORITY
    controller.playBlendedAnimation(group, options)
    overlays[group] = nil
end

local function switchSeatIdle(group)
    if group == seatIdleGroup then return end
    local previous = seatIdleGroup or SEAT_IDLE
    seatIdleGroup = group

    if not animation.hasAnimation(self) then
        played[previous] = nil
        return
    end
    if animation.isPlaying(self, previous) then
        played[previous] = nil
        animation.cancel(self, previous)
    end
end

local function settleSeatIdle(play)
    local transition, settle = seatIdleGroup, seatIdleSettle
    seatIdleSettle = nil
    switchSeatIdle(settle)
    if transition then
        played[transition] = nil
        if animation.hasAnimation(self) then animation.cancel(self, transition) end
    end
    if play then
        controller.playBlendedAnimation(SEAT_IDLE, { loops = 999, forceLoop = true, priority = animation.PRIORITY.Movement })
    end
end


local function pollSeatIdleSettle()
    if not seatIdleSettle then return end
    if not animation.hasAnimation(self) then return settleSeatIdle(false) end
    local completion = animation.getCompletion(self, seatIdleGroup)
    if completion and completion < 1 then return end
    settleSeatIdle(completion ~= nil)
end

local function cancel(actor, group)
    if Block.isBlocked(self.id) and (sharedGroups[group] or not played[group]) then return end
    played[group] = nil
    overlays[group] = nil
    local animated = animation.hasAnimation(actor)
    if group == SEAT_IDLE and seatIdleGroup then
        played[seatIdleGroup] = nil
        if animated then animation.cancel(actor, seatIdleGroup) end
        if seatIdleSettle then seatIdleGroup, seatIdleSettle = seatIdleSettle, nil end
    end
    if animated then return animation.cancel(actor, group) end
end

local function hasGroup(actor, group)
    return animation.hasAnimation(actor) and animation.hasGroup(actor, group)
end

local function isPlaying(actor, group)
    if group == SEAT_IDLE then pollSeatIdleSettle() end
    if not animation.hasAnimation(actor) then return false end
    if group == SEAT_IDLE and seatIdleGroup and animation.isPlaying(actor, seatIdleGroup) then return true end
    return animation.isPlaying(actor, group)
end



local function setSeatIdleGroup(group, settle)
    if settle then
        if not settleHandlerInstalled then
            settleHandlerInstalled = true
            interfaces.AnimationController.addAnimationEndedHandler(function(ended, info)
                if seatIdleSettle and ended == seatIdleGroup then
                    settleSeatIdle(info ~= nil and info.completion ~= nil and info.completion >= 0.99)
                end
            end)
        end
        switchSeatIdle(group)
        seatIdleSettle = settle
        return
    end
    if seatIdleSettle and group == seatIdleSettle then
        pollSeatIdleSettle()
        if seatIdleSettle then return end
    end
    seatIdleSettle = nil
    switchSeatIdle(group)
end


local function resumeTravel(options)
    if Block.isBlocked(self.id) or (beforeAiMutation and not beforeAiMutation()) or WalkRoute.isReplaced() then
        BarDoorWalk.clear()
        WalkRoute.clear()
        return
    end
    startTravel(options)
end

return {
    updateWalk = function(dt)
        BarDoorWalk.update(dt, resumeTravel)
        WalkRoute.update(dt, resumeTravel)
    end,
    setAiObserver = function(before, after)
        beforeAiMutation, afterAiStart = before, after
    end,
    interfaces = setmetatable({ AI = ai, AnimationController = controller }, { __index = interfaces }),
    animation = setmetatable({ cancel = cancel, isPlaying = isPlaying, hasGroup = hasGroup, play = guarded(animation.play) },
        { __index = animation }),
    setSeatIdleGroup = setSeatIdleGroup,
    seatIdleGroup = function() return seatIdleGroup end,
    playUnderOverlays = playUnderOverlays,
    playLowerBody = playLowerBody,
    releaseAnimations = function()
        local animated = animation.hasAnimation(self)
        for group in pairs(played) do
            if animated and not sharedGroups[group] then animation.cancel(self, group) end
        end
        played = {}
    end,
    resetRuntimeState = function()
        played = {}
        overlays = {}
        seatIdleGroup = nil
        seatIdleSettle = nil
    end,
}
