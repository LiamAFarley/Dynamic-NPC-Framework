
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")





















local core = require('openmw.core')
local types = require('openmw.types')
local world = require('openmw.world')
local util = require('openmw.util')

local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local SequenceRunStore = require("scripts.ProceduralChatter.Sequences.SequenceRunStore")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SequenceRoutineHold = require("scripts.ProceduralChatter.Sequences.SequenceRoutineHold")
local SequenceLibrary = require("scripts.ProceduralChatter.Data.Libraries.SequenceLibrary")
local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local SittingEligibility = require("scripts.ProceduralChatter.Managers.SittingEligibility")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local SermonAudience = {}

local INTENT_KEY = "attend"
local LABEL = "sermon_attending"
local SWEEP_COOLDOWN_SECONDS = 5.0
local PENDING_PLACEMENT_TIMEOUT_SECONDS = 30.0
local GROUP_ORDER = { "sit", "kneel", "stand" }


local occupancy = {}



local occupancySweptAt = {}

local sweptWindows = {}
local lastSweepSummary = nil
local DIAGNOSTIC_BUILD = "2026-09-16-c"

local windowCache = {}

local reservedSeats = {}

local reservedByStool = {}



local pendingPlacements = {}



local declinedSeats = {}



local guestVenues = {}

local adoptedGuestKeys = {}
local lastSweepAt = 0

local function now()
    return core.getSimulationTime()
end

local function normalizedCell(actor)
    if not actor then return nil end
    return NPCState.currentCellNameForProfile(actor)
end

local function liveActor(npcId)
    local actor = Utils.resolveActorHandle(nil, npcId)
    if actor and Utils.isObjValid(actor) then return actor end
    return nil
end

local function guestKey(cellKey, gathering)
    return "guest|" .. string.lower(tostring(cellKey)) .. "|" .. tostring(gathering)
end

local function isGuestKey(key)
    return string.sub(tostring(key or ""), 1, 6) == "guest|"
end



function SermonAudience.currentAudienceKey(key)
    return adoptedGuestKeys[key] or key
end


local function windowCell(window)
    return window.cell or (window.preacherActor and window.preacherActor.cell) or nil
end

local function slotKey(cellKey, layout, group, index)
    return string.format("%s|%s|%s|%d", tostring(cellKey), tostring(layout), tostring(group),
        tonumber(index) or 0)
end

local function pendingPlacementKey(window, group, index)
    return tostring(window.audienceKey) .. "|" .. slotKey(window.cellKey, window.layout, group, index)
end

local function prunePendingPlacements()
    local cutoff = now() - PENDING_PLACEMENT_TIMEOUT_SECONDS
    for key, entry in pairs(pendingPlacements) do
        if entry.createdAt and entry.createdAt <= cutoff then pendingPlacements[key] = nil end
    end
end

local function reservePendingPlacement(window, actor, group, index)
    if Block.isBlocked(actor.id) then return false, "foreign_control" end
    if not (window and actor and actor.id) then return false, "invalid_request" end
    prunePendingPlacements()
    local key = pendingPlacementKey(window, group, index)
    local existing = pendingPlacements[key]
    if existing and tostring(existing.npcId) ~= tostring(actor.id) then
        return false, "slot_reserved"
    end
    pendingPlacements[key] = {
        npcId = tostring(actor.id),
        audienceKey = window.audienceKey,
        slot = group .. ":" .. tostring(index),
        createdAt = now(),
    }
    return true
end

local function pendingSlotTaken(window, group, index, actor)
    prunePendingPlacements()
    local existing = pendingPlacements[pendingPlacementKey(window, group, index)]
    return existing ~= nil and tostring(existing.npcId) ~= tostring(actor and actor.id)
end

