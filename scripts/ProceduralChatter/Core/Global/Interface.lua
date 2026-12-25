

local ScheduleConfig           = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local core                     = require("openmw.core")
local world                    = require("openmw.world")
local SaveState                = require("scripts.ProceduralChatter.Persistence.SaveState")
local SittingGlobal            = require("scripts.ProceduralChatter.Managers.SittingGlobal")
local TimeService              = require("scripts.ProceduralChatter.Shared.TimeService")
local NPCState                 = require("scripts.ProceduralChatter.State.NPCState")
local types                    = require("openmw.types")
local TrackDirector            = require("scripts.ProceduralChatter.Schedule.Track.TrackDirector")
local GeneratedScheduleManager = require("scripts.ProceduralChatter.Schedule.GeneratedScheduleManager")
local Utils                    = require("scripts.ProceduralChatter.Shared.Utils")
local PCIntentStore            = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local FurnitureProfiles        = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local SittingLog               = require("scripts.ProceduralChatter.Shared.SittingLog")
local JSONScheduleManager      = require("scripts.ProceduralChatter.Schedule.JSONScheduleManager")
local PositionRecorder         = require("scripts.ProceduralChatter.Debug.PositionRecorder")
local FurnitureRegistry        = require("scripts.ProceduralChatter.Shared.FurnitureRegistry")
local SpatialBakeAdmin         = require("scripts.ProceduralChatter.Spatial.SpatialBakeAdmin")
local SpatialPlacementResolver = require("scripts.ProceduralChatter.Spatial.SpatialPlacementResolver")
local SpatialCounters          = require("scripts.ProceduralChatter.Spatial.SpatialCounters")
local WorkCounters             = require("scripts.ProceduralChatter.Shared.WorkCounters")
local IdleBakeCoordinator      = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
local FurnitureBakeQueue       = require("scripts.ProceduralChatter.Spatial.FurnitureBakeQueue")
local SermonAudience           = require("scripts.ProceduralChatter.Managers.SermonAudience")
local ScheduleQueryServer = require('scripts.ProceduralChatter.Schedule.QueryServer')

local FurnitureBakeEnumerator = require("scripts.ProceduralChatter.Spatial.FurnitureBakeEnumerator")



local GlobalInterface = {}


