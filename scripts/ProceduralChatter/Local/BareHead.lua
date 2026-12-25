





local core = require("openmw.core")
local async = require("openmw.async")
local types = require("openmw.types")
local selfActor = require("openmw.self")
local BehaviorControl = require("scripts.ProceduralChatter.Local.BehaviorControl")
local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")

local anim, I = BehaviorControl.animation, BehaviorControl.interfaces
local SLOT = types.Actor.EQUIPMENT_SLOT.Helmet
local OFF, ON = "pc_helmet_off", "pc_helmet_on"
local ARMS_AND_TORSO = 14
local VFX_ID = "PC_HELMET"

local BareHead = {}

local off
local playing
local listening = false

local function equip(item)
    local equipment = types.Actor.getEquipment(selfActor)
    equipment[SLOT] = item
    types.Actor.setEquipment(selfActor, equipment)
end

local function show(shown)
    local handle, reason = VfxPropManager.attach({ backend = "vfx", mesh = shown.mesh, bone = "PC Prop 1", loop = true,
        vfxId = VFX_ID, transform = shown.offset and { translation = shown.offset } or nil })
    if not handle then error(reason) end
end

local function hide() VfxPropManager.cleanup(VFX_ID) end

local function endClip()
    if not playing then return end
    anim.cancel(selfActor, playing.group)
    playing = nil
    hide()
end

local function play(group, onKey)
    if not listening then
        listening = true
        for _, name in ipairs({ OFF, ON }) do
            I.AnimationController.addTextKeyHandler(name, function(_, key)
                local act = playing and playing.group == name and playing.onKey[key:match("([^ ]+)$")]
                if act then act() end
            end)
        end
    end
    playing = { group = group, onKey = onKey }
    I.AnimationController.playBlendedAnimation(group, { loops = 0, priority = anim.PRIORITY.Scripted,
        blendMask = ARMS_AND_TORSO })
    return playing
end

local function bare(shown)
    local item = types.Actor.getEquipment(selfActor, SLOT)
    if not item then return end
    off = { recordId = item.recordId, shown = shown, cellId = selfActor.cell.id }
    equip(nil)
end

local function wear()
    hide()
    if not off then return end
    local item = types.Actor.inventory(selfActor):find(off.recordId)
    off = nil
    if item and not types.Actor.getEquipment(selfActor, SLOT) then equip(item) end
end


function BareHead.wearNow()
    endClip()
    wear()
end


function BareHead.putOn()
    if not off or playing then return end
    if types.Actor.getEquipment(selfActor, SLOT) then
        off = nil
        return
    end
    local shown = off.shown
    local clip = play(ON, { take = function() show(shown) end, worn = wear })
    async:newUnsavableSimulationTimer(shown.seconds, function()
        if playing == clip then BareHead.wearNow() end
    end)
end

local Removal = {}

function Removal:start(ctx, payload)
    if not types.Actor.getEquipment(selfActor, SLOT) then
        self.begun = true
        return self.handler:start(ctx, payload)
    end
    self.ctx, self.payload = ctx, payload
    self.doneAt = core.getSimulationTime() + self.shown.seconds
    endClip()
    play(OFF, { take = function() show(self.shown); bare(self.shown) end, away = hide })
    return true
end

function Removal:update(now)
    if self.begun then return self.handler:update(now) end
    if now < self.doneAt then return "running" end
    endClip()
    bare(self.shown)
    self.begun = true
    local ok, reason = self.handler:start(self.ctx, self.payload)
    if not ok then return "failed", reason end
    return "running"
end

function Removal:updateVisuals(ctx, dt)
    if self.begun and self.handler.updateVisuals then self.handler:updateVisuals(ctx, dt) end
end

function Removal:stop()
    if self.begun then return self.handler:stop() end
    endClip()
end



function BareHead.before(handler, shown)
    if not shown then return handler end
    return setmetatable({ handler = handler, shown = shown }, { __index = function(_, key)
        return Removal[key] or handler[key]
    end })
end

function BareHead.onActive()
    if off and selfActor.cell.id ~= off.cellId then BareHead.wearNow() end
end

function BareHead.onInactive()
    if playing and playing.group == ON then return BareHead.wearNow() end
    endClip()
end

function BareHead.saveState() return off end

function BareHead.loadState(state) off, playing = state, nil end

return BareHead
