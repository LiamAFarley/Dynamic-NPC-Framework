











local storage = require('openmw.storage')
local async = require('openmw.async')
local saved = storage.globalSection('PC_ScheduleJourneys')

local roaming = storage.globalSection('PC_JourneyRoaming')
local Store = {}

local claims = {}
local function dropClaims(_, key)
    if key == nil then
        claims = {}
    elseif key:sub(1, 6) == 'claim|' then
        claims[key:sub(7)] = nil
    end
end
saved:subscribe(async:callback(dropClaims))
roaming:subscribe(async:callback(dropClaims))

local function isRoaming(sourceId)
    return sourceId:sub(1, 5) == 'roam:'
end

local function sectionFor(sourceId)
    return isRoaming(sourceId) and roaming or saved
end

local function claimOf(id)
    local npcId = tostring(id)
    local claim = claims[npcId]
    if claim == nil then
        claim = saved:getCopy('claim|' .. npcId) or roaming:getCopy('claim|' .. npcId) or false
        claims[npcId] = claim
    end
    return claim or nil
end


function Store.claim(id)
    return claimOf(id)
end

function Store.owns(id)
    local claim = claimOf(id)
    return claim ~= nil and claim.owns
end


function Store.travelling(id)
    local claim = claimOf(id)
    return claim ~= nil and claim.travelling and not claim.talking
end


function Store.isSpawned(id)
    return roaming:get('spawned|' .. tostring(id)) == true
end


function Store.owesLocal(id)
    return saved:get('owed|' .. tostring(id)) ~= nil
end


function Store.variant(recordId)
    return saved:get('variant|' .. string.lower(recordId or ''))
end

function Store.ref(recordId)
    return saved:get('ref|' .. string.lower(recordId))
end


function Store.placeOf(recordId)
    return saved:get('place|' .. string.lower(recordId))
end


function Store.placeRow(rows, recordId)

    if recordId:sub(1, 10) ~= 'generated:' then return nil end
    local place = Store.placeOf(recordId)
    return place and rows[place]
end


function Store.made(place)
    return saved:getCopy('made|' .. place)
end

function Store.stand(place, stop)
    return saved:getCopy('stand|' .. place .. '|' .. stop)
end


function Store.cursor(id)
    local claim = claimOf(id)
    local trip = claim and sectionFor(claim.sourceId):getCopy('trip|' .. claim.sourceId)
    return trip and trip.members[claim.slot].legIndex or nil
end

local function same(a, b)
    if a == b then return true end
    if type(a) ~= 'table' or type(b) ~= 'table' then return false end
    for k, v in pairs(a) do
        if not same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end



local live

local function writer(section)

    return section
end


function Store.trips()
    if not live then
        live = {}
        for _, section in ipairs({ saved, roaming }) do
            for key in pairs(section:asTable()) do
                if key:sub(1, 5) == 'trip|' then live[key:sub(6)] = section:getCopy(key) end
            end
        end
    end
    return live
end

function Store.trip(sourceId)
    return Store.trips()[sourceId]
end


function Store.memberFor(id)
    local claim = claimOf(id)
    local trip = claim and Store.trips()[claim.sourceId]
    if not trip then return nil end
    return trip, trip.members[claim.slot]
end

local function setClaim(section, npcId, claim)
    if same(claim, claimOf(npcId)) then return end
    writer(section):set('claim|' .. npcId, claim)
end

local function claimFor(trip, m)
    if m.outcome then return nil end
    return {
        sourceId = trip.sourceId, slot = m.slot, spawned = trip.kind == 'roam' or nil,
        owns = trip.stayPolicy ~= 'schedule' or m.movementClaimed == true or trip.startedAtGameSeconds ~= nil,
        travelling = trip.startedAtGameSeconds ~= nil, talking = m.talking,
    }
end

local function ownClaim(trip, npcId)
    local claim = claimOf(npcId)
    return claim == nil or claim.sourceId == trip.sourceId
end

function Store.put(trip)
    Store.trips()[trip.sourceId] = trip
    local section, key = sectionFor(trip.sourceId), 'trip|' .. trip.sourceId
    if not same(trip, section:getCopy(key)) then writer(section):set(key, trip) end
    for _, m in ipairs(trip.members) do
        if m.npcId and ownClaim(trip, m.npcId) then setClaim(section, m.npcId, claimFor(trip, m)) end
    end
end


function Store.close(trip, last)
    Store.trips()[trip.sourceId] = nil
    local section = sectionFor(trip.sourceId)
    writer(section):set('trip|' .. trip.sourceId, nil)
    for _, m in ipairs(trip.members) do
        if m.npcId and ownClaim(trip, m.npcId) then setClaim(section, m.npcId, nil) end
    end
    if last then writer(saved):set('last|' .. trip.sourceId, last) end
end

function Store.last(sourceId)
    return saved:getCopy('last|' .. sourceId)
end


function Store.nextTripId()
    local serial = (saved:get('serial') or 0) + 1
    writer(saved):set('serial', serial)
    return serial
end

function Store.putVariant(recordId, variant)
    writer(saved):set('variant|' .. string.lower(recordId), variant)
end

function Store.putRef(recordId, npcId)
    writer(saved):set('ref|' .. string.lower(recordId), npcId)
end

function Store.putMade(place, row)
    writer(saved):set('made|' .. place, row)
    if row then writer(saved):set('place|' .. row.recordId, place) end
end

function Store.putStand(place, stop, spot)
    writer(saved):set('stand|' .. place .. '|' .. stop, spot)
end


function Store.pitchSeen(partyId, stop)
    return saved:get('pitch|' .. partyId .. '|' .. stop) == true
end

function Store.markPitch(partyId, stop)
    writer(saved):set('pitch|' .. partyId .. '|' .. stop, true)
end

function Store.setSpawned(npcId, spawned)
    writer(roaming):set('spawned|' .. npcId, spawned or nil)
end


function Store.owe(npcId, debt)
    local key = 'owed|' .. npcId
    local owed = saved:getCopy(key) or {}
    for k, v in pairs(debt) do owed[k] = v end
    writer(saved):set(key, owed)
end

function Store.takeOwed(npcId)
    local key = 'owed|' .. npcId
    local owed = saved:getCopy(key)
    if owed then writer(saved):set(key, nil) end
    return owed
end


function Store.resetRuntimeState()
    live = nil
    claims = {}
end


return Store
