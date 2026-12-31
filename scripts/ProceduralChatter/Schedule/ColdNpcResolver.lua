











local ProfileDataLoader = require('scripts.ProceduralChatter.Profiles.ProfileDataLoader')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local RefRegistry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local core = require('openmw.core')
local storage = require('openmw.storage')
local types = require('openmw.types')
local world = require('openmw.world')

local ColdNpcResolver = {}



local NEAR_GRID_RADIUS = 2

local MARKER_SECTION = 'PC_ColdNpcResolved'

local attempts = {}
local startupChecked = false

local cellNpcs = { sim = nil, game = nil, byCell = {} }


function ColdNpcResolver.resetRuntimeState()
    attempts = {}
    startupChecked = false
    cellNpcs = { sim = nil, game = nil, byCell = {} }
end

local function dbg(fmt, ...)
    PCLog.debug('[ColdNpcResolver] ' .. fmt, ...)
end


function ColdNpcResolver.knownRef(recordId)
    local rid = string.lower(tostring(recordId or ""))
    if rid == "" then return nil end
    return RefRegistry.knownId(rid)
end



local function resolveDefaultCell(token, recordId)
    local key = tostring(token or "")
    if key == "" then return nil end
    local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
    local anchorId = JSONScheduleManager.parseExteriorAnchorId(key)
    if anchorId then
        local ProfileResolver = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
        local anchor = ProfileResolver.getExteriorAnchor({ actorRecordId = recordId or "" }, anchorId)
        return anchor and anchor.cell or nil
    end
    return key
end

local function candidateCells(recordId)
    local out, seen = {}, {}
    local function push(cellKey)
        local key = tostring(cellKey or "")
        if key ~= "" and not seen[key] then
            seen[key] = true
            out[#out + 1] = key
        end
    end
    local compiled = ProfileDataLoader.getCompiledNpc(recordId)
    local rid = string.lower(tostring(recordId or ""))
    local raw = nil
    local npcs = ProfileDataLoader.getNpcs()
    if type(npcs) == "table" then
        raw = npcs[rid]
        if not raw then
            for key, value in pairs(npcs) do
                if string.lower(tostring(key)) == rid then
                    raw = value
                    break
                end
            end
        end
    end


    local originKey = nil
    local originToken = raw and raw.originCell or nil
    if not originToken and compiled then originToken = compiled.originCell end
    if originToken then originKey = resolveDefaultCell(originToken, recordId) end
    if originKey then push(originKey) end
    local defaultToken = nil
    if raw then
        local nativeDefault = raw.nativePositions and raw.nativePositions.default
        defaultToken = nativeDefault and nativeDefault.cell or nil
        if not defaultToken then
            local scheduleDefault = raw.schedule and raw.schedule.default
            defaultToken = type(scheduleDefault) == "table" and scheduleDefault.cell or nil
        end
        defaultToken = defaultToken or raw.baseExterior or raw.BaseExterior
    end
    local resolvedDefault = defaultToken and resolveDefaultCell(defaultToken, recordId) or nil
    if resolvedDefault then push(resolvedDefault) end




    if raw and raw.homeCell then push(raw.homeCell) end
    if raw and raw.home then push(raw.home) end
    if compiled then
        if compiled.homeCell then push(compiled.homeCell) end
        if compiled.home then push(compiled.home) end
        for cellKey in pairs(compiled.nativePositions or {}) do push(cellKey) end
        for _, anchor in pairs(compiled.exteriorAnchors or {}) do
            if type(anchor) == "table" then push(anchor.cell) end
        end
    end


    local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
    for _, cellKey in ipairs(JSONScheduleManager.getScheduleCells(recordId) or {}) do
        push(cellKey)
    end
    return out, originKey
end

local function loadCell(cellKey)


    local ok, cell = pcall(function()
        local gx, gy = ScheduleUtils.parseExteriorGridIdentity(cellKey)
        if gx then
            return world.getExteriorCell(gx, gy)
        end
        return world.getCellByName(cellKey)
    end)
    if not ok then
        PCLog.warn('[ColdNpcResolver] cannot load cell "%s": %s', tostring(cellKey), tostring(cell))
        return nil
    end
    return cell
end
ColdNpcResolver.loadCell = loadCell

local function npcsInCell(cellKey)
    local sim, game = core.getSimulationTime(), core.getGameTime()
    if cellNpcs.sim ~= sim or cellNpcs.game ~= game then
        cellNpcs.sim, cellNpcs.game, cellNpcs.byCell = sim, game, {}
    end
    local index = cellNpcs.byCell[cellKey]
    if index == nil then
        index = false
        local cell = loadCell(cellKey)
        if cell then
            index = {}
            local identity = ScheduleUtils.cellIdentity(cell)
            local tWalk = FrameTiming.mark()
            local cellNpcs = cell:getAll(types.NPC)
            FrameTiming.part("walk.ColdNpcResolver.npcsInCell", tWalk)
            if WorkCounters.on then WorkCounters.walk("ColdNpcResolver.npcsInCell", cell, "NPC", #cellNpcs) end
            for _, npc in ipairs(cellNpcs) do
                local rid = string.lower(tostring(npc.recordId or ""))
                if index[rid] == nil
                    and ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), identity) then
                    index[rid] = npc
                end
            end
        end
        cellNpcs.byCell[cellKey] = index
    end
    return index or nil
