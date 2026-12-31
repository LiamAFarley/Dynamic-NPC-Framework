








local core = require('openmw.core')
local types = require('openmw.types')
local util = require('openmw.util')
local world = require('openmw.world')
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Reservations = require("scripts.ProceduralChatter.Sequences.SequenceReservationRegistry")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local PropAlignment = require("scripts.ProceduralChatter.Shared.PropAlignment")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")
local ObjectFacts = require("scripts.ProceduralChatter.Shared.ObjectFacts")
local FrameTiming = require('scripts.ProceduralChatter.Shared.FrameTiming')
local ItemSearch = require("scripts.ProceduralChatter.Shared.ItemSearch")

local TargetResolver = {}

local modelOf = ObjectFacts.modelOf
local itemRecord = ObjectFacts.itemRecord

local function typeMatches(selector, obj)
    local wanted = selector.type
    if wanted == nil then return true end
    if type(wanted) == "string" then wanted = { wanted } end
    for _, name in ipairs(wanted) do
        local api = types[tostring(name)]
        if api and api.objectIsInstance(obj) then
            return true
        end
    end
    return false
end

local function factsTypeMatches(wanted, facts)
    if type(wanted) == "string" then wanted = { wanted } end
    for _, name in ipairs(wanted) do
        if ObjectFacts.isType(facts, tostring(name)) then return true end
    end
    return false
end


local function subtypeMatches(wanted, facts)
    local value, apiName = ObjectFacts.itemType(facts)
    local api = apiName and types[apiName]
    if not (api and api.TYPE and value ~= nil) then return false end
    if type(wanted) == "string" then wanted = { wanted } end
    for _, name in ipairs(wanted) do
        if api.TYPE[name] == value then return true end
    end
    return false
end

local function listMatches(value, actual)
    if value == nil then return true end
    if type(value) == "string" then value = { value } end
    local lower = string.lower(tostring(actual or ""))
    for _, v in ipairs(value) do
        if string.lower(tostring(v)) == lower then return true end
    end
    return false
end

