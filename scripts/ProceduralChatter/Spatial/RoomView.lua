





local types = require('openmw.types')
local core = require('openmw.core')

local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")
local CellSnapshot = require("scripts.ProceduralChatter.Shared.CellSnapshot")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local ObjectFacts = require("scripts.ProceduralChatter.Shared.ObjectFacts")
local ScopeMatcher = require("scripts.ProceduralChatter.Shared.FurnitureProfileScopeMatcher")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local RoomView = {}

local CLASSES = { "seats", "beds", "bars", "tables" }

local views = {}


local RECENT_ROOMS = 12
local recent = {}


local COUNTED = { types.Static, types.Activator, types.Container, types.Door, types.Light }

local playerIdentity = nil
local playerCellKey = nil
local pCellExt, pCellName, pCellGx, pCellGy, pCellWs = false, "", nil, nil, ""

local pendingIdentity = nil

local recordAnswers = setmetatable({}, { __mode = "k" })



local verdicts = { verified = {}, other = {} }

local function worldSpaceOf(cell)
    return cell.isExterior and tostring(cell.worldSpaceId or "") or ""
end

local function rememberPlayerCell(id, cellKey, cell)
    playerIdentity, playerCellKey = id, cellKey
    pCellExt = cell.isExterior == true
    pCellName = pCellExt and "" or tostring(cell.name or "")
    pCellGx = pCellExt and cell.gridX or nil
    pCellGy = pCellExt and cell.gridY or nil
    pCellWs = worldSpaceOf(cell)
end

local function clearPlayerCell()
    playerIdentity, playerCellKey, pCellExt, pCellName, pCellGx, pCellGy, pCellWs = nil, nil, false, "", nil, nil, ""
end

local function matchesPlayerCell(cell)
    if not playerIdentity then return false end
    if pCellExt then
        return cell.isExterior == true and cell.gridX == pCellGx and cell.gridY == pCellGy
            and tostring(cell.worldSpaceId or "") == pCellWs
    end
    return not cell.isExterior and pCellName ~= "" and cell.name == pCellName
end


local function identityOf(cell)
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil end
    return SpatialIdentity.targetsKey(cellKey, worldSpaceOf(cell)), cellKey
end

function RoomView.resetRuntimeState()
    views, pendingIdentity, recent = {}, nil, {}
    recordAnswers = setmetatable({}, { __mode = "k" })
    clearPlayerCell()
end





local function classMatches(view)
    return view.cacheGen == FurnitureProfiles.getCacheGeneration()
        and view.verifiedOnly == FurnitureProfiles.isVerifiedLocationsOnly()
        and view.scopeKey == ScopeMatcher.currentScopeKey()
end

