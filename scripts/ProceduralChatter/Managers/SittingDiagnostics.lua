




local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local types = require("openmw.types")

local SittingDiagnostics = {}

local function isVerifiedLocationsOnlyEnabled()
    return FurnitureProfiles.isVerifiedLocationsOnly()
end

local function registryOwnerKind(obj)
    if not FurnitureRegistry.isRegistered(obj) then return "none", nil end
    local slots = FurnitureRegistry.getSlotStates(obj)
    if not slots then return "none", nil end
    local reason = nil
    for _, slot in ipairs(slots) do
        if slot.ownerKind == "external" then
            reason = slot.reservationReason
            return "external", reason
        elseif slot.ownerKind == "pc" or slot.npcId ~= nil then
            return "pc", nil
        end
    end
    return "none", nil
end

local function slotCountFor(obj)
    local slots = FurnitureRegistry.getSlotStates(obj)
    return slots and #slots or 0
end



function SittingDiagnostics.auditCell(cell)
    local results = {}
    if not cell then return results end
    local verifiedOnly = isVerifiedLocationsOnlyEnabled()

    local all = cell:getAll()
    if not all then return results end

    for _, obj in ipairs(all) do
        local rid = obj.recordId or ""
        local objId = tostring(obj.id)

        local isSeat = SittingSeatUtils.isSeatObject(obj)
        local isBlacklisted = FurnitureProfiles.isFurnitureObjectBlacklisted(obj)
        local profile = isSeat and not isBlacklisted and FurnitureProfiles.getProfileForObject(obj, "sit", nil, cell) or
            nil

        if isSeat or isBlacklisted then
            local source = FurnitureProfiles.getProfileSource(obj, "sit", nil, cell)
            local ownerKind, reservationReason = registryOwnerKind(obj)
            local rejectionReason = nil
            if isBlacklisted then
                rejectionReason = "object_blacklisted"
            elseif not profile then
                rejectionReason = "no_profile"
            end

            table.insert(results, {
                objectId = objId,
                recordId = rid,
                profileSource = source,
                slotCount = slotCountFor(obj),
                registryOwnerKind = ownerKind,
                reservationReason = reservationReason,
                rejectionReason = rejectionReason,
                verifiedLocationsOnly = verifiedOnly,
            })
        end
    end

    return results
end


function SittingDiagnostics.dumpCellAudit(cell)
    local results = SittingDiagnostics.auditCell(cell)
    local cellName = cell.name or ""
    print(string.format("[SittingDiagnostics] === Cell audit for '%s' (%d objects) ===", cellName, #results))
    for _, r in ipairs(results) do
        print(string.format(
            "[SittingDiagnostics] id=%s record=%s source=%s slots=%d owner=%s reserve=%s reject=%s verifiedOnly=%s",
            r.objectId,
            r.recordId,
            r.profileSource,
            r.slotCount,
            r.registryOwnerKind,
            tostring(r.reservationReason),
            tostring(r.rejectionReason),
            tostring(r.verifiedLocationsOnly)
        ))
    end
    print("[SittingDiagnostics] === End cell audit ===")




    print(string.format("[SittingDiagnostics] === Cell static/activator dump '%s' ===", cellName))
    local all = cell:getAll()
    if all then
        for _, obj in ipairs(all) do
            local rec = nil
            if types.Static.objectIsInstance(obj) then
                rec = types.Static.record(obj)
            elseif types.Activator.objectIsInstance(obj) then
                rec = types.Activator.record(obj)
            end
            if rec then
                local slots = FurnitureProfiles.getSlots(obj, "sit", cell)
                local slotDesc = ""
                if slots then
                    for i, s in ipairs(slots) do
                        if s.pos then
                            slotDesc = slotDesc .. string.format(" slot%d=(%.1f,%.1f,%.1f)", i, s.pos.x, s.pos.y, s.pos.z)
                        end
                    end
                end
                print(string.format("[SittingDiagnostics] so id=%s record=%s model=%s pos=(%.1f,%.1f,%.1f)%s",
                    tostring(obj.id), tostring(obj.recordId), tostring(rec.model or ""),
                    obj.position.x, obj.position.y, obj.position.z, slotDesc))
            end
        end
    end
    print("[SittingDiagnostics] === End static/activator dump ===")
end

return SittingDiagnostics
