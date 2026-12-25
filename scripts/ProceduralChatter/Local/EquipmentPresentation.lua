

local types = require("openmw.types")
local self = require("openmw.self")
local EquipmentFit = require("scripts.ProceduralChatter.Shared.EquipmentFit")
local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")

local EquipmentPresentation = {}
local held, recovery

function EquipmentPresentation.select(spec, runId)
    local fit, reason = EquipmentFit.select(spec, self)
    if not fit then return nil, reason end
    return {
        animation = spec.animation, slot = fit.slot, item = fit.item, recordId = fit.item.recordId, runId = runId,
        takeKey = spec.takeKey, restoreKey = spec.restoreKey,
        vfx = { backend = "vfx", mesh = fit.mesh, bone = spec.bone, loop = true,
            vfxId = "PC_SEQ_" .. tostring(runId) .. "_equipment", transform = fit.variant.transform or {} },
    }
end

function EquipmentPresentation.take(presentation)
    if held or presentation.closed then return nil, "equipment_already_presented" end
    local equipment = types.Actor.getEquipment(self)
    if equipment[presentation.slot] ~= presentation.item then return nil, "equipment_changed" end
    local handle, reason = VfxPropManager.attach(presentation.vfx)
    if not handle then return nil, reason end
    presentation.handle = handle
    held = presentation
    equipment[presentation.slot] = nil
    types.Actor.setEquipment(self, equipment)
    return true
end

local function restore(state)
    local equipment = types.Actor.getEquipment(self)
    local item = state.item
    if equipment[state.slot] and equipment[state.slot] ~= item then return end
    if not (item and item:isValid()) then
        item = types.Actor.inventory(self):find(state.recordId)
    end
    if not item then return end
    equipment[state.slot] = item
    types.Actor.setEquipment(self, equipment)
end

function EquipmentPresentation.close(presentation)
    if not presentation then return end
    presentation.closed = true
    if held ~= presentation then return end
    VfxPropManager.cleanup(presentation.handle)
    restore(presentation)
    held = nil
end

function EquipmentPresentation.closeActive(runId)
    if held and (runId == nil or tostring(held.runId) == tostring(runId)) then
        EquipmentPresentation.close(held)
    end
end

function EquipmentPresentation.saveState()
    local state = held or recovery
    if state then return { slot = state.slot, item = state.item, recordId = state.recordId } end
end

function EquipmentPresentation.loadState(state)
    held, recovery = nil, state
end

function EquipmentPresentation.recover()
    if not recovery then return end
    restore(recovery)
    recovery = nil
end

return EquipmentPresentation
