





local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local TrackPolicy = require("scripts.ProceduralChatter.Shared.TrackPolicy")
local SeatPolicy = require("scripts.ProceduralChatter.Shared.SeatPolicy")
local SeatTargets = require("scripts.ProceduralChatter.Shared.SeatTargets")
local SittingSeatUtils = require("scripts.ProceduralChatter.Shared.SittingSeatUtils")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local Reach = {}



local bakeSection = require('openmw.storage').globalSection("PC_SpatialBakeCache")
local held = { cellKey = nil, epoch = nil, version = nil, seats = nil }

function Reach.resetRuntimeState()
    held = { cellKey = nil, epoch = nil, version = nil, seats = nil }
end

local function bakedSeats(cellKey)
    local SpatialBakeStore = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
    local epoch = SpatialBakeStore.getMeta().activeEpoch
    local version = bakeSection:get("v")
    if held.cellKey == cellKey and held.epoch == epoch and held.version == version then return held.seats end
    local seats, seen = {}, {}
    local rows = SpatialBakeStore.listRows("seat", cellKey, math.huge).rows
    if WorkCounters.on then WorkCounters.add("reach.decode", #rows) end
    for _, row in ipairs(rows) do
        local placement = row.epoch == epoch and FurnitureBakeCodec.decodeSeat(row) or nil
        if placement and placement.exit and not SeatTargets.facingOf(placement.targetHash) then
            local object = placement.object
            local objectId = tostring(object.objectId)
            local slotIndex = tonumber(placement.slotIndex) or 1
            local key = objectId .. "#" .. slotIndex
            if not seen[key] then
                seen[key] = true
                seats[#seats + 1] = {
                    candidateId = row.identity, objectId = objectId, slotIndex = slotIndex,
                    position = object.position,
                    ident = SeatPolicy.identity(placement.profileId, object.recordId, object.model),
                    snapshot = SittingSeatUtils.bakedSeatIntent(row, placement),
                }
            end
        end
    end
    held = { cellKey = cellKey, epoch = epoch, version = version, seats = seats }
    return seats
end

local function sitProfile(context)
    if context.sitProfile == nil and context.view then
        local compiled = context.compiled or require("scripts.ProceduralChatter.Chooser.Views").now(context.view)
        context.sitProfile = { allowed = compiled.sitOn, policy = compiled.sitPolicy, radius = compiled.sitRadius }
    end
    if context.sitProfile == nil then
        local npc = context.npc
        local cell = npc.cell
        local effective = ProfileResolver.resolve({
            actor = npc,
            actorRecordId = string.lower(tostring(npc.recordId or "")),
            cell = cell,
            cellName = cell.name or "",
            isExterior = cell.isExterior,
            gridX = cell.gridX,
            gridY = cell.gridY,
            dayIndex = TimeService.getDayIndex(),
            hour = TimeService.getHour(),
            subsystem = "sit",
        })
        local radius = tonumber(effective.sittingRadius)
        context.sitProfile = {
            allowed = ProfileResolver.isSubsystemEnabledEffective(effective, "sit"),
            policy = ProfileResolver.getFurniturePolicyFromEffective(effective, "sit"),
            radius = (radius and radius >= 0) and radius or ScheduleConfig.SIT_SCAN_DISTANCE,
        }
    end
    return context.sitProfile
end



function Reach.maySit(context)
    if context.maySit == nil then
        local npc = context.npc
        local SittingEligibility = require("scripts.ProceduralChatter.Managers.SittingEligibility")
        context.maySit = ScheduleConfig.SITTING_GLOBAL_ENABLED == true and not context.isExterior
            and TrackPolicy.serves('sitting', npc.id)
            and not SittingEligibility.isActorBlacklisted(npc, TimeService.getHour())
            and not require("scripts.ProceduralChatter.Managers.ServicePolicy").isBlockedModMerchant(npc)
            and NPCState.canTakeActivitySeat(npc.id)
            and sitProfile(context).allowed == true
    end
    return context.maySit
end

local function bySeatOrder(a, b)
    if a.score ~= b.score then return a.score < b.score end
    return a.candidateId < b.candidateId
end




function Reach.seats(context, unordered)
    if context.seats then
        if context.seatsUnsorted and not unordered then
            table.sort(context.seats, bySeatOrder)
            context.seatsUnsorted = nil
        end
        return context.seats
    end
    local list = {}
    context.seats = list
    local t = FrameTiming.mark()
    local may = Reach.maySit(context)
    t = FrameTiming.part("reach.maySit", t)
    if not may then return list end
    local npc = context.npc
    local cellKey = SpatialIdentity.normalizeCellKey(npc.cell)
    if not cellKey then return list end
    local SittingGlobal = require("scripts.ProceduralChatter.Managers.SittingGlobal")
    local SeatRoutes = require("scripts.ProceduralChatter.Managers.SeatRoutes")
    local profile = sitProfile(context)
    local pos = npc.position
    local zScale, radiusSquared = ScheduleConfig.SIT_Z_SQUARE_SCALE, profile.radius * profile.radius
    local baked = context.view and context.view.access.seats or bakedSeats(cellKey)
    if WorkCounters.on then WorkCounters.add("reach.seats", #baked) end
    for _, seat in ipairs(baked) do
        if SeatPolicy.allowed(profile.policy, seat.ident, seat.objectId) then
            local p = seat.position
            local dx, dy, dz = p.x - pos.x, p.y - pos.y, math.abs(p.z - pos.z)
            local flat = dx * dx + dy * dy
            local score = SeatPolicy.score(profile.policy, seat.ident, math.sqrt(flat) + dz * dz * zScale)
            if flat + dz * dz < radiusSquared and SittingGlobal.seatSlotFree(seat.objectId, seat.slotIndex, npc.id)
                and not SeatRoutes.isBlocked(npc.id, seat.candidateId) then
                list[#list + 1] = {
                    candidateId = seat.candidateId, objectId = seat.objectId, slotIndex = seat.slotIndex,
                    score = score, snapshot = seat.snapshot,
                }
            end
        end
    end
    if unordered then context.seatsUnsorted = true else table.sort(list, bySeatOrder) end
    FrameTiming.part("reach.scan", t)
    if WorkCounters.on then WorkCounters.add("reach.inRange", #list) end
    return list
end

return Reach
