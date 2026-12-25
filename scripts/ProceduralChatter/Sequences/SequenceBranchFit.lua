




local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")

local M = {}

function M.seatFitOpen(def, br, seatSurfaces)
    if br.seatFit == nil then return true end
    local fitStep = def.stepById and def.stepById[br.seatFit]
    local spec = fitStep and fitStep.fitVariants
    local surface = fitStep and seatSurfaces and seatSurfaces[tostring(fitStep.role)]
    if type(spec) ~= "table" or surface == nil then return false end
    if spec.spineOffsets == nil then return SurfaceFit.pick(spec.variants or {}, surface, spec) ~= nil end
    local set = require("scripts.ProceduralChatter.Data.Loaders.SeatClipLoader").overlaySet(surface.skeleton, spec.spineOffsets)
    return set ~= nil and SurfaceFit.fitsEveryEntry(spec.variants or {}, surface, spec, set.offsets)
end

return M
