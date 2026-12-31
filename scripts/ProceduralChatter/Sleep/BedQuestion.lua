










local world = require('openmw.world')
local BedHandout = require('scripts.ProceduralChatter.Sleep.BedHandout')
local BedPolicy = require('scripts.ProceduralChatter.Sleep.BedPolicy')
local BedPool = require('scripts.ProceduralChatter.Sleep.BedPool')
local BedPreference = require('scripts.ProceduralChatter.Sleep.BedPreference')
local BedRegistry = require('scripts.ProceduralChatter.Sleep.BedRegistry')
local SleepConfig = require('scripts.ProceduralChatter.Sleep.Config')
local Eligibility = require('scripts.ProceduralChatter.Sleep.Eligibility')
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local ProfileResolver = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
local SpatialIdentity = require('scripts.ProceduralChatter.Spatial.SpatialIdentity')
local SpatialBakeStore = require('scripts.ProceduralChatter.Spatial.SpatialBakeStore')
local FurnitureBakeCodec = require('scripts.ProceduralChatter.Spatial.FurnitureBakeCodec')
local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
local TrackPolicy = require('scripts.ProceduralChatter.Shared.TrackPolicy')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local FramePlayer = require('scripts.ProceduralChatter.Shared.FramePlayer')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local BedQuestion = {}

local wants = {}
local asked = {}
local verdicts = {}
local outstanding = nil
local nextAskId = 0

function BedQuestion.reset()
    wants, asked, verdicts, outstanding = {}, {}, {}, nil
end


function BedQuestion.want(npc, row)
    local id = npc.id
    if asked[id] == row.token then return end
    local verdict = verdicts[id]
    if verdict and verdict.token == row.token then return end
    wants[id] = { npc = npc, token = row.token }
end


function BedQuestion.waiting(npcId)
    return wants[npcId] ~= nil or asked[npcId] ~= nil
end



function BedQuestion.verdict(npcId, token)
    local verdict = verdicts[npcId]
    if verdict and verdict.token == token then return verdict end
    return nil
end

local function distance(from, p, zScale)
    local dx, dy, dz = p.x - from.x, p.y - from.y, p.z - from.z
    return math.sqrt(dx * dx + dy * dy) + dz * dz * zScale
end

local function sleepEnabled(npc, cell)
    return ProfileResolver.isSubsystemEnabled({ actor = npc, actorRecordId = npc.recordId, cell = cell,
        cellName = cell.name, isExterior = cell.isExterior, gridX = cell.gridX, gridY = cell.gridY,
        dayIndex = TimeService.getDayIndex(), hour = TimeService.getHour(), subsystem = 'sleep' })
end


local function fit(npc, cellKey)
    return npc:isValid() and npc.enabled and SpatialIdentity.normalizeCellKey(npc.cell) == cellKey
        and not Intents.hasKey(npc.id, 'assignedBed') and not NPCState.isHostile(npc.id)
end


local function bedless(npc, cellKey)
    return BedPreference.get(npc.id, cellKey) == nil
        or require('scripts.ProceduralChatter.Sleep.BedAssignment').resolveTrackBinding(npc, cellKey) == nil
end