function GlobalInterface.create()
    return {
        getGeneratedProfile = GeneratedScheduleManager.getGeneratedProfile,
        scheduleQuery = ScheduleQueryServer.query,
        scheduleProbe = function(recordId, dayIndex, hour)
            local cell, cellType, details = JSONScheduleManager.getCurrentAssignment(recordId, dayIndex, hour)
            return { cellName = cell, cellType = cellType,
                startHour = details and details.startHour, endHour = details and details.endHour }
        end,
        getTrackDiagnostics = function()
            return require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').diagnostics()
        end,
        generatedScheduleMetadataFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            if opts.mode == "write" then
                return GeneratedScheduleManager.debugWriteRootMetadataFixture(opts.token)
            end
            return GeneratedScheduleManager.debugReadRootMetadataFixture(opts.token)
        end,
        dumpGeneratedSchedules = function()
            GeneratedScheduleManager.dumpAllSchedulesToLog()
        end,
        clearGeneratedSchedules = function()
            GeneratedScheduleManager.clearGeneratedSchedules(); ScheduleQueryServer.invalidateRoster()
            print("[ProceduralChatter] Cleared generated schedules")
        end,
        clearGeneratedScheduleRejections = function()
            GeneratedScheduleManager.clearRejectedCache()
            print("[ProceduralChatter] Cleared generated schedule rejections")
        end,
        auditSaveStateStorage = function()
            return SaveState.auditGlobalStorage()
        end,
        dumpFurnitureProfileDiagnostics = function()
            print(FurnitureProfiles.getDiagnostics())
            if (SittingLog.currentLevel or 0) >= 4 then
                local diag = FurnitureProfiles.getProfileLoadDiagnostics()
                if diag and diag.files then
                    print("[FurnitureProfileDiagnostics] Per-file accept/reject details:")
                    for _, f in ipairs(diag.files) do
                        local rejected = (f.rejectedRows and #f.rejectedRows) or 0
                        local loaded = f.loaded or 0
                        print(string.format("  %s loaded=%d rejected=%d missing=%s",
                            tostring(f.path), loaded, rejected, tostring(f.missing == true)))
                        if f.rejectedRows then
                            for _, r in ipairs(f.rejectedRows) do
                                local rid = r and r.recordId or "?"
                                local reason = r and r.reason or "?"
                                print(string.format("    REJECT record=%s reason=%s", tostring(rid), tostring(reason)))
                            end
                        end
                    end
                end
            end
        end,
        dumpSermonAudience = function()
            require("scripts.ProceduralChatter.Managers.SermonAudience").dumpDiagnostics()
        end,


        audienceKeyFor = function(key)
            return SermonAudience.currentAudienceKey(key)
        end,
        recordPosition = function(name)
            PositionRecorder.record(name)
        end,
        dumpRecordedPositions = function()
            PositionRecorder.dump()
        end,
        clearRecordedPositions = function()
            PositionRecorder.clear()
        end,



        clearSpatialCache = function(opts)
            local result, err = SpatialBakeAdmin.clearSpatialCache(opts)
            if not result then
                print(string.format("[ProceduralChatter] clearSpatialCache failed: %s", tostring(err)))
                return nil, err
            end
            print(string.format(
                "[ProceduralChatter] clearSpatialCache mode=%s kind=%s cell=%s deleted=%d truncated=%s epoch=%d",
                tostring(result.mode), tostring(result.kind), tostring(result.cell),
                tonumber(result.deleted) or 0, tostring(result.truncated), tonumber(result.epoch) or 0))
            return result
        end,
        spatialCacheStatus = function()
            return SpatialBakeAdmin.getStatus()
        end,




        trackDescriptionFixture = function()
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            return TrackDirector.debugDescriptionEquivalence()
        end,
        trackSignatureFixture = function()
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            local startMinute = math.floor((TimeService.getHour() * 60) / 15) * 15
            local function details(revision)
                return {
                    blockToken = "pc_harness_track",
                    track = {
                        startMinute = startMinute,
                        duration = 60,
                        revision = revision,
                        segments = {
                            { offset = 0, finish = 60, kind = "free", warmupMinutes = 0 },
                        },
                    },
                }
            end
            local currentDetails = details(7)
            local current = TrackDirector.describe(currentDetails)
            local target = current and { track = current } or nil
            local staleDetails = details(8)
            return {
                current = current ~= nil,
                sameRevisionAccepted = TrackDirector.isCurrentTrack(target, currentDetails),
                changedRevisionRejected = not TrackDirector.isCurrentTrack(target, staleDetails),
                blockToken = current and current.blockToken or nil,
                segmentIndex = current and current.segmentIndex or nil,
                revision = current and current.revision or nil,
            }
        end,
        bedResolutionFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            local npc = Utils.resolveActorHandle(nil, tostring(opts.npcId or ""))
            if not npc then return nil, "unresolved_actor" end
            if PCIntentStore.hasKey(npc.id, "assignedSeat") then
                return { skipped = "existing_seat_claim" }
            end
            if PCIntentStore.hasKey(npc.id, "assignedBed") then
                return { skipped = "existing_bed_claim" }
            end
            local priorState = NPCState.get(npc.id)
            local BedAssignment = require("scripts.ProceduralChatter.Sleep.BedAssignment")
            local target, reason = BedAssignment.resolveTrackBinding(npc, opts.cellKey)
            if not target then return { resolved = false, reason = reason } end
            local bed = world.getObjectByFormId("FormId:" .. tostring(target.bedBinding.objectId))
            local before = bed and FurnitureRegistry.pendingClaimOwner(bed, target.bedBinding.slotIndex) or nil
            local state = {}
            local served, serveReason = BedAssignment.serveTrackBinding(npc, false, state)
            local after = state.target and bed
                and FurnitureRegistry.pendingClaimOwner(bed, state.target.bedBinding.slotIndex) or nil
            local assignedBedAfter = PCIntentStore.hasKey(npc.id, "assignedBed")
            if assignedBedAfter then
                PCIntentStore.clearKey(npc.id, "assignedBed")
                FurnitureRegistry.releaseByNpc(npc.id)
            end
            NPCState.set(npc.id, priorState)
            return {
                resolved = state.target ~= nil,
                previewPendingBefore = before,
                served = served,
                serveReason = serveReason,
                reserved = state.reserved,
                reserveReason = state.reserveReason,
                claimed = state.claimed,
                claimReason = state.claimReason,
                pendingAfterServe = after,
                assignedBedAfter = assignedBedAfter,
            }
        end,
        audienceReservationFixture = function()
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            local suffix = tostring(core.getSimulationTime())
            local audienceKey = "pc_harness_audience_" .. suffix
            local target = {
                attendance = {
                    audienceKey = audienceKey,
                    slot = "kneel:1",
                },
                cellKey = "Harness Fixture Cell",
                layout = "fixture",
            }
            local firstId = audienceKey .. "_first"
            local secondId = audienceKey .. "_second"
            local first, firstReason = SermonAudience.reservePendingPlacement({ id = firstId }, target)
            local second, secondReason = SermonAudience.reservePendingPlacement({ id = secondId }, target)
            local expired = SermonAudience.debugAgePendingPlacements(31)
            local retry, retryReason = SermonAudience.reservePendingPlacement({ id = firstId }, target)
            SermonAudience.cancelPendingPlacement(firstId, target)
            return {
                first = first == true,
                firstReason = firstReason,
                second = second == true,
                secondReason = secondReason,
                expired = expired,
                retryAfterExpiry = retry == true,
                retryReason = retryReason,
            }
        end,
        nativeOriginFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            local npcId = tostring(opts.npcId or "")
            if npcId == "" then return nil, "npcId required" end
            local npc = world.getObjectByFormId("FormId:" .. npcId)
            if not npc or not npc:isValid() then return nil, "object_not_loaded" end
            NPCState.saveNativeOrigin(npc)
            local before = NPCState.getNativeOriginGeneration()
            local storedBefore = NPCState.loadStoredNativeOriginData(npcId) ~= nil
            if opts.clear == true then
                NPCState.clearAllNativeOrigins()
            end
            local after = NPCState.getNativeOriginGeneration()
            local storedAfter = NPCState.loadStoredNativeOriginData(npcId) ~= nil
            return {
                npcId = npcId,
                generationBefore = before,
                generationAfter = after,
                storedBefore = storedBefore,
                storedAfter = storedAfter,
            }
        end,
        nativeOriginStatusFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            local npcId = tostring(opts.npcId or "")
            local row = npcId ~= "" and NPCState.loadStoredNativeOriginData(npcId) or nil
            return {
                npcId = npcId,
                generation = NPCState.getNativeOriginGeneration(),
                stored = row ~= nil,
                storedGeneration = row and row.generation or nil,
            }
        end,
        nativeOriginClearAndSaveFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            NPCState.clearAllNativeOrigins()
            local player = world.players[1]
            if not player then return nil, "no player available" end
            local description = tostring(opts.description or "PC native origin clear save")
            if description == "" then return nil, "description required" end
            types.Player.sendMenuEvent(player, "PC_NativeOriginSaveFixture", {
                description = description,
            })
            return {
                generation = NPCState.getNativeOriginGeneration(),
                description = description,
            }
        end,
        pendingArrivalFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            local npcId = tostring(opts.npcId or "")
            local cellKey = tostring(opts.cellKey or "")
            if npcId == "" or cellKey == "" then return nil, "npcId and cellKey required" end
            local Registry = require("scripts.ProceduralChatter.Schedule.Background.RefRegistry")
            local row = Registry.get(npcId) or {
                recordId = string.lower(tostring(opts.recordId or npcId)),
                learnedCell = cellKey,
                initiallyDisabled = false,
            }
            row.pendingArrival = {
                cellKey = cellKey,
                timeBlock = tostring(opts.timeBlock or "harness"),
                allowInstant = false,
            }
            Registry.put(npcId, row)
            return { npcId = npcId, pendingArrival = row.pendingArrival }
        end,
        pendingArrivalStatusFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            local Registry = require("scripts.ProceduralChatter.Schedule.Background.RefRegistry")
            local row = Registry.get(tostring(opts.npcId or ""))
            return {
                npcId = tostring(opts.npcId or ""),
                pendingArrival = row and row.pendingArrival or nil,
            }
        end,




        spatialBakeQueueStatus = function()
            return FurnitureBakeQueue.getQueueStats()
        end,
        spatialBakeQueueRequest = function(opts)
            return FurnitureBakeEnumerator.enqueueForInterface(opts)
        end,
        spatialBakeQueueReset = function()
            FurnitureBakeQueue.reset()
            return { reset = true }
        end,
        writeSpatialCacheFixtures = function()
            return SpatialBakeAdmin.writeMalformedFixtures()
        end,



        idleBakeCell = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.requestPlayerCellBake(opts.reason or "interface", opts.arm)
        end,
        idleBakeStatus = function()
            return IdleBakeCoordinator.getStatus()
        end,
        idleBakeResult = function(cellKey, arm)
            return IdleBakeCoordinator.getLastResult(cellKey, arm)
        end,
        idleBakeSet = function(cellKey, arm)
            return IdleBakeCoordinator.getSet(cellKey, arm)
        end,
        idleVenueProbe = function()
            return IdleBakeCoordinator.probeCell(nil)
        end,
        idleCacheDump = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.dumpSets(opts.cell, tonumber(opts.limit) or 50, opts.arm)
        end,
        idleDryRun = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.dryRunRoster(opts.npcIds)
        end,
        idleApply = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.applyAssignments({
                cellName = opts.cell,
                npcIds = opts.npcIds,
                arm = opts.arm,
                pin = opts.pin,
            })
        end,
        idleResolve = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.resolveProbe(opts.npcIds, opts.allowInstant, opts.cell)
        end,
        idleHoldStatus = function()
            return IdleBakeCoordinator.getHoldStatus()
        end,
        idleHoldRelease = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.releaseObservationHold(opts.npcId or opts.npcIds and opts.npcIds[1])
        end,
        idleWalkTo = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.walkToIdle(opts.npcId or opts.npcIds and opts.npcIds[1], opts.cell, {
                ignoreObserved = opts.ignoreObserved,
                candidateId = opts.candidateId,
            })
        end,



        idleAnchorAssign = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.assignAnchor(opts.npcId or opts.npcIds and opts.npcIds[1], opts.cell)
        end,
        spatialCacheDump = function(opts)
            opts = opts or {}
            return IdleBakeCoordinator.dumpRows(opts.kind, opts.cell, tonumber(opts.limit) or 50)
        end,
        spatialCountersReset = function()
            SpatialCounters.reset()
            return { reset = true }
        end,


        workCounters = function(opts)
            opts = opts or {}
            local out = WorkCounters.snapshot(opts)
            if opts.reset then WorkCounters.resetRuntimeState() end
            return out
        end,
        spatialCacheCompare = function(opts)


            return SpatialPlacementResolver.compareSpatialCache(opts)
        end,



        backgroundBindingFixture = function(opts)
            return SpatialBakeAdmin.writeBackgroundBindingFixture(opts)
        end,
        backgroundFurnitureRowFixture = function(opts)
            return SpatialBakeAdmin.writeFurnitureRowFixture(opts)
        end,
        backgroundFurnitureResolve = function(opts)
            opts = opts or {}
            local result, status, reason = SpatialPlacementResolver.resolveForAssignment({
                kind = "hardFurniture",
                npcId = opts.npcId,
                cellKey = opts.cellKey,
                purpose = opts.purpose,
                ownerType = opts.ownerType,
                ownerId = opts.ownerId,
                guaranteed = opts.guaranteed,
                ambient = opts.ambient,
                allowInstant = opts.allowInstant,
                roster = opts.roster,
                activeSet = opts.activeSet,
                requireLive = opts.requireLive,
                sourceFingerprint = opts.sourceFingerprint,
            })
            if not result then
                return { status = tostring(status), reason = tostring(reason) }
            end
            return {
                status = "hit",
                source = result.source,
                hard = result.hard == true,
                objectId = result.objectId,
                slotIndex = result.slotIndex,
                profileId = result.profileId,
                placementKey = result.placementKey,
                candidateId = result.candidateId,
                position = result.position,
                yaw = result.yaw,
                liveValidated = result.liveValidated == true,
                mode = result.bound and result.bound.mode,
                fallback = result.bound and result.bound.fallback,
            }
        end,
        backgroundFurnitureClaim = function(opts)
            opts = opts or {}
            if opts.npcId == nil then return nil, "npcId required" end
            local ok, reason
            if opts.purpose == "bed" then
                local BedAssignment = require("scripts.ProceduralChatter.Sleep.BedAssignment")
                ok, reason = BedAssignment.claimBakedBedForBackground(
                    opts.npcId, opts.placementKey, opts)
            else
                ok, reason = SittingGlobal.claimBakedSeatForBackground(
                    opts.npcId, opts.placementKey, opts)
            end
            local intentKey = opts.purpose == "bed" and "assignedBed" or "assignedSeat"
            return {
                ok = ok == true,
                reason = reason,
                intent = PCIntentStore.getKey(opts.npcId, intentKey),
            }
        end,



        backgroundFurnitureClaimFixture = function(opts)
            if not ScheduleConfig.DEBUG_MODE then return nil, "debug_mode_disabled" end
            opts = opts or {}
            if opts.npcId == nil then return nil, "npcId required" end
            local claimOpts = {
                candidateId = opts.candidateId,
                cellKey = opts.cellKey,
                purpose = opts.purpose,
                guaranteed = true,
                allowInstant = opts.allowInstant,
                actor = opts.actor,
            }
            local ok, reason
            if opts.purpose == "bed" then
                local BedAssignment = require("scripts.ProceduralChatter.Sleep.BedAssignment")
                ok, reason = BedAssignment.claimBakedBedForBackground(
                    opts.npcId, opts.placementKey, claimOpts)
            else
                ok, reason = SittingGlobal.claimBakedSeatForBackground(
                    opts.npcId, opts.placementKey, claimOpts)
            end
            local intentKey = opts.purpose == "bed" and "assignedBed" or "assignedSeat"
            return {
                ok = ok == true,
                reason = reason,
                intent = PCIntentStore.getKey(opts.npcId, intentKey),
            }
        end,
        getJourneyDiagnostics = function()
            return require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').diagnostics()
        end,


        furnitureSlotStates = function(objectId)
            local id = tostring(objectId or "")
            if id == "" then return nil end
            local obj = world.getObjectByFormId("FormId:" .. id)
            if not (obj and obj:isValid()) then return nil end
            local slots = FurnitureRegistry.getSlotStates(obj)
            if not slots then return nil end
            local out = { objectId = id, recordId = obj.recordId, slots = {} }
            for i, slot in ipairs(slots) do
                out.slots[i] = {
                    index = slot.index,
                    npcId = slot.npcId and tostring(slot.npcId) or nil,
                    ownerKind = slot.ownerKind,
                    heldKind = slot.heldKind,
                }
            end
            return out
        end,

        furnitureClaim = function(npcId)
            local id = tostring(npcId or "")
            if id == "" then return nil end
            local claim = FurnitureRegistry.findByNpc(id)
            if not (claim and claim.obj and claim.obj:isValid()) then return nil end
            local slots = FurnitureRegistry.getSlotStates(claim.obj)
            local out = {
                npcId = id,
                objectId = tostring(claim.obj.id),
                recordId = claim.obj.recordId,
                ownerKind = claim.ownerKind,
                slotIndex = claim.slot and claim.slot.index or nil,
            }
            if slots then
                out.slots = {}
                for i, slot in ipairs(slots) do
                    out.slots[i] = {
                        index = slot.index,
                        npcId = slot.npcId and tostring(slot.npcId) or nil,
                        ownerKind = slot.ownerKind,
                        heldKind = slot.heldKind,
                    }
                end
            end
            return out
        end,















    }
end

return GlobalInterface
