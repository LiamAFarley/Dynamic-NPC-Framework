




local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")
local core = require('openmw.core')

local PropAttach = {}
PropAttach.__index = PropAttach

function PropAttach.new()
    return setmetatable({ finished = false }, PropAttach)
end

function PropAttach:start(ctx, payload)
    local vfxId = payload.vfxId
    if type(vfxId) ~= "string" or vfxId == "" then
        return nil, "missing_vfx_id"
    end
    local spec = {}
    if type(payload.spec) == "table" then
        for k, v in pairs(payload.spec) do
            spec[k] = v
        end
    end
    spec.ref = spec.ref or payload.ref
    spec.id = spec.id or payload.ref or vfxId
    spec.vfxId = vfxId
    local handle, err = VfxPropManager.attach(spec)
    if not handle then
        return nil, err or "attach_failed"
    end
    self.handle = handle
    if payload.runId and payload.roleId and payload.ref then
        core.sendGlobalEvent("PC_SequenceHoldProp", {
            runId = payload.runId,
            roleId = payload.roleId,
            actionId = payload.actionId,
            dispatchGeneration = payload.dispatchGeneration,
            ref = payload.ref,
            vfxId = vfxId,
            spec = handle.restoreSpec or spec,
        })
    end
    self.finished = true
    return true
end

function PropAttach:update()
    return "done"
end

function PropAttach:stop() end

return PropAttach