local function rowSleepers(cell, cellKey)
    local list = {}
    for id, want in pairs(wants) do
        local row = TrackPolicy.goal(id)
        if row and row.token == want.token and row.kind == 'sleep' and fit(want.npc, cellKey)
            and bedless(want.npc, cellKey) and sleepEnabled(want.npc, cell) then
            list[#list + 1] = { npc = want.npc, token = want.token }
        end
    end
    wants = {}
    return list
end

local function advanceSleepers(cell, cellKey, taken)
    local Director = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
    local list = {}
    for _, npc in ipairs(Utils.collectCellNpcs(cell)) do
        if not taken[npc.id] and fit(npc, cellKey) and BedPreference.get(npc.id, cellKey) == nil
            and not Eligibility.isSleepExcluded(npc) and not Eligibility.keepsPost(npc) and sleepEnabled(npc, cell)
            and Director.sleepsHereTonight(npc, cellKey) then
            list[#list + 1] = { npc = npc, advance = true }
        end
    end
    return list
end


local function claimable(objectId, profileId, slotId)
    if profileId == nil or profileId == '' or profileId == 'fallback_sleeping' or slotId == '' then return nil end
    local bed = world.getObjectByFormId('FormId:' .. tostring(objectId))
    if not (bed and bed:isValid() and bed.enabled and BedRegistry.isBedObject(bed)) then return nil end
    return bed
end

local function slotKey(objectId, slotIndex) return tostring(objectId) .. '#' .. tostring(slotIndex) end

local function reservedToOther(owners, objectId, slotIndex, npcId)
    local held = owners[tostring(objectId)]
    local owner = held and held[tonumber(slotIndex) or 1]
    return owner ~= nil and owner ~= tostring(npcId)
end


local function freeBeds(cell, cellKey, descriptors)
    BedPreference.pruneForCell(cell)
    local owners = BedPreference.ownersForCell(cell)
    local beds, seen = {}, {}
    for _, d in ipairs(descriptors or {}) do
        local key = slotKey(d.objectId, tonumber(d.slotIndex) or 1)
        if d.interaction == 'sleep' and not seen[key] and not reservedToOther(owners, d.objectId, d.slotIndex) then
            local bed = claimable(d.objectId, d.profileId, nil)
            if bed then
                seen[key] = true
                beds[#beds + 1] = { id = d.identity, bed = bed, pos = bed.position }
            end
        end
    end
    for _, row in ipairs(SpatialBakeStore.servableRows('bed', cellKey)) do
        local placement = FurnitureBakeCodec.decodeBed(row)
        local object = placement and placement.object
        local key = object and slotKey(object.objectId, tonumber(placement.slotIndex) or 1)
        if key and not seen[key] and not reservedToOther(owners, object.objectId, placement.slotIndex) then
            local bed = claimable(object.objectId, placement.profileId, placement.slotId or '')
            if bed then
                seen[key] = true
                local points = {}
                for i, exit in ipairs(placement.exits) do points[i] = exit.position end
                beds[#beds + 1] = { id = row.identity, bed = bed, pos = bed.position, points = points }
            end
        end
    end
    return beds
end



local function freeSeats(cell, descriptors)
    local Sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    local SleepSeat = require('scripts.ProceduralChatter.Shared.SleepSeat')
    local seats, seen = {}, {}
    for _, d in ipairs(descriptors or {}) do
        local key = slotKey(d.objectId, tonumber(d.slotIndex) or 1)
        local obj = d.interaction == 'sit' and not seen[key] and world.getObjectByFormId('FormId:' .. tostring(d.objectId))
        if obj and obj:isValid() and Sitting.seatSlotFree(d.objectId, d.slotIndex, nil) then
            seen[key] = true
            seats[#seats + 1] = { id = d.identity, pos = obj.position }
        end
    end
    for _, seat in ipairs(require('scripts.ProceduralChatter.Chooser.CellAccess').view(cell).seats) do
        local key = slotKey(seat.objectId, seat.slotIndex)
        if not seen[key] and SleepSeat.canSleepIn(seat.snapshot)
            and Sitting.seatSlotFree(seat.objectId, seat.slotIndex, nil) then
            seen[key] = true
            seats[#seats + 1] = { id = seat.candidateId, pos = seat.position, point = seat.snapshot.approachPos }
        end
    end
    return seats
end

local function nearestFirst(from, entries, zScale, allowed)
    local order = {}
    for i, entry in ipairs(entries) do
        if not allowed or allowed(entry) then
            order[#order + 1] = { index = i, d = distance(from, entry.pos, zScale) }
        end
    end
    table.sort(order, function(a, b)
        if a.d ~= b.d then return a.d < b.d end
        return a.index < b.index
    end)
    local out = {}
    for i, o in ipairs(order) do out[i] = o.index end
    return out
end



local function gettingUp()
    local Sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    for id in pairs(wants) do if Sitting.isStandingUp(id) then return true end end
    return false
end


local function build(cell, cellKey, descriptors)
    if gettingUp() then return nil end
    local sleepers = rowSleepers(cell, cellKey)
    local taken = {}
    for _, s in ipairs(sleepers) do taken[s.npc.id] = true end
    local baking = false
    for _, d in ipairs(descriptors or {}) do
        if d.interaction == 'sleep' then baking = true; break end
    end
    if baking then
        for _, s in ipairs(advanceSleepers(cell, cellKey, taken)) do sleepers[#sleepers + 1] = s end
    end
    if #sleepers == 0 then return nil end
    local beds = freeBeds(cell, cellKey, descriptors)
    local rowCount = 0
    for _, s in ipairs(sleepers) do if not s.advance then rowCount = rowCount + 1 end end

    local seatsAsked = rowCount > #beds
    local seats = seatsAsked and freeSeats(cell, descriptors) or {}
    local DoorKeys = require('scripts.ProceduralChatter.Schedule.DoorKeys')
    local ScheduleConfig = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
    nextAskId = nextAskId + 1
    local question = { askId = nextAskId, cellKey = cellKey, beds = {}, seats = {}, sleepers = {} }
    local members = {}
    for i, bed in ipairs(beds) do question.beds[i] = { id = bed.id, points = bed.points } end
    for i, seat in ipairs(seats) do question.seats[i] = { id = seat.id, point = seat.point } end
    for _, s in ipairs(sleepers) do
        local npc = s.npc
        local policy = BedPolicy.forNpc(npc, cell)
        question.sleepers[#question.sleepers + 1] = {
            id = npc.id, npc = npc, entitled = DoorKeys.isEntitled(npc),
            beds = nearestFirst(npc.position, beds, SleepConfig.Z_SQUARE_SCALE,
                function(bed) return BedPolicy.allows(policy, bed.bed, cell) end),
            seats = not s.advance and nearestFirst(npc.position, seats, ScheduleConfig.SIT_Z_SQUARE_SCALE) or nil,
        }
        members[npc.id] = s
        if s.token then asked[npc.id] = s.token end
    end
    outstanding = { askId = question.askId, cellKey = cellKey, members = members, seatsAsked = seatsAsked }
    PCLog.debug('[BedQuestion] ask=%d cell=%s sleepers=%d beds=%d seats=%d', question.askId, cellKey,
        #question.sleepers, #question.beds, #question.seats)
    return question
end

local function drop()
    if not outstanding then return end
    for id in pairs(outstanding.members) do asked[id] = nil end
    outstanding = nil
end



BedQuestion.rider = {}

function BedQuestion.rider.attach(cellKey, descriptors, batchId)
    if outstanding then return nil end
    local cell = FramePlayer.cell()
    if not cell or cell.isExterior or SpatialIdentity.normalizeCellKey(cell) ~= cellKey then return nil end
    local question = build(cell, cellKey, descriptors)
    if question then outstanding.batchId = batchId end
    return question
end


function BedQuestion.rider.lost(batchId)
    if outstanding and outstanding.batchId == batchId then drop() end
end


function BedQuestion.onBakeResult(ev)
    if not (outstanding and outstanding.batchId ~= nil and outstanding.batchId == ev.batchId) then return end
    if ev.walks then BedQuestion.onAnswer(ev.walks) else drop() end
end




function BedQuestion.flush(sweeping)
    if next(wants) == nil or outstanding or sweeping then return end
    local cell = FramePlayer.cell()
    if not cell or cell.isExterior then wants = {}; return end
    local cellKey = SpatialIdentity.normalizeCellKey(cell)
    if require('scripts.ProceduralChatter.Spatial.FurnitureBakeQueue').busyFor(cellKey) then return end
    local question = build(cell, cellKey, nil)
    if question then FramePlayer.get():sendEvent('PC_BedWalkQuestion', question) end
end


function BedQuestion.onCellChange()
    drop()
    wants = {}
end

local function writeOwn(npc, cellKey, slot)
    BedPreference.rememberId(npc.id, cellKey, slot.objectId, slot.slotIndex)
end


local function handOutBeds(cell, cellKey, members, answers)
    local BedAssignment = require('scripts.ProceduralChatter.Sleep.BedAssignment')
    local slots = {}
    for _, row in ipairs(SpatialBakeStore.servableRows('bed', cellKey)) do
        local placement = FurnitureBakeCodec.decodeBed(row)
        if placement then
            local objectId = tostring(placement.object.objectId)
            local bed = claimable(objectId, placement.profileId, placement.slotId or '')
            if bed then
                slots[row.identity] = { objectId = objectId, slotIndex = tonumber(placement.slotIndex) or 1, bed = bed }
            end
        end
    end
    local roster = {}
    for _, other in ipairs(Utils.collectCellNpcs(cell)) do roster[#roster + 1] = other.id end
    local owners = BedPreference.ownersForCell(cell)
    local pairs_, byId = {}, {}
    for _, answer in ipairs(answers) do
        local member = members[answer.id]
        local npc = member.npc
        byId[answer.id] = member
        local pool = not member.advance and BedPool.name(npc.id)
        if pool then

            for identity, slot in pairs(slots) do
                if BedPool.allows(npc, slot.bed) then
                    pairs_[#pairs_ + 1] = { sleeper = answer.id, place = identity, length = 0, first = true }
                end
            end
        end
        local own = BedPreference.get(npc.id, cellKey)
        for identity, slot in pairs(slots) do

            if own and own.objectId == slot.objectId and (tonumber(own.slotIndex) or 1) == slot.slotIndex then
                pairs_[#pairs_ + 1] = { sleeper = answer.id, place = identity, length = 0, first = true }
            end
        end
        for _, walk in ipairs(answer.beds) do
            if slots[walk.id] then
                pairs_[#pairs_ + 1] = { sleeper = answer.id, place = walk.id, length = walk.length }
            end
        end
    end
    local given = BedHandout.assign(pairs_, function(identity, npcId)
        local slot = slots[identity]
        return not reservedToOther(owners, slot.objectId, slot.slotIndex, npcId)
            and BedAssignment.checkBakedBedConflicts(npcId, slot.objectId, slot.slotIndex, { roster = roster }) == nil
    end)
    local left = {}
    for _, answer in ipairs(answers) do
        local member = byId[answer.id]
        local identity = given[answer.id]
        if identity then
            writeOwn(member.npc, cellKey, slots[identity])
            PCLog.info('[BedQuestion] bed npc=%s bed=%s slot=%d%s', tostring(member.npc.recordId),
                slots[identity].objectId, slots[identity].slotIndex, member.advance and ' (in advance)' or '')
        elseif not member.advance then
            left[#left + 1] = answer
        end
        if member.token then verdicts[answer.id] = { token = member.token, bed = identity ~= nil } end
    end
    return left
end



local function handOutSeats(cell, members, left)
    local Sitting = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    local SleepSeat = require('scripts.ProceduralChatter.Shared.SleepSeat')
    local seats = {}
    for _, seat in ipairs(require('scripts.ProceduralChatter.Chooser.CellAccess').view(cell).seats) do
        if SleepSeat.canSleepIn(seat.snapshot) then seats[seat.candidateId] = seat end
    end
    local pairs_ = {}
    for _, answer in ipairs(left) do
        for _, walk in ipairs(answer.seats) do
            if seats[walk.id] then
                pairs_[#pairs_ + 1] = { sleeper = answer.id, place = walk.id, length = walk.length }
            end
        end
    end
    local given = BedHandout.assign(pairs_, function(candidateId, npcId)
        local seat = seats[candidateId]
        return Sitting.seatSlotFree(seat.objectId, seat.slotIndex, npcId)
    end)
    for _, answer in ipairs(left) do
        local verdict = verdicts[answer.id]
        verdict.seatsAsked, verdict.seat = true, given[answer.id]
        if given[answer.id] then
            PCLog.info('[BedQuestion] seat npc=%s seat=%s', tostring(members[answer.id].npc.recordId), given[answer.id])
        end
    end
end


function BedQuestion.onAnswer(answer)
    local question = outstanding
    if not (question and answer and answer.askId == question.askId) then return end
    drop()
    local cell = FramePlayer.cell()
    local cellKey = cell and SpatialIdentity.normalizeCellKey(cell)
    if cellKey ~= question.cellKey then return end
    local members = question.members
    local answers = {}
    for _, entry in ipairs(answer.sleepers or {}) do
        local member = members[entry.id]
        if member and fit(member.npc, cellKey) then
            local row = member.token and TrackPolicy.goal(entry.id)
            if not member.token or (row and row.token == member.token and row.kind == 'sleep') then
                answers[#answers + 1] = entry
            end
        end
    end
    local left = handOutBeds(cell, cellKey, members, answers)
    if question.seatsAsked then handOutSeats(cell, members, left) end
    local Director = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
    for _, entry in ipairs(answers) do
        local member = members[entry.id]
        if member.token then Director.serveNow(member.npc) end
    end
end

require('scripts.ProceduralChatter.Shared.RuntimeReset').register('BedQuestion.reset', BedQuestion.reset)

return BedQuestion
