




local types = require("openmw.types")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local core = require("openmw.core")

local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ScheduleDestinationLoader = require("scripts.ProceduralChatter.Schedule.ScheduleDestinationLoader")
local DestinationData = ScheduleDestinationLoader.getData()
local DestinationResolver = require("scripts.ProceduralChatter.Schedule.DestinationResolver")

local Collector = {}



local _cityPoolCache = {}
local _cellDoorCache = {}
local CITY_POOL_CACHE_TTL = 60.0

local SOURCE_PRIORITY = {
    door_scan = 1,
    static_schedule = 2,
    town_data = 3,
    fallback = 4,
}

local function lower(value)
    return string.lower(tostring(value or ""))
end

local function exactCellMatch(value, cells)
    local text = lower(value)
    if text == "" then return false end
    for _, cellName in ipairs(cells or {}) do
        if text == lower(cellName) then
            return true
        end
    end
    return false
end

local function keywordMatchesCell(cellName, keyword)
    local text = lower(cellName)
    local pattern = lower(keyword)
    if text == "" or pattern == "" then return false end



    if pattern:find(",", 1, true) then
        return text == pattern
    end
    return text:find(pattern, 1, true) ~= nil
end

local function hasDestinationKeyword(cellName, keywords)
    for _, keyword in ipairs(keywords or {}) do
        if keywordMatchesCell(cellName, keyword) then
            return true
        end
    end
    return false
end

local function destinationRef()
    return DestinationData.scheduleData or {}
end

local function isGenerationBlacklistedCell(cellName)
    local ref = destinationRef()
    return Blacklist.isDestinationBlacklisted(cellName, "generation")
        or exactCellMatch(cellName, ref.blacklistedCells)
end

local function displayCityName(name)
    if not name or name == "" then return nil end
    return (name:gsub("^%l", string.upper))
end

