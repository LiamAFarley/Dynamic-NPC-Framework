














local core = require("openmw.core")
local storage = require("openmw.storage")
local vfs = require("openmw.vfs")

local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")
local SpatialCounters = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local BlacklistDataLoader = require("scripts.ProceduralChatter.Data.Loaders.BlacklistDataLoader")
local FurnitureProfileCatalog = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfileCatalog")
local FurnitureProfileLoader = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfileLoader")
local ActivityLibrary = require("scripts.ProceduralChatter.Data.Libraries.ActivityLibrary")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SequenceCleanupEquipment = require("scripts.ProceduralChatter.Data.Libraries.SequenceCleanupEquipment")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local ExternalAiDataLoader = require("scripts.ProceduralChatter.Data.Compatibility.ExternalAiDataLoader")
local DoorRecommendations = require("scripts.ProceduralChatter.Schedule.DoorRouter.Recommendations")
local SeatClipLoader = require("scripts.ProceduralChatter.Data.Loaders.SeatClipLoader")
local BedClipLoader = require("scripts.ProceduralChatter.Data.Loaders.BedClipLoader")
local AnimKeyLoader = require("scripts.ProceduralChatter.Data.Loaders.AnimKeyLoader")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local SessionDataPublisher = {}

local BLACKLIST_PREFIX = "scripts/proceduralchatter/data/blacklists/"
local ACTIVITY_PREFIX = "scripts/proceduralchatter/data/activities/"
local SEQUENCE_PREFIX = "scripts/proceduralchatter/data/sequences/"
local FURNITURE_PREFIX = "furnitureProfiles/"
local PROFILE_PREFIX = "scripts/proceduralchatter/data/profiles/"
local EXTERNAL_AI_PREFIX = "scripts/proceduralchatter/data/compatibility/"
local ROUTING_PREFIX = "scripts/proceduralchatter/data/routing/"

