





























local IdleVenue = {}

IdleVenue.DEFAULT_VENUE = "generic"


IdleVenue.VENUE_TYPES = {
    "tavern",
    "guild",
    "store",
    "home",
    "temple",
    "workshop",
    "hall",
    "generic",
}

local VENUE_INDEX = {}
for i, venueType in ipairs(IdleVenue.VENUE_TYPES) do
    VENUE_INDEX[venueType] = i
end



IdleVenue.CENSUS_CLASSES = {
    "objects", "npcs", "seats", "beds", "bars", "tables",
    "shelves", "counters", "goods", "altars", "shrines", "pews",
    "forges", "anvils", "workbenches", "hearths", "candles", "dais",
    "practice", "books", "doors",
}



IdleVenue.CENSUS_MIN_SCORE = 3.0
IdleVenue.CENSUS_MARGIN = 0.75





IdleVenue.CENSUS_SIGNALS = {
    tavern = { bars = 2.0, tables = 1.0, seats = 0.25, hearths = 0.5, beds = -1.0 },
    guild = { tables = 0.8, seats = 0.25, counters = 0.6, shelves = 0.5, books = 0.4, practice = 1.5, beds = 0.3 },
    store = { shelves = 1.5, counters = 1.0, goods = 1.5, beds = -0.5 },
    home = { beds = 2.0, hearths = 1.0, tables = 0.4, shelves = 0.2, counters = -1.0 },
    temple = { altars = 3.0, shrines = 2.5, pews = 1.5, candles = 0.3, beds = -1.0 },
    workshop = { forges = 3.0, anvils = 2.5, workbenches = 2.0 },
    hall = { tables = 1.2, seats = 0.2, dais = 2.0, hearths = 0.3 },
}





IdleVenue.STATIC_FIRST_RUN = true





IdleVenue.GRAMMAR = {




    tavern = {
        focals = { "bars" },
        layout = "walls",
        clusterMax = 2,
        clusterRadius = 96,
        standOff = 48,
        facing = "focal_then_room_center",
        keepClear = { "door_lanes", "bar_front", "hearth_radius" },

        postPackage = { type = "static" },
    },
    guild = {
        focals = { "tables", "counters", "practice" },
        layout = "mixed",
        clusterMax = 2,
        clusterRadius = 96,
        standOff = 56,
        facing = "focal_then_room_center",
        keepClear = { "door_lanes", "training_floor" },
        postPackage = { type = "wander", distance = 128 },
    },
    store = {


        focals = { "counters", "shelves" },
        layout = "walls",
        clusterMax = 1,
        clusterRadius = 0,
        standOff = 64,
        facing = "focal",
        keepClear = { "door_lanes", "counter_work_side" },


        postPackage = { type = "wander", distance = 256 },
    },
    home = {
        focals = { "hearths" },
        layout = "walls",
        clusterMax = 2,
        clusterRadius = 80,
        standOff = 48,
        facing = "focal_then_room_center",
        keepClear = { "door_lanes", "bed_approach", "stairs" },
        postPackage = { type = "static" },
    },
    temple = {
        focals = { "altars", "shrines" },
        layout = "walls",
        rowSpacing = 96,
        clusterMax = 1,
        clusterRadius = 0,
        standOff = 96,
        facing = "focal",
        keepClear = { "door_lanes", "center_aisle", "altar_rail" },


        postPackage = { type = "wander", distance = 256 },
    },
    workshop = {
        focals = { "forges", "anvils", "workbenches" },
        layout = "solitary",
        clusterMax = 1,
        clusterRadius = 0,
        standOff = 80,
        facing = "focal",
        keepClear = { "door_lanes", "forge_heat_radius" },
        postPackage = { type = "static" },
    },
    hall = {
        focals = { "dais" },
        layout = "walls",
        clusterMax = 3,
        clusterRadius = 112,
        standOff = 64,
        facing = "focal_then_room_center",
        keepClear = { "door_lanes", "center_aisle", "dais" },
        postPackage = { type = "wander", distance = 160 },
    },
    generic = {
        focals = {},
        layout = "walls",
        clusterMax = 2,
        clusterRadius = 96,
        standOff = 64,
        facing = "room_center",
        keepClear = { "door_lanes" },
        postPackage = { type = "wander", distance = 128 },
    },
}



function IdleVenue.normalizeVenueType(value)
    if type(value) ~= "string" then return nil end
    local normalized = string.lower(value)
    normalized = normalized:match("^%s*(.-)%s*$") or normalized
    if normalized == "" then return nil end
    if VENUE_INDEX[normalized] then return normalized end
    return nil
end












function IdleVenue.readAuthoredOverride(ctx)
    local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
    local query = {



        hour = 12,
        dayIndex = 0,
        period = "afternoon",
    }
    if type(ctx) == "table" then
        query.cell = ctx.cell
        query.cellName = ctx.cellName
        query.isExterior = ctx.isExterior
        query.gridX = ctx.gridX
        query.gridY = ctx.gridY
        query.regionName = ctx.regionName
    end
    local resolved = ProfileResolver.getVenue(query)
    local venueType = IdleVenue.normalizeVenueType(resolved and resolved.venueType)
    if not venueType then return nil end
    local venue = resolved.venue
    if type(venue) ~= "table" then venue = {} end
    return {
        venueType = venueType,
        venue = venue,
        provenance = "authored",
    }
end