local function modelTextMatches(value, actual, mode)
    if value == nil then return true end
    if type(value) == "string" then value = { value } end
    local hay = string.lower(tostring(actual or ""))
    for _, v in ipairs(value) do
        local needle = string.lower(tostring(v))
        if mode == "prefix" then
            if needle ~= "" and hay:sub(1, #needle) == needle then return true end
        else
            if needle ~= "" and hay:find(needle, 1, true) then return true end
        end
    end
    return false
end

local function formIdMatches(selector, obj)
    local wanted = selector.formId or selector.formIds
    if wanted == nil then return true end
    if type(wanted) == "string" then wanted = { wanted } end
    local id = tostring(obj.id)
    for _, v in ipairs(wanted) do
        if tostring(v) == id then return true end
    end
    return false
end




local function nearAny(list, p)
    for _, e in ipairs(list) do
        local dx, dy, dz = p.x - (tonumber(e.x) or 0), p.y - (tonumber(e.y) or 0), p.z - (tonumber(e.z) or 0)
        local r = tonumber(e.radius) or 8
        if dx * dx + dy * dy + dz * dz <= r * r then return true end
    end
    return false
end



local function notExcluded(selector, obj)
    local p = obj.position
    local ex = selector.excludeNear
    if type(ex) == "table" and nearAny(ex, p) then return false end
    local inc = selector.includeNear
    if type(inc) == "table" and #inc > 0 and not nearAny(inc, p) then return false end
    return true
end

local function tagMatches(selector, obj)
    local wanted = selector.tag or selector.tags
    if wanted == nil then return true end
    if type(wanted) == "string" then wanted = { wanted } end
    local recordId = string.lower(tostring(obj.recordId or ""))
    local tags = ProfileDataLoader.getTags() or {}
    for _, tag in ipairs(wanted) do
        local tagName = string.lower(tostring(tag))
        if tagName == recordId then return true end
        local entry = tags[tagName]
        if entry then
            for _, id in ipairs(entry.recordIds or {}) do
                if string.lower(tostring(id)) == recordId then return true end
            end
        end
    end
    return false
end

local function contextFor(actor)
    local cell = actor and actor.cell or nil


    local ctx = {
        actor = actor,
        actorRecordId = actor and string.lower(tostring(actor.recordId or "")) or nil,
        cell = cell,
        cellName = cell and cell.name or "",
    }
    if cell and cell.isExterior ~= nil then
        ctx.isExterior = cell.isExterior
        ctx.gridX = cell.gridX
        ctx.gridY = cell.gridY
    end
    return ctx
end

local function objectYaw(obj)
    local fwd = obj.rotation * util.vector3(0, 1, 0)
    return math.atan2(fwd.x, fwd.y)
end

local function offsetVector(offset)
    if type(offset) ~= "table" then return nil end
    if offset.x ~= nil then
        return util.vector3(tonumber(offset.x) or 0, tonumber(offset.y) or 0, tonumber(offset.z) or 0)
    end
    if offset[1] ~= nil then
        return util.vector3(tonumber(offset[1]) or 0, tonumber(offset[2]) or 0, tonumber(offset[3]) or 0)
    end
    return nil
end

local function slotPoint(obj, slot)
    slot = slot or {}
    local pos
    local offset = offsetVector(slot.offset or slot.position)
    if offset then
        if slot.localSpace == false then
            pos = obj.position + offset
        else
            pos = obj.position + (obj.rotation * offset)
        end
    else
        pos = obj.position
    end
    local yaw
    if slot.yawFromObject then
        local delta = obj.position - pos
        yaw = math.atan2(delta.x, delta.y)
    elseif slot.yawOffset ~= nil then
        yaw = objectYaw(obj) + (tonumber(slot.yawOffset) or 0)
    elseif slot.yaw ~= nil then
        yaw = tonumber(slot.yaw)
    else
        yaw = objectYaw(obj)
    end
    local reachScale = tonumber(slot.reachScale)
    return {
        x = pos.x, y = pos.y, z = pos.z,
        yaw = yaw,
        posture = slot.posture,
        lerpSeconds = tonumber(slot.lerpSeconds),
        reachScale = reachScale,
        anchorX = reachScale and obj.position.x or nil,
        anchorY = reachScale and obj.position.y or nil,
    }
end

local function nearestSide(obj, sides, fromPos)
    local best, bestDist = sides[1], math.huge
    for _, side in ipairs(sides) do
        local p = slotPoint(obj, side.approach or side.pose)
        local d = (util.vector3(p.x, p.y, p.z) - fromPos):length()
        if d < bestDist then best, bestDist = side, d end
    end
    return best
end

local function buildDescriptor(targetId, obj, slots, slotSetName, selector, capacity)
    local resolvedSlots = {}
    for slotName, slotSpec in pairs(slots) do
        resolvedSlots[slotName] = slotPoint(obj, slotSpec)
    end
    return {
        targetId = targetId,
        objectId = tostring(obj.id),
        recordId = tostring(obj.recordId or ""),
        cellName = obj.cell and obj.cell.name or "",
        slotSetName = slotSetName,
        selector = selector,
        capacity = capacity,
        slots = resolvedSlots,
        resolvedAt = core.getSimulationTime(),
    }
end



local function cellIdentity(cell)
    if not cell then return nil end
    if cell.isExterior == true then
        return string.format("Exterior: %d, %d", cell.gridX or 0, cell.gridY or 0)
    end
    return tostring(cell.name or "")
end




local function pointReservationId(explicitId, cell, point)
    if type(explicitId) == "string" and explicitId ~= "" then return explicitId end
    local identity = cellIdentity(cell)
    if not identity or not point then return nil end
    return string.format("point:%s:%.3f:%.3f:%.3f", string.lower(identity),
        tonumber(point.x) or 0, tonumber(point.y) or 0, tonumber(point.z) or 0)
end

local function claimDescriptor(run, descriptor)
    local ids = descriptor.reservationIds
    if type(ids) ~= "table" then
        ids = descriptor.reservationId and { descriptor.reservationId } or {}
    end
    if #ids == 0 then return false end
    local claims = Reservations.readSnapshot()
    for _, id in ipairs(ids) do
        if not Reservations.canClaimIn(claims, id, run.runId, 1) then
            return false
        end
    end
    local newlyClaimed = {}
    for _, id in ipairs(ids) do
        if not Reservations.claim(id, run.runId, 1) then
            for _, claimedId in ipairs(newlyClaimed) do
                Reservations.release(claimedId, run.runId)
            end
            return false
        end
        local prior = claims[tostring(id)]
        if not (prior and prior.runs and prior.runs[run.runId]) then
            newlyClaimed[#newlyClaimed + 1] = id
        end
    end
    return true
end

local function sameCell(a, b)
    if not a or not b then return false end
    local ia, ib = cellIdentity(a.cell), cellIdentity(b.cell)
    if not ia or not ib then return false end
    return string.lower(ia) == string.lower(ib)
end

local function actorFor(npcId)
    return Utils.resolveActorHandle(nil, npcId)
end

local PLACED_TOLERANCE = 48











local function keyMatchesFacts(key, facts, hideModel, recordOnly)
    local model = not hideModel and facts.model or nil
    if type(key) == "string" then
        local needle = string.lower(key):gsub("%*", "")
        if needle == "" then return false end
        if string.lower(tostring(facts.recordId or "")):find(needle, 1, true) then return true end
        if model and string.lower(tostring(model)):find(needle, 1, true) then return true end
        return false
    end
    if type(key) ~= "table" then return false end
    local constrained = false
    if key.recordId ~= nil then
        constrained = true
        if not listMatches(key.recordId, facts.recordId) then return false end
    end
    if key.placedAt ~= nil and not recordOnly then
        local at, pos = key.placedAt, ObjectFacts.position(facts)
        local dx, dy, dz = pos.x - at.x, pos.y - at.y, pos.z - at.z
        local tolerance = tonumber(key.placedTolerance) or PLACED_TOLERANCE
        if dx * dx + dy * dy + dz * dz > tolerance * tolerance then return false end
    end
    if key.formId ~= nil then
        constrained = true
        if not recordOnly and not formIdMatches({ formId = key.formId }, facts) then return false end
    end
    if key.model ~= nil then
        constrained = true
        if type(model) ~= "string" then return false end
        local wanted = type(key.model) == "string" and { key.model } or key.model
        local mesh = PropAlignment.meshKey(model)
        local matched = false
        for _, candidate in ipairs(wanted) do
            if PropAlignment.meshKey(candidate) == mesh then matched = true break end
        end
        if not matched then return false end
    end
    if key.modelContains ~= nil then
        constrained = true
        if not modelTextMatches(key.modelContains, model, "contains") then return false end
    end
    if key.modelPrefix ~= nil then
        constrained = true
        if not modelTextMatches(key.modelPrefix, model, "prefix") then return false end
    end
    if key.type ~= nil then
        constrained = true
        if not factsTypeMatches(key.type, facts) then return false end
    end
    if key.subtype ~= nil then
        constrained = true
        if not subtypeMatches(key.subtype, facts) then return false end
    end
    if key.scroll ~= nil then
        constrained = true
        local isScroll = ObjectFacts.isScroll(facts)
        if isScroll == nil or isScroll ~= key.scroll then return false end
    end
    if key.recordContains ~= nil then
        constrained = true
        if not modelTextMatches(key.recordContains, facts.recordId, "contains") then return false end
    end
    if key.recordExcludes ~= nil and modelTextMatches(key.recordExcludes, facts.recordId, "contains") then
        return false
    end
    if key.modelExcludes ~= nil and modelTextMatches(key.modelExcludes, model, "contains") then
        return false
    end
    if key.scriptContains ~= nil or key.excludeScripts ~= nil then
        local script = ObjectFacts.script(facts)
        if key.scriptContains ~= nil then
            constrained = true
            if not modelTextMatches(key.scriptContains, script, "contains") then return false end
        end
        if key.excludeScripts ~= nil and script ~= nil and listMatches(key.excludeScripts, script) then
            return false
        end
    end
    return constrained
end


local keysByRecord = setmetatable({}, { __mode = "k" })



local function matchingKey(keys, obj, model)
    local facts = ObjectFacts.live(obj, model)
    local byRecord = keysByRecord[keys]
    if not byRecord then
        byRecord = {}
        keysByRecord[keys] = byRecord
    end
    local candidates = byRecord[facts.recordId]
    if not candidates then
        candidates = {}
        for _, key in ipairs(keys) do
            if keyMatchesFacts(key, facts, false, true) then candidates[#candidates + 1] = key end
        end
        byRecord[facts.recordId] = candidates
    end
    for _, key in ipairs(candidates) do
        if keyMatchesFacts(key, facts) then return key end
    end
    return nil
end





local function roomObjects(cell, prefilter, items, caller)
    local tr = FrameTiming.mark()
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell, caller)
    local out = {}
    if view then
        for _, entry in ipairs(RoomView.matching(view, prefilter)) do
            local obj = RoomView.resolve(view, entry, true)
            if obj then out[#out + 1] = obj end
        end
    end
    tr = FrameTiming.part("objects.room", tr)
    for _, obj in ipairs(ItemSearch.find(cell, items, caller)) do out[#out + 1] = obj end
    FrameTiming.part("objects.items", tr)
    return out
end


local prefilters = setmetatable({}, { __mode = "k" })
local function keysPrefilter(keys)
    local f = prefilters[keys]
    if not f then
        f = function(facts)
            for _, key in ipairs(keys) do
                if keyMatchesFacts(key, facts, false, true) then return true end
            end
            return false
        end
        prefilters[keys] = f
    end
    return f
end


local function itemTypesForSelector(selector, recordIds)
    return ItemSearch.typesFor({ type = selector.type, recordId = selector.recordId or recordIds })
end



local prefiltersWithIds = setmetatable({}, { __mode = "k" })

local NO_SELECTOR = {}



local function selectorPrefilter(selector, recordIds)
    local cache, key = prefilters, selector
    if recordIds ~= nil then
        cache = prefiltersWithIds[selector]
        if not cache then
            cache = setmetatable({}, { __mode = "k" })
            prefiltersWithIds[selector] = cache
        end
        key = recordIds
    end
    local f = cache[key]
    if not f then
        f = function(facts)
            return (selector.type == nil or factsTypeMatches(selector.type, facts))
                and listMatches(selector.recordId, facts.recordId)
                and listMatches(recordIds, facts.recordId)
        end
        cache[key] = f
    end
    return f
end

local function keyAuthoredPoint(key)
    if type(key) ~= "table" or type(key.position) ~= "table" then return nil end
    local p = key.position
    local x, y, z = tonumber(p.x), tonumber(p.y), tonumber(p.z)
    if not (x and y and z) then return nil end
    return { x = x, y = y, z = z, yaw = tonumber(key.yaw), snapToNavmesh = true,
        reservationId = type(key.reservationId) == "string" and key.reservationId or nil }
end


local itemTypesByKeys = setmetatable({}, { __mode = "k" })
local function itemTypesForKeys(keys)
    local known = itemTypesByKeys[keys]
    if known == nil then
        local set = nil
        for _, key in ipairs(keys) do
            if not keyAuthoredPoint(key) then set = ItemSearch.union(set, ItemSearch.typesFor(key)) end
        end
        known = set or false
        itemTypesByKeys[keys] = known
    end
    return known or nil
end



local function scaledStand(obj, stand)
    local offset = offsetVector(stand.offset)
    if not offset or (obj.scale or 1) == 1 then return stand end
    local copy = {}
    for k, v in pairs(stand) do copy[k] = v end

    copy.offset = { x = offset.x * obj.scale, y = offset.y * obj.scale, z = offset.z * obj.scale }
    return copy
end

local SERVICE_FOR_TYPE = { Weapon = "Weapon", Armor = "Armor", Clothing = "Clothing", Book = "Books",
    Ingredient = "Ingredients", Apparatus = "Apparatus", Lockpick = "Picks", Probe = "Probes", Miscellaneous = "Misc",
    Potion = "Potions", Repair = "RepairItem" }
local ENCHANTABLE = { Weapon = true, Armor = true, Clothing = true, Book = true }


local function trades(services, obj)
    local rec, _, name = itemRecord(obj)
    if not rec then return false end
    if services[SERVICE_FOR_TYPE[name]] then return true end
    return ENCHANTABLE[name] == true and services.MagicItems == true and rec.enchant ~= nil and rec.enchant ~= ""
end


local function sellersFor(run, forSale, anchorActor)
    local actors = {}
    if forSale.by then
        local participant = run.participants and run.participants[forSale.by]
        actors[1] = participant and actorFor(participant.npcId) or nil
    else
        for _, actor in ipairs(require("scripts.ProceduralChatter.Shared.ActorIndex").all()) do
            if actor ~= anchorActor then actors[#actors + 1] = actor end
        end
    end
    local sellers = {}
    for _, actor in ipairs(actors) do
        if Utils.isObjValid(actor) and types.NPC.objectIsInstance(actor) and sameCell(actor, anchorActor) then
            local services = types.NPC.record(actor).servicesOffered
            if services.Barter then
                sellers[#sellers + 1] = { id = string.lower(actor.recordId), services = services }
            end
        end
    end
    return sellers
end




local function forSaleCandidates(candidates, byId, sellers, forSale)
    if #sellers == 0 and forSale.widen ~= false then return candidates end
    local owned, traded = {}, {}
    for _, candidate in ipairs(candidates) do
        local obj = candidate.objectId and byId[candidate.objectId]
        local mine, sold = false, false
        for _, seller in ipairs(obj and sellers or {}) do
            if trades(seller.services, obj) then
                sold = true
                local owner = obj.owner.recordId
                if owner and string.lower(owner) == seller.id then mine = true end
            end
        end
        if mine then owned[#owned + 1] = candidate end
        if sold then traded[#traded + 1] = candidate end
    end
    if forSale.widen == false then return owned end
    return #owned >= (tonumber(forSale.minOwned) or 1) and owned or traded
end


local function ownedByCandidates(candidates, byId, run, role)
    local participant = run.participants and run.participants[role]
    local actor = participant and actorFor(participant.npcId)
    local ownerId = actor and string.lower(actor.recordId)
    local kept = {}
    for _, candidate in ipairs(candidates) do
        local obj = candidate.objectId and byId[candidate.objectId]
        local owner = obj and obj.owner.recordId
        if ownerId and owner and string.lower(owner) == ownerId then kept[#kept + 1] = candidate end
    end
    return kept
end


local function ownedCandidates(candidates, byId, run, targetDef, anchorActor)
    if targetDef.ownedBy then
        candidates = ownedByCandidates(candidates, byId, run, targetDef.ownedBy)
    end
    if targetDef.forSale then
        candidates = forSaleCandidates(candidates, byId, sellersFor(run, targetDef.forSale, anchorActor),
            targetDef.forSale)
    end
    return candidates
end

local STROLL_STEP = 96




local function stroll(candidates, from, limit)
    local left, out = {}, {}
    for i, candidate in ipairs(candidates) do left[i] = candidate end
    local at = from
    local function squared(a, b)
        local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
        return dx * dx + dy * dy + dz * dz
    end
    local function fresh(candidate)
        for _, seen in ipairs(out) do
            if squared(candidate, seen) < STROLL_STEP * STROLL_STEP then return false end
        end
        return true
    end
    while #left > 0 and #out < limit do
        local near, crowded = {}, {}
        for i, candidate in ipairs(left) do
            local list = fresh(candidate) and near or crowded
            local distance = squared(candidate, at)
            local slot = #list + 1
            while slot > 1 and distance < list[slot - 1].distance do slot = slot - 1 end
            if slot <= 3 then
                table.insert(list, slot, { index = i, distance = distance })
                list[4] = nil
            end
        end
        if #near == 0 then near = crowded end
        at = table.remove(left, near[math.random(#near)].index)
        out[#out + 1] = at
    end
    return out
end





local function inBrowseArea(pos, center, area)
    if type(area) ~= "table" then return true end
    if type(area.min) == "table" and type(area.max) == "table" then
        return pos.x >= area.min.x and pos.x <= area.max.x
            and pos.y >= area.min.y and pos.y <= area.max.y
            and pos.z >= area.min.z and pos.z <= area.max.z
    end
    local ref = type(area.position) == "table" and area.position or center
    local radius = tonumber(area.radius)
    if radius and ref then
        local dx, dy = pos.x - ref.x, pos.y - ref.y
        if math.sqrt(dx * dx + dy * dy) > radius then return false end
    end
    local zBand = tonumber(area.zBand)
    if zBand and ref and math.abs(pos.z - ref.z) > zBand then return false end
    return true
end

local SHOP_ROLES = { trader = true, publican = true }








local function browseAreaCenter(run, anchorActor)
    for _, roleName in ipairs({ "merchant", "publican", "trader", "shopkeeper" }) do
        local participant = run.participants and run.participants[roleName]
        local actor = participant and actorFor(participant.npcId)
        if actor and Utils.isObjValid(actor) and sameCell(actor, anchorActor) then
            return actor.position
        end
    end
    if not anchorActor then return nil end
    if anchorActor.cell.isExterior then return anchorActor.position end
    local best, bestDist = nil, math.huge
    for _, actor in ipairs(require("scripts.ProceduralChatter.Shared.ActorIndex").inCell(anchorActor.cell)) do
        if actor ~= anchorActor and types.NPC.objectIsInstance(actor) and sameCell(actor, anchorActor)
            and SHOP_ROLES[ServicePolicy.getServiceRole(actor)] then
            local d = (actor.position - anchorActor.position):length()
            if d < bestDist then best, bestDist = actor, d end
        end
    end
    return best and best.position or anchorActor.position
end




local function meshBounds(obj)
    local box = obj:getBoundingBox()
    local d = obj.rotation:inverse() * (box.center - obj.position)
    local s = obj.scale or 1
    local centre = { d.x / s, d.y / s, d.z / s }
    local yaw, pitch, roll = obj.rotation:getAnglesZYX()
    if math.abs(pitch) > 0.05 or math.abs(roll) > 0.05 then return centre, nil end
    local c, n = math.abs(math.cos(yaw)), math.abs(math.sin(yaw))
    local det = c * c - n * n
    if math.abs(det) < 0.3 then return centre, nil end
    local h = box.halfSize
    return centre, { (c * h.x - n * h.y) / det / s, (c * h.y - n * h.x) / det / s, h.z / s }
end


local function collectCandidates(targetDef, keys, area, center, cell)
    local stand = type(targetDef.stand) == "table" and targetDef.stand or nil
    local candidates = {}
    for _, key in ipairs(keys) do
        local point = keyAuthoredPoint(key)
        if point then
            point.reservationId = pointReservationId(point.reservationId, cell, point)
            candidates[#candidates + 1] = point
        end
    end
    local seen, byId = {}, {}
    for _, obj in ipairs(roomObjects(cell, keysPrefilter(keys), itemTypesForKeys(keys),
        "SequenceTargetResolver.keys")) do

        if obj:isValid() and obj.enabled ~= false then
            local model = modelOf(obj)
            local key = matchingKey(keys, obj, model)
            if key then
                local pos = obj.position
                local id = tostring(obj.id)
                if not seen[id] and inBrowseArea(pos, center, area) then
                    seen[id] = true
                    byId[id] = obj


                    local own = type(key) == "table" and key or nil
                    local stands = own and own.stands or { own and own.stand or stand or false }
                    for i, standSpec in ipairs(stands) do
                        local entry = {
                            x = pos.x, y = pos.y, z = pos.z,
                            standNear = true,
                            face = { x = pos.x, y = pos.y, z = pos.z },
                            objectId = id,
                            reservationId = own and stands == own.stands and (id .. "#" .. i) or id,
                            recordId = tostring(obj.recordId or ""),
                            model = model,
                            scale = obj.scale,
                            kind = type(key) == "table" and key.kind or nil,
                        }
                        if standSpec then

                            local p = slotPoint(obj, scaledStand(obj, standSpec))
                            local reach = tonumber(standSpec.reach) or 0
                            entry.x, entry.y, entry.z = p.x - math.sin(p.yaw) * reach, p.y - math.cos(p.yaw) * reach, p.z
                            entry.yaw = p.yaw
                            entry.lerpSeconds = p.lerpSeconds
                            entry.keepHeight = true
                            if type(standSpec.rise) == "table" then
                                entry.rise = { min = tonumber(standSpec.rise.min), max = tonumber(standSpec.rise.max) }
                            end
                            entry.maxShift = tonumber(standSpec.maxShift)
                        end
                        candidates[#candidates + 1] = entry
                    end
                end
            end
        end
    end
    return candidates, byId
end




local function buildBrowseQueue(run, targetDef, block, anchorActor, cell)
    local keys = block and block.keys or targetDef.keys
    local area = block and block.area or targetDef.area
    local visits = block and block.visits or targetDef.visits
    if type(keys) ~= "table" or #keys == 0 then return nil, "browse_keys_missing" end



    local minVisits = tonumber(visits and visits.min) or 1
    local maxVisits = tonumber(visits and visits.max) or minVisits
    if maxVisits < minVisits then maxVisits = minVisits end
    local center = browseAreaCenter(run, anchorActor) or anchorActor.position
    local candidates, byId = collectCandidates(targetDef, keys, area, center, cell)
    candidates = ownedCandidates(candidates, byId, run, targetDef, anchorActor)
    if #candidates == 0 then return nil, "no_candidate" end
    local count = math.random(minVisits, maxVisits)
    if count > #candidates then count = #candidates end
    if targetDef.order == "stroll" then

        candidates = stroll(candidates, anchorActor.position, count + 6)
    else
        for i = #candidates, 2, -1 do
            local j = math.random(i)
            candidates[i], candidates[j] = candidates[j], candidates[i]
        end
    end
    local queue = {}
    local claims = targetDef.reserve == true and Reservations.readSnapshot() or nil
    for _, candidate in ipairs(candidates) do
        if #queue >= count then break end
        local reservationId = candidate.reservationId
        if not claims then
            queue[#queue + 1] = candidate
        elseif reservationId and Reservations.canClaimIn(claims, reservationId, run.runId, 1)
            and Reservations.claim(reservationId, run.runId, 1) then
            queue[#queue + 1] = candidate
        end
    end
    if #queue == 0 then return nil, "reservation_full" end
    for _, entry in ipairs(queue) do
        local obj = entry.objectId and byId[entry.objectId]
        if obj then
            entry.centre, entry.size = meshBounds(obj)
            entry.itemType = select(3, itemRecord(obj))
        end
    end
    return queue
end



local function hasKeyedCandidate(targetDef, actor, relinquishing)
    local cell = actor.cell
    local claims = targetDef.reserve == true and Reservations.readSnapshot() or nil
    local function free(reservationId)
        return not claims or Reservations.canClaimIn(claims, reservationId, nil, 1, relinquishing)
    end
    for _, key in ipairs(targetDef.keys) do
        local point = keyAuthoredPoint(key)
        if point and free(pointReservationId(point.reservationId, cell, point)) then return true end
    end
    for _, obj in ipairs(roomObjects(cell, keysPrefilter(targetDef.keys), itemTypesForKeys(targetDef.keys),
        "SequenceTargetResolver.keys")) do
        if obj:isValid() then
            local model = modelOf(obj)
            local key = matchingKey(targetDef.keys, obj, model)
            if key and inBrowseArea(obj.position, actor.position, targetDef.area) then
                local id = tostring(obj.id)
                if type(key) ~= "table" or type(key.stands) ~= "table" then
                    if free(id) then return true end
                else
                    for i in ipairs(key.stands) do
                        if free(id .. "#" .. i) then return true end
                    end
                end
            end
        end
    end
    return false
end

local function advanceBrowseQueue(descriptor)
    local queue = descriptor.queue or {}
    local index = (tonumber(descriptor.queueIndex) or 0) + 1
    if index > #queue then return nil, "visits_exhausted" end
    descriptor.queueIndex = index
    descriptor.slots = { next = queue[index], approach = queue[index], pose = queue[index] }
    descriptor.objectId = queue[index].objectId
    descriptor.model = queue[index].model
    descriptor.scale = queue[index].scale
    descriptor.centre = queue[index].centre
    descriptor.size = queue[index].size
    descriptor.itemType = queue[index].itemType
    descriptor.kind = queue[index].kind
    return descriptor
end















local function bindingSpecFor(targetDef, anchorActor)
    local ref = targetDef.binding
    if type(ref) == "table" then return ref end
    if type(ref) ~= "string" or ref == "" then return nil, "binding_reference" end
    local blocks = ProfileResolver.getBindings(contextFor(anchorActor))
    local spec = blocks[string.lower(ref)] or blocks[ref]
    if not spec then return nil, "binding_not_found:" .. tostring(ref) end
    return spec
end

local function bindingOwner(spec, run, targetId)
    local owner = spec.owner
    if type(owner) == "table" and type(owner.type) == "string" and owner.id ~= nil then
        return owner.type, tostring(owner.id)
    end


    return "sequence", tostring(run.definitionId or run.runId) .. ":" .. tostring(targetId)
end




local function bindingObjectMatches(spec, selector, obj, model, opts)
    if typeMatches(selector, obj)
        and formIdMatches(selector, obj)
        and notExcluded(selector, obj)
        and listMatches(selector.recordId, obj.recordId)
        and listMatches(spec.recordId, obj.recordId)
    then
        if selector.model ~= nil or selector.modelPrefix ~= nil or selector.modelContains ~= nil
            or spec.model ~= nil then
            model = model or modelOf(obj)
        end
        if not (listMatches(selector.model, model)
            and modelTextMatches(selector.modelPrefix, model, "prefix")
            and modelTextMatches(selector.modelContains, model, "contains")
            and listMatches(spec.model, model)
            and tagMatches(selector, obj)) then
            return false
        end
    else
        return false
    end
    if spec.yaw ~= nil then
        local want = tonumber(spec.yaw)
        if not want then return false end
        local delta = math.abs(util.normalizeAngle(objectYaw(obj) - want))
        if delta > (tonumber(spec.yawTolerance) or 0.15) then return false end
    end
    if opts.area ~= nil and not inBrowseArea(obj.position, opts.center, opts.area) then
        return false
    end
    local maxDistance = tonumber(selector.maxDistance)
    if maxDistance ~= nil and opts.anchorPos then
        local d = (obj.position - opts.anchorPos):length()
        if d > maxDistance then return false end
    end
    return true
end


local function plainPoint(value)
    if type(value) ~= "table" then return nil end
    local x = tonumber(value.x or value[1])
    local y = tonumber(value.y or value[2])
    local z = tonumber(value.z or value[3])
    if not (x and y and z) then return nil end
    return { x = x, y = y, z = z }
end



local function findBindingObject(spec, anchorActor)
    local cell = anchorActor and anchorActor.cell
    if not cell then return nil, "no_cell" end
    local anchorPos = anchorActor.position
    local area = spec.area
    local center = anchorPos
    if type(area) == "table" and type(area.position) == "table" then
        center = plainPoint(area.position) or anchorPos
    end
    local selector = type(spec.selector) == "table" and spec.selector or NO_SELECTOR
    local best, bestDist
    for _, obj in ipairs(roomObjects(cell, selectorPrefilter(selector, spec.recordId),
        itemTypesForSelector(selector, spec.recordId), "SequenceTargetResolver.binding")) do
        if obj:isValid() then
            if bindingObjectMatches(spec, selector, obj, nil, {
                area = area, center = center, anchorPos = anchorPos,
            }) then
                local d = (obj.position - anchorPos):length()
                if not bestDist or d < bestDist then best, bestDist = obj, d end
            end
        end
    end
    if not best then return nil, "no_candidate" end
    return best
end





local function bindingSlots(placement, anchorActor, posture)
    local finalPos = placement.final and placement.final.position or placement.position
    if not (type(finalPos) == "table") then return nil, "missing_final_position" end
    local yaw = placement.final and tonumber(placement.final.yaw) or tonumber(placement.yaw)
    if yaw == nil then return nil, "missing_yaw" end
    local best, bestScore
    for _, member in ipairs(placement.fan or {}) do
        local p = member.approachPos
        if type(p) == "table" then
            local dx = p.x - anchorActor.position.x
            local dy = p.y - anchorActor.position.y
            local dz = p.z - anchorActor.position.z
            local score = dx * dx + dy * dy + dz * dz
            if member.group == "fallback" then score = score + 1e9 end
            if not bestScore or score < bestScore then best, bestScore = p, score end
        end
    end
    local approach = best or finalPos
    return {
        approach = {
            x = approach.x, y = approach.y, z = approach.z,
            yaw = yaw, posture = posture, snapToNavmesh = true,
        },
        pose = {
            x = finalPos.x, y = finalPos.y, z = finalPos.z,
            yaw = yaw, posture = posture,
            animation = placement.final and placement.final.animationId or nil,
            lerpSeconds = tonumber(placement.final and placement.final.lerpSeconds),
        },
    }
end

local function bindingDescriptor(targetId, obj, placement, spec, slots, capacity)
    return {
        targetId = targetId,
        objectId = tostring(obj.id),
        recordId = tostring(obj.recordId or ""),
        cellName = obj.cell and obj.cell.name or "",
        selector = spec.selector,
        capacity = capacity,
        slots = slots,
        resolvedAt = core.getSimulationTime(),
        binding = {
            name = spec.name,
            owner = placement.bound and placement.bound.owner or spec.owner,
            purpose = placement.bound and placement.bound.purpose or spec.purpose,
            mode = placement.bound and placement.bound.mode or spec.mode,
            placementKey = placement.placementKey,
            candidateId = placement.candidateId,
        },
    }
end





local function resolveBindingTarget(run, def, targetDef, targetId, anchorActor, reserve)
    local spec, specErr = bindingSpecFor(targetDef, anchorActor)
    if not spec then return nil, specErr or "binding_unresolved", false end
    local mode = spec.mode or "preferred"
    local fallback = spec.fallback or (mode == "hard" and "fail_step" or "live")
    local hardFail = mode == "hard" and fallback == "fail_step"
    local function unavailable(reason)
        if mode == "hard" then
            PCLog.warn("[SequenceTargetResolver] HARD binding unavailable run=%s target=%s binding=%s "
                .. "reason=%s fallback=%s", tostring(run.runId), tostring(targetId),
                tostring(spec.name or targetDef.binding), tostring(reason), tostring(fallback))
        end
        return hardFail and true or false
    end

    local cell = anchorActor and anchorActor.cell
    if not cell then return nil, "no_cell", false end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if not cellKey then return nil, "no_cell_key", false end

    local purpose = spec.purpose or "target"
    local ownerType, ownerId = bindingOwner(spec, run, targetId)
    local sourceFingerprint = ProfileDataLoader.bindingSourceFingerprint(spec)



    local placement, status, reason = SpatialPlacementResolver.resolveBinding(
        ownerType, ownerId, cellKey, purpose, { sourceFingerprint = sourceFingerprint })

    local obj = nil
    if placement and (placement.kind == "seat" or placement.kind == "bed") then
        obj = world.getObjectByFormId("FormId:" .. tostring(placement.objectId))
        if not (obj and obj:isValid()) then
            placement, status, reason = nil, "miss", "object_not_loaded"
        end
    end

    if not placement then



        if purpose ~= "seat" and purpose ~= "bed" then
            local hard = unavailable(reason or specErr or "no_binding_row")
            return nil, "binding_unavailable:" .. tostring(reason or specErr or "no_binding_row"), hard
        end
        local liveObj, findErr = findBindingObject(spec, anchorActor)
        if not liveObj then
            local hard = unavailable(findErr)
            return nil, "binding_unavailable:" .. tostring(findErr), hard
        end
        local kind = purpose == "bed" and "bed" or "seat"
        local interaction = kind == "bed" and "sleep" or "sit"
        local rows, rowErr = SpatialBakeStore.findRowsForObject(kind, cellKey, liveObj.id,
            { slotIndex = tonumber(spec.slot) })
        if not rows then
            local hard = unavailable("no_baked_row:" .. tostring(rowErr))
            return nil, "binding_unavailable:no_baked_row", hard
        end
        local row = rows[1]
        local pointed = {
            kind = kind,
            cellKey = cellKey,
            objectId = tostring(liveObj.id),
            interaction = interaction,
            profileId = row.canonical.profileId,
            slotIndex = tonumber(row.canonical.slotIndex) or 1,
            targetHash = row.canonical.targetHash,
        }
        local stable = spec.stable
        if stable == nil then stable = (mode == "hard") end
        local written, putErr = SpatialBakeStore.putBinding(ownerType, ownerId, cellKey, purpose, {
            owner = { type = ownerType, id = ownerId },
            purpose = purpose,
            mode = mode,
            fallback = fallback,
            stable = stable,
            pointed = pointed,
            postPackage = spec.postPackage,
            sourceName = spec.name,
            sourceFingerprint = sourceFingerprint,
        })
        if not written then
            PCLog.warn("[SequenceTargetResolver] binding write failed run=%s target=%s binding=%s err=%s",
                tostring(run.runId), tostring(targetId), tostring(spec.name), tostring(putErr))
            return nil, "binding_write_failed:" .. tostring(putErr), hardFail
        end
        placement, status, reason = SpatialPlacementResolver.resolveBinding(
            ownerType, ownerId, cellKey, purpose, { sourceFingerprint = sourceFingerprint })
        if placement then obj = liveObj end
    end

    if not placement then
        local hard = unavailable(reason or status)
        return nil, "binding_unavailable:" .. tostring(reason or status), hard
    end
    if placement.kind ~= "seat" and placement.kind ~= "bed" then
        local hard = unavailable("pointed_kind:" .. tostring(placement.kind))
        return nil, "binding_unavailable:pointed_kind", hard
    end
    if not (obj and obj:isValid()) then
        local hard = unavailable("object_not_loaded")
        return nil, "binding_unavailable:object_not_loaded", hard
    end

    local posture = placement.kind == "seat" and "sit" or nil
    local slots, slotErr = bindingSlots(placement, anchorActor, posture)
    if not slots then
        local hard = unavailable(slotErr)
        return nil, "binding_unavailable:" .. tostring(slotErr), hard
    end

    local descriptor = bindingDescriptor(targetId, obj, placement, spec, slots,
        tonumber(targetDef.capacity) or tonumber(spec.capacity) or 1)


    if reserve and not Reservations.canClaimIn(Reservations.readSnapshot(), obj.id, run.runId,
        descriptor.capacity) then
        local hard = unavailable("reservation_full")
        return nil, "binding_unavailable:reservation_full", hard
    end
    if reserve and not Reservations.claim(obj.id, run.runId, descriptor.capacity) then
        local hard = unavailable("reservation_race")
        return nil, "binding_unavailable:reservation_race", hard
    end
    PCLog.info("[SequenceTargetResolver] binding hit run=%s target=%s binding=%s object=%s key=%s",
        tostring(run.runId), tostring(targetId), tostring(spec.name or "inline"),
        tostring(obj.id), tostring(placement.placementKey))
    return descriptor
end



function TargetResolver.resolve(run, def, targetId, anchorActor, reserveOnly)
    local targetDef = def.targets and def.targets[targetId]
    if type(targetDef) ~= "table" then
        return nil, "unknown_target"
    end
    local override = run.trackTarget
    if override and override.pool and (not override.slot or override.slot == targetId) then
        local copy = {}
        for k, v in pairs(targetDef) do copy[k] = v end
        copy.selector = override.pool
        targetDef = copy
    end
    local reserve = targetDef.reserve ~= false



    if tostring(targetDef.source or "") == "routinePose" then
        local cached = run.targets and run.targets[targetId]
        if cached and cached.slots then
            if cached.cellKey and cached.cellKey ~= cellIdentity(anchorActor and anchorActor.cell) then
                return nil, "target_cell_changed"
            end
            cached.reservationId = cached.reservationId or pointReservationId(
                targetDef.reservationId or (run.routinePolicy and run.routinePolicy.reservationId),
                anchorActor and anchorActor.cell, cached.slots[targetDef.slot or "pose"])
            if reserve and not claimDescriptor(run, cached) then return nil, "reservation_full" end
            return cached
        end
        local authored = run.routinePolicy and run.routinePolicy.pose
        local p = type(authored) == "table" and authored.position or nil
        local x, y, z = p and tonumber(p.x), p and tonumber(p.y), p and tonumber(p.z)
        if not (x and y and z) then return nil, "routine_pose_missing" end
        local point = { x = x, y = y, z = z, yaw = tonumber(authored.yaw),
            posture = targetDef.posture or authored.posture,
            lerpSeconds = tonumber(targetDef.lerpSeconds) or tonumber(authored.lerpSeconds) }
        local slotName = targetDef.slot or "pose"
        local descriptor = {
            targetId = targetId,
            cellKey = cellIdentity(anchorActor and anchorActor.cell),
            cellName = anchorActor and anchorActor.cell and anchorActor.cell.name or "",
            capacity = 1,
            resolvedAt = core.getSimulationTime(),
            slots = { [slotName] = point,
                approach = { x = point.x, y = point.y, z = point.z, yaw = point.yaw, posture = point.posture } },
        }
        if reserve then
            descriptor.reservationId = pointReservationId(targetDef.reservationId
                or (run.routinePolicy and run.routinePolicy.reservationId),
                anchorActor and anchorActor.cell, point)
            if not claimDescriptor(run, descriptor) then return nil, "reservation_full" end
        end
        run.targets = run.targets or {}
        run.targets[targetId] = descriptor
        return descriptor
    end



    if tostring(targetDef.source or "") == "currentPosition" then
        local cached = run.targets and run.targets[targetId]
        if cached and cached.slots then
            if cached.cellKey and cached.cellKey ~= cellIdentity(anchorActor and anchorActor.cell) then
                return nil, "target_cell_changed"
            end
            if reserve and not claimDescriptor(run, cached) then return nil, "reservation_full" end
            return cached
        end
        if not anchorActor or not anchorActor.position then return nil, "actor_position_missing" end
        if targetDef.reserve == true then
            local reservationId = run.routinePolicy and run.routinePolicy.reservationId
            if type(reservationId) ~= "string" or reservationId == "" then
                return nil, "reservation_id_missing"
            end
            if not Reservations.claim(reservationId, run.runId, 1) then
                return nil, "reservation_full"
            end
        end
        local pos = anchorActor.position
        local rotation = anchorActor.rotation
        local yaw = nil
        if rotation then
            local fwd = rotation * util.vector3(0, 1, 0)
            yaw = math.atan2(fwd.x, fwd.y)
        end
        local point = { x = pos.x, y = pos.y, z = pos.z, yaw = yaw,
            posture = targetDef.posture, lerpSeconds = tonumber(targetDef.lerpSeconds) }
        local slotName = targetDef.slot or "pose"
        local descriptor = {
            targetId = targetId,
            cellKey = cellIdentity(anchorActor.cell),
            cellName = anchorActor.cell and anchorActor.cell.name or "",
            capacity = 1,
            resolvedAt = core.getSimulationTime(),
            slots = { [slotName] = point,
                approach = { x = point.x, y = point.y, z = point.z, yaw = yaw, posture = point.posture } },
        }
        if targetDef.reserve == true then
            descriptor.reservationId = run.routinePolicy and run.routinePolicy.reservationId
        end
        run.targets = run.targets or {}
        run.targets[targetId] = descriptor
        return descriptor
    end




    if tostring(targetDef.source or "") == "nativeOrigin" then
        local cached = run.targets and run.targets[targetId]
        if cached and cached.slots then return cached end


        local anchor = anchorActor
        if targetDef.role and run.participants and run.participants[targetDef.role] then
            local other = actorFor(run.participants[targetDef.role].npcId)
            if other and Utils.isObjValid(other) then anchor = other end
        end
        local NPCState = require("scripts.ProceduralChatter.State.NPCState")
        local homeCell, homePos, homeRot = NPCState.loadNativeOrigin(anchor)
        if not homePos then return nil, "native_home_unknown" end
        local yaw = 0
        if homeRot then
            local fwd = homeRot * util.vector3(0, 1, 0)
            yaw = math.atan2(fwd.x, fwd.y)
        end
        local slotName = targetDef.slot or "pose"
        local point = { x = homePos.x, y = homePos.y, z = homePos.z, yaw = yaw,
            posture = targetDef.posture, lerpSeconds = tonumber(targetDef.lerpSeconds) }
        local descriptor = {
            targetId = targetId,
            cellName = homeCell or (anchorActor and anchorActor.cell and anchorActor.cell.name) or "",
            capacity = 1,
            resolvedAt = core.getSimulationTime(),
            slots = {
                [slotName] = point,
                approach = { x = point.x, y = point.y, z = point.z, yaw = yaw, posture = point.posture },
            },
        }
        run.targets = run.targets or {}
        run.targets[targetId] = descriptor
        return descriptor
    end




    if type(targetDef.position) == "table" then
        local cached = run.targets and run.targets[targetId]
        if cached and cached.slots then
            if cached.cellKey and cached.cellKey ~= cellIdentity(anchorActor and anchorActor.cell) then
                return nil, "target_cell_changed"
            end
            cached.reservationId = cached.reservationId or pointReservationId(targetDef.reservationId,
                anchorActor and anchorActor.cell, cached.slots[targetDef.slot or "pose"])
            if reserve and not claimDescriptor(run, cached) then return nil, "reservation_full" end
            return cached
        end
        local p = targetDef.position
        local slotName = targetDef.slot or "pose"
        local pointYaw = tonumber(targetDef.yaw)
        local point = {
            x = tonumber(p.x) or 0, y = tonumber(p.y) or 0, z = tonumber(p.z) or 0,
            yaw = pointYaw,
            posture = targetDef.posture,
            lerpSeconds = tonumber(targetDef.lerpSeconds),
        }
        local descriptor = {
            targetId = targetId,
            cellKey = cellIdentity(anchorActor and anchorActor.cell),
            cellName = anchorActor and anchorActor.cell and anchorActor.cell.name or "",
            capacity = 1,
            resolvedAt = core.getSimulationTime(),
            slots = {
                [slotName] = point,
                approach = { x = point.x, y = point.y, z = point.z, yaw = pointYaw, posture = point.posture },
            },
        }
        if reserve then
            descriptor.reservationId = pointReservationId(targetDef.reservationId,
                anchorActor and anchorActor.cell, point)
            if not claimDescriptor(run, descriptor) then return nil, "reservation_full" end
        end
        run.targets = run.targets or {}
        run.targets[targetId] = descriptor
        return descriptor
    end




    local browseProfile = type(targetDef.profile) == "string" and targetDef.profile or nil
    local definitionKeys = type(targetDef.keys) == "table" and targetDef.keys or nil
    local definitionVisits = type(targetDef.visits) == "table" and targetDef.visits or nil
    if browseProfile or definitionKeys or definitionVisits then
        local block = nil
        if browseProfile then
            local blocks = ProfileResolver.getBrowseTargets(contextFor(anchorActor))
            block = blocks[string.lower(browseProfile)] or blocks[browseProfile]
        end
        local cached = run.targets and run.targets[targetId]
        if cached and cached.queue then
            if cached.cellKey == cellIdentity(anchorActor and anchorActor.cell) then
                if targetDef.reserve == true and not cached.reservationIds then
                    cached.reservationIds = {}
                    for _, entry in ipairs(cached.queue) do
                        entry.reservationId = pointReservationId(entry.reservationId,
                            anchorActor.cell, entry)
                        cached.reservationIds[#cached.reservationIds + 1] = entry.reservationId
                    end
                end
                if targetDef.reserve == true and not claimDescriptor(run, cached) then
                    return nil, "reservation_full"
                end
                if reserveOnly then return cached end
                local descriptor, advancingErr = advanceBrowseQueue(cached)
                if not descriptor then return nil, advancingErr end
                Utils.log("[SequenceTargetResolver] browse run=%s target=%s next=%d/%d object=%s",
                    tostring(run.runId), tostring(targetId), descriptor.queueIndex, #(descriptor.queue or {}),
                    tostring(descriptor.objectId))
                return descriptor
            end
            run.targets[targetId] = nil
        end
        if not block and not (definitionKeys or definitionVisits) then
            return nil, "browse_block_missing:" .. tostring(browseProfile)
        end
        local cell = anchorActor and anchorActor.cell
        if not cell then return nil, "no_cell" end
        local queue, queueErr = buildBrowseQueue(run, targetDef, block, anchorActor, cell)
        if not queue then return nil, queueErr end
        local descriptor = {
            targetId = targetId,
            cellKey = cellIdentity(cell),
            cellName = cell.name or "",
            profile = browseProfile,
            queue = queue,
            queueIndex = 0,
            reservationIds = targetDef.reserve == true and {} or nil,
            resolvedAt = core.getSimulationTime(),
        }
        if descriptor.reservationIds then
            for _, entry in ipairs(queue) do
                descriptor.reservationIds[#descriptor.reservationIds + 1] = entry.reservationId
            end
        end
        run.targets = run.targets or {}
        run.targets[targetId] = descriptor
        Utils.log("[SequenceTargetResolver] browse run=%s target=%s queued=%d profile=%s object=%s",
            tostring(run.runId), tostring(targetId), #queue, tostring(browseProfile or "definition"),
            tostring(queue[1].objectId))
        if reserveOnly then return descriptor end
        return advanceBrowseQueue(descriptor)
    end

    local cached = run.targets and run.targets[targetId]
    if cached and cached.objectId then
        local obj = world.getObjectByFormId("FormId:" .. tostring(cached.objectId))
        if obj and obj:isValid() and sameCell(obj, anchorActor)
            and (not reserve or Reservations.claim(cached.objectId, run.runId, cached.capacity)) then
            return cached
        end
        run.targets[targetId] = nil
    end












    if targetDef.binding ~= nil then
        local descriptor, bindErr, hard = resolveBindingTarget(run, def, targetDef, targetId,
            anchorActor, reserve)
        if descriptor then return descriptor end
        if hard then return nil, bindErr end
        local hasLiveSelector = type(targetDef.selector) == "table"
            or type(targetDef.selector) == "string"
            or type(targetDef.profile) == "string"
        if not hasLiveSelector then return nil, bindErr end
        PCLog.info("[SequenceTargetResolver] binding fell through to live selector run=%s target=%s reason=%s",
            tostring(run.runId), tostring(targetId), tostring(bindErr))
    end

    local selector = targetDef.selector
    local slots = targetDef.slots
    local capacity = tonumber(targetDef.capacity) or 1
    local slotSetName = nil
    if type(selector) == "string" then
        slotSetName = selector
        local sets = ProfileResolver.getInteractionSlots(contextFor(anchorActor))
        local set = sets[string.lower(tostring(selector))] or sets[selector]
        if not set then
            return nil, "slot_set_not_found:" .. tostring(selector)
        end
        selector = set.selector
        slots = slots or set.slots
        capacity = tonumber(set.capacity) or capacity
    end
    if type(selector) ~= "table" then return nil, "missing_selector" end
    local sides = type(targetDef.sides) == "table" and #targetDef.sides > 0 and targetDef.sides or nil
    if type(slots) ~= "table" and not sides then return nil, "missing_slots" end
    local cell = anchorActor and anchorActor.cell
    if not cell then return nil, "no_cell" end

    local anchorPos = anchorActor.position
    local claims = reserve and Reservations.readSnapshot() or nil
    local best, bestDist = nil, math.huge
    for _, obj in ipairs(roomObjects(cell, selectorPrefilter(selector), itemTypesForSelector(selector),
        "SequenceTargetResolver.selector")) do
        if obj:isValid() then
            if typeMatches(selector, obj)
                and formIdMatches(selector, obj)
                and notExcluded(selector, obj)
                and listMatches(selector.recordId, obj.recordId)
            then
                local model
                if selector.model ~= nil or selector.modelPrefix ~= nil or selector.modelContains ~= nil then
                    model = modelOf(obj)
                end
                if listMatches(selector.model, model)
                    and modelTextMatches(selector.modelPrefix, model, "prefix")
                    and modelTextMatches(selector.modelContains, model, "contains")
                    and tagMatches(selector, obj)
                then
                    local d = (obj.position - anchorPos):length()
                    if (selector.maxDistance == nil or d <= tonumber(selector.maxDistance))
                        and d < bestDist
                        and (not reserve or Reservations.canClaimIn(claims, obj.id, run.runId, capacity))
                    then
                        best, bestDist = obj, d
                    end
                end
            end
        end
    end
    if not best then return nil, "no_candidate" end
    if reserve and not Reservations.claim(best.id, run.runId, capacity) then
        return nil, "reservation_race"
    end

    if sides then
        slots = nearestSide(best, sides, anchorPos)
    end

    Utils.log("[SequenceTargetResolver] run=%s target=%s object=%s record=%s dist=%.1f",
        tostring(run.runId), tostring(targetId), tostring(best.id), tostring(best.recordId), bestDist)
    return buildDescriptor(targetId, best, slots, slotSetName, selector, capacity)
end






function TargetResolver.keyedTargetReachable(targetDef, actor, relinquishing)
    if type(targetDef) ~= "table" or type(targetDef.keys) ~= "table" or #targetDef.keys == 0
        or targetDef.profile ~= nil or targetDef.binding ~= nil then
        return true
    end
    if not (actor and Utils.isObjValid(actor) and actor.cell) then return false end
    return hasKeyedCandidate(targetDef, actor, relinquishing)
end




function TargetResolver.slotSetTargetFree(targetDef, actor, relinquishing)
    if type(targetDef) ~= "table" or type(targetDef.selector) ~= "string" or targetDef.reserve ~= true
        or targetDef.binding ~= nil then
        return true
    end
    if not (actor and Utils.isObjValid(actor) and actor.cell) then return false end
    local sets = ProfileResolver.getInteractionSlots(contextFor(actor))
    local set = sets[string.lower(targetDef.selector)] or sets[targetDef.selector]
    if not set or type(set.selector) ~= "table" then return true end
    local selector = set.selector
    local capacity = tonumber(set.capacity) or tonumber(targetDef.capacity) or 1
    local claims = Reservations.readSnapshot()
    for _, obj in ipairs(roomObjects(actor.cell, selectorPrefilter(selector),
        itemTypesForSelector(selector), "SequenceTargetResolver.selector")) do
        if obj:isValid() and typeMatches(selector, obj) and formIdMatches(selector, obj)
            and notExcluded(selector, obj) and listMatches(selector.recordId, obj.recordId) then
            local model = modelOf(obj)
            if listMatches(selector.model, model)
                and modelTextMatches(selector.modelPrefix, model, "prefix")
                and modelTextMatches(selector.modelContains, model, "contains")
                and tagMatches(selector, obj)
                and (selector.maxDistance == nil
                    or (obj.position - actor.position):length() <= tonumber(selector.maxDistance))
                and Reservations.canClaimIn(claims, obj.id, nil, capacity, relinquishing) then
                return true
            end
        end
    end
    return false
end




function TargetResolver.hasFreePlacement(run, def, targetId, anchorActor)
    local targetDef = def.targets and def.targets[targetId]
    if type(targetDef) ~= "table" then return false end
    local cached = run.targets and run.targets[targetId]
    if cached and cached.queue and cached.cellKey == cellIdentity(anchorActor and anchorActor.cell) then
        return (tonumber(cached.queueIndex) or 0) < #cached.queue
    end
    local block = nil
    if type(targetDef.profile) == "string" then
        local blocks = ProfileResolver.getBrowseTargets(contextFor(anchorActor))
        block = blocks[string.lower(targetDef.profile)] or blocks[targetDef.profile]
    end
    local keys = block and block.keys or targetDef.keys
    if type(keys) ~= "table" or #keys == 0 then return true end
    local cell = anchorActor and anchorActor.cell
    if not cell then return false end
    local area = block and block.area or targetDef.area
    local center = browseAreaCenter(run, anchorActor) or anchorActor.position
    local claims = targetDef.reserve == true and Reservations.readSnapshot() or nil
    local function free(reservationId)
        return not claims or Reservations.canClaimIn(claims, reservationId, run.runId, 1)
    end
    if targetDef.forSale or targetDef.ownedBy then
        local candidates, byId = collectCandidates(targetDef, keys, area, center, cell)
        for _, candidate in ipairs(ownedCandidates(candidates, byId, run, targetDef, anchorActor)) do
            if free(candidate.reservationId) then return true end
        end
        return false
    end
    for _, key in ipairs(keys) do
        local point = keyAuthoredPoint(key)
        if point and free(pointReservationId(point.reservationId, cell, point)) then return true end
    end
    for _, obj in ipairs(roomObjects(cell, keysPrefilter(keys), itemTypesForKeys(keys),
        "SequenceTargetResolver.keys")) do
        if obj:isValid() and obj.enabled ~= false then
            local model = modelOf(obj)
            local key = matchingKey(keys, obj, model)
            if key and inBrowseArea(obj.position, center, area) then
                local id = tostring(obj.id)
                if type(key) ~= "table" or type(key.stands) ~= "table" then
                    if free(id) then return true end
                else
                    for i in ipairs(key.stands) do
                        if free(id .. "#" .. i) then return true end
                    end
                end
            end
        end
    end
    return false
end

local presence = setmetatable({}, { __mode = "k" })


local function presenceBypassed(targetDef)
    return type(targetDef) ~= "table" or targetDef.required ~= true or type(targetDef.keys) ~= "table"
        or targetDef.profile ~= nil or targetDef.binding ~= nil
end



local function presenceEntry(targetDef)
    local entry = presence[targetDef]
    if entry then return entry end
    entry = { byRecord = {}, other = {} }
    for _, key in ipairs(targetDef.keys) do
        if keyAuthoredPoint(key) then
            presence[targetDef] = true
            return true
        end
        if type(key) == "table" and (key.placedAt ~= nil or key.formId ~= nil) then entry.placed = true end
        local only = type(key) == "table" and type(key.recordId) == "string" and key.model == nil
            and key.modelContains == nil and key.modelPrefix == nil and key.formId == nil and key.type == nil
            and key.scriptContains == nil
        if only then
            local rid = string.lower(key.recordId)
            entry.byRecord[rid] = entry.byRecord[rid] or {}
            table.insert(entry.byRecord[rid], key)
        else
            entry.other[#entry.other + 1] = key
        end
    end
    presence[targetDef] = entry
    return entry
end


local function presentObject(entry, obj)
    local named = entry.byRecord[string.lower(tostring(obj.recordId or ""))]
    if named and matchingKey(named, obj, nil) then return true end
    return #entry.other > 0 and matchingKey(entry.other, obj, modelOf(obj)) ~= nil
end


local presenceFilters = setmetatable({}, { __mode = "k" })
local function presencePrefilter(entry)
    local f = presenceFilters[entry]
    if not f then
        f = function(facts)
            for _, key in ipairs(entry.byRecord[string.lower(facts.recordId)] or {}) do
                if keyMatchesFacts(key, facts, true, true) then return true end
            end
            for _, key in ipairs(entry.other) do
                if keyMatchesFacts(key, facts, false, true) then return true end
            end
            return false
        end
        presenceFilters[entry] = f
    end
    return f
end






function TargetResolver.presenceMatches(targetDef, view)
    if presenceBypassed(targetDef) then return true end
    local entry = presenceEntry(targetDef)
    if entry == true then return true end
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local out = {}
    for _, facts in ipairs(RoomView.matching(view, presencePrefilter(entry))) do
        local found = not entry.placed

        if not found and facts.object:isValid() then
            for _, key in ipairs(entry.byRecord[string.lower(facts.recordId)] or {}) do
                if keyMatchesFacts(key, facts, true) then found = true break end
            end
            if not found then
                for _, key in ipairs(entry.other) do
                    if keyMatchesFacts(key, facts) then found = true break end
                end
            end
        end
        if found then out[#out + 1] = { facts = facts } end
    end
    return out
end



function TargetResolver.itemPresent(targetDef, cell)
    local items = itemTypesForKeys(targetDef.keys)
    if not items then return false end
    local entry = presenceEntry(targetDef)
    if entry == true then return true end
    for _, obj in ipairs(ItemSearch.find(cell, items, "SequenceTargetResolver.itemPresent")) do
        if presentObject(entry, obj) then return true end
    end
    return false
end

function TargetResolver.keyedTargetPresent(targetDef, actor)
    if presenceBypassed(targetDef) then return true end
    local cell = actor and actor.cell
    if not cell then return false end
    local entry = presenceEntry(targetDef)
    if entry == true then return true end
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell, "SequenceTargetResolver.keyedTargetPresent")
    if view then
        for _, match in ipairs(TargetResolver.presenceMatches(targetDef, view)) do
            if RoomView.resolve(view, match.facts, true) then return true end
        end
    end
    return TargetResolver.itemPresent(targetDef, cell)
end

function TargetResolver.reclaimCached(run, targetId)
    local descriptor = run.targets and run.targets[targetId]
    if not descriptor or not descriptor.queue then return false end
    if not descriptor.reservationIds then
        descriptor.reservationIds = {}
        for _, entry in ipairs(descriptor.queue) do
            local id = entry.reservationId or entry.objectId
            if not id and descriptor.cellKey then
                id = string.format("point:%s:%.3f:%.3f:%.3f",
                    string.lower(descriptor.cellKey),
                    tonumber(entry.x) or 0, tonumber(entry.y) or 0, tonumber(entry.z) or 0)
            end
            descriptor.reservationIds[#descriptor.reservationIds + 1] = id
        end
    end
    return claimDescriptor(run, descriptor)
end


function TargetResolver.matchesPool(actor, object, name)
    if name == 'any' then return true end
    local sets = ProfileResolver.getInteractionSlots(contextFor(actor))
    local set = sets[string.lower(name)] or sets[name]
    local selector = set and set.selector
    if type(selector) ~= 'table' then return false end
    local model = modelOf(object)
    return typeMatches(selector, object) and formIdMatches(selector, object) and notExcluded(selector, object)
        and listMatches(selector.recordId, object.recordId) and listMatches(selector.model, model)
        and modelTextMatches(selector.modelPrefix, model, 'prefix')
        and modelTextMatches(selector.modelContains, model, 'contains') and tagMatches(selector, object)
        and (not selector.maxDistance or (object.position - actor.position):length() <= selector.maxDistance)
end

function TargetResolver.releaseRun(runId)
    Reservations.releaseRun(runId)
end


function TargetResolver.reservationSnapshot()
    return Reservations.readSnapshot()
end

function TargetResolver.restoreReservations(claims)
    Reservations.restore(claims)
end

function TargetResolver.snapshot()
    return Reservations.snapshot()
end

function TargetResolver.pruneRuns(activeRunIds)
    Reservations.pruneRuns(activeRunIds)
end

function TargetResolver.resetRuntimeState()
    presence = setmetatable({}, { __mode = "k" })
    presenceFilters = setmetatable({}, { __mode = "k" })
    itemTypesByKeys = setmetatable({}, { __mode = "k" })
    prefilters = setmetatable({}, { __mode = "k" })
    prefiltersWithIds = setmetatable({}, { __mode = "k" })
end
require("scripts.ProceduralChatter.Shared.RuntimeReset").register(
    'SequenceTargetResolver.resetRuntimeState', TargetResolver.resetRuntimeState)

return TargetResolver
