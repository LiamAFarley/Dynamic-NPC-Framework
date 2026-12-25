



local VfxPropManager = require("scripts.ProceduralChatter.Local.VfxPropManager")
local core = require('openmw.core')

local PropClear = {}
PropClear.__index = PropClear

function PropClear.new()
    return setmetatable({ finished = false }, PropClear)
end

function PropClear:start(ctx, payload)
    local vfxId = payload.vfxId
    if type(vfxId) ~= "string" or vfxId == "" then
        return nil, "missing_vfx_id"
    end
    VfxPropManager.cleanup(vfxId)
    local cleared = VfxPropManager.cleanupRunRef(payload.runId, payload.ref)
    if payload.runId and payload.roleId then
        cleared[#cleared + 1] = vfxId
        for _, removedId in ipairs(cleared) do
            core.sendGlobalEvent("PC_SequenceHoldProp", {
                runId = payload.runId,
                roleId = payload.roleId,
                actionId = payload.actionId,
                dispatchGeneration = payload.dispatchGeneration,
                vfxId = removedId,
                clear = true,
            })
        end
    end
    self.finished = true
    return true
end

function PropClear:update()
    return "done"
end

function PropClear:stop() end

return PropClear
