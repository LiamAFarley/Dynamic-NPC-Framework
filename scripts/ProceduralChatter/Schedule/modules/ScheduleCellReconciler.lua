

local world = require('openmw.world')
local FrameTiming = require('scripts.ProceduralChatter.Shared.FrameTiming')
local Blacklist = require('scripts.ProceduralChatter.Managers.Blacklist')
local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local DestinationResolver = require('scripts.ProceduralChatter.Schedule.DestinationResolver')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
local isObjValid = Support.isObjValid
local getCellIdentity = Support.getCellIdentity
local getNpcCellKey = Support.getNpcCellKey
local dbg = Support.dbg
local getRelocator = Support.getRelocator

local Diagnostics = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Diagnostics')
local Eviction = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Eviction')
local Admission = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Admission')
local dumpCellRoster = Diagnostics.dumpCellRoster

local ScheduleCellReconciler = {}




function ScheduleCellReconciler.reconcileCell(ctx, playerCell, dayIndex, hour, forceInstant, waitContext, activeByCell, only)
    if not playerCell then return end
    local t = FrameTiming.mark()
    require('scripts.ProceduralChatter.Schedule.Background.RefRegistry').seedNativeOrigins()
    forceInstant = forceInstant == true
    local cellName, cellIsExterior = getCellIdentity(playerCell)
    if not cellName or cellName == "" then return end
    local cellDisplayName = cellName

    if not Config.SCHEDULE_ENABLED then
        dbg("reconcileCell SKIP (schedules disabled) cell='%s'", cellName)
        return
    end
    if not Config.SCHEDULE_MOVEMENT_ENABLED then
        dbg("reconcileCell SKIP (schedule movement disabled) cell='%s'", cellName)
        return
    end

    dbg("reconcileCell START cell='%s' exterior=%s hour=%.1f day=%d wait=%s",
        cellDisplayName, tostring(cellIsExterior), hour, dayIndex, tostring(waitContext ~= nil))


    local playerGridX, playerGridY = playerCell.gridX, playerCell.gridY
    if Blacklist.isCellBlacklisted(cellName, "schedule", cellIsExterior, playerGridX, playerGridY) then
        dbg("reconcileCell SKIP cell='%s' (schedule-blacklisted)", cellDisplayName)
        return
    end

    local snapshot = JSONScheduleManager.buildReconcileSnapshot(dayIndex, hour)
    t = FrameTiming.part("reconcile.snapshot", t)

    local function endpointProjectionFor(recordId)
        if not waitContext or not waitContext.startGameTime or not waitContext.endGameTime then
            return nil
        end
        return JSONScheduleManager.getWaitEndpointProjection(recordId,
            waitContext.startGameTime, waitContext.endGameTime, waitContext.endDayIndex or dayIndex)
    end



    local doorSnapshotsByCellId = {}
    local function doorSnapshotFor(actor)
        if not isObjValid(actor) then return nil end
        local cellId = getNpcCellKey(actor)
        if not cellId then return nil end
        local existing = doorSnapshotsByCellId[cellId]
        if existing then
            if DestinationResolver.isDoorSnapshotValid(existing, actor) then
                return existing
            end
            doorSnapshotsByCellId[cellId] = nil
        end
        local built = DestinationResolver.buildDoorSnapshot(actor)
        if built then
            doorSnapshotsByCellId[cellId] = built
        end
        return built
    end

    if not only then dumpCellRoster(ctx, playerCell, dayIndex, hour, snapshot) end

    local Relocator = getRelocator()
    if not Relocator then return end
    local journeyStore = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')

    if not only then activeByCell = activeByCell or Utils.activeNpcsByCell() end
    local collectOpts = { activeByCell = activeByCell }


    local wantedByCell = nil
    if only then
        wantedByCell = {}
        local seen = {}
        for _, list in ipairs({ only.actors or {}, Support.wantedActiveActors(only) }) do
            for _, actor in ipairs(list) do
                if isObjValid(actor) and not seen[actor.id] then
                    seen[actor.id] = true
                    local key = not journeyStore.owns(actor.id) and Utils.cellIdentity(actor.cell)
                    if key then
                        key = string.lower(key)
                        local group = wantedByCell[key] or {}
                        wantedByCell[key] = group
                        group[#group + 1] = actor
                    end
                end
            end
        end
    end
    local function ordinaryActorsIn(cell)
        local actors = {}
        if only then
            local key = Utils.cellIdentity(cell)
            for i, actor in ipairs(key and wantedByCell[string.lower(key)] or {}) do actors[i] = actor end
            return actors
        end
        for _, actor in ipairs(Utils.collectCellNpcs(cell, collectOpts)) do
            if not journeyStore.owns(actor.id) then actors[#actors+1] = actor end
        end
        return actors
    end

    local function buildOp(cell, name, isExterior)
        return {
            ctx = ctx, playerCell = cell, dayIndex = dayIndex, hour = hour,
            forceInstant = forceInstant, waitContext = waitContext,
            cellName = name, cellIsExterior = isExterior,
            cellDisplayName = name, loCellName = string.lower(name),
            loRawPlayerCellName = string.lower(cell.name or ""), snapshot = snapshot,
            Relocator = Relocator, player = world.players[1], inCell = {},
            endpointProjectionFor = endpointProjectionFor, doorSnapshotFor = doorSnapshotFor,
            actors = ordinaryActorsIn(cell), only = only,
        }
    end
    local op = buildOp(playerCell, cellName, cellIsExterior)

    Support.pruneReservations(ctx, snapshot, op.actors)
    t = FrameTiming.part("reconcile.actors", t)
    Eviction.run(op)
    t = FrameTiming.part("reconcile.evict", t)
    Admission.run(op)
    t = FrameTiming.part("reconcile.admit", t)


    if cellIsExterior and playerGridX and playerGridY then
        for _, grid in ipairs(Support.gridsAround(playerCell, wantedByCell or activeByCell, only ~= nil)) do
            local cell = world.getExteriorCell(grid.x, grid.y, playerCell)
            local name, isExterior = getCellIdentity(cell)
            if cell and name and name ~= "" and isExterior
                and not Blacklist.isCellBlacklisted(name, "schedule", true, cell.gridX, cell.gridY) then
                local neighbourOp = buildOp(cell, name, true)
                if #neighbourOp.actors > 0 then
                    dbg("reconcileCell neighbour EVICT cell='%s' actors=%d", name, #neighbourOp.actors)
                    Eviction.run(neighbourOp)
                end
            end
        end
    end
    FrameTiming.part("reconcile.neighbours", t)
    dbg("reconcileCell END cell='%s'", cellName)
end

ScheduleCellReconciler.occupancyPriority = Support.occupancyPriority

return ScheduleCellReconciler
