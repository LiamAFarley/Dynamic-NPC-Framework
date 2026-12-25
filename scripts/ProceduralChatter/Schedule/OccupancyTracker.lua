












local config = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local util   = require("openmw.util")

local GRID_SPACING    = config.GRID_SPACING




local reservations = {}







local cachedSlots = {}
local cachedSlotsByNpc = {}






local function cellKey(name)
    local value = string.lower(tostring(name or '')):match('^%s*(.-)%s*$')
    local gx, gy = value:match('^exterior:%s*(%-?%d+)%s*,%s*(%-?%d+)$')
    if gx and gy then return string.format('exterior: %d, %d', tonumber(gx), tonumber(gy)) end
    return value
end

local function cachedCellKey(cellName)
    local key = cellKey(cellName)
    return key ~= "" and key or nil
end

local function dropCachedSlot(cellLower, placementKey, slotIndex)
    local cell = cachedSlots[cellLower]
    if not cell then return end
    local placement = cell[placementKey]
    if not placement then return end
    placement[slotIndex] = nil
    if next(placement) == nil then cell[placementKey] = nil end
    if next(cell) == nil then cachedSlots[cellLower] = nil end
end

local function releaseCachedSlotsForNpc(npcId, cellFilter)
    local byNpc = cachedSlotsByNpc[npcId]
    if not byNpc then return end
    for cellLower, placements in pairs(byNpc) do
        if cellFilter == nil or cellFilter == cellLower then
            for placementKey, slots in pairs(placements) do
                for slotIndex in pairs(slots) do
                    local owner = cachedSlots[cellLower]
                        and cachedSlots[cellLower][placementKey]
                        and cachedSlots[cellLower][placementKey][slotIndex]
                    if owner == npcId then
                        dropCachedSlot(cellLower, placementKey, slotIndex)
                    end
                end
            end
            byNpc[cellLower] = nil
        end
    end
    if next(byNpc) == nil then cachedSlotsByNpc[npcId] = nil end
end

local function releaseCachedSlotsForCell(cellLower)
    if cellLower == nil then return end
    for npcId, byNpc in pairs(cachedSlotsByNpc) do
        if byNpc[cellLower] then
            byNpc[cellLower] = nil
            if next(byNpc) == nil then cachedSlotsByNpc[npcId] = nil end
        end
    end
    cachedSlots[cellLower] = nil
end


local function getEntry(key)
    if not reservations[key] then
        reservations[key] = { count = 0, nextSlot = 1 }
    end
    return reservations[key]
end





local OccupancyTracker = {}





function OccupancyTracker.reserve(destCellName, npcId)
    local key   = cellKey(destCellName)
    local entry = getEntry(key)


    if entry[npcId] then
        return true
    end


    entry[npcId]    = entry.nextSlot
    entry.nextSlot  = entry.nextSlot + 1
    entry.count     = entry.count + 1
    return true
end



function OccupancyTracker.getReservedSlot(destCellName, npcId)
    local entry = reservations[cellKey(destCellName)]
    local slot = entry and entry[npcId]
    return type(slot) == "number" and slot or nil
end

function OccupancyTracker.getSlot(destCellName, npcId)
    local key   = cellKey(destCellName)
    local entry = reservations[key]
    if not entry then return 1 end
    local slot = entry[npcId]

    if type(slot) == "number" then return slot end
    return 1
end





function OccupancyTracker.reserveCachedSlot(destCellName, placementKey, slotIndex, npcId)
    local key = cachedCellKey(destCellName)
    if not key or placementKey == nil or npcId == nil then return false end
    local index = tonumber(slotIndex)
    if not index or index < 0 or index % 1 ~= 0 then return false end
    placementKey = tostring(placementKey)

    local cell = cachedSlots[key]
    if not cell then
        cell = {}
        cachedSlots[key] = cell
    end
    local placement = cell[placementKey]
    if not placement then
        placement = {}
        cell[placementKey] = placement
    end
    local owner = placement[index]
    if owner ~= nil and owner ~= npcId then return false end
    placement[index] = npcId

    local byNpc = cachedSlotsByNpc[npcId]
    if not byNpc then
        byNpc = {}
        cachedSlotsByNpc[npcId] = byNpc
    end
    local npcCell = byNpc[key]
    if not npcCell then
        npcCell = {}
        byNpc[key] = npcCell
    end
    local npcPlacement = npcCell[placementKey]
    if not npcPlacement then
        npcPlacement = {}
        npcCell[placementKey] = npcPlacement
    end
    npcPlacement[index] = true
    return true
