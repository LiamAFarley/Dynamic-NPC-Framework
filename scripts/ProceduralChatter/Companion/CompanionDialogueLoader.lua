


local Files = require("scripts.ProceduralChatter.Companion.CompanionDialogueFiles")

local CompanionDialogueLoader = {}

local normalize = Files.normalize
local NONE = {}

local loaded = false
local speakers = {}
local ambient = {}
local byQuest = {}
local byCell = {}

local function append(map, key, entry)
    local list = map[key]
    if not list then
        list = {}
        map[key] = list
    end
    list[#list + 1] = entry
end



local function index(entry, owner)
    if type(entry) ~= "table" or not entry.id or entry.id == "" then return "an entry has no id" end
    if type(entry.lines) ~= "table" or #entry.lines == 0 then return entry.id .. " has no lines" end
    local cast, seen = {}, {}
    local function add(id)
        id = normalize(id)
        if id == "" or seen[id] then return end
        seen[id] = true
        cast[#cast + 1] = id
    end
    local participants = entry.participants or NONE
    add(entry.companion)
    for _, id in ipairs(participants) do add(id) end
    if #cast == 0 then add(owner) end
    for _, line in ipairs(entry.lines) do
        line.speaker = line.speaker and normalize(line.speaker) or cast[1]
        add(line.speaker)
    end
    entry.cast, entry.companionId = cast, cast[1]
    entry.partnerId = entry.type == "conversation" and participants[2] and normalize(participants[2]) or nil

    local trigger = entry.trigger
    if trigger then
        local quest, cell = trigger.quest and trigger.quest.id, trigger.cell
        if not quest and not cell then return entry.id .. " has a trigger with neither a quest nor a cell" end
        if quest then append(byQuest, normalize(quest), entry) end
        if cell then
            trigger.cell = string.lower(cell)
            byCell[#byCell + 1] = entry
        end
    end
    for _, id in ipairs(cast) do
        speakers[id] = true
        if not trigger then append(ambient, id, entry) end
    end
    return nil
end

local function ensureLoaded()
    if loaded then return end
    loaded = true
    Files.each(function(path, entries, names)
        for _, entry in ipairs(entries) do

            local fault = index(entry, names[1])
            if fault then print(string.format("[CompanionDialogue] WARNING: %s: %s", path, fault)) end
        end
        print(string.format("[CompanionDialogue] Loaded %s (%d entries)", path, #entries))
    end)
end

function CompanionDialogueLoader.hasLines(recordId)
    ensureLoaded()
    return speakers[recordId] == true
end


function CompanionDialogueLoader.ambientFor(recordId)
    ensureLoaded()
    return ambient[recordId] or NONE
end

function CompanionDialogueLoader.setOffByQuest(questId)
    ensureLoaded()
    return byQuest[normalize(questId)] or NONE
end

function CompanionDialogueLoader.setOffByCell()
    ensureLoaded()
    return byCell
end

return CompanionDialogueLoader
