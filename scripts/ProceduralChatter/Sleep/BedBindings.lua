


local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local world             = require('openmw.world')
local types             = require('openmw.types')
local Eligibility       = require("scripts.ProceduralChatter.Sleep.Eligibility")
local TimeService       = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local FurnitureRegistry = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local Blacklist         = require("scripts.ProceduralChatter.Managers.Blacklist")
local PCLog             = require("scripts.ProceduralChatter.Shared.PCLog")
local ProfileResolver   = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local SpatialIdentity   = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local SpatialBakeStore  = require("scripts.ProceduralChatter.Spatial.SpatialBakeStore")
local FurnitureBakeCodec = require("scripts.ProceduralChatter.Spatial.FurnitureBakeCodec")

return function(BedAssignment)
    local BedBindings = {}





    function BedBindings.assignedHomeCell(npc)
        local recordId = string.lower(tostring(npc and npc.recordId or ""))
        if recordId == "" then return nil end
        local generated = require('scripts.ProceduralChatter.Schedule.GeneratedScheduleManager')
        local home = generated.getHomeCell(recordId)
        if home and home ~= "" then return home end
        local json = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
        home = json.getHomeCell(recordId)
        if home and home ~= "" then return home end
        return nil
    end




    function BedBindings.scheduledSleepCell(npc)
        local recordId = string.lower(tostring(npc and npc.recordId or ""))
        if recordId == "" then return nil end
        local json = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
        local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
        local hour = TimeService.getHour()
        local cell = json.getCurrentAssignment(recordId, TimeService.getDayIndex(), hour)
        if not cell or cell == "" then return nil end
        local details = select(3, json.getCurrentAssignment(recordId, TimeService.getDayIndex(), hour))
        local track = details and details.track
        if not track then return nil end
        local Compiler = require('scripts.ProceduralChatter.Schedule.Track.TrackCompiler')
        local segment = Compiler.current(track, hour)
        if segment and segment.kind == "sleep" then return cell end
        return nil
    end



    local function sameCellKey(a, b)
        local ka = SpatialIdentity.normalizeCellKey(a)
        local kb = SpatialIdentity.normalizeCellKey(b)
        if not ka or not kb then return false end
        return string.lower(ka) == string.lower(kb)
    end






    function BedBindings.isEntitledToSleepInCell(npc, cellKey, isExterior)
        if not npc then return false end
        local key = cellKey or SpatialIdentity.normalizeCellKey(npc.cell)
        if not key or key == "" then return false end
        if isExterior == nil then isExterior = npc.cell and npc.cell.isExterior == true end
        if not isExterior then
            local originCell = NPCState.loadNativeOrigin(npc)
            if originCell and sameCellKey(originCell, key) then return true end
        end
        local homeCell = BedAssignment.assignedHomeCell(npc)
        if homeCell and sameCellKey(homeCell, key) then return true end
        local sleepCell = BedAssignment.scheduledSleepCell(npc)
        if sleepCell and sameCellKey(sleepCell, key) then return true end
        return false
    end

    function BedBindings.reserveTrackBinding(npc, binding)
        if npc and Block.isBlocked(npc.id) then return false, "foreign_control" end
        if not (npc and binding and binding.objectId) then return false, 'bad_binding' end
        local bed = world.getObjectByFormId('FormId:' .. tostring(binding.objectId))
        if not bed or not bed:isValid() then return false, 'missing_bed' end
        if not require('scripts.ProceduralChatter.Sleep.BedRegistry').isBedObject(bed) then
            return false, 'not_sleep_furniture'
        end
        require('scripts.ProceduralChatter.Sleep.BedRegistry').ensureBedRegistered(bed)
        if not FurnitureRegistry.isRegistered(bed) then return false, 'bed_not_registerable' end
        return FurnitureRegistry.reservePendingClaim(bed, npc.id, tonumber(binding.slotIndex) or 1)
    end



    local function poolCandidates(npc, cellKey, pool)
        local Targets = require('scripts.ProceduralChatter.Sequences.SequenceTargetResolver')
        local found = {}
        for _, raw in ipairs(SpatialBakeStore.listRows('bed', cellKey, 64).rows) do
            local object = raw.canonical and raw.canonical.object
            local bed = object and world.getObjectByFormId('FormId:' .. tostring(object.objectId))
            if bed and bed:isValid() and Targets.matchesPool(npc, bed, pool) then
                found[#found + 1] = { candidateId = raw.identity, placementKey = SpatialIdentity.entryKey('bed', raw.identity) }
            end
        end
        return found
    end


    local function reservedCandidate(npc, cellKey)
        local reservation = require('scripts.ProceduralChatter.Sleep.BedPreference').get(npc.id, cellKey)
        if not reservation then return nil end
        local slotIndex = tonumber(reservation.slotIndex) or 1
        for _, raw in ipairs(SpatialBakeStore.listRows('bed', cellKey, 64).rows) do
            local object = raw.canonical and raw.canonical.object
            if object and tostring(object.objectId) == tostring(reservation.objectId)
                and (tonumber(raw.canonical.slotIndex) or 1) == slotIndex then
                return { candidateId = raw.identity, placementKey = SpatialIdentity.entryKey('bed', raw.identity) }
            end
        end
        return nil
    end



    local function cellRoster(npc)
        local roster = { npc.id }
        if npc.cell then
            local tWalk = FrameTiming.mark()
            local cellNpcs = npc.cell:getAll(types.NPC)
            FrameTiming.part("walk.BedBindings.cellRoster", tWalk)
            if WorkCounters.on then WorkCounters.walk("BedBindings.cellRoster", npc.cell, "NPC", #cellNpcs) end
            for _, other in ipairs(cellNpcs) do
                if other.id ~= npc.id then roster[#roster + 1] = other.id end
            end
        end
        return roster
    end

    local function resolveCandidate(npc, cellKey, b, roster)
        local row = SpatialBakeStore.getRow('bed', b.candidateId)
        if not row then return nil, 'stale_binding' end
        local placement, reason = FurnitureBakeCodec.decodeBed(row)
        if not placement then return nil, reason end
        local bed = world.getObjectByFormId('FormId:' .. tostring(placement.object.objectId))
        if not bed or not bed:isValid() or not bed.enabled then return nil, 'missing_bed' end
        local final = placement.final
        local valid, why = BedAssignment.validateBakedBedForRecovery(bed, {
            candidateId = b.candidateId, placementKey = b.placementKey,
            seatedPos = { x = final.position.x, y = final.position.y, z = final.position.z, yaw = final.yaw },
        })
        if not valid then return nil, why end
        local conflict = BedAssignment.checkBakedBedConflicts(npc.id, placement.object.objectId, placement.slotIndex, { roster = roster })
        if conflict then return nil, conflict end
        return { position = final.position, yaw = final.yaw, source = 'track_bed',
            bedBinding = { candidateId = b.candidateId, placementKey = b.placementKey,
                cellKey = cellKey, objectId = tostring(placement.object.objectId),
                slotIndex = tonumber(placement.slotIndex) or 1 } }
    end



    function BedBindings.resolveTrackBinding(npc, cellKey, pool)
        cellKey = cellKey or SpatialIdentity.normalizeCellKey(npc.cell)
        if not ScheduleConfig.SLEEP_MANAGER_ENABLED then return nil, 'sleep_disabled' end
        if Blacklist.isActorBlacklisted(npc, 'sleep') then return nil, 'sleep_policy' end
        if not ProfileResolver.isSubsystemEnabled({ actor = npc, actorRecordId = npc.recordId,
            cellName = cellKey, dayIndex = TimeService.getDayIndex(), hour = TimeService.getHour(), subsystem = 'sleep' }) then
            return nil, 'sleep_profile'
        end
        local binding = SpatialBakeStore.getBinding('npc', npc.id, cellKey, 'bed')
        local learned = binding and binding.canonical
        local roster = cellRoster(npc)
        local target, reason
        if learned then
            target, reason = resolveCandidate(npc, cellKey, learned, roster)
            if target then return target end
        end

        local reserved = reservedCandidate(npc, cellKey)
        if reserved and not (learned and reserved.candidateId == learned.candidateId) then
            target, reason = resolveCandidate(npc, cellKey, reserved, roster)
            if target then return target end
        end
        local candidates = pool and poolCandidates(npc, cellKey, pool) or {}
        for _, b in ipairs(candidates) do
            if not (learned and b.candidateId == learned.candidateId) then
                local t, r = resolveCandidate(npc, cellKey, b, roster)
                if t then
                    PCLog.debug("[BedBindings] pool candidate npc=%s bed=%s slot=%s learned=%s",
                        tostring(npc.recordId), t.bedBinding.objectId, tostring(t.bedBinding.slotIndex), tostring(learned ~= nil))
                    return t
                end
                reason = reason or r
            end
        end
        return nil, reason or 'no_binding'
    end

    function BedBindings.cancelPendingTrackBinding(npcId, binding)
        if not binding then return false end
        local objectId = binding.objectId
        if objectId == nil or objectId == "" then return false end
        FurnitureRegistry.releasePendingClaimById(tostring(objectId), npcId, tonumber(binding.slotIndex) or 1)
        return true
    end


    function BedBindings.serveTrackBinding(npc, teleport, debugState, pool)
        if PCIntentStore.hasKey(npc.id, 'assignedBed') then



            return Eligibility.isBedClaimActuating(npc.id)
        end
        local target, reason = BedAssignment.resolveTrackBinding(npc, nil, pool)
        if not target then
            if reason ~= 'no_binding' then
                PCLog.debug('[ScheduleTrack] bed fallback npc=%s reason=%s', tostring(npc.id), tostring(reason))
            end
            return false
        end
        local b = target.bedBinding
        local reserved, reserveReason = BedAssignment.reserveTrackBinding(npc, b)
        if debugState then
            debugState.reserved = reserved
            debugState.reserveReason = reserveReason
            debugState.target = target
        end
        if not reserved then return false, reserveReason end
        local ok, reason = BedAssignment.claimBakedBedForBackground(npc.id, b.placementKey, {
            guaranteed = true, purpose = 'bed', trackBinding = true,
            candidateId = b.candidateId, cellKey = b.cellKey, actor = npc,
            recordId = npc.recordId, teleport = teleport,
        })
        if debugState then
            debugState.claimed = ok
            debugState.claimReason = reason
        end
        if not ok then
            BedAssignment.cancelPendingTrackBinding(npc.id, b)
            return false, reason
        end
        return true
    end


    return BedBindings
end