end


function OccupancyTracker.cachedSlotOwner(destCellName, placementKey, slotIndex)
    local key = cachedCellKey(destCellName)
    if not key or placementKey == nil then return nil end
    local index = tonumber(slotIndex)
    if not index then return nil end
    local placement = cachedSlots[key] and cachedSlots[key][tostring(placementKey)]
    if not placement then return nil end
    return placement[index]
end





function OccupancyTracker.release(destCellName, npcId)
    local key   = cellKey(destCellName)
    local entry = reservations[key]

    if entry and entry[npcId] then
        entry[npcId] = nil
        entry.count  = entry.count - 1


        if entry.count <= 0 then
            reservations[key] = nil
        end
    end

    releaseCachedSlotsForNpc(npcId, cachedCellKey(destCellName))
end







function OccupancyTracker.pruneAgainstSchedules(currentTargetByNpcId, sameCellIdentity)
    local released = 0
    for cellName, entry in pairs(reservations) do
        for npcId, slot in pairs(entry) do
            if npcId ~= "count" and npcId ~= "nextSlot" and type(slot) == "number" then
                local target = currentTargetByNpcId[npcId]
                if target ~= nil then
                    if target == false or not sameCellIdentity(target, cellName) then
                        entry[npcId] = nil
                        entry.count = entry.count - 1
                        releaseCachedSlotsForNpc(npcId, cachedCellKey(cellName))
                        released = released + 1
                    end
                end
            end
        end
        if entry.count <= 0 then
            reservations[cellName] = nil
        end
    end
    return released
end


function OccupancyTracker.count(destCellName)    local key   = cellKey(destCellName)
    local entry = reservations[key]
    if not entry then return 0 end
    return entry.count
end





















function OccupancyTracker.getGridSlot(destCellName, doorInsidePos, doorInsideRot, index, spacing, forwardStep)
    spacing = spacing or config.GRID_SPACING
    forwardStep = forwardStep or spacing

    local localY   = util.vector3(0, 1, 0)
    local forward  = doorInsideRot * localY

    local fLen = forward:length()
    if fLen > 0 then
        forward = forward / fLen
    else
        forward = util.vector3(0, 1, 0)
    end


    local worldUp = util.vector3(0, 0, 1)
    local right   = util.vector3(
        forward.y * worldUp.z - forward.z * worldUp.y,
        forward.z * worldUp.x - forward.x * worldUp.z,
        forward.x * worldUp.y - forward.y * worldUp.x
    )
    local rLen = right:length()
    if rLen > 0 then
        right = right / rLen
    else
        right = util.vector3(1, 0, 0)
    end



    local LATERAL_ORDER = { 0, -1, 1 }
    local idx = index - 1
    local col = LATERAL_ORDER[(idx % 3) + 1]
    local row = math.floor(idx / 3)


    local colOffset = right   * (col * spacing)
    local rowOffset = forward * (row * spacing)
    local doorStep  = forward * forwardStep

    return doorInsidePos + doorStep + rowOffset + colOffset
end


function OccupancyTracker.releaseAll(destCellName)
    local key = cellKey(destCellName)
    reservations[key] = nil
    releaseCachedSlotsForCell(cachedCellKey(destCellName))
end



function OccupancyTracker.releaseNpc(npcId)
    for key, entry in pairs(reservations) do
        if entry[npcId] then
            entry[npcId] = nil
            entry.count  = entry.count - 1
            if entry.count <= 0 then
                reservations[key] = nil
            end
        end
    end
    releaseCachedSlotsForNpc(npcId, nil)
end




function OccupancyTracker.resetRuntimeState()
    reservations = {}
    cachedSlots = {}
    cachedSlotsByNpc = {}
end

return OccupancyTracker
