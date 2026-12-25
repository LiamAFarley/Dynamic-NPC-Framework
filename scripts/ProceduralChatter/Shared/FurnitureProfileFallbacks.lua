





local FurnitureProfileFallbacks = {}

local function makeFallbackProfile(id, interactionType, seatType, zOffset, fwdOffset, yawOffset)
    return {
        profileId = id,
        interactionType = interactionType,
        source = "fallback",
        recordId = "",
        model = "",
        seatType = seatType,
        bedType = seatType,
        rotationMode = seatType == "backed_chair" and "respectFurnitureForward" or "faceOpenSide",
        yawOffset = yawOffset or 0,
        finalForwardOffset = fwdOffset,
        finalRightOffset = 0,
        finalZOffset = zOffset,
        surfaceMode = "surface",
        flags = {},
        slots = {
            {
                slotId = "default",
                interactionType = interactionType,
                profileId = id,
                localOffset = { x = 0, y = fwdOffset, z = zOffset },
                localFacingYaw = yawOffset or 0,
                flags = {},
            }
        },
    }
end


function FurnitureProfileFallbacks.getSittingFallback(seatType)
    seatType = seatType or "stool"
    if seatType == "backed_chair" or seatType == "single_seat_bench" then
        return makeFallbackProfile("fallback_backed_chair", "sit", seatType, -36, -7, 0)
    end
    return makeFallbackProfile("fallback_sitting", "sit", seatType, -36, -7, 0)
end



function FurnitureProfileFallbacks.seatTypeFromName(name)
    local id = string.lower(tostring(name or ""))
    if id:find("barstool", 1, true) then return "barstool" end
    if id:find("stool", 1, true) then return "stool" end
    if id:find("bench", 1, true) then return "bench" end
    if id:find("chair", 1, true) then return "backed_chair" end
    return nil
end

function FurnitureProfileFallbacks.inferSeatType(recordId)
    return FurnitureProfileFallbacks.seatTypeFromName(recordId) or "stool"
end

return FurnitureProfileFallbacks