end



function ColdNpcResolver.destinationKey(assignment)
    if not assignment then return nil end
    if assignment.cellType == "interior" and assignment.cellName and assignment.cellName ~= "" then
        return assignment.cellName
    end
    return assignment.exteriorTargetKey or assignment.baseExteriorKey
end



function ColdNpcResolver.nearPlayer()
    local player = world.players[1]
    local cell = player and player.cell
    local playerKey = cell and ScheduleUtils.cellIdentity(cell)
    playerKey = playerKey and string.lower(playerKey)
    local gx, gy = nil, nil
    if cell and cell.isExterior then gx, gy = cell.gridX, cell.gridY end
    local function nearKey(key)
        if not key then return false end
        local lowered = string.lower(tostring(key))
        if lowered == playerKey then return true end
        if not gx then return false end
        local x, y = ScheduleUtils.parseExteriorGridIdentity(tostring(key))
        return x ~= nil and math.max(math.abs(x - gx), math.abs(y - gy)) <= NEAR_GRID_RADIUS
    end
    local SpatialBakeStore = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
    return function(destKey)
        if nearKey(destKey) then return true end
        if ScheduleUtils.parseExteriorGridIdentity(tostring(destKey or "")) then return false end
        for source in pairs(SpatialBakeStore.doorSourcesTo(destKey) or {}) do
            if nearKey(source) then return true end
        end
        return false
    end
end

local function learn(npc, rid)
    RefRegistry.learn(npc)
    NPCState.saveNativeOrigin(npc)
    attempts[rid] = nil
    return npc.id
end



local function fromCachedRefs(rid, allowLoad)
    local SpatialBakeStore = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
    for _, ref in ipairs(SpatialBakeStore.findNpcRefs(rid)) do
        local npc = ScheduleUtils.findNpcByFormId(ref.id)
        if npc and string.lower(tostring(npc.recordId or "")) ~= rid then npc = nil end
        if not npc and allowLoad then
            local index = npcsInCell(ref.cellKey)
            npc = index and index[rid]
        end
        if npc then
            dbg('learned npc=%s (%s) from cached reference in %s', tostring(npc.id), rid, tostring(ref.cellKey))
            return learn(npc, rid)
        end
    end
    return nil
end




function ColdNpcResolver.ensureKnown(recordId, destKey)
    local rid = string.lower(tostring(recordId or ""))
    if rid == "" then return nil end
    local known = ColdNpcResolver.knownRef(rid)
    if known then return known end
    local attemptKey = string.lower(tostring(destKey or "")) .. "#"
        .. tostring(require('scripts.ProceduralChatter.Spatial.SpatialBakeStore').npcRefGeneration())
    if attempts[rid] == attemptKey then return nil end
    attempts[rid] = attemptKey
    return fromCachedRefs(rid, false)
end


function ColdNpcResolver.resolveCold(recordId)
    local rid = string.lower(tostring(recordId or ""))
    if rid == "" then return nil end
    local known = ColdNpcResolver.knownRef(rid)
    if known then return known end
    local cached = fromCachedRefs(rid, true)
    if cached then return cached end
    local cells, originKey = candidateCells(rid)
    for _, cellKey in ipairs(cells) do
        local index = npcsInCell(cellKey)
        local npc = index and index[rid]
        if npc then
            if originKey and tostring(cellKey) ~= tostring(originKey) then
                PCLog.warn('[ColdNpcResolver] originCell miss record=%s declared=%s found=%s',
                    tostring(rid), tostring(originKey), tostring(cellKey))
            end
            dbg('learned cold npc=%s (%s) in %s', tostring(npc.id), rid, tostring(cellKey))
            return learn(npc, rid)
        end
    end
    dbg('no reference found for %s in %d authored cell(s)', rid, #cells)
    return nil
end



function ColdNpcResolver.startupTick()
    if startupChecked then return end
    startupChecked = true
    local markers = storage.globalSection(MARKER_SECTION)
    local tried, found = 0, 0
    for _, rid in ipairs(ProfileDataLoader.getColdLoadRecordIds()) do
        if not markers:get(rid) and types.NPC.records[rid] then
            tried = tried + 1
            if ColdNpcResolver.resolveCold(rid) then found = found + 1 end
            markers:set(rid, true)
        end
    end
    if tried > 0 then PCLog.info('[ColdNpcResolver] resolved %d of %d coldLoad NPC(s)', found, tried) end
    require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').findAnimals(markers, loadCell)
end

return ColdNpcResolver