local function lookupVariants(city)
    local variants = {}
    local seen = {}
    local function add(value)
        if value and value ~= "" and not seen[value] then
            seen[value] = true
            variants[#variants + 1] = value
        end
    end
    add(city)
    if city then
        add(city:gsub("Ald%-ruhn", "Ald'ruhn"))
        add(city:gsub("Ald'ruhn", "Ald-ruhn"))
        add(city:gsub("Sadrith Mora", "Sadrith-Mora"))
        add(city:gsub("Sadrith%-Mora", "Sadrith Mora"))
    end
    return variants
end

local function valuesForCity(map, city)
    local values = {}
    for _, variant in ipairs(lookupVariants(city)) do
        for key, list in pairs(map or {}) do
            if lower(key) == lower(variant) then
                return list
            end
        end
    end
    return values
end

local function readClass(name)
    local class = {
        safe = false,
        religious = false,
        military = false,
        shop = false,
        temple = false,
        imperialShrine = false,
        blacklisted = isGenerationBlacklistedCell(name),
    }
    local ref = destinationRef()
    class.tavern = hasDestinationKeyword(name, ref.tavernKeywords)
    class.tavernShop = hasDestinationKeyword(name, ref.tavernShopKeywords)
    if class.blacklisted then return class end

    for _, cellName in ipairs(ref.tribunalTempleCells or {}) do
        if lower(cellName) == lower(name) then
            class.religious = true
            class.temple = true
        end
    end
    for _, cellName in ipairs(ref.imperialShrineCells or {}) do
        if lower(cellName) == lower(name) then
            class.religious = true
            class.imperialShrine = true
        end
    end
    for _, keyword in ipairs(ref.shopKeywords or {}) do
        if lower(name):find(lower(keyword), 1, true) then
            class.shop = true
        end
    end
    if exactCellMatch(name, ref.shopCells) or exactCellMatch(name, ref.marketCells) then class.shop = true end
    if class.tavern then
        class.safe = true
    end
    if hasDestinationKeyword(name, ref.militaryKeywords) then
        class.military = true
        if not exactCellMatch(name, ref.tavernKeywords) then
            class.safe = false
        end
    end
    return class
end


local classes = {}
local function classifyWithReferenceData(name)
    local class = classes[name]
    if not class then
        class = readClass(name)
        classes[name] = class
    end
    return class
end

local function candidate(name, kind, source, distance, extra, precomputedClass)
    local class = precomputedClass or classifyWithReferenceData(name)
    if class.blacklisted then return nil end
    local item = {
        name = name,
        kind = kind,
        source = source or "fallback",
        distance = distance,
        locked = extra and extra.locked or false,
        blacklisted = false,
        safe = class.safe,
        religious = class.religious,
        temple = class.temple,
        imperialShrine = class.imperialShrine,
        military = class.military,
        shop = class.shop,
    }
    return item
end

local function addCandidate(pool, seen, item)
    if not item or not item.name or item.name == "" then return end
    local key = lower(item.name)
    local existing = seen[key]
    if existing then
        local oldPriority = SOURCE_PRIORITY[existing.source] or 99
        local newPriority = SOURCE_PRIORITY[item.source] or 99
        local oldDist = existing.distance or math.huge
        local newDist = item.distance or math.huge
        if newPriority < oldPriority or (newPriority == oldPriority and newDist < oldDist) then
            for index, value in ipairs(pool) do
                if value == existing then
                    pool[index] = item
                    break
                end
            end
            seen[key] = item
        end
        return
    end
    seen[key] = item
    pool[#pool + 1] = item
end

local function sortPool(pool)
    table.sort(pool, function(a, b)
        local ad = a.distance or math.huge
        local bd = b.distance or math.huge
        if ad ~= bd then return ad < bd end
        local ap = SOURCE_PRIORITY[a.source] or 99
        local bp = SOURCE_PRIORITY[b.source] or 99
        if ap ~= bp then return ap < bp end
        return lower(a.name) < lower(b.name)
    end)
end

local function getRecordId(actor)
    if not actor then return nil end
    return string.lower(actor.recordId)
end

local function copyCandidate(item)
    if type(item) ~= "table" then return item end
    local out = {}
    for key, value in pairs(item) do out[key] = value end
    return out
end

local function emptySeen()
    return {
        taverns = {},
        shops = {},
        religious = {},
        temples = {},
        imperialShrines = {},
        military = {},
    }
end

local function rebuildSeenFromPools(pools)
    local seen = emptySeen()
    for poolName, seenPool in pairs(seen) do
        for _, item in ipairs((pools and pools[poolName]) or {}) do
            if item and item.name then
                seenPool[lower(item.name)] = item
            end
        end
    end
    return seen
end


local function settlementOf(cellName)
    if cellName == "" then return nil end
    local lowerCell = lower(cellName)

    if Blacklist.isStreetCell(cellName) then return displayCityName(lowerCell:match("^(.-),%s")) end
    if Blacklist.isInCity(cellName) or Blacklist.isCellWhitelisted(cellName) then return cellName end
    local prefix = lowerCell:match("^(.-),%s")
    if prefix and (Blacklist.isInCity(prefix) or Blacklist.isCellWhitelisted(prefix)) then
        return displayCityName(prefix)
    end
    return nil
end


local AROUND = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }
local _cellsAround = {}


local function cellsAround(cell)
    local cells = _cellsAround[cell.id]
    if cells then return cells end
    cells = {}
    if cell.isExterior and Blacklist.isGridCellWhitelisted(cell.gridX, cell.gridY) then
        local world = require("openmw.world")
        for i, step in ipairs(AROUND) do
            cells[i] = world.getExteriorCell(cell.gridX + step[1], cell.gridY + step[2], cell)
        end
    end
    _cellsAround[cell.id] = cells
    return cells
end



function Collector.getCityForActor(actor)
    local cell = actor and actor.cell
    if not cell then return nil end
    local city = settlementOf(cell.name)
    if city then return city end
    local around = cellsAround(cell)
    for _, other in ipairs(around) do
        city = settlementOf(other.name)
        if city then return city end
    end
    return #around > 0 and string.format("Exterior: %d, %d", cell.gridX, cell.gridY) or nil
end



local function venueDoors(cell)
    local now = core.getSimulationTime()
    local cached = _cellDoorCache[cell.id]
    if cached and now - cached.timestamp < CITY_POOL_CACHE_TTL then return cached.doors end
    local tWalk = FrameTiming.mark()
    local objects = cell:getAll(types.Door)
    FrameTiming.part("walk.ScheduleDestinationCollector.scanDoors", tWalk)
    if WorkCounters.on then WorkCounters.walk("ScheduleDestinationCollector.scanDoors", cell, "Door", #objects) end
    local doors = {}
    for doorIndex, obj in ipairs(objects) do
        local destCell = types.Door.isTeleport(obj) and types.Door.destCell(obj)
        local name = destCell and not destCell.isExterior and destCell.name or ""
        if name ~= "" then
            local class = classifyWithReferenceData(name)
            if not class.blacklisted then


                DestinationResolver.recordDoorRoute(obj, doorIndex)
                if not types.Lockable.isLocked(obj) then
                    doors[#doors + 1] = { name = name, position = obj.position, class = class }
                end
            end
        end
    end
    _cellDoorCache[cell.id] = { doors = doors, timestamp = now }
    return doors
end


local NEAR_STREET, FAR_STREET = 2000, 10000
local _streetDoorCache = {}



local function streetDoors(cell)
    local now = core.getSimulationTime()
    local cached = _streetDoorCache[cell.id]
    if cached and now - cached.timestamp < CITY_POOL_CACHE_TTL then return cached.doors end
    local Preload = require("scripts.ProceduralChatter.Spatial.InteriorPreload")
    local doors, seen, hosted = {}, {}, false
    local function add(names, distance)
        for _, street in ipairs(names) do
            for _, exit in ipairs(Preload.exitsFor(street, "street") or {}) do
                local name = Preload.destName(exit)
                if not exit.ext and not exit.locked and not seen[lower(name)] and not Blacklist.isStreetCell(name) then
                    seen[lower(name)] = true
                    local class = classifyWithReferenceData(name)
                    hosted = hosted or class.religious or (class.tavern and not class.military)
                    doors[#doors + 1] = { name = name, class = class, distance = distance }
                end
            end
        end
    end
    local near, far = Blacklist.streetNeighbours(cell.name)
    for _, door in ipairs(venueDoors(cell)) do
        hosted = hosted or door.class.religious or (door.class.tavern and not door.class.military)
    end
    add(near, NEAR_STREET)
    if not hosted then add(far, FAR_STREET) end
    _streetDoorCache[cell.id] = { doors = doors, timestamp = now }
    return doors
end

local function scanDoors(actor, pools, seen)
    if not actor.cell then return end
    local doors = {}
    local function addDoorsOf(cell)
        for _, door in ipairs(venueDoors(cell)) do
            doors[#doors + 1] = { name = door.name, class = door.class,
                distance = (door.position - actor.position):length() }
        end
    end
    addDoorsOf(actor.cell)
    for _, cell in ipairs(cellsAround(actor.cell)) do addDoorsOf(cell) end
    if Blacklist.isStreetCell(actor.cell.name) then
        for _, door in ipairs(streetDoors(actor.cell)) do doors[#doors + 1] = door end
    end
    for _, door in ipairs(doors) do
        local name, class, distance = door.name, door.class, door.distance
        local function add(poolName, kind)
            addCandidate(pools[poolName], seen[poolName], candidate(name, kind, "door_scan", distance, nil, class))
        end
        if class.tavern and not class.military then
            add("taverns", "tavern")

            if class.tavernShop then add("shops", "shop") end
        end
        if class.shop and not class.tavern then add("shops", "shop") end
        if class.religious then add("religious", "religious") end
        if class.temple then add("temples", "temple") end
        if class.imperialShrine then add("imperialShrines", "imperialShrine") end
        if class.military then add("military", "military") end
    end
end

local function addTownData(city, pools, seen)
    for _, shopName in ipairs(valuesForCity(DestinationData.storesByTown, city)) do
        if not hasDestinationKeyword(shopName, destinationRef().tavernKeywords) then
            addCandidate(pools.shops, seen.shops, candidate(shopName, "shop", "town_data"))
        end
    end
    for _, religiousName in ipairs(valuesForCity(DestinationData.religiousByTown, city)) do
        local class = classifyWithReferenceData(religiousName)
        local item = candidate(religiousName, "religious", "town_data", nil, nil, class)
        addCandidate(pools.religious, seen.religious, item)
        if class.temple then
            addCandidate(pools.temples, seen.temples, candidate(religiousName, "temple", "town_data", nil, nil, class))
        end
        if class.imperialShrine then
            addCandidate(pools.imperialShrines, seen.imperialShrines, candidate(religiousName, "imperialShrine", "town_data", nil, nil, class))
        end
    end
    for _, religiousName in ipairs(valuesForCity((DestinationData.scheduleData or {}).religiousByTown, city)) do
        local class = classifyWithReferenceData(religiousName)
        addCandidate(pools.religious, seen.religious, candidate(religiousName, "religious", "fallback", nil, nil, class))
        if class.temple then
            addCandidate(pools.temples, seen.temples, candidate(religiousName, "temple", "fallback", nil, nil, class))
        end
        if class.imperialShrine then
            addCandidate(pools.imperialShrines, seen.imperialShrines, candidate(religiousName, "imperialShrine", "fallback", nil, nil, class))
        end
    end

    for _, cellName in ipairs(valuesForCity((DestinationData.scheduleData or {}).overrideCellsByTown, city)) do
        local class = classifyWithReferenceData(cellName)
        if class.tavern and not class.military then
            addCandidate(pools.taverns, seen.taverns, candidate(cellName, "tavern", "fallback", nil, nil, class))
            if class.tavernShop then
                addCandidate(pools.shops, seen.shops, candidate(cellName, "shop", "fallback", nil, nil, class))
            end
        end
        if class.shop and not class.tavern then
            addCandidate(pools.shops, seen.shops, candidate(cellName, "shop", "fallback", nil, nil, class))
        end
        if class.religious then
            addCandidate(pools.religious, seen.religious, candidate(cellName, "religious", "fallback", nil, nil, class))
        end
        if class.temple then
            addCandidate(pools.temples, seen.temples, candidate(cellName, "temple", "fallback", nil, nil, class))
        end
        if class.imperialShrine then
            addCandidate(pools.imperialShrines, seen.imperialShrines, candidate(cellName, "imperialShrine", "fallback", nil, nil, class))
        end
        if class.military then
            addCandidate(pools.military, seen.military, candidate(cellName, "military", "fallback", nil, nil, class))
        end
    end
end

function Collector.resolveHome(actor, summary)
    local recordId = summary and summary.recordId or getRecordId(actor)
    local home = nil
    local dest = DestinationResolver.findPersonalHome(actor, recordId)
    if dest and dest.destCellName then
        home = dest.destCellName
    elseif actor.cell and Blacklist.isStreetCell(actor.cell.name) then
        for _, door in ipairs(streetDoors(actor.cell)) do
            if door.distance == NEAR_STREET and DestinationResolver.isHomeOf(recordId, door.name) then
                home = door.name
                break
            end
        end
    end
    if home and not isGenerationBlacklistedCell(home) then
        return home
    end

    local nativeCell = summary and summary.nativeCell or nil



    local nativeIsExterior = type(nativeCell) == "string"
        and nativeCell:lower():sub(1, 9) == "exterior:"
    if nativeCell and nativeCell ~= "" and not nativeIsExterior
        and not Blacklist.isStreetCell(nativeCell) and not Blacklist.isInCity(nativeCell) then
        if not isGenerationBlacklistedCell(nativeCell) then
            return nativeCell
        end
    end
    return nil
end

function Collector.collect(actor, summary)
    local city = summary and summary.city or Collector.getCityForActor(actor)
    if not city then
        return nil, "no_city_context"
    end

    local home = summary and summary.homeCell or nil
    local cityKey = lower(city)
    local now = core.getSimulationTime()
    local cached = _cityPoolCache[cityKey]
    if cached and (now - cached.timestamp) < CITY_POOL_CACHE_TTL then

        local pools = {
            home = home,
            taverns = {},
            shops = {},
            religious = {},
            temples = {},
            imperialShrines = {},
            military = {},
            exteriorMarket = cached.pools.exteriorMarket,
        }
        for _, poolName in ipairs({ "taverns", "shops", "religious", "temples", "imperialShrines", "military" }) do
            for _, item in ipairs(cached.pools[poolName] or {}) do
                table.insert(pools[poolName], copyCandidate(item))
            end
        end
        local seen = rebuildSeenFromPools(pools)
        scanDoors(actor, pools, seen)
        for _, poolName in ipairs({ "taverns", "shops", "religious", "temples", "imperialShrines", "military" }) do
            sortPool(pools[poolName])
        end
        return pools, nil
    end

    local pools = {
        home = home,
        taverns = {},
        shops = {},
        religious = {},
        temples = {},
        imperialShrines = {},
        military = {},
        exteriorMarket = false,
    }
    local seen = emptySeen()

    addTownData(city, pools, seen)
    scanDoors(actor, pools, seen)

    for _, poolName in ipairs({ "taverns", "shops", "religious", "temples", "imperialShrines", "military" }) do
        sortPool(pools[poolName])
    end


    local cachePools = {
        home = nil,
        taverns = {},
        shops = {},
        religious = {},
        temples = {},
        imperialShrines = {},
        military = {},
        exteriorMarket = pools.exteriorMarket,
    }
    for _, poolName in ipairs({ "taverns", "shops", "religious", "temples", "imperialShrines", "military" }) do
        for _, item in ipairs(pools[poolName] or {}) do
            if item.source ~= "door_scan" then
                table.insert(cachePools[poolName], copyCandidate(item))
            end
        end
    end
    _cityPoolCache[cityKey] = { pools = cachePools, timestamp = now }

    return pools, nil
end










function Collector.classifyCellName(cellName)
    if type(cellName) ~= "string" or cellName == "" then return nil end
    local class = classifyWithReferenceData(cellName)
    return {
        safe = class.safe,
        religious = class.religious,
        military = class.military,
        shop = class.shop,
        temple = class.temple,
        imperialShrine = class.imperialShrine,
        tavern = class.tavern,
        blacklisted = class.blacklisted,
        venueType = Collector.classifyVenueType(cellName),
    }
end









function Collector.classifyVenueType(cellName)
    if type(cellName) ~= "string" or cellName == "" then return nil end
    local class = classifyWithReferenceData(cellName)
    if class.temple or class.imperialShrine then return "temple" end
    if class.military then return "hall" end
    if class.tavern then return "tavern" end
    if class.shop then return "store" end
    return nil
end

function Collector.resetRuntimeState()
    _cityPoolCache, _cellDoorCache, _streetDoorCache, _cellsAround = {}, {}, {}, {}
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register(
    'ScheduleDestinationCollector.resetRuntimeState', Collector.resetRuntimeState)

return Collector