function IdleVenue.scoreCensus(counts)
    counts = type(counts) == "table" and counts or {}
    local scored = {}
    for _, venueType in ipairs(IdleVenue.VENUE_TYPES) do
        if venueType ~= "generic" then
            local signals = IdleVenue.CENSUS_SIGNALS[venueType] or {}
            local score = 0
            local contributions = {}
            local classes = {}
            for className in pairs(signals) do classes[#classes + 1] = className end
            table.sort(classes)
            for _, className in ipairs(classes) do
                local weight = signals[className]
                local count = tonumber(counts[className]) or 0
                if count ~= 0 and weight ~= 0 then
                    local value = count * weight
                    score = score + value
                    contributions[#contributions + 1] = {
                        class = className,
                        count = count,
                        weight = weight,
                        value = value,
                    }
                end
            end
            scored[#scored + 1] = {
                venueType = venueType,
                score = score,
                contributions = contributions,
            }
        end
    end
    table.sort(scored, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return (VENUE_INDEX[a.venueType] or 99) < (VENUE_INDEX[b.venueType] or 99)
    end)
    return scored
end


















local HOME_NAME_PATTERNS = {
    "'s house", "'s shack", "'s hut", "'s farmhouse", "'s cottage",
    "'s cabin", "'s manor", "'s apartment",
    "s' house", "s' shack", "s' hut", "s' farmhouse", "s' cottage",
    "s' cabin", "s' manor", "s' apartment",
}

function IdleVenue.isNamedHome(cellName)
    local name = string.lower(tostring(cellName or ""))
    if name == "" then return false end
    for i = 1, #HOME_NAME_PATTERNS do
        if string.find(name, HOME_NAME_PATTERNS[i], 1, true) then return true end
    end
    return false
end

function IdleVenue.classify(ctx, counts, opts)
    opts = opts or {}
    local scores = IdleVenue.scoreCensus(counts)
    local authored = IdleVenue.readAuthoredOverride(ctx)
    if authored then
        return {
            venueType = authored.venueType,
            venueProvenance = "authored",
            venue = authored.venue,
            scores = scores,
            thresholdPassed = true,
        }
    end
    local generatorType = IdleVenue.normalizeVenueType(opts.generatorVenue)
    if generatorType then
        return {
            venueType = generatorType,
            venueProvenance = opts.generatorProvenance or "schedule",
            venue = {},
            scores = scores,
            thresholdPassed = true,
        }
    end
    local winner = scores[1]
    local runnerUp = scores[2]
    local margin = (winner and winner.score or 0) - (runnerUp and runnerUp.score or 0)
    local thresholdPassed = winner ~= nil
        and winner.score >= IdleVenue.CENSUS_MIN_SCORE
        and margin >= IdleVenue.CENSUS_MARGIN
    if opts.censusEnabled and thresholdPassed then
        return {
            venueType = winner.venueType,
            venueProvenance = "census",
            venue = {},
            scores = scores,
            thresholdPassed = true,
        }
    end
    return {
        venueType = IdleVenue.DEFAULT_VENUE,
        venueProvenance = "generic",
        venue = {},
        scores = scores,
        thresholdPassed = thresholdPassed and opts.censusEnabled == true,
    }
end








function IdleVenue.getGrammar(venueType, venueOverrides)
    local base = IdleVenue.GRAMMAR[venueType] or IdleVenue.GRAMMAR.generic
    local grammar = {}
    for key, value in pairs(base) do
        if type(value) == "table" then
            local copy = {}
            for i, item in ipairs(value) do copy[i] = item end
            for k, v in pairs(value) do
                if type(k) ~= "number" then copy[k] = v end
            end
            grammar[key] = copy
        else
            grammar[key] = value
        end
    end


    if grammar.venueType == "home" and grammar.floorPolicy == nil then
        grammar.floorPolicy = "all"
    end


    if IdleVenue.STATIC_FIRST_RUN then
        grammar.postPackage = { type = "static" }
        grammar.postPackageOverridden = true
    end
    if type(venueOverrides) == "table" then
        if type(venueOverrides.focalTags) == "table" then
            grammar.focalTags = {}
            for i, tag in ipairs(venueOverrides.focalTags) do
                if type(tag) == "string" then grammar.focalTags[i] = tag end
            end
        end
        if type(venueOverrides.faceFocal) == "boolean" then
            grammar.faceFocal = venueOverrides.faceFocal
        end
        if tonumber(venueOverrides.clusterMax) then
            local max = math.floor(tonumber(venueOverrides.clusterMax))
            if max < 1 then max = 1 end
            grammar.clusterMax = max
        end




        if venueOverrides.floorPolicy ~= nil then
            grammar.floorPolicy = tostring(venueOverrides.floorPolicy)
        end
        if type(venueOverrides.allowAllFloors) == "boolean" then
            grammar.floorPolicy = venueOverrides.allowAllFloors and "all" or nil
        end
        if type(venueOverrides.avoidTags) == "table" then
            grammar.avoidTags = {}
            for i, tag in ipairs(venueOverrides.avoidTags) do
                if type(tag) == "string" then grammar.avoidTags[i] = tag end
            end
        end
        local zones = venueOverrides.standZones
        if type(zones) == "table" then
            local cleaned = {}
            for i, zone in ipairs(zones) do
                if type(zone) == "table" then
                    local center = zone.center
                    local radius = tonumber(zone.radius)
                    if type(center) == "table" and radius and radius > 0 then

                        local cx, cy, cz = tonumber(center[1]), tonumber(center[2]), tonumber(center[3])
                        if cx and cy and cz then
                            cleaned[#cleaned + 1] = {
                                center = { x = cx, y = cy, z = cz },
                                radius = radius,
                                weight = tonumber(zone.weight) or 1.0,
                            }
                        end
                    end
                end
            end
            grammar.standZones = cleaned
        end
    end
    return grammar
end

return IdleVenue
