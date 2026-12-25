













local util = require("openmw.util")

local FurnitureFloorRules = {}



FurnitureFloorRules.EXIT_MIN_CLEARANCE = 45
FurnitureFloorRules.EXIT_FLOOR_BAND = 12


local function toVec3(value)
    if value == nil then return nil end
    local valueType = type(value)
    if valueType ~= "table" and valueType ~= "userdata" then return nil end
    local x, y, z = value.x, value.y, value.z
    if x ~= nil and y ~= nil and z ~= nil then
        return util.vector3(x, y, z)
    end
    return nil
end











function FurnitureFloorRules.validateStandExit(stool, candidate, refFloorZ, requireClearance)
    if not candidate or not stool or not stool.position then return false, nil, "missing_input" end
    local cv = candidate
    if type(cv) == "table" then cv = toVec3(cv) end
    if not cv or not cv.x or not cv.y or not cv.z then return false, nil, "invalid_candidate" end
    local dx, dy = cv.x - stool.position.x, cv.y - stool.position.y
    local horiz = math.sqrt(dx * dx + dy * dy)
    if horiz < 20 then return false, nil, "stand_exit_too_close" end
    if requireClearance and horiz < FurnitureFloorRules.EXIT_MIN_CLEARANCE then
        return false, nil, "stand_exit_clearance"
    end
    if horiz > 300 or math.abs(cv.z - stool.position.z) > 180 then
        return false, nil, "stand_exit_too_far"
    end
    if refFloorZ and cv.z > (refFloorZ + FurnitureFloorRules.EXIT_FLOOR_BAND) then
        return false, nil, "stand_exit_floor_band"
    end
    return true, cv
end




function FurnitureFloorRules.floorReferenceZ(stool, ...)
    local refFloorZ = stool and stool.position and stool.position.z or nil
    for i = 1, select("#", ...) do
        local cand = select(i, ...)
        if type(cand) == "table" then cand = toVec3(cand) end
        if cand and cand.z and (not refFloorZ or cand.z < refFloorZ) then
            refFloorZ = cand.z
        end
    end
    return refFloorZ
end

return FurnitureFloorRules
