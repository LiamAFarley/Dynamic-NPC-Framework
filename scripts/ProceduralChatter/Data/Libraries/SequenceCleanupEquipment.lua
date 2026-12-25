



local SessionDataCache = require("scripts.ProceduralChatter.Shared.SessionDataCache")

local SequenceCleanupEquipment = {}
local ids = nil
local importedGeneration = nil


function SequenceCleanupEquipment.build(entries)
    local result = {}
    for _, def in pairs(entries) do
        if type(def) == "table" then
            for _, recordId in ipairs(def.cleanupEquipment or {}) do
                result[string.lower(recordId)] = true
            end
        end
    end
    return result
end

function SequenceCleanupEquipment.get()
    if ids then
        if importedGeneration then
            local generation = SessionDataCache.currentGeneration()
            if generation and generation > importedGeneration then
                ids = nil
                importedGeneration = nil
            end
        end
        if ids then return ids end
    end

    local published, meta = SessionDataCache.getDataset("sequenceCleanupEquipment")
    if published then
        ids = published
        importedGeneration = meta and meta.generation or nil
        return ids
    end



    local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
    SequenceLibrary.ensureLoaded()
    ids = SequenceCleanupEquipment.build(SequenceLibrary)
    return ids
end

return SequenceCleanupEquipment
