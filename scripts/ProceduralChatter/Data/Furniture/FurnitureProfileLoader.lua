




local Loader = {}

local vfs = require("openmw.vfs")

local function trim(s)
    if s == nil then return "" end
    return tostring(s):match("^%s*(.-)%s*$") or ""
end

local function splitTabs(line)
    local out = {}
    line = tostring(line or "")
    local start = 1
    while true do
        local tabAt = line:find("\t", start, true)
        if not tabAt then
            out[#out + 1] = trim(line:sub(start))
            break
        end
        out[#out + 1] = trim(line:sub(start, tabAt - 1))
        start = tabAt + 1
    end
    return out
end

local function splitPipes(line)
    local out = {}
    line = tostring(line or "")
    local start = 1
    while true do
        local at = line:find("|", start, true)
        if not at then
            out[#out + 1] = trim(line:sub(start))
            break
        end
        out[#out + 1] = trim(line:sub(start, at - 1))
        start = at + 1
    end
    return out
end

local function parseNumber(raw)
    raw = trim(raw)
    if raw == "" then return nil end
    return tonumber(raw)
end

local function parseVec3(raw)
    raw = trim(raw)
    if raw == "" then return nil end
    local x, y, z = raw:match("^%s*([^,]+),%s*([^,]+),%s*([^,]+)%s*$")
    if not x then return nil end
    return { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
end

local VALID_FLAGS = {
    sharedslotaxes = true,
    unsafeifblocked = true,
    whitelistonly = true,
    allowblockedapproachteleport = true,
    disableapproachfallback = true,
    disableringfallback = true,
    preferapproachside = true,
    objectsleepsurfaceonly = true,
}

local VALID_ROTATION_MODES = {
    faceopenside = true,
    facenearesttableorcounter = true,
    respectfurnitureforward = true,
    object = true,
}

local VALID_SURFACE_MODES = {
    surface = true,
    origin = true,
}

local function parseFlags(raw)
    local flags = {}
    raw = trim(raw)
    if raw == "" then return flags end
    for token in raw:gmatch("[^,;|%s]+") do
        local key = string.lower(token)
        if VALID_FLAGS[key] then
            flags[key] = true
        else
            flags._unknown = flags._unknown or {}
            table.insert(flags._unknown, token)
        end
    end
    return flags
end

local function parseApproachOffsets(raw)
    local out = {}
    raw = trim(raw)
    if raw == "" then return out end
    for part in raw:gmatch("[^;]+") do
        local name, x, y, z = part:match("^%s*([^:]+):([^:]+):([^:]+):([^:]+)%s*$")
        if name then
            out[#out + 1] = {
                id = trim(name),
                offset = { x = tonumber(x) or 0, y = tonumber(y) or 0, z = tonumber(z) or 0 },
            }
        end
    end
    return out
end

local function forEachVfsLine(stream, onLine)
    local content = nil
    if stream.read then
        local readResult = stream:read("*all")
        if readResult then content = tostring(readResult) end
    end

    if content then
        for line in content:gmatch("[^\r\n]+") do
            onLine(line)
        end
    elseif stream.readline then
        while true do
            local line = stream:readline()
            if line == nil then break end
            onLine(line)
        end
    end
end

local function inferSurfaceMode(seatType, raw)
    raw = trim(raw)
    if raw ~= "" then
        local key = string.lower(raw)
        if VALID_SURFACE_MODES[key] then return key end
        return raw
    end
    if seatType == "backed_chair" or seatType == "single_seat_bench" then
        return "surface"
    end
    return "surface"
end

local function parseSlots(raw, interactionType, profile)
    local slots = {}
    raw = trim(raw)
    if interactionType == "sleep" and raw == "" then return slots end
    if raw == "" or raw == "default" then
        return {
            {
                slotId = raw ~= "" and raw or "default",
                interactionType = interactionType,
                profileId = profile.profileId,
                localOffset = {
                    x = interactionType == "sit" and (profile.width or 0) or (profile.finalRightOffset or 0),
                    y = interactionType == "sit" and (profile.depth or 0) or (profile.finalForwardOffset or 0),
                    z = interactionType == "sit" and (profile.height or 0) or (profile.finalZOffset or 0),
                },
                localFacingYaw = profile.yawOffset,
                flags = profile.flags or {},
            }
        }
    end

    for part in raw:gmatch("[^;]+") do
        local fields = splitPipes(part)
        if #fields >= 2 then
            local slotId = fields[1]
            local finalOffset, approachOffset, exitOffset, yaw

            if interactionType == "sleep" then

                local sleepOffset = parseVec3(fields[2])
                approachOffset = parseVec3(fields[3])
                local sleepRootLocal = parseVec3(fields[4])


                if sleepRootLocal and sleepOffset then
                    finalOffset = {
                        x = sleepRootLocal.x + sleepOffset.x,
                        y = sleepRootLocal.y + sleepOffset.y,
                        z = sleepRootLocal.z + sleepOffset.z,
                    }
                elseif sleepRootLocal then
                    finalOffset = sleepRootLocal
                elseif sleepOffset then
                    finalOffset = sleepOffset
                else
                    finalOffset = {
                        x = profile.finalRightOffset or profile.sleepRootRightOffset or 0,
                        y = profile.finalForwardOffset or profile.sleepRootForwardOffset or 0,
                        z = profile.finalZOffset or 0,
                    }
                end


                yaw = profile.yawOffset
            else

                approachOffset = parseVec3(fields[2])
                exitOffset = parseVec3(fields[3])
                finalOffset = parseVec3(fields[4]) or parseVec3(fields[2]) or {
                    x = profile.finalRightOffset or 0,
                    y = profile.finalForwardOffset or 0,
                    z = profile.finalZOffset or 0,
                }
                yaw = parseNumber(fields[5]) or profile.yawOffset
            end

            slots[#slots + 1] = {
                slotId = trim(slotId) ~= "" and trim(slotId) or ("slot_" .. tostring(#slots + 1)),
                interactionType = interactionType,
                profileId = profile.profileId,
                localOffset = finalOffset,
                localFacingYaw = yaw,
                approachOffset = approachOffset,
                exitOffset = exitOffset,
                flags = profile.flags or {},
            }
        else
            local id = trim(part)
            if id ~= "" then
                slots[#slots + 1] = {
                    slotId = id,
                    interactionType = interactionType,
                    profileId = profile.profileId,
                    localOffset = {
                        x = interactionType == "sit" and (profile.width or 0) or (profile.finalRightOffset or 0),
                        y = interactionType == "sit" and (profile.depth or 0) or (profile.finalForwardOffset or 0),
                        z = interactionType == "sit" and (profile.height or 0) or (profile.finalZOffset or 0),
                    },
                    localFacingYaw = profile.yawOffset,
                    usesSharedSeatAnchor = interactionType == "sit" and id ~= "default",
                    flags = profile.flags or {},
                }
            end
        end
    end
    return slots
end

local function readRows(path)
    local rows = {}
    local diagnostics = { path = path, lines = 0, loaded = 0, missing = false, rejectedRows = {} }
    local stream = vfs.open(path)
    if not stream then
        diagnostics.missing = true
        return rows, diagnostics
    end

    local header = nil
    local function consumeLine(line)
        diagnostics.lines = diagnostics.lines + 1
        line = trim(line)
        if line == "" or line:sub(1, 1) == "#" then return end
        local cols = splitTabs(line)
        if not header then
            header = {}
            for i, name in ipairs(cols) do
                header[name] = i
            end
            return
        end
        rows[#rows + 1] = { header = header, cols = cols }
        diagnostics.loaded = diagnostics.loaded + 1
    end

    forEachVfsLine(stream, consumeLine)
    stream:close()
    return rows, diagnostics
end

local function col(row, name)
    local idx = row.header[name]
    if not idx then return "" end
    return trim(row.cols[idx])
end

function Loader.loadChairProfiles(path)
    local rows, diag = readRows(path)
    local profiles = {}
    for _, row in ipairs(rows) do
        local recordId = string.lower(col(row, "RecordID"))
        local rotationMode = col(row, "RotationMode")
        local rotationModeLower = string.lower(rotationMode)
        if rotationMode ~= "" and not VALID_ROTATION_MODES[rotationModeLower] then
            table.insert(diag.rejectedRows, {
                line = "?",
                recordId = recordId,
                reason = "invalid_rotation_mode:" .. rotationMode,
            })
        end
        local surfaceMode = inferSurfaceMode(col(row, "SeatType"), col(row, "SurfaceMode"))
        local flags = parseFlags(col(row, "Flags"))
        local profile = {
            profileId = col(row, "ProfileID"),
            interactionType = "sit",
            source = "sdp",
            recordId = recordId,
            model = string.lower(col(row, "Model")),
            seatType = col(row, "SeatType"),
            width = parseNumber(col(row, "WidthOffset")),
            depth = parseNumber(col(row, "DepthOffset")),
            height = parseNumber(col(row, "HeightOffset")),
            rotationMode = rotationMode,
            yawOffset = parseNumber(col(row, "YawOffset")),
            finalForwardOffset = parseNumber(col(row, "FinalForwardOffset")),
            finalRightOffset = parseNumber(col(row, "WidthOffset")),
            finalZOffset = parseNumber(col(row, "FinalZOffset")),
            approachOffsets = parseApproachOffsets(col(row, "ApproachOffsets")),
            surfaceMode = surfaceMode,
            flags = flags,
        }
        if profile.profileId == "" then profile.profileId = recordId end
        profile.slots = parseSlots(col(row, "Slots"), "sit", profile)
        profiles[#profiles + 1] = profile
    end
    return profiles, diag
end

function Loader.loadBedProfiles(path)
    local rows, diag = readRows(path)
    local profiles = {}
    for _, row in ipairs(rows) do
        local recordId = string.lower(col(row, "RecordID"))
        local root = parseVec3(col(row, "SleepRootLocalOffset")) or { x = 0, y = 0, z = 0 }
        local dedicatedZ = parseNumber(col(row, "SleepRootZOffset"))
        local grid = parseVec3(col(row, "SleepSurfaceGrid"))
        local profile = {
            profileId = col(row, "ProfileID"),
            interactionType = "sleep",
            source = "sdp",
            recordId = recordId,
            model = string.lower(col(row, "Model")),
            bedType = col(row, "BedType"),
            rotationMode = "object",
            yawOffset = parseNumber(col(row, "SleepPoseYawDeg")),
            finalForwardOffset = root.y,
            finalRightOffset = root.x,
            finalZOffset = root.z,
            sleepRootForwardOffset = root.y,
            sleepRootRightOffset = root.x,
            sleepRootZOffset = dedicatedZ,
            surfaceSampleWidth = grid and grid.x or nil,
            surfaceSampleDepth = grid and grid.y or nil,
            surfaceMinZ = parseNumber(col(row, "SleepSurfaceMinHeight")),
            surfaceMaxZ = parseNumber(col(row, "SleepSurfaceMaxHeight")),
            sleepSurfaceCenterMode = col(row, "SleepSurfaceCenterMode"),
            flags = parseFlags(col(row, "Flags")),
        }
        if profile.profileId == "" then profile.profileId = recordId end
        profile.slots = parseSlots(col(row, "Slots"), "sleep", profile)
        profiles[#profiles + 1] = profile
    end
    return profiles, diag
end

local function loadVariants(path, interactionType)
    local rows, diag = readRows(path)
    local variants = {}
    for _, row in ipairs(rows) do
        variants[#variants + 1] = {
            interactionType = interactionType,
            recordId = string.lower(col(row, "RecordID")),
            model = string.lower(col(row, "Model")),
            profileId = col(row, "ProfileID"),
            slotId = col(row, "SlotName"),
            yawBucket90 = parseNumber(col(row, "YawBucket90")),
            yawMinDeg = parseNumber(col(row, "YawMinDeg")),
            yawMaxDeg = parseNumber(col(row, "YawMaxDeg")),
            finalRightOffset = parseNumber(col(row, "WidthOffset")),
            finalForwardOffset = parseNumber(col(row, "DepthOffset")),
            finalZOffset = parseNumber(col(row, "HeightOffset")),
            yawOffset = parseNumber(col(row, "YawOffset")) or parseNumber(col(row, "SleepPoseYawDeg")),
            sleepRootLocalOffset = parseVec3(col(row, "SleepRootLocalOffset")),
            objectX = parseNumber(col(row, "ObjectX")),
            objectY = parseNumber(col(row, "ObjectY")),
            objectZ = parseNumber(col(row, "ObjectZ")),
        }
    end
    return variants, diag
end

function Loader.loadChairVariants(path)
    return loadVariants(path, "sit")
end

function Loader.loadBedVariants(path)
    return loadVariants(path, "sleep")
end

function Loader.loadAnimationOffsets(path)
    local rows, diag = readRows(path)
    local offsets = {}
    for _, row in ipairs(rows) do
        offsets[#offsets + 1] = {
            interactionType = col(row, "InteractionType"),
            animationId = string.lower(col(row, "Animation")),
            recordId = string.lower(col(row, "RecordID")),
            model = string.lower(col(row, "Model")),
            profileId = col(row, "ProfileID"),
            slotId = col(row, "SlotName"),
            yawBucket90 = parseNumber(col(row, "YawBucket90")),
            finalRightOffset = parseNumber(col(row, "WidthOffset")),
            finalForwardOffset = parseNumber(col(row, "DepthOffset")),
            finalZOffset = parseNumber(col(row, "HeightOffset")),
            yawOffset = parseNumber(col(row, "YawOffset")),
            yawMinDeg = parseNumber(col(row, "YawMinDeg")),
            yawMaxDeg = parseNumber(col(row, "YawMaxDeg")),
        }
    end
    return offsets, diag
end

function Loader.loadObjectList(path)
    local records, models = {}, {}
    local diag = { path = path, missing = false, loaded = 0, lines = 0, rejectedRows = {} }
    local stream = vfs.open(path)
    if not stream then
        diag.missing = true
        return records, models, diag
    end
    forEachVfsLine(stream, function(line)
        diag.lines = diag.lines + 1
        line = trim(line)
        if line == "" or line:sub(1, 1) == "#" then return end
        local cols = splitTabs(line)
        local recordId = string.lower(trim(cols[1]))
        local model = string.lower(trim(cols[2] or ""))
        if recordId ~= "" then records[recordId] = true end
        if model ~= "" then models[model] = true end
        if recordId ~= "" or model ~= "" then diag.loaded = diag.loaded + 1 end
    end)
    stream:close()
    return records, models, diag
end






local PROFILE_FILE_NAMES = {
    ["chairprofiles.txt"] = true,
    ["bedprofiles.txt"] = true,
    ["chairprofilevariants.txt"] = true,
    ["bedprofilevariants.txt"] = true,
    ["chairobjectoverrides.txt"] = true,
    ["bedobjectoverrides.txt"] = true,
    ["animationnormalizationoffsets.txt"] = true,
    ["table_objects.txt"] = true,
}

function Loader.discoverProfileFiles(prefix)
    local found = {}
    prefix = prefix or "furnitureProfiles/"
    for path in vfs.pathsWithPrefix(prefix) do
        local name = string.lower(path:match("([^/\\]+)$") or path)
        if PROFILE_FILE_NAMES[name] then
            found[path] = true
        end
    end
    return found
end

return Loader