local function countPendingForWindow(window, excludeNpcId)
    prunePendingPlacements()
    local count = 0
    local prefix = tostring(window.audienceKey) .. "|"
    for key, entry in pairs(pendingPlacements) do
        if string.sub(key, 1, #prefix) == prefix
            and (excludeNpcId == nil or tostring(entry.npcId) ~= tostring(excludeNpcId)) then
            count = count + 1
        end
    end
    return count
end

function SermonAudience.cancelPendingPlacement(npcId, target)
    npcId = tostring(npcId)
    local audienceKey = target and target.audienceKey and SermonAudience.currentAudienceKey(target.audienceKey)
    local slot = target and target.slot
    for key, entry in pairs(pendingPlacements) do
        if tostring(entry.npcId) == npcId
            and (audienceKey == nil or tostring(entry.audienceKey) == tostring(audienceKey))
            and (slot == nil or tostring(entry.slot) == tostring(slot)) then
            pendingPlacements[key] = nil
        end
    end
end

function SermonAudience.debugAgePendingPlacements(seconds)
    local age = tonumber(seconds) or 0
    for _, entry in pairs(pendingPlacements) do
        if entry.createdAt then entry.createdAt = entry.createdAt - age end
    end
    local before = 0
    for _ in pairs(pendingPlacements) do before = before + 1 end
    prunePendingPlacements()
    local after = 0
    for _ in pairs(pendingPlacements) do after = after + 1 end
    return before - after
end

function SermonAudience.reservePendingPlacement(actor, target)
    if actor and (Block.isBlocked(actor.id) or NPCState.isHostile(actor.id)) then
        return false, "foreign_control_or_hostile"
    end
    if not (actor and target and target.attendance) then return false, "invalid_request" end
    local attendance = target.attendance
    local group, index = tostring(attendance.slot or ""):match("^(%w+):(%d+)$")
    if not group or not index then return false, "invalid_slot" end
    local window = {
        audienceKey = attendance.audienceKey,
        cellKey = target.cellKey,
        layout = target.layout,
    }
    return reservePendingPlacement(window, actor, group, tonumber(index))
end
local function intentSnapshot(npcId)
    local snapshot = PCIntentStore.getSnapshot(npcId)
    return type(snapshot) == "table" and snapshot or {}
end





local unknownGatheringWarned = {}








local function audiencePolicy(run)
    local policy = run and run.routinePolicy
    local definition = run and SequenceLibrary[run.definitionId]
    local audience = (policy and policy.audience) or (definition and definition.audience)
    policy = policy or {}
    if type(audience) ~= "table" then return nil, nil, nil end
    local gathering = audience.gathering
    if type(gathering) ~= "string" or gathering == "" then
        gathering = run and run.definitionId
    end
    if type(gathering) ~= "string" or gathering == "" then
        PCLog.warn("[SermonAudience] ignoring audience block without a gathering citation run=%s",
            tostring(run and run.runId))
        return nil, nil, nil
    end
    if SequenceLibrary[gathering] == nil then
        if not unknownGatheringWarned[gathering] then
            unknownGatheringWarned[gathering] = true
            PCLog.warn("[SermonAudience] ignoring unknown gathering '%s' "
                .. "(no compiled definition with that id)", tostring(gathering))
        end
        return nil, nil, nil
    end
    return policy, audience, gathering
end



local function seatedIdles(audience, gathering)
    local list = audience.seatedIdles
    if type(list) ~= "table" then
        local definition = SequenceLibrary[gathering]
        local own = definition and definition.audience
        list = type(own) == "table" and own.seatedIdles or nil
    end
    if type(list) ~= "table" then return nil end
    local out = {}
    for _, idle in ipairs(list) do
        if type(idle) == "table" and type(idle.animation) == "string" then
            out[#out + 1] = { animation = idle.animation, mask = tonumber(idle.mask) or 14,
                duration = tonumber(idle.duration) or 8, weight = tonumber(idle.weight) or 1 }
        end
    end
    return #out > 0 and out or nil
end

local function buildWindow(run)
    local policy, audience, gathering = audiencePolicy(run)
    if not policy then return nil, "no_audience_policy" end
    if not SequenceRunQuery.isRunActive(run.runId) then return nil, "run_not_active" end
    local role = policy.role
    if not role then
        local roles = {}
        for key in pairs(run.participants or {}) do roles[#roles + 1] = key end
        table.sort(roles)
        role = roles[1]
    end
    local participant = run.participants and run.participants[role]
    local preacherNpcId = participant and participant.npcId
    if not preacherNpcId then return nil, "no_participant:" .. tostring(role) end
    local actor = liveActor(preacherNpcId)
    if not actor then return nil, "preacher_not_live" end
    local cellKey = normalizedCell(actor)
    if not cellKey then return nil, "no_cell_key" end
    local audienceKey = tostring(preacherNpcId) .. "|" .. tostring(run.sourceToken or run.runId)
    return {
        runId = run.runId,
        audienceKey = audienceKey,
        preacherNpcId = preacherNpcId,
        preacherActor = actor,
        cellKey = cellKey,
        sourceToken = run.sourceToken,
        gathering = gathering,
        attendRole = audience.attendeeRole or "attendee",
        audience = audience,
        layout = audience.layout,
        seatedIdles = seatedIdles(audience, gathering),
    }
end


function SermonAudience.activeWindows()
    local windows = {}
    local live = {}
    for _, run in ipairs(SequenceRunStore.list() or {}) do
        local window = buildWindow(run)
        if window then
            live[window.audienceKey] = true
            local cached = windowCache[window.audienceKey]
            if cached and cached.cellKey == window.cellKey and cached.layout == window.layout then
                window.layoutData = cached.layoutData
                window.sitSlots = cached.sitSlots
                window.sitSlotObjects = cached.sitSlotObjects


                window.cachedPlacements = cached.cachedPlacements
                window.cachedConsumed = cached.cachedConsumed
            end


            if not (cached and cached.cellKey == window.cellKey) then SermonAudience.adoptGuests(window) end
            windowCache[window.audienceKey] = window
            windows[#windows + 1] = window
        end
    end
    for key, entry in pairs(windowCache) do
        if not live[key] then


            local hold = SequenceRoutineHold.get(entry.preacherNpcId)
            local preacher = liveActor(entry.preacherNpcId)
            if hold and hold.token == entry.sourceToken and not hold.pendingClaim
                and hold.expiresAt > now() and preacher
                and normalizedCell(preacher) == entry.cellKey
                and not Block.isBlocked(entry.preacherNpcId)
                and not NPCState.isHostile(entry.preacherNpcId) then
                entry.preacherActor = preacher
                windows[#windows + 1] = entry
            else
                SermonAudience.clearAudience(entry)
            end
        end
    end
    return windows
end

function SermonAudience.findWindowForCell(cellKey, gathering)
    if not cellKey then return nil end
    local needle = string.lower(tostring(cellKey))
    for _, window in ipairs(SermonAudience.activeWindows()) do
        if string.lower(tostring(window.cellKey)) == needle and (not gathering or window.gathering == gathering) then
            return window
        end
    end
    return nil
end





local function guestVenue(cellKey, gathering)
    if not (cellKey and gathering) then return nil end
    local definition = SequenceLibrary[gathering]
    local audience = definition and definition.audience
    if type(audience) ~= "table" or not audience.layout then return nil end
    local key = guestKey(cellKey, gathering)
    local venue = guestVenues[key]
    if venue then return venue end
    local cell = require("scripts.ProceduralChatter.Schedule.ColdNpcResolver").loadCell(cellKey)
    if not cell then return nil end
    venue = {
        guest = true,
        audienceKey = key,
        cellKey = cellKey,
        cell = cell,
        gathering = gathering,
        attendRole = audience.attendeeRole or "attendee",
        audience = audience,
        layout = audience.layout,
        seatedIdles = seatedIdles(audience, gathering),
    }
    guestVenues[key] = venue
    return venue
end




function SermonAudience.venueFor(cellKey, gathering, role)
    local window = SermonAudience.findWindowForCell(cellKey, gathering)
    if window then
        if role and window.attendRole ~= role then return nil end
        return window
    end
    local venue = guestVenue(cellKey, gathering)
    if venue and role and venue.attendRole ~= role then return nil end
    return venue
end



function SermonAudience.venueKeyMatches(window, key)
    if not (window and key) then return false end
    if key == window.audienceKey or SermonAudience.currentAudienceKey(key) == window.audienceKey then
        return true
    end
    return isGuestKey(key) and key == guestKey(window.cellKey, window.gathering)
end

function SermonAudience.isWindowLive(audienceKey)
    if not audienceKey then return false end
    audienceKey = SermonAudience.currentAudienceKey(audienceKey)

    if isGuestKey(audienceKey) then return true end
    for _, window in ipairs(SermonAudience.activeWindows()) do
        if window.audienceKey == audienceKey then return true end
    end
    return false
end





local function profileContext(window, subsystem)

    local actor = window.preacherActor
    local cell = windowCell(window)
    return {
        actor = actor,
        actorRecordId = actor and string.lower(tostring(actor.recordId or "")) or nil,
        cell = cell,
        isExterior = cell and cell.isExterior or false,
        dayIndex = TimeService.getDayIndex(),
        hour = TimeService.getHour(),
        subsystem = subsystem or "activity",
    }
end


local function describeLayout(window, layout)
    if not layout then return "missing" end
    local function n(group)
        local list = layout[group]
        return (type(list) == "table") and #list or 0
    end
    local expanded = 0
    local sitSlots = SermonAudience.getSitSlots(window)
    if sitSlots then expanded = #sitSlots end
    return string.format("sit=%d(slots=%d) kneel=%d stand=%d facing=%s",
        n("sit"), expanded, n("kneel"), n("stand"),
        type(layout.facing) == "table" and "yes" or "no")
end


function SermonAudience.getLayout(window)
    if not window then return nil end
    if window.layoutData ~= nil then return window.layoutData or nil end
    local layoutName = window.layout
    local layoutData = nil
    if layoutName then
        local sets = ProfileResolver.getGatheringAttendance(profileContext(window, "activity"))
        layoutData = sets and sets[layoutName] or nil
    end


    if type(layoutData) == "table" then
        local slots = 0
        for _, group in ipairs(GROUP_ORDER) do
            if type(layoutData[group]) == "table" then slots = slots + #layoutData[group] end
        end
        if slots == 0 then layoutData = nil end
    end
    window.layoutData = layoutData or false
    local cached = windowCache[window.audienceKey]
    if cached then cached.layoutData = window.layoutData end
    return layoutData or nil
end

local function groupSlots(layout, group)
    if type(layout) ~= "table" then return nil end
    local list = layout[group]
    if type(list) ~= "table" or #list == 0 then return nil end
    return list
end





local function verifyOccupancyForWindow(window)
    local sim, game = core.getSimulationTime(), core.getGameTime()
    local swept = occupancySweptAt[window.audienceKey]
    if swept and swept.sim == sim and swept.game == game then return end
    if swept then
        swept.sim, swept.game = sim, game
    else
        occupancySweptAt[window.audienceKey] = { sim = sim, game = game }
    end
    local prefix = tostring(window.cellKey) .. "|" .. tostring(window.layout) .. "|"
    for key, entry in pairs(occupancy) do
        if string.sub(key, 1, #prefix) == prefix then
            local keep = false
            local data = PCIntentStore.getKey(entry.npcId, INTENT_KEY)
            if data and data.audienceKey == window.audienceKey then
                keep = true
            else



                local seat = PCIntentStore.getKey(entry.npcId, "assignedSeat")
                if seat and tostring(seat.attendanceWindowId or "") == tostring(window.audienceKey) then
                    keep = true
                end
            end
            if keep then


                local actor = liveActor(entry.npcId)
                if actor and actor.cell then
                    local cellKey = normalizedCell(actor)
                    if cellKey and string.lower(tostring(cellKey)) ~= string.lower(tostring(window.cellKey)) then
                        keep = false
                    end
                end
            end
            if not keep then
                occupancy[key] = nil
            end
        end
    end


    for _, actor in ipairs(world.activeActors or {}) do
        local data = PCIntentStore.getKey(actor.id, INTENT_KEY)
        local index = data and data.audienceKey == window.audienceKey and tonumber(data.index) or 0
        local cellKey = index > 0 and normalizedCell(actor)
        if cellKey and string.lower(tostring(cellKey)) == string.lower(tostring(window.cellKey)) then
            local key = slotKey(window.cellKey, window.layout, data.group or "stand", index)
            if not occupancy[key] then
                occupancy[key] = {
                    npcId = actor.id,
                    audienceKey = window.audienceKey,
                    since = tonumber(data.since) or now(),
                }
            end
        end
    end
end

local function seatDeclined(window, group, index, actor)
    if group ~= "sit" or not actor then return false end
    local declined = declinedSeats[window.audienceKey]
    declined = declined and declined[tostring(actor.id)]
    return declined ~= nil and declined[index] ~= nil
end

local function occupiedIndexes(window, group)
    local taken = {}
    local prefix = tostring(window.cellKey) .. "|" .. tostring(window.layout) .. "|" .. tostring(group) .. "|"
    for key, entry in pairs(occupancy) do
        if string.sub(key, 1, #prefix) == prefix then
            local index = tonumber(string.match(key, "|(%d+)$"))
            if index then taken[index] = entry end
        end
    end
    return taken
end


local function rebuildOccupancy(window)
    local count = 0
    for _, actor in ipairs(world.activeActors or {}) do
        local data = PCIntentStore.getKey(actor.id, INTENT_KEY)
        if data and data.audienceKey == window.audienceKey then
            local group = data.group or "stand"
            local index = tonumber(data.index) or 0
            if index > 0 then
                occupancy[slotKey(window.cellKey, window.layout, group, index)] = {
                    npcId = actor.id,
                    audienceKey = window.audienceKey,
                    since = tonumber(data.since) or now(),
                }
                count = count + 1
            end
        end
    end



    for _, actor in ipairs(world.activeActors or {}) do
        local seat = PCIntentStore.getKey(actor.id, "assignedSeat")
        if seat and tostring(seat.attendanceWindowId or "") == tostring(window.audienceKey) then
            local data = PCIntentStore.getKey(actor.id, INTENT_KEY)
            if not (data and data.audienceKey == window.audienceKey) then
                occupancy[string.format("%s|%s|sit|claim:%s", tostring(window.cellKey),
                    tostring(window.layout), tostring(actor.id))] = {
                    npcId = actor.id,
                    audienceKey = window.audienceKey,
                    since = now(),
                }
                count = count + 1
            end
        end
    end
    if count > 0 then
        PCLog.debug("[SermonAudience] rebuilt occupancy window=%s listeners=%d",
            tostring(window.audienceKey), count)
    end
    return count
end





local function objectForRef(cell, ref, near)





    if not (cell and ref) then return nil end
    local needle = tostring(ref)
    local nx, ny, nz
    if type(near) == "table" then
        nx = tonumber(near[1] or near.x)
        ny = tonumber(near[2] or near.y)
        nz = tonumber(near[3] or near.z)
        if not (nx and ny and nz) then nx, ny, nz = nil, nil, nil end
    end
    local best, bestDist
    local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
    local view = RoomView.peek(cell, "SermonAudience.objectForRef")
    if not view then return nil end
    for _, facts in ipairs(RoomView.byRecord(view, needle)) do
        local obj = RoomView.resolve(view, facts)
        if obj then
            if not nx then return obj end
            local p = obj.position
            local dx, dy, dz = p.x - nx, p.y - ny, p.z - nz
            local d = dx * dx + dy * dy + dz * dz
            if not bestDist or d < bestDist then
                best, bestDist = obj, d
            end
        end
    end
    return best
end


local function seatObjectId(obj)
    return obj and tostring(obj.id) or nil
end





local function boxContains(box, pos)
    if type(box) ~= "table" or not pos then return false end
    local min, max = box.min, box.max
    if type(min) ~= "table" or type(max) ~= "table" then return false end
    local function c(tbl, i, k) return tonumber(tbl[i] or tbl[k]) end
    local mnx, mny, mnz = c(min, 1, "x"), c(min, 2, "y"), c(min, 3, "z")
    local mxx, mxy, mxz = c(max, 1, "x"), c(max, 2, "y"), c(max, 3, "z")
    if not (mnx and mny and mnz and mxx and mxy and mxz) then return false end
    return pos.x >= mnx and pos.x <= mxx
        and pos.y >= mny and pos.y <= mxy
        and pos.z >= mnz and pos.z <= mxz
end

local function expandSitSlots(window, layout)



    local out = {}
    for _, entry in ipairs(groupSlots(layout, "sit") or {}) do
        if type(entry.box) == "table" then
            local cell = windowCell(window)
            local refs = entry.refs or (entry.ref and { entry.ref }) or {}
            local wanted = {}
            for _, r in ipairs(refs) do
                wanted[string.lower(tostring(r))] = true
            end
            local found = {}
            local RoomView = require("scripts.ProceduralChatter.Spatial.RoomView")
            local view = cell and RoomView.peek(cell, "SermonAudience.expandSitSlots")
            if view then
                for _, r in ipairs(refs) do
                    for _, facts in ipairs(RoomView.byRecord(view, r, true)) do
                        if wanted[string.lower(facts.recordId)] then
                            local obj = RoomView.resolve(view, facts)
                            if obj and boxContains(entry.box, obj.position) then found[#found + 1] = obj end
                        end
                    end
                    wanted[string.lower(tostring(r))] = nil
                end
            end
            table.sort(found, function(a, b)
                local pa, pb = a.position, b.position
                if pa.x ~= pb.x then return pa.x < pb.x end
                if pa.y ~= pb.y then return pa.y < pb.y end
                return pa.z < pb.z
            end)
            for _, obj in ipairs(found) do
                out[#out + 1] = { objectId = tostring(obj.id), slot = entry.slot }
            end
            if #found == 0 then
                PCLog.warn("[SermonAudience] box sit entry matched no seats in window %s",
                    tostring(window.audienceKey))
            end
        else
            out[#out + 1] = entry
        end
    end
    return out
end


function SermonAudience.getSitSlots(window)
    if not window then return nil end
    if window.sitSlots then return window.sitSlots end
    local layout = SermonAudience.getLayout(window)
    if not layout then return nil end
    local slots = expandSitSlots(window, layout)
    window.sitSlots = slots
    local cached = windowCache[window.audienceKey]
    if cached then cached.sitSlots = slots end
    return slots
end

local function reserveLayoutSeats(window, layout)
    local reserved = {}
    for _, entry in ipairs(SermonAudience.getSitSlots(window) or {}) do
        local obj = entry.objectId and world.getObjectByFormId("FormId:" .. tostring(entry.objectId))
            or objectForRef(windowCell(window), entry.ref, entry.near)
        local slotIndex = tonumber(entry.slot) or 1
        if obj and obj:isValid() then
            local stoolKey = SittingSeatUtils.getObjId(obj)
            reserved[stoolKey] = reserved[stoolKey] or {}
            reserved[stoolKey][slotIndex] = true
            reservedByStool[stoolKey] = reservedByStool[stoolKey] or {}
            reservedByStool[stoolKey][slotIndex] = true
        else
            PCLog.debug("[SermonAudience] unresolvable sit ref %s in window %s", tostring(entry.ref),
                tostring(window.audienceKey))
        end
    end
    reservedSeats[window.audienceKey] = reserved
end

local function releaseReservations(window)
    local reserved = reservedSeats[window.audienceKey]
    reservedSeats[window.audienceKey] = nil
    if not reserved then return end
    for stoolKey, slots in pairs(reserved) do
        for slotIndex in pairs(slots) do

            local stillHeld = false
            for _, other in pairs(reservedSeats) do
                if other[stoolKey] and other[stoolKey][slotIndex] then
                    stillHeld = true
                    break
                end
            end
            if not stillHeld and reservedByStool[stoolKey] then
                reservedByStool[stoolKey][slotIndex] = nil
                if next(reservedByStool[stoolKey]) == nil then
                    reservedByStool[stoolKey] = nil
                end
            end
        end
    end
end



function SermonAudience.isSlotReserved(stoolId, slotIndex)
    if not stoolId then return false end
    local slots = reservedByStool[tostring(stoolId)]
    if not slots then return false end
    if slotIndex == nil then return next(slots) ~= nil end
    return slots[tonumber(slotIndex)] == true
end












local function cachedPlacement(window, purpose)
    if not (window and window.gathering and window.cellKey) then return nil end
    window.cachedPlacements = window.cachedPlacements or {}
    local cached = window.cachedPlacements[purpose]
    if cached ~= nil then return cached or nil end
    local placement, status, reason = SpatialPlacementResolver.resolveBinding(
        "gathering", window.gathering, window.cellKey, purpose)
    if placement and placement.status == "hit" then
        window.cachedPlacements[purpose] = placement
        PCLog.debug("[SermonAudience] cached %s placement window=%s key=%s", purpose,
            tostring(window.audienceKey), tostring(placement.placementKey))
        return placement
    end
    window.cachedPlacements[purpose] = false
    PCLog.debug("[SermonAudience] no cached %s placement window=%s status=%s reason=%s", purpose,
        tostring(window.audienceKey), tostring(status), tostring(reason))
    return nil
end





local BLOCKING_INTENTS = {
    "assignedSeat", "assignedBed", "convPartner", "convReturn", "sequenceReturn",
    "waitWrapUp", "scheduleDeparture", "pendingTransitionWalk", "pendingArrivalWalk",
    "pendingExteriorTravel", "sequenceAction",
    "seatedSequence",
}

function SermonAudience.isEligible(actor, window)
    if not (actor and Utils.isObjValid(actor)) then return false, "invalid" end
    if not types.NPC.objectIsInstance(actor) then return false, "not_npc" end
    if Block.isBlocked(actor.id) then return false, "foreign_control" end


    for _, player in ipairs(world.players or {}) do
        if player.id == actor.id then return false, "player" end
    end
    if not require('scripts.ProceduralChatter.Shared.TrackPolicy').serves('attend', actor.id) then return false, 'track_owned' end
    if actor.id == window.preacherNpcId then return false, "preacher" end
    if SequenceRunQuery.playsIn(actor.id) and not SequenceRunQuery.allowsConversation(actor.id) then
        return false, "run"
    end
    if SequenceRoutineHold.isHeld(actor.id) then return false, "routine_hold" end
    if NPCState.isHostile(actor.id) then return false, "hostile" end
    if Blacklist.isHostileByDefault(actor) then return false, "hostile_default" end
    if Blacklist.isCompanion(actor) then return false, "companion" end

    if require("scripts.ProceduralChatter.Managers.SittingGlobal").isStandingUp(actor.id) then
        return false, "standing_up"
    end



    local snapshot = intentSnapshot(actor.id)
    for _, key in ipairs(BLOCKING_INTENTS) do
        if snapshot[key] ~= nil then return false, key end
    end
    local own = snapshot[INTENT_KEY]
    if own and own.audienceKey ~= window.audienceKey then return false, "other_window" end
    return true
end





local function writeIntent(actor, data)
    PCIntentStore.set(actor.id, INTENT_KEY, data)
    actor:sendEvent("PC_HTNIntentDirty", {})
end

local function yawFromFacing(window, slot)
    local facing = slot.facing
    local layout = window.layoutData
    if not facing and type(layout) == "table" then facing = layout.facing end
    local pos = slot.position
    if not (type(facing) == "table" and type(pos) == "table") then return nil end
    local dx = (tonumber(facing[1]) or 0) - (tonumber(pos[1]) or 0)
    local dy = (tonumber(facing[2]) or 0) - (tonumber(pos[2]) or 0)
    if dx == 0 and dy == 0 then return nil end

    return math.atan2(dx, dy)
end


local function slotFacing(window, slot)
    local layout = SermonAudience.getLayout(window)
    local f = slot.facing or (layout and layout.facing)
    if type(f) ~= "table" or not (tonumber(f[1]) and tonumber(f[2])) then return nil end
    return { x = tonumber(f[1]), y = tonumber(f[2]), z = tonumber(f[3]) or 0 }
end



function SermonAudience.facedSeats(cell, cellKey)
    local out = {}
    local venue = { cell = cell, cellKey = cellKey, audienceKey = "bake|" .. tostring(cellKey) }
    for name, layout in pairs(ProfileResolver.getGatheringAttendance(profileContext(venue, "activity"))) do
        local window = { cell = cell, cellKey = cellKey, audienceKey = venue.audienceKey, layout = name,
            layoutData = layout }
        for _, slot in ipairs(expandSitSlots(window, layout)) do
            local facing = slotFacing(window, slot)
            local obj = facing and (slot.objectId and world.getObjectByFormId("FormId:" .. tostring(slot.objectId))
                or objectForRef(cell, slot.ref, slot.near))
            if obj and obj:isValid() then
                out[#out + 1] = { objectId = seatObjectId(obj), slotIndex = tonumber(slot.slot) or 1, facing = facing }
            end
        end
    end
    return out
end

local function assignKneelStand(window, actor, group, index, slot, exact)


    local authored = type(slot.position) == "table" and slot.position or {}
    local pos = { x = tonumber(authored[1] or authored.x),
                  y = tonumber(authored[2] or authored.y),
                  z = tonumber(authored[3] or authored.z) }
    local yaw = tonumber(slot.yaw) or yawFromFacing(window, slot)
    local placement = not exact and cachedPlacement(window, "target")
    local useCached = false
    if placement and placement.position and pos.x and pos.y and pos.z
        and (placement.kind == "sequenceTarget" or placement.kind == "pointSet")
        and math.abs(placement.position.x - pos.x) <= 1
        and math.abs(placement.position.y - pos.y) <= 1
        and math.abs(placement.position.z - pos.z) <= 1 then
        window.cachedConsumed = window.cachedConsumed or {}
        if not window.cachedConsumed.target then
            window.cachedConsumed.target = true
            useCached = true
        end
    end
    local data = {
        mode = group,
        gathering = window.gathering,
        role = window.attendRole,
        slotKey = string.format("%s:%d", tostring(group), tonumber(index) or 0),
        preacherNpcId = window.preacherNpcId and tostring(window.preacherNpcId) or nil,
        sourceToken = window.sourceToken,
        audienceKey = window.audienceKey,
        layout = window.layout,
        group = group,
        index = index,
        pos = pos,
        yaw = yaw,
        animation = slot.animation,
        mask = tonumber(slot.mask),
        since = now(),
        cellKey = window.cellKey,
        cachedPlacementKey = useCached and placement.placementKey or nil,
        cachedCandidateId = useCached and placement.candidateId or nil,
    }
    if not data.pos.x then return false, "bad_position" end
    writeIntent(actor, data)
    NPCState.set(actor.id, LABEL)
    occupancy[slotKey(window.cellKey, window.layout, group, index)] = {
        npcId = actor.id,
        audienceKey = window.audienceKey,
        since = data.since,
    }
    pendingPlacements[pendingPlacementKey(window, group, index)] = nil

    local PostArrivalCoordinator = require("scripts.ProceduralChatter.Schedule.PostArrivalCoordinator")
    if not PostArrivalCoordinator.queueArrivalWalkForSermon(actor, data.pos, data.yaw) then
        PCLog.debug("[SermonAudience] walk queue failed for %s", tostring(actor.recordId))
    end
    return true
end







local function writeSitAttendance(window, actor, index, baked)
    writeIntent(actor, {
        mode = "sit",
        gathering = window.gathering,
        role = window.attendRole,
        slotKey = string.format("sit:%d", tonumber(index) or 0),
        preacherNpcId = window.preacherNpcId and tostring(window.preacherNpcId) or nil,
        sourceToken = window.sourceToken,
        audienceKey = window.audienceKey,
        layout = window.layout,
        group = "sit",
        index = index,
        cellKey = window.cellKey,
        since = now(),
        seatedIdles = window.seatedIdles,
        cachedPlacementKey = baked and baked.placementKey or nil,
        cachedCandidateId = baked and baked.candidateId or nil,
    })
    occupancy[slotKey(window.cellKey, window.layout, "sit", index)] = {
        npcId = actor.id,
        audienceKey = window.audienceKey,
        since = now(),
        pending = not baked or nil,
    }
end




local function sitSlotObject(window, slot)
    if slot.objectId then return world.getObjectByFormId("FormId:" .. tostring(slot.objectId)) end
    local known = window.sitSlotObjects and window.sitSlotObjects[slot]
    if known == false then return nil end
    if known and Utils.isGameObjectValid(known) then return known end
    local cell = windowCell(window)
    local obj = objectForRef(cell, slot.ref, slot.near)
    if obj or cell then
        if not window.sitSlotObjects then
            window.sitSlotObjects = {}
            local cached = windowCache[window.audienceKey]
            if cached then cached.sitSlotObjects = window.sitSlotObjects end
        end
        window.sitSlotObjects[slot] = obj or false
    end
    return obj
end

local function sitSlotObjectId(window, slot)
    local obj = sitSlotObject(window, slot)
    return obj and obj:isValid() and seatObjectId(obj) or nil
end



local function bakedSeatTarget(window, actor, slot)
    local chairId = sitSlotObjectId(window, slot)
    if not chairId then return nil, "seat_unresolved" end
    return require("scripts.ProceduralChatter.Managers.SittingTrackBindings").resolveTrackBinding(actor,
        window.cellKey, { objectId = chairId, slotIndex = tonumber(slot.slot) or 1,
            facing = slotFacing(window, slot) })
end





function SermonAudience.assignBakedSeat(window, actor, wanted, binding)
    local group, index = tostring(wanted or ""):match("^(%w+):(%d+)$")
    index = tonumber(index)
    if group ~= "sit" or not index or not binding then return false, "invalid_slot" end
    verifyOccupancyForWindow(window)
    local holder = occupiedIndexes(window, "sit")[index]
    if holder and holder.npcId ~= actor.id then return false, "slot_taken" end
    local ok, reason = require("scripts.ProceduralChatter.Managers.SittingGlobal").claimBakedSeatForBackground(
        actor.id, binding.placementKey, {
            guaranteed = true, purpose = "seat", candidateId = binding.candidateId,
            cellKey = binding.cellKey, actor = actor,
            attendanceWindowId = window.audienceKey,
        })
    if not ok then return false, reason end
    writeSitAttendance(window, actor, index, binding)
    require("scripts.ProceduralChatter.Managers.AudienceFocus").notifySeated(actor.id)
    return true
end



local function assignSit(window, actor, index, slot)
    local target, why = bakedSeatTarget(window, actor, slot)
    if not target then return false, why end
    local npcId, audienceKey = actor.id, window.audienceKey
    local asked, refused = require("scripts.ProceduralChatter.Managers.SittingGlobal").walkToAttendanceSeat(actor,
        target.seatBinding, audienceKey, function(ok, reason)
            if ok then
                SermonAudience.onSeatClaimed(npcId, audienceKey)
            else
                SermonAudience.onSeatRefused(npcId, audienceKey, reason)
            end
        end)
    if not asked then return false, refused end
    writeSitAttendance(window, actor, index, nil)
    return true
end

function SermonAudience.previewPlacement(window, actor, wanted)
    local layout = SermonAudience.getLayout(window)
    if not layout then return nil, 'no_layout' end
    local occupied = 0
    verifyOccupancyForWindow(window)
    for _, entry in pairs(occupancy) do
        if entry.audienceKey == window.audienceKey then occupied = occupied + 1 end
    end
    occupied = occupied + countPendingForWindow(window, actor and actor.id)
    if occupied >= (tonumber(window.audience.capacity) or math.huge) then return nil, 'full' end
    local sitBarred = actor and SittingEligibility.isActorBlacklisted(actor)
    for _, group in ipairs(GROUP_ORDER) do
        local slots
        if group == 'sit' then
            slots = not sitBarred and SermonAudience.getSitSlots(window) or nil
        else
            slots = groupSlots(layout, group)
        end
        local taken = occupiedIndexes(window, group)
        for index, slot in ipairs(slots or {}) do
            local key = group .. ':' .. index
            if not taken[index] and not pendingSlotTaken(window, group, index, actor)
                and not seatDeclined(window, group, index, actor)
                and (not wanted or wanted == key) then
                if group == 'sit' then
                    local target = bakedSeatTarget(window, actor, slot)
                    if target then
                        target.cellKey, target.layout = window.cellKey, window.layout
                        target.attendance = { audienceKey = window.audienceKey, slot = key }
                        return target
                    end
                else
                    local p = slot.position or {}
                    local pos = { x = tonumber(p.x or p[1]), y = tonumber(p.y or p[2]), z = tonumber(p.z or p[3]) }
                    if pos.x and pos.y and pos.z then
                        return { position = pos, yaw = tonumber(slot.yaw) or yawFromFacing(window, slot),
                            source = 'track_attend', cellKey = window.cellKey, layout = window.layout,
                            attendance = { audienceKey = window.audienceKey, slot = key } }
                    end
                end
            end
        end
    end
    return nil, 'no_slots'
end




function SermonAudience.seatNow(window, actor, wanted)
    local target, reason = SermonAudience.previewPlacement(window, actor, wanted)
    if not (target and target.seatBinding) then return false, reason or "no_baked_seat" end
    return SermonAudience.assignBakedSeat(window, actor, target.attendance.slot, target.seatBinding)
end





function SermonAudience.assignSlot(window, actor, wanted, opts)
    local layout = SermonAudience.getLayout(window)
    if not layout then return false, "no_layout" end
    local capacity = tonumber(window.audience.capacity) or math.huge

    local function countAssigned()
        verifyOccupancyForWindow(window)
        local assigned = 0
        for _, entry in pairs(occupancy) do
            if entry.audienceKey == window.audienceKey then assigned = assigned + 1 end
        end
        if assigned == 0 then

            assigned = rebuildOccupancy(window)
        end
        return assigned
    end

    if countAssigned() + countPendingForWindow(window, actor and actor.id) >= capacity then
        return false, "full"
    end



    local sitBarred = SittingEligibility.isActorBlacklisted(actor)
    for _, group in ipairs(GROUP_ORDER) do
        local slots
        if group == "sit" then
            slots = not sitBarred and SermonAudience.getSitSlots(window) or nil
        else
            slots = groupSlots(layout, group)
        end
        if slots then
            local taken = occupiedIndexes(window, group)
            for index, slot in ipairs(slots) do
                if not taken[index] and not pendingSlotTaken(window, group, index, actor)
                    and not seatDeclined(window, group, index, actor)
                    and (not wanted or wanted == group .. ":" .. index) then
                    local ok, reason
                    if group == "sit" then
                        if opts and opts.place then
                            local target
                            target, reason = bakedSeatTarget(window, actor, slot)
                            if target then
                                ok, reason = SermonAudience.assignBakedSeat(window, actor, "sit:" .. index,
                                    target.seatBinding)
                            end
                        else
                            ok, reason = assignSit(window, actor, index, slot)
                        end
                    else
                        ok, reason = assignKneelStand(window, actor, group, index, slot, wanted ~= nil)
                    end
                    if ok then return true end
                    PCLog.debug("[SermonAudience] slot %s[%d] rejected for %s: %s", group, index,
                        tostring(actor.recordId), tostring(reason))
                end
            end
        end
    end
    return false, "no_slots"
end




function SermonAudience.onSeatRefused(npcId, audienceKey, reason)
    audienceKey = SermonAudience.currentAudienceKey(audienceKey)
    for key, entry in pairs(occupancy) do
        if entry.npcId == npcId and entry.audienceKey == audienceKey then
            occupancy[key] = nil
        end
    end


    local own = PCIntentStore.getKey(npcId, INTENT_KEY)
    local actor = liveActor(npcId)
    if own and own.audienceKey == audienceKey and own.mode == "sit" then
        local index = tonumber(own.index)
        if index then
            local byActor = declinedSeats[audienceKey] or {}
            declinedSeats[audienceKey] = byActor
            byActor[tostring(npcId)] = byActor[tostring(npcId)] or {}
            byActor[tostring(npcId)][index] = tostring(reason)
        end
        PCIntentStore.clearKey(npcId, INTENT_KEY)
        if actor then actor:sendEvent("PC_HTNIntentDirty", {}) end
    end
    PCLog.debug("[SermonAudience] seat refused npc=%s window=%s reason=%s",
        tostring(npcId), tostring(audienceKey), tostring(reason))
    if actor and SermonAudience.isWindowLive(audienceKey) then
        local window = windowCache[audienceKey]
        if window and SermonAudience.isEligible(actor, window) then
            SermonAudience.assignSlot(window, actor)
        end
    end
end


function SermonAudience.onSeatClaimed(npcId, audienceKey)
    audienceKey = SermonAudience.currentAudienceKey(audienceKey)
    if Block.isBlocked(npcId) or NPCState.isHostile(npcId) then
        require("scripts.ProceduralChatter.Managers.SittingGlobal").forceRelease(npcId, true)
        SermonAudience.releaseListener(npcId, "seat_claim_preempted")
        return
    end
    local key
    for slot, entry in pairs(occupancy) do
        if entry.npcId == npcId and entry.audienceKey == audienceKey then
            key = slot
            entry.pending = nil
            break
        end
    end


    local own = PCIntentStore.getKey(npcId, INTENT_KEY)
    if not (own and own.audienceKey == audienceKey) then
        local actor = liveActor(npcId)
        if actor then
            writeIntent(actor, { mode = "sit", audienceKey = audienceKey, since = now() })
        end
    end
    if key then
        PCLog.debug("[SermonAudience] seat claimed npc=%s window=%s slot=%s", tostring(npcId),
            tostring(audienceKey), tostring(key))
    end
end









local function attendanceTeardownInstant(npcId)
    return require("scripts.ProceduralChatter.Schedule.Track.TrackCursor").pastSmoothWindow(npcId)
end



local function resolveSnap(actor, anchor)
    if not (anchor and tonumber(anchor.x)) then return nil end
    if string.lower(tostring(anchor.cellKey)) ~= string.lower(tostring(NPCState.currentCellNameForProfile(actor))) then
        return nil
    end
    return {
        pos = util.vector3(anchor.x, anchor.y, anchor.z),
        rot = anchor.yaw and util.transform.rotateZ(anchor.yaw) or actor.rotation,
    }
end





local function returnAfterStand(npcId, anchor)
    local actor = liveActor(npcId)
    if not (actor and Utils.isObjValid(actor)) then return false end


    if anchor == nil and require("scripts.ProceduralChatter.Shared.WaitRuntime").isHolding() then
        require("scripts.ProceduralChatter.Managers.WaitCleanup").deferWanderRestore(npcId)
        return true
    end
    PCIntentStore.set(npcId, "sequenceReturn", {
        anchor = anchor, restoreWander = true, createdAt = core.getSimulationTime(),
        deadlineGameTime = core.getGameTime()
            + require("scripts.ProceduralChatter.Schedule.RelocatorState").DEFAULT_GRACE_DURATION * 3600,
    })
    actor:sendEvent("PC_HTNIntentDirty", { key = "sequenceReturn" })
    return true
end




function SermonAudience.releaseListener(npcId, reason)
    SermonAudience.cancelPendingPlacement(npcId)
    local data = PCIntentStore.getKey(npcId, INTENT_KEY)
    PCIntentStore.clearKey(npcId, INTENT_KEY)
    local actor = liveActor(npcId)
    require("scripts.ProceduralChatter.Managers.SittingGlobal").cancelSeatQuestion(npcId)
    local seat = PCIntentStore.getKey(npcId, "assignedSeat")

    local walksBack = false
    if seat and seat.attendanceWindowId
        and (not data or (data.mode == "sit" and seat.attendanceWindowId == data.audienceKey)) then
        local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
        if actor and Utils.isObjValid(actor) then


            local anchor = require("scripts.ProceduralChatter.Managers.SequenceManager").resolveTeardownAnchor(
                actor, (data and data.gathering and SequenceLibrary[data.gathering]) or {})
            local snap = attendanceTeardownInstant(npcId) and resolveSnap(actor, anchor) or nil
            if snap then anchor = nil end
            walksBack = true
            SittingGlobal.onCancelSittingForNpc({ npc = actor, reason = "attend_end", force = true,
                standExitPos = seat.entryAnchor or seat.exitPos or seat.approachPos, snapTo = snap,
                onStandComplete = function() return returnAfterStand(npcId, anchor) end })
        else

            SittingGlobal.forceRelease(npcId, true)
        end
    end
    if NPCState.get(npcId) == LABEL then
        NPCState.clear(npcId)
    end
    if actor then actor:sendEvent("PC_HTNIntentDirty", {}) end
    for key, entry in pairs(occupancy) do
        if entry.npcId == npcId then occupancy[key] = nil end
    end
    if data and not walksBack then
        require("scripts.ProceduralChatter.Chooser.Endings").ended(npcId, "attendance_released")
    end
    PCLog.debug("[SermonAudience] released npc=%s reason=%s", tostring(npcId), tostring(reason))
    return true
end


local function audienceKeyOf(windowOrRun)
    if windowOrRun == nil then return nil end
    if type(windowOrRun) ~= "table" then return tostring(windowOrRun) end
    if windowOrRun.audienceKey then return windowOrRun.audienceKey end
    local policy = windowOrRun.routinePolicy
    local role = policy and policy.role
    if not role then
        local roles = {}
        for key in pairs(windowOrRun.participants or {}) do roles[#roles + 1] = key end
        table.sort(roles)
        role = roles[1]
    end
    local participant = windowOrRun.participants and windowOrRun.participants[role]
    local npcId = participant and participant.npcId
    if npcId then
        return tostring(npcId) .. "|" .. tostring(windowOrRun.sourceToken or windowOrRun.runId)
    end
    if windowOrRun.runId then return tostring(windowOrRun.runId) end
    return nil
end



function SermonAudience.clearAudience(windowOrRun, reason)
    local audienceKey = audienceKeyOf(windowOrRun)
    if not audienceKey then return end
    local audiencePrefix = tostring(audienceKey) .. "|"
    for key in pairs(pendingPlacements) do
        if string.sub(key, 1, #audiencePrefix) == audiencePrefix then pendingPlacements[key] = nil end
    end
    declinedSeats[audienceKey] = nil
    local window = windowCache[audienceKey]
    if not window and type(windowOrRun) == "table" and windowOrRun.cellKey then
        window = windowOrRun
    end
    if window then
        verifyOccupancyForWindow(window)
    end
    local released = {}
    for key, entry in pairs(occupancy) do
        if entry.audienceKey == audienceKey then
            released[entry.npcId] = true
            occupancy[key] = nil
        end
    end

    for _, actor in ipairs(world.activeActors or {}) do
        local data = PCIntentStore.getKey(actor.id, INTENT_KEY)
        if data and data.audienceKey == audienceKey then
            released[actor.id] = true
        end
    end
    for npcId in pairs(released) do
        SermonAudience.releaseListener(npcId, "window_end")
    end
    if window then
        releaseReservations(window)
    else


        releaseReservations({ audienceKey = audienceKey })
    end
    sweptWindows[audienceKey] = nil
    windowCache[audienceKey] = nil
    for gKey, liveKey in pairs(adoptedGuestKeys) do
        if liveKey == audienceKey then adoptedGuestKeys[gKey] = nil end
    end
end





function SermonAudience.adoptGuests(window)
    if not (window and window.cellKey and window.gathering) or window.guest then return 0 end
    local gKey = guestKey(window.cellKey, window.gathering)
    local venue = guestVenues[gKey]
    if venue and venue.layout ~= window.layout then return 0 end
    adoptedGuestKeys[gKey] = window.audienceKey
    local count = 0
    local moved = {}
    for key, entry in pairs(occupancy) do
        if entry.audienceKey == gKey then moved[#moved + 1] = key end
    end
    for _, key in ipairs(moved) do
        local entry = occupancy[key]
        occupancy[key] = nil
        local group, index = string.match(key, "|([^|]+)|(%d+)$")
        entry.audienceKey = window.audienceKey
        occupancy[group and slotKey(window.cellKey, window.layout, group, index) or key] = entry
    end
    local pending = {}
    for key, entry in pairs(pendingPlacements) do
        if entry.audienceKey == gKey then pending[#pending + 1] = key end
    end
    for _, key in ipairs(pending) do
        local entry = pendingPlacements[key]
        pendingPlacements[key] = nil
        local group, index = string.match(entry.slot or "", "^(%w+):(%d+)$")
        if group then
            entry.audienceKey = window.audienceKey
            pendingPlacements[pendingPlacementKey(window, group, index)] = entry
        end
    end
    for _, actor in ipairs(world.activeActors) do
        local data = PCIntentStore.getKey(actor.id, INTENT_KEY)
        if data and data.audienceKey == gKey then
            data.audienceKey = window.audienceKey
            data.preacherNpcId = tostring(window.preacherNpcId)
            data.sourceToken = window.sourceToken
            PCIntentStore.set(actor.id, INTENT_KEY, data)
            count = count + 1
        end
        local seat = PCIntentStore.getKey(actor.id, "assignedSeat")
        if seat and seat.attendanceWindowId == gKey then
            seat.attendanceWindowId = window.audienceKey
            PCIntentStore.set(actor.id, "assignedSeat", seat)
        end
    end
    if count > 0 or #moved > 0 then
        print(string.format("[SermonAudience] window=%s adopted guests=%d slots=%d venue=%s",
            tostring(window.audienceKey), count, #moved, gKey))
    end
    return count
end





local function sweepCandidates(window)
    local candidates = {}
    for _, actor in ipairs(world.activeActors or {}) do
        local cellKey = normalizedCell(actor)
        local own = PCIntentStore.getKey(actor.id, INTENT_KEY)
        if cellKey and string.lower(tostring(cellKey)) == string.lower(tostring(window.cellKey))
            and not (own and own.audienceKey == window.audienceKey) then
            local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
            local eligible = false
            if not Track.boundToWindow(actor, window) and Track.servesGoal('attend', actor.id) then
                local ok, reason = SermonAudience.isEligible(actor, window)
                if ok then
                    eligible = true
                elseif reason == "assignedSeat" and NPCState.isSitting(actor.id) then
                    PCLog.debug("[SermonAudience] releasing ambient seat for %s to join window=%s",
                        tostring(actor.recordId), tostring(window.audienceKey))


                    require('scripts.ProceduralChatter.Managers.SittingGlobal').onCancelSittingForNpc({
                        npc = actor, reason = 'attend_join', force = true,


                        onStandComplete = function()
                            return SermonAudience.isWindowLive(window.audienceKey)
                                and SermonAudience.isEligible(actor, window)
                                and SermonAudience.assignSlot(window, actor) == true
                        end })
                else
                    PCLog.debug("[SermonAudience] sweep skip %s reason=%s", tostring(actor.recordId), tostring(reason))
                end
            end
            if eligible then
                local delta = window.preacherActor and (actor.position - window.preacherActor.position) or nil
                local dist = delta and math.sqrt(delta.x * delta.x + delta.y * delta.y) or 0
                candidates[#candidates + 1] = { actor = actor, dist = dist }
            end
        end
    end
    table.sort(candidates, function(a, b)
        if a.dist ~= b.dist then return a.dist < b.dist end
        return tostring(a.actor.id) < tostring(b.actor.id)
    end)
    return candidates
end

function SermonAudience.sweepWindow(window, opts)
    opts = opts or {}
    if not window then return 0 end
    local layout = SermonAudience.getLayout(window)
    if not layout then return 0 end



    if not sweptWindows[window.audienceKey] then
        reserveLayoutSeats(window, layout)
        sweptWindows[window.audienceKey] = true
    end

    local Track = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector')
    local bound = {}
    for _, actor in ipairs(world.activeActors) do
        if types.NPC.objectIsInstance(actor) and normalizedCell(actor) == window.cellKey
            and Track.boundToWindow(actor, window) then bound[#bound + 1] = actor end
    end
    table.sort(bound, function(a, b) return tostring(a.id) < tostring(b.id) end)
    for _, actor in ipairs(bound) do Track.startSegment(actor) end
    local candidates = window.audience.open ~= false and sweepCandidates(window) or {}
    local assigned = 0
    local reasons = {}
    local capacity = tonumber(window.audience.capacity) or math.huge
    for _, candidate in ipairs(candidates) do
        if assigned >= capacity then
            reasons.full = (reasons.full or 0) + 1
        else
            local ok, reason = SermonAudience.assignSlot(window, candidate.actor)
            if ok then
                assigned = assigned + 1
            else
                local key = tostring(reason or "unknown")
                reasons[key] = (reasons[key] or 0) + 1
            end
        end
    end


    if #candidates > 0 or assigned > 0 or opts.initial then
        local parts = {}
        for key, count in pairs(reasons) do
            parts[#parts + 1] = string.format("%s:%d", key, count)
        end
        table.sort(parts)
        local summary = string.format(
            "[SermonAudience] sweep window=%s layout=%s candidates=%d assigned=%d reasons=%s",
            tostring(window.audienceKey), describeLayout(window, layout), #candidates, assigned,
            #parts > 0 and table.concat(parts, ",") or "-")
        lastSweepSummary = summary
        print(summary)
    end
    return assigned
end




local arrivalSkipLogged = {}

function SermonAudience.tryJoinArrival(npc)
    if not (npc and Utils.isObjValid(npc)) then return false end
    local window = SermonAudience.findWindowForCell(NPCState.currentCellNameForProfile(npc))
    if not window then return false end
    local held = PCIntentStore.getKey(npc.id, INTENT_KEY)
    if held and held.audienceKey == window.audienceKey then return false end

    if window.audience.open == false
        and not require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').boundToWindow(npc, window) then
        return false
    end
    local eligible, reason = SermonAudience.isEligible(npc, window)
    if not eligible then
        local key = tostring(npc.id) .. "|" .. tostring(window.audienceKey)
        if not arrivalSkipLogged[key] then
            arrivalSkipLogged[key] = true
            print(string.format("[SermonAudience] arrival skip npc=%s window=%s reason=%s",
                tostring(npc.recordId), tostring(window.audienceKey), tostring(reason)))
        end
        return false
    end
    local assigned = SermonAudience.assignSlot(window, npc)
    if assigned then
        print(string.format("[SermonAudience] arrival joined window=%s npc=%s",
            tostring(window.audienceKey), tostring(npc.recordId)))
    end
    return assigned == true
end





function SermonAudience.sweepCellForLiveWindows(cellKey)
    if not cellKey then return 0 end
    local total = 0
    for _, window in ipairs(SermonAudience.activeWindows()) do
        if window.audience.sweep ~= false
            and string.lower(tostring(window.cellKey)) == string.lower(tostring(cellKey)) then
            total = total + SermonAudience.sweepWindow(window)
        end
    end
    return total
end


function SermonAudience.maybeSweep(force)
    local t = now()
    if not force and (t - lastSweepAt) < SWEEP_COOLDOWN_SECONDS then return 0 end
    lastSweepAt = t
    local total = 0
    for _, window in ipairs(SermonAudience.activeWindows()) do
        if window.audience.sweep ~= false then
            total = total + SermonAudience.sweepWindow(window)
        end
    end
    return total
end

function SermonAudience.onRunStarted(run)
    local policy = audiencePolicy(run)
    if not policy then return end
    local window, why = buildWindow(run)
    if not window then


        print(string.format("[SermonAudience] window skipped run=%s reason=%s",
            tostring(run and run.runId), tostring(why)))
        return
    end
    local cached = windowCache[window.audienceKey]
    if not (cached and cached.cellKey == window.cellKey) then SermonAudience.adoptGuests(window) end
    local layout = SermonAudience.getLayout(window)
    print(string.format("[SermonAudience] window live key=%s cell=%s layout=%s",
        tostring(window.audienceKey), tostring(window.cellKey),
        describeLayout(window, layout)))
    if layout then
        reserveLayoutSeats(window, layout)
    end


    if window.audience.sweep ~= false and not sweptWindows[window.audienceKey] then
        SermonAudience.sweepWindow(window, { initial = true })
    end
end





function SermonAudience.getDiagnostics()
    local windows = {}
    for _, window in ipairs(SermonAudience.activeWindows()) do
        local rows = {}
        for key, entry in pairs(occupancy) do
            if entry.audienceKey == window.audienceKey then
                rows[#rows + 1] = { slot = key, npcId = entry.npcId, since = entry.since }
            end
        end
        windows[#windows + 1] = {
            audienceKey = window.audienceKey,
            runId = window.runId,
            cellKey = window.cellKey,
            layout = window.layout,
            hasLayout = SermonAudience.getLayout(window) ~= nil,
            attendees = rows,
        }
    end
    return windows
end






function SermonAudience.dumpDiagnostics()
    local occupancyCount = 0
    for _ in pairs(occupancy) do occupancyCount = occupancyCount + 1 end
    local reservedStools = 0
    for _ in pairs(reservedByStool) do reservedStools = reservedStools + 1 end
    local sweptCount = 0
    for _ in pairs(sweptWindows) do sweptCount = sweptCount + 1 end
    local player = world.players[1]
    local playerCell = (player and player.cell)
        and NPCState.currentCellNameForProfile(player) or "?"
    print(string.format("[SermonAudience] build=%s playerCell=%s occupancy=%d reservedStools=%d swept=%d",
        DIAGNOSTIC_BUILD, tostring(playerCell), occupancyCount, reservedStools, sweptCount))
    local runs = SequenceRunStore.list() or {}
    local gathering = 0
    for _, run in ipairs(runs) do
        if audiencePolicy(run) then
            gathering = gathering + 1
            local window, why = buildWindow(run)
            if window then
                local layout = SermonAudience.getLayout(window)
                local attendees = 0
                for _, entry in pairs(occupancy) do
                    if entry.audienceKey == window.audienceKey then attendees = attendees + 1 end
                end
                print(string.format("[SermonAudience] run=%s src=%s window=%s cell=%s layout=%s attendees=%d",
                    tostring(run.runId), tostring(run.source), tostring(window.audienceKey),
                    tostring(window.cellKey), describeLayout(window, layout), attendees))
            else
                print(string.format("[SermonAudience] run=%s src=%s SKIP reason=%s",
                    tostring(run.runId), tostring(run.source), tostring(why)))
            end
        end
    end
    if gathering == 0 then
        print(string.format("[SermonAudience] no gathering runs in the %d active run(s)", #runs))
    end
    print("[SermonAudience] lastSweep=" .. tostring(lastSweepSummary or "none"))
end

function SermonAudience.reset()
    occupancy = {}
    occupancySweptAt = {}
    guestVenues = {}
    adoptedGuestKeys = {}
    sweptWindows = {}
    windowCache = {}
    reservedSeats = {}
    reservedByStool = {}
    pendingPlacements = {}
    declinedSeats = {}
    lastSweepAt = 0
    lastSweepSummary = nil
    unknownGatheringWarned = {}
    arrivalSkipLogged = {}
end

return SermonAudience
