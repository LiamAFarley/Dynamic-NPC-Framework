



local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Profiles = require('scripts.ProceduralChatter.Profiles.ProfileDataLoader')
local Resolver = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local ReturnHome = require('scripts.ProceduralChatter.Schedule.ReturnHome')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local QuestLives = {}


local OUTDOOR_REACH = 1500

local byQuest, generation = nil, nil

local closed = {}

local function eachQuest(gate, fn)
    if gate.quest then fn(string.lower(gate.quest)) end
    for _, part in ipairs(gate.any or gate.all or {}) do eachQuest(part, fn) end
end

local function index()
    if byQuest and generation == Profiles.getGeneration() then return byQuest end
    byQuest, generation = {}, Profiles.getGeneration()
    local function name(quest, recordId)
        byQuest[quest] = byQuest[quest] or {}
        byQuest[quest][recordId] = true
    end
    for recordId, profile in pairs(Profiles.getNpcs()) do
        for _, gate in ipairs(profile.questConditions or {}) do
            eachQuest(gate, function(quest) name(quest, recordId) end)
        end
        for _, move in ipairs(profile.movesTo or {}) do
            if move.quest then name(string.lower(move.quest), recordId) end
        end
    end
    return byQuest
end

local function stopsSchedule(gate)
    for _, entry in ipairs(gate.entries or {}) do
        local schedule = entry.systems and entry.systems.schedule
        if schedule and schedule.enabled == false then return true end
    end
    return false
end

local function isClosed(profile)
    for _, gate in ipairs(profile.questConditions or {}) do
        if stopsSchedule(gate) and Resolver.gateHolds(gate) then return true end
    end
    return false
end

local function putHome(npc, recordId)
    if ReturnHome.isSentOut(npc, recordId) and not ReturnHome.isSeen(npc) then ReturnHome.take(npc, recordId, 'quest') end
end

local function letGo(npc, recordId)
    require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(npc.id, npc, 'quest_gate')
    PCLog.info("[QuestLives] npc=%s let go for a quest", recordId)
    putHome(npc, recordId)
end

local function standsAt(npc, move)
    local cell = npc.cell
    if move.cell then return string.lower(cell.name or '') == string.lower(move.cell) end
    if not cell.isExterior then return false end
    local dx, dy = npc.position.x - move.position.x, npc.position.y - move.position.y
    return dx * dx + dy * dy <= OUTDOOR_REACH * OUTDOOR_REACH
end


local function livesHere(npc)
    local row = NPCState.loadStoredNativeOriginData(npc.id)
    if not row then return true end
    if npc.cell.isExterior ~= true then return NPCState.nativeOriginMatchesCurrent(row.cellName, npc) end
    local dx, dy = npc.position.x - row.x, npc.position.y - row.y
    return dx * dx + dy * dy <= OUTDOOR_REACH * OUTDOOR_REACH
end

local function settle(npc, recordId, profile)
    if not profile.movesTo or closed[recordId] or livesHere(npc) then return end
    if require('scripts.ProceduralChatter.Schedule.Relocator').isInTransit(npc.id) then return end
    for _, move in ipairs(profile.movesTo) do
        if standsAt(npc, move) and (not move.quest or Resolver.gateHolds(move)) then
            require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(npc.id, npc, 'quest_moved')
            NPCState.moveNativeOrigin(npc)
            require('scripts.ProceduralChatter.Sleep.BedPreference').releaseAll(npc.id)
            require('scripts.ProceduralChatter.Schedule.Track.TrackCursor').clear(npc.id)
            local Generated = require('scripts.ProceduralChatter.Schedule.GeneratedScheduleManager')
            Generated.forget(recordId, npc)
            if Generated.isGenerationEnabled() then Generated.requestGeneration(npc) end
            PCLog.info("[QuestLives] npc=%s lives in '%s' now", recordId, NPCState.currentCellNameForProfile(npc))
            return
        end
    end
end


function QuestLives.onQuestUpdated(questId)
    for recordId in pairs(index()[string.lower(questId or '')] or {}) do
        local profile = Profiles.getNpcs()[recordId]
        local holds = isClosed(profile)
        local id = Registry.knownId(recordId)
        local npc = id and Registry.resolve(id)
        if npc and holds and not closed[recordId] then letGo(npc, recordId) end
        closed[recordId] = holds or nil
        if npc then settle(npc, recordId, profile) end
    end
end


function QuestLives.onActorActive(npc)
    local recordId = string.lower(npc.recordId)
    local profile = Profiles.getNpcs()[recordId]
    if not profile or not profile.movesTo then return end
    closed[recordId] = isClosed(profile) or nil
    settle(npc, recordId, profile)
end


function QuestLives.onActorInactive(npc)
    local recordId = string.lower(npc.recordId)
    local profile = Profiles.getNpcs()[recordId]
    if profile and profile.questConditions and Utils.isObjValid(npc) and isClosed(profile) then putHome(npc, recordId) end
end

function QuestLives.resetRuntimeState()
    byQuest, generation, closed = nil, nil, {}
end
require('scripts.ProceduralChatter.Shared.RuntimeReset').register('QuestLives.resetRuntimeState', QuestLives.resetRuntimeState)

return QuestLives
