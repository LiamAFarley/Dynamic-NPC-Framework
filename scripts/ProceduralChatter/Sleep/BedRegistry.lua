




local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")

local BedRegistry = {}


function BedRegistry.ensureBedRegistered(bed)

    if not BedRegistry.isBedObject(bed) then return end
    if FurnitureRegistry.isRegistered(bed) then return end
    if FurnitureProfiles.isFurnitureObjectBlacklisted(bed) then return end

    local profileSlots = FurnitureProfiles.getSlots(bed, "sleep")
    print(string.format("[SleepManager] registering profile bed recordId='%s' slots=%d",
        string.lower(bed.recordId or ""), #profileSlots))
    FurnitureRegistry.register(bed, profileSlots)
end


function BedRegistry.isBedObject(obj)
    if not obj then return false end
    if FurnitureProfiles.isFurnitureObjectBlacklisted(obj) then return false end
    local slots, profile = FurnitureProfiles.getSlots(obj, "sleep", obj.cell)
    return profile ~= nil and profile.source ~= "fallback" and slots ~= nil and #slots > 0
end

return BedRegistry
