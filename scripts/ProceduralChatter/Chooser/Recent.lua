





local core = require('openmw.core')
local ChooserConfig = require("scripts.ProceduralChatter.Data.Config.ChooserConfig")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")

local Recent = {}

local HOUR = 3600
local started = {}
local lastTags = {}
local lastKey = {}

local function key(entry) return entry.sequenceRef or entry.id end

local function tagsOf(entry)
    return entry.tags or (entry.sequenceRef and SequenceManager.definitionTags(entry.sequenceRef)) or {}
end

function Recent.note(npcId, entry)
    local id = tostring(npcId)
    started[id] = started[id] or {}
    started[id][key(entry)] = core.getGameTime()

    if not (entry.sequenceRef and SequenceManager.definitionIsFiller(entry.sequenceRef)) then
        lastTags[id], lastKey[id] = tagsOf(entry), key(entry)
    end
end



function Recent.factor(npcId, entry)
    if entry.sequenceRef and SequenceManager.definitionConsumesInPart(entry.sequenceRef) then return 1 end
    local byNpc = started[tostring(npcId)]
    local at = byNpc and byNpc[key(entry)]
    if not at then return 1 end
    local recovered = (core.getGameTime() - at) / (ChooserConfig.RECENT_HOURS * HOUR)
    return math.max(ChooserConfig.RECENT_FLOOR, math.min(1, recovered))
end


function Recent.sharesTag(npcId, entry)
    local last = lastTags[tostring(npcId)]
    if not last or lastKey[tostring(npcId)] == key(entry) then return false end
    for _, tag in ipairs(tagsOf(entry)) do
        for _, previous in ipairs(last) do
            if tag == previous then return true end
        end
    end
    return false
end

function Recent.resetRuntimeState()
    started, lastTags, lastKey = {}, {}, {}
end

return Recent
