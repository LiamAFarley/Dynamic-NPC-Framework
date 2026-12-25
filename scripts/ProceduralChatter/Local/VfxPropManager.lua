

local anim = require('openmw.animation')
local self = require('openmw.self')
local ActivityPropLibrary = require("scripts.ProceduralChatter.Data.Libraries.ActivityPropLibrary")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local PropAlignment = require("scripts.ProceduralChatter.Shared.PropAlignment")

local VfxPropManager = {}

local active = {}
local routineIds = {}

local function removeVfx(vfxId)
    if not vfxId then return end
    if self.object and self.object:isValid() and anim.hasAnimation(self) then
        anim.removeVfx(self, vfxId)
    end
    if active[vfxId] then
        PCLog.debug("[VfxPropManager] clear vfxId=%s", tostring(vfxId))
    end
    active[vfxId] = nil
end

function VfxPropManager.attach(specInput)
    local spec, reason = ActivityPropLibrary.resolveSpec(specInput)
    if not spec then
        return nil, reason
    end
    if spec.backend ~= "vfx" then
        return nil, "unsupported_backend"
    end
    if type(spec.mesh) ~= "string" or spec.mesh == "" then
        return nil, "invalid_mesh"
    end
    local alignmentError = PropAlignment.validate(spec)
    if alignmentError then return nil, alignmentError end
    local fit = PropAlignment.resolve(spec)
    local options = {
        loop = spec.loop ~= false,
        vfxId = spec.vfxId,
        boneName = spec.bone or spec.boneName or "Weapon Bone",
        useAmbientLight = spec.useAmbientLight == true,
    }
    PropAlignment.apply(options, fit)






    removeVfx(spec.vfxId)
    anim.addVfx(self, spec.mesh, options)

    local handle = {
        backend = "vfx",
        id = spec.id,
        ref = type(specInput) == "table" and specInput.ref or specInput,
        mesh = spec.mesh,
        vfxId = spec.vfxId,
        bone = spec.bone or spec.boneName,
    }
    if spec.transform or spec.meshTransforms then
        handle.restoreSpec = {
            id = spec.id, backend = spec.backend, mesh = spec.mesh, bone = options.boneName,
            loop = options.loop, useAmbientLight = options.useAmbientLight, transform = fit,
        }
    end
    active[spec.vfxId] = handle
    if tostring(spec.vfxId):sub(1, 11) == "PC_ROUTINE_" then


        routineIds[spec.vfxId] = true
    end
    PCLog.debug("[VfxPropManager] attach vfxId=%s mesh=%s bone=%s", tostring(spec.vfxId),
        tostring(spec.mesh), tostring(spec.bone or spec.boneName or "Weapon Bone"))
    return handle
end



function VfxPropManager.cleanupRunRef(runId, ref)
    if not runId or not ref then return {} end
    local prefix = "PC_SEQ_" .. tostring(runId) .. "_"
    local ids = {}
    for vfxId, handle in pairs(active) do
        if type(vfxId) == "string" and vfxId:sub(1, #prefix) == prefix
            and (tostring(handle.ref or "") == tostring(ref)
                or tostring(handle.id or "") == tostring(ref)) then
            ids[#ids + 1] = vfxId
        end
    end
    for _, vfxId in ipairs(ids) do removeVfx(vfxId) end
    return ids
end



function VfxPropManager.clearRoutineProps()
    for vfxId in pairs(routineIds) do
        removeVfx(vfxId)
    end
    routineIds = {}
end

function VfxPropManager.cleanup(handleOrSpec)
    if type(handleOrSpec) == "string" then
        removeVfx(handleOrSpec)
        return
    end
    if type(handleOrSpec) ~= "table" then return end

    if handleOrSpec.vfxId then
        removeVfx(handleOrSpec.vfxId)
        return
    end

    local spec = ActivityPropLibrary.resolveSpec(handleOrSpec)
    if spec and spec.vfxId then
        removeVfx(spec.vfxId)
    end
end




function VfxPropManager.cleanupRun(runId, keep)
    if not runId then return end
    local prefix = "PC_SEQ_" .. tostring(runId) .. "_"
    local ids = {}
    for vfxId in pairs(active) do
        if type(vfxId) == "string" and vfxId:sub(1, #prefix) == prefix and not (keep and keep[vfxId]) then
            ids[#ids + 1] = vfxId
        end
    end
    for _, vfxId in ipairs(ids) do
        removeVfx(vfxId)
    end
end




function VfxPropManager.cleanupOtherRuns(keepRunId)
    local keepPrefix = keepRunId and ("PC_SEQ_" .. tostring(keepRunId) .. "_") or nil
    local ids = {}
    for vfxId in pairs(active) do
        if type(vfxId) == "string" and vfxId:sub(1, 7) == "PC_SEQ_" then
            if not keepPrefix or vfxId:sub(1, #keepPrefix) ~= keepPrefix then
                ids[#ids + 1] = vfxId
            end
        end
    end
    for _, vfxId in ipairs(ids) do
        removeVfx(vfxId)
    end
end

function VfxPropManager.isActive(vfxId)
    return type(vfxId) == "string" and active[vfxId] ~= nil
end

function VfxPropManager.cleanupAll()



    local ids = {}
    for vfxId, _ in pairs(active) do
        if type(vfxId) == "string"
            and vfxId:sub(1, 7) ~= "PC_SEQ_"
            and vfxId:sub(1, 11) ~= "PC_ROUTINE_" then
            ids[#ids + 1] = vfxId
        end
    end
    for _, vfxId in ipairs(ids) do
        removeVfx(vfxId)
    end
end















return VfxPropManager