local function collectJsonPaths(prefix)
    local out = {}
    for path in vfs.pathsWithPrefix(prefix) do
        if path:lower():match("%.json$") then
            out[#out + 1] = path
        end
    end
    return out
end




local function computeFingerprint()
    local paths = collectJsonPaths(BLACKLIST_PREFIX)
    local activityPaths = collectJsonPaths(ACTIVITY_PREFIX)
    for _, p in ipairs(activityPaths) do paths[#paths + 1] = p end
    local sequencePaths = collectJsonPaths(SEQUENCE_PREFIX)
    for _, p in ipairs(sequencePaths) do paths[#paths + 1] = p end
    local discovered = FurnitureProfileLoader.discoverProfileFiles(FURNITURE_PREFIX)
    for path in pairs(discovered) do paths[#paths + 1] = path end
    local profilePaths = collectJsonPaths(PROFILE_PREFIX)
    for _, p in ipairs(profilePaths) do paths[#paths + 1] = p end
    local externalAiPaths = collectJsonPaths(EXTERNAL_AI_PREFIX)
    for _, p in ipairs(externalAiPaths) do paths[#paths + 1] = p end
    for _, p in ipairs(collectJsonPaths(ROUTING_PREFIX)) do paths[#paths + 1] = p end
    table.sort(paths)
    local acc = tostring(SessionDataCache.SCHEMA_VERSION) .. "|" .. table.concat(paths, "|")
    local h = 5381
    for i = 1, #acc do
        h = (h * 33 + string.byte(acc, i)) % 4294967296
    end
    return string.format("%08x", h)
end















local function computeDataFingerprints(blacklistBundle, furnitureBundle, activityBundle, sequenceBundle, profileBundle)
    local started = core.getRealTime()
    local fingerprints = {
        furniture = SpatialIdentity.hashCanonical(furnitureBundle),
        profiles = SpatialIdentity.hashCanonical(profileBundle),
        sequences = SpatialIdentity.hashCanonical(sequenceBundle),
    }
    if SpatialCounters.isEnabled() then
        SpatialCounters.observe("publisher.dataFingerprintMs", (core.getRealTime() - started) * 1000)
    end
    return fingerprints
end









local function fitSpecs(entries)
    local out = {}
    for id, def in pairs(entries) do
        for stepId, step in pairs(def.stepById) do
            if step.fitVariants then
                out[id] = out[id] or {}
                out[id][stepId] = step.fitVariants
            end
        end
    end
    return out
end

function SessionDataPublisher.publishAll()
    local section = storage.globalSection(SessionDataCache.SECTION_NAME)

    section:setLifeTime(storage.LIFE_TIME.GameSession)
    section:set("ready", false)




    local previousMeta = section:getCopy("meta")
    local generation = 1
    if type(previousMeta) == "table" and type(previousMeta.generation) == "number" then
        generation = previousMeta.generation + 1
    end





    if BlacklistDataLoader.isHydratedFromCache() then BlacklistDataLoader.resetForPublish() end
    if FurnitureProfileCatalog.isHydratedFromCache() then FurnitureProfileCatalog.resetForPublish() end
    if ActivityLibrary.isHydratedFromCache() then ActivityLibrary.resetForPublish() end
    if SequenceLibrary.isHydratedFromCache() then SequenceLibrary.resetForPublish() end
    if ProfileDataLoader.isHydratedFromCache() then ProfileDataLoader.resetForPublish() end
    if ExternalAiDataLoader.isHydratedFromCache() then ExternalAiDataLoader.resetForPublish() end

    BlacklistDataLoader.ensureLoaded()
    FurnitureProfileCatalog.ensureLoaded()
    ActivityLibrary.ensureLoaded()
    SequenceLibrary.ensureLoaded()
    ProfileDataLoader.ensureLoaded()
    ExternalAiDataLoader.ensureLoaded()

    DoorRecommendations.reset()
    local routingFiles = DoorRecommendations.fileCount()

    local blacklistBundle = BlacklistDataLoader.exportForPublish()
    local furnitureBundle = FurnitureProfileCatalog.exportForPublish()
    local activityBundle = ActivityLibrary.exportForPublish()
    local sequenceBundle = SequenceLibrary.exportForPublish()
    local profileBundle = ProfileDataLoader.exportForPublish()
    local externalAiBundle = ExternalAiDataLoader.exportForPublish()

    local fingerprint = computeFingerprint()
    local dataFingerprints = computeDataFingerprints(
        blacklistBundle, furnitureBundle, activityBundle, sequenceBundle, profileBundle)



    section:set("blacklist", blacklistBundle)
    section:set("furniture", furnitureBundle)
    section:set("activity", activityBundle)
    section:set("sequence", sequenceBundle)

    section:set("sequenceCleanupEquipment", SequenceCleanupEquipment.build(sequenceBundle.entries))

    section:set("sequenceFits", fitSpecs(sequenceBundle.entries))
    section:set("profiles", profileBundle)

    section:set("profileLocationIndex", ProfileDataLoader.exportLocationIndex())
    section:set("profileNativeGate", ProfileDataLoader.exportNativePositionGate())
    section:set("externalAi", externalAiBundle)
    local seatClipBundle = SeatClipLoader.exportForPublish()
    section:set("seatClips", seatClipBundle)
    local bedClipBundle = BedClipLoader.exportForPublish()
    section:set("bedClips", bedClipBundle)
    local animKeyStarted = FrameTiming.mark()
    local animKeyBundle = AnimKeyLoader.exportForPublish()
    section:set("animKeys", animKeyBundle)
    local animKeyEnded = FrameTiming.part("publish.animKeys", animKeyStarted)
    local animKeyMs = animKeyStarted and (animKeyEnded - animKeyStarted) * 1000 or -1
    section:set("meta", {
        schemaVersion = SessionDataCache.SCHEMA_VERSION,
        publisher = "ProceduralChatter",
        publishedAtSimTime = core.getSimulationTime(),
        vfsFingerprint = fingerprint,


        dataFingerprints = dataFingerprints,
        generation = generation,
        datasets = {
            blacklistFiles = blacklistBundle.fileCount or 0,
            furnitureFiles = furnitureBundle.fileCount or 0,
            activityFiles = activityBundle.fileCount or 0,
            activityEntries = activityBundle.entryCount or 0,
            sequenceFiles = sequenceBundle.fileCount or 0,
            sequenceEntries = sequenceBundle.entryCount or 0,
            sequenceRejected = sequenceBundle.rejectedCount or 0,
            profileFiles = profileBundle.fileCount or 0,
            externalAiFiles = externalAiBundle.fileCount or 0,
            routingFiles = routingFiles,
            seatClipFiles = seatClipBundle.fileCount,
            bedClipFiles = bedClipBundle.fileCount,
            animKeyFiles = animKeyBundle.fileCount,
            animKeyGroups = animKeyBundle.groupCount,
            animKeyDropped = #animKeyBundle.dropped,
        },
    })


    section:get("profiles")
    section:get("furniture")
    section:get("profileLocationIndex")
    section:get("profileNativeGate")
    section:get("seatClips")
    section:get("bedClips")
    section:get("animKeys")
    section:get("sequenceFits")

    print(string.format(
        "[SessionDataPublisher] published generation=%d fingerprint=%s blacklistFiles=%d furnitureFiles=%d activityFiles=%d activityEntries=%d sequenceFiles=%d sequenceEntries=%d sequenceRejected=%d profileFiles=%d externalAiFiles=%d routingFiles=%d animKeyFiles=%d animKeyGroups=%d animKeyDropped=%d animKeyMs=%.1f",
        generation,
        fingerprint,
        blacklistBundle.fileCount or 0,
        furnitureBundle.fileCount or 0,
        activityBundle.fileCount or 0,
        activityBundle.entryCount or 0,
        sequenceBundle.fileCount or 0,
        sequenceBundle.entryCount or 0,
        sequenceBundle.rejectedCount or 0,
        profileBundle.fileCount or 0,
        externalAiBundle.fileCount or 0,
        routingFiles,
        animKeyBundle.fileCount,
        animKeyBundle.groupCount,
        #animKeyBundle.dropped,
        animKeyMs
    ))

    section:set("ready", true)
end

return SessionDataPublisher