local function push(lists, name, entry)
    local list = lists[name]
    if not list then
        list = {}
        lists[name] = list
    end
    list[#list + 1] = entry
end


local function entryAt(view, i)
    local entry = view.entries[i]
    if entry then return entry end
    local obj, rec = view.objects[i], view.recOf[i]
    entry = { object = obj, id = tostring(obj.id), recordId = rec.recordId, model = rec.model, script = rec.script,
        types = rec.types, order = i, rec = rec }
    view.entries[i] = entry
    return entry
end



local function isMade(entry)
    return entry.id:sub(1, 1) == "@"
end

local function verdictTable(cell)
    local gen, verifiedOnly = FurnitureProfiles.getCacheGeneration(), FurnitureProfiles.isVerifiedLocationsOnly()
    if verdicts.gen ~= gen or verdicts.verifiedOnly ~= verifiedOnly then
        verdicts = { gen = gen, verifiedOnly = verifiedOnly, verified = {}, other = {} }
    end
    if verifiedOnly and require("scripts.ProceduralChatter.Managers.Blacklist").isCellVerifiedObj(cell) then
        return verdicts.verified
    end
    return verdicts.other
end

local function recordVerdict(rec, cell)
    local rid, model = rec.recordId, rec.model or ""
    local lower = string.lower(rid)
    local verdict = {
        seat = FurnitureProfiles.isSeatRecord(rid, model,
            ObjectFacts.isType(rec, "Static") or ObjectFacts.isType(rec, "Activator"), cell),
        bed = FurnitureProfiles.isBedRecord(rid, model, cell),
        bar = lower:find("bar", 1, true) ~= nil and not lower:find("barstool", 1, true),
        table = FurnitureProfiles.isTableRecord(rid, model),
        census = CellSnapshot.classifyCensus(rid),
        door = ObjectFacts.isType(rec, "Door"),
    }
    verdict.any = verdict.seat or verdict.bed or verdict.bar or verdict.table or verdict.census ~= nil
        or verdict.door
    return verdict
end



local function classify(view)
    local t = FrameTiming.mark()
    local cell = view.cell
    local any = false
    local known = verdictTable(cell)
    local worked = 0
    for _, rec in ipairs(view.recordList) do
        local verdict = known[rec.recordId]
        if not verdict then
            verdict = recordVerdict(rec, cell)
            worked = worked + 1
            if not FurnitureProfiles.hasScopedRows(rec.recordId, rec.model or "") then known[rec.recordId] = verdict end
        end
        rec.verdict = verdict
        any = any or verdict.any
    end
    local classes = { seats = {}, beds = {}, bars = {}, tables = {}, census = {} }
    local doors = {}
    if any then
        for i = 1, #view.objects do
            local verdict = view.recOf[i].verdict
            local entry = verdict.any and entryAt(view, i)
            if entry and not isMade(entry) then
                if verdict.seat then push(classes, "seats", entry) end
                if verdict.bed then push(classes, "beds", entry) end
                if verdict.bar then push(classes, "bars", entry) end
                if verdict.table then push(classes, "tables", entry) end
                if verdict.census then
                    for className in pairs(verdict.census) do push(classes.census, className, entry) end
                end
                if verdict.door then doors[#doors + 1] = entry end
            end
        end
    end
    view.classes, view.doors, view.byIdIndex = classes, doors, nil
    view.seatLayout = { identities = {}, priorities = {} }
    view.cacheGen = FurnitureProfiles.getCacheGeneration()
    view.verifiedOnly = FurnitureProfiles.isVerifiedLocationsOnly()
    view.scopeKey = ScopeMatcher.currentScopeKey()
    if WorkCounters.on then WorkCounters.add("roomView.classify", worked) end
    FrameTiming.part("roomView.classify", t)
end






local function here(view, obj)
    local cell = obj.cell
    if not cell then return false end
    if view.isExterior then
        return cell.isExterior == true and cell.gridX == view.gridX and cell.gridY == view.gridY
            and tostring(cell.worldSpaceId or "") == view.worldSpaceId
    end
    if cell.isExterior then return false end
    if view.rawName ~= "" and cell.name == view.rawName then return true end
    return CellIdentity.same(cell, view.cell)
end

local function fixedCounts(cell)
    local counts = {}
    for i, typeApi in ipairs(COUNTED) do counts[i] = #cell:getAll(typeApi) end
    return counts
end

local function sameCounts(a, b)
    for i = 1, #COUNTED do
        if a[i] ~= b[i] then return false end
    end
    return true
end




local function build(cell, id, cellKey)
    local t = FrameTiming.mark()
    local all = cell:getAll()
    t = FrameTiming.part("roomView.list", t)
    if WorkCounters.on then WorkCounters.walk("RoomView.prepare", cell, nil, #all) end
    if #all == 0 then return nil end
    local view = { cell = cell, id = id, cellKey = cellKey, worldSpaceId = worldSpaceOf(cell),
        isExterior = cell.isExterior == true, rawName = cell.isExterior and "" or tostring(cell.name or ""),
        gridX = cell.gridX, gridY = cell.gridY,
        objects = {}, recOf = {}, records = {}, recordList = {}, entries = {},
        matches = setmetatable({}, { __mode = "k" }) }
    local objects, recOf, records, recordList = view.objects, view.recOf, view.records, view.recordList
    for i = 1, #all do
        local obj = all[i]
        local rid = obj.recordId
        local rec = records[rid]
        if rec == nil then
            if ObjectFacts.isActor(obj) or ObjectFacts.isLoose(obj) then
                rec = false
            else
                rec = { recordId = tostring(rid or ""), types = ObjectFacts.typeNames(obj),
                    model = ObjectFacts.modelOf(obj), script = ObjectFacts.scriptOf(obj), indices = {} }
                recordList[#recordList + 1] = rec
            end
            records[rid] = rec
        end
        if rec then
            local n = #objects + 1
            objects[n], recOf[n] = obj, rec
            rec.indices[#rec.indices + 1] = n
        end
    end
    FrameTiming.part("roomView.group", t)
    if #objects == 0 then return nil end
    view.counts = fixedCounts(cell)
    classify(view)
    if WorkCounters.on then WorkCounters.add("roomView.prepare", #objects) end
    return view
end



function RoomView.prepare(cell, reason)
    if not cell then return nil, "pending" end
    local id, cellKey = identityOf(cell)
    if not id then return nil, "pending" end
    local view = views[id]
    if view then
        if not classMatches(view) then classify(view) end
        return view, "hit"
    end
    local t = FrameTiming.mark()
    view = build(cell, id, cellKey)
    FrameTiming.part("roomView.prepare", t)
    if not view then
        if WorkCounters.on then WorkCounters.add("roomView.pending:" .. tostring(reason)) end
        return nil, "pending"
    end
    views[id] = view
    return view, "built"
end


local function retain(keepKey)
    local kept = {}
    for _, id in ipairs(recent) do kept[id] = true end
    for id, view in pairs(views) do
        if not (kept[id] or SpatialIdentity.inNeighbourhood(view.cellKey, keepKey)) then views[id] = nil end
    end
end

local function entered(id)
    for i = #recent, 1, -1 do
        if recent[i] == id then table.remove(recent, i) end
    end
    recent[#recent + 1] = id
    if #recent > RECENT_ROOMS then table.remove(recent, 1) end
end




function RoomView.preparePlayerCell(cell, reason, force)
    if not cell then return nil, "pending" end
    local same = matchesPlayerCell(cell)
    if same and not force and views[playerIdentity] then return views[playerIdentity], "visit" end
    local id, cellKey
    if same then id, cellKey = playerIdentity, playerCellKey else id, cellKey = identityOf(cell) end
    if not id then return nil, "pending" end
    if id == pendingIdentity and reason == "entered" and not force then return nil, "pending" end
    if force then
        views, recent = {}, {}
    else
        local kept = views[id]
        if kept and not sameCounts(kept.counts, fixedCounts(cell)) then views[id] = nil end
    end
    local view, status = RoomView.prepare(cell, reason)
    if view then
        rememberPlayerCell(id, cellKey, cell)
        entered(id)
        pendingIdentity = nil
    else
        clearPlayerCell()
        pendingIdentity = id
    end
    if not force then retain(cellKey) end
    return view, status
end




function RoomView.peek(cell, caller)
    if not cell then return nil, "pending" end
    local id = matchesPlayerCell(cell) and playerIdentity or identityOf(cell)
    if not id then return nil, "pending" end
    local view = views[id]
    if view then
        if not classMatches(view) then
            classify(view)
            if WorkCounters.on then WorkCounters.add("roomView.reclassify") end
        end
        return view, "hit"
    end
    local t = FrameTiming.mark()
    local status
    view, status = RoomView.prepare(cell, "lazy")
    if WorkCounters.on then WorkCounters.add("roomView.lazyPrepare:" .. tostring(caller)) end
    FrameTiming.part("roomView.lazyPrepare", t)
    return view, status
end







function RoomView.resolve(view, entry, requireEnabled)
    local obj = entry.object
    if not (obj and obj:isValid() and obj.count ~= 0 and here(view, obj)) then return nil, "gone" end
    if requireEnabled and obj.enabled == false then return nil, "disabled" end
    return obj
end

local function handles(view, list)
    local out = {}
    for _, entry in ipairs(list or {}) do
        local obj = RoomView.resolve(view, entry)
        if obj then out[#out + 1] = obj end
    end
    return out
end



function RoomView.list(view, class)
    if WorkCounters.on then WorkCounters.add("roomView.list") end
    if class == "doors" then return handles(view, view.doors) end
    return handles(view, view.classes[class] or view.classes.census[class])
end


function RoomView.byRecord(view, recordId, folded)
    local recs
    if folded then
        local foldedIndex = view.foldedIndex
        if not foldedIndex then
            foldedIndex = {}
            for _, rec in ipairs(view.recordList) do push(foldedIndex, string.lower(rec.recordId), rec) end
            view.foldedIndex = foldedIndex
        end
        recs = foldedIndex[string.lower(tostring(recordId))]
    else
        local rec = view.records[recordId]
        recs = rec and { rec } or nil
    end
    if not recs then return {} end
    local indices = {}
    for _, rec in ipairs(recs) do
        for _, i in ipairs(rec.indices) do indices[#indices + 1] = i end
    end
    if #recs > 1 then table.sort(indices) end
    local out = {}
    for _, i in ipairs(indices) do
        local entry = entryAt(view, i)
        if not isMade(entry) then out[#out + 1] = entry end
    end
    return out
end


function RoomView.byId(view, id)
    local index = view.byIdIndex
    if not index then
        index = {}
        local function add(list)
            for _, entry in ipairs(list) do index[entry.id] = entry end
        end
        for _, name in ipairs(CLASSES) do add(view.classes[name]) end
        for _, list in pairs(view.classes.census) do add(list) end
        add(view.doors)
        view.byIdIndex = index
    end
    return index[tostring(id)]
end



function RoomView.matching(view, prefilter)
    local hit = view.matches[prefilter]
    if hit then return hit end
    local known = recordAnswers[prefilter]
    if not known then
        known = {}
        recordAnswers[prefilter] = known
    end
    local indices = {}
    local recs = 0
    for _, rec in ipairs(view.recordList) do
        local pass = known[rec.recordId]
        if pass == nil then
            pass = prefilter(rec) == true
            known[rec.recordId] = pass
        end
        if pass then
            recs = recs + 1
            for _, i in ipairs(rec.indices) do indices[#indices + 1] = i end
        end
    end
    if recs > 1 then table.sort(indices) end
    hit = {}
    for _, i in ipairs(indices) do
        local entry = entryAt(view, i)
        if not isMade(entry) then hit[#hit + 1] = entry end
    end
    view.matches[prefilter] = hit
    return hit
end

local ALL_FIELDS = { npcs = true, seats = true, beds = true, bars = true, tables = true, censusObjects = true }



function RoomView.snapshot(view, caller, fields)
    local t = FrameTiming.mark()
    fields = fields or ALL_FIELDS
    local snap = {
        cell = view.cell,
        cellKey = CellSnapshot.cellKey(view.cell),
        timestamp = core.getSimulationTime(),
        npcs = {}, seats = {}, beds = {}, bars = {}, tables = {}, censusObjects = {},
    }
    if fields.npcs then
        local npcs = view.cell:getAll(types.NPC)
        if WorkCounters.on then WorkCounters.walk(caller or "RoomView.snapshot", view.cell, "NPC", #npcs) end
        snap.npcs = npcs
    end
    if fields.bars and fields.tables then snap.seatLayout = view.seatLayout end
    for _, name in ipairs(CLASSES) do
        if fields[name] then snap[name] = handles(view, view.classes[name]) end
    end
    local census = { objects = #view.objects, npcs = #snap.npcs, doors = #view.doors }
    for _, name in ipairs(CLASSES) do census[name] = #snap[name] end
    for _, className in ipairs(CellSnapshot.CENSUS_CLASSES) do
        local list = view.classes.census[className]
        if fields.censusObjects and list then
            snap.censusObjects[className] = handles(view, list)
            census[className] = #snap.censusObjects[className]
        else
            census[className] = list and #list or 0
        end
    end
    snap.census = census
    if WorkCounters.on then WorkCounters.add("roomView.snapshot") end
    if t then FrameTiming.part("roomView.snapshot:" .. tostring(caller), t) end
    return snap
end

return RoomView
