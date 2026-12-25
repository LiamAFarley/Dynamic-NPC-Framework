





local types = require("openmw.types")
local vfs = require("openmw.vfs")
local json = require("scripts.ProceduralChatter.lib.json")
local PropAlignment = require("scripts.ProceduralChatter.Shared.PropAlignment")

local PATH = "scripts/ProceduralChatter/Data/Equipment/closed_helmets.generated.json"

local ClosedHelmets = {
    SECONDS = 4.0,
}

local rows


function ClosedHelmets.row(model)
    if not rows then
        local ok, data = json.tryDecode(vfs.open(PATH):read("*a"))
        if not ok then error(PATH .. ": " .. tostring(data)) end
        rows = data
    end
    return rows[PropAlignment.meshKey(model)]
end


function ClosedHelmets.worn(actor)
    local item = types.Actor.getEquipment(actor, types.Actor.EQUIPMENT_SLOT.Helmet)
    if not item then return nil end
    local row = ClosedHelmets.row(types.Armor.record(item).model)
    return row and { mesh = row.mesh, offset = row.offset, seconds = ClosedHelmets.SECONDS } or nil
end

return ClosedHelmets
