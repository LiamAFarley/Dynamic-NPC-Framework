

local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Support = require('scripts.ProceduralChatter.Schedule.modules.Reconcile.Support')
local isObjValid = Support.isObjValid
local dbg = Support.dbg
local getRelocator = Support.getRelocator

local function dumpCellRoster(ctx, playerCell, dayIndex, hour, snapshot)
    if not PCLog.isEnabled(Config.LOG_LEVEL_DEBUG or 4) then return end
    local cellName = ScheduleUtils.cellIdentity(playerCell) or ""
    local cellIsExterior = playerCell.isExterior
    local loCellName = string.lower(cellName)
    dbg("\n===== ROSTER for '%s' (exterior=%s) hour=%.1f =====", cellName,
        tostring(cellIsExterior), hour)

    local Relocator = getRelocator()

    local scheduled = {}
    for npcId, recordId in pairs(ctx.knownNpcRecordIds) do
        local snap = snapshot.assignmentByRecordId[recordId]
        if snap and snap.hasSchedule then
            local targetCell, targetType = snap.cellName, snap.cellType
            local shouldBeHere = false
            if cellIsExterior then
                shouldBeHere = not (targetCell and targetType == "interior")
            else
                shouldBeHere = targetCell and targetType == "interior" and string.lower(targetCell) == loCellName
            end

            local npcRef = ctx.knownNpcs[npcId]
            local valid = isObjValid(npcRef)
            local enabled = valid and npcRef.enabled or false
            local state = NPCState.get(npcId)

            local location = valid and (ScheduleUtils.cellIdentity(npcRef.cell) or "?") or "STALE_HANDLE"
            local physicallyHere = valid and ScheduleUtils.sameCellIdentity(location, cellName)

            local inGrace = Relocator and Relocator.isQueued(npcId) or false
            local inTransit = Relocator and Relocator.isInTransit(npcId) or false
            local departing = Relocator and Relocator.isDeparting(npcId) or false

            table.insert(scheduled, {
                npcId = npcId,
                recordId = recordId,
                targetCell = targetCell or "nil",
                targetType = targetType or "nil",
                shouldBeHere = shouldBeHere,
                valid = valid,
                physicallyHere = physicallyHere,
                enabled = enabled,
                state = state or "nil",
                location = location,
                inGrace = inGrace,
                inTransit = inTransit,
                departing = departing,
            })
        end
    end

    for _, info in ipairs(scheduled) do
        local presence = "NO_HANDLE"
        if info.valid then
            presence = info.physicallyHere and "PRESENT" or "OFF_CELL"
            presence = presence .. (info.enabled and "_ENABLED" or "_DISABLED")
        end
        dbg(
            "[ROSTER] %s (%s) -> target='%s' (%s) shouldBeHere=%s | %s | state=%s | loc='%s' | grace=%s transit=%s depart=%s",
            info.npcId, info.recordId, info.targetCell, info.targetType,
            tostring(info.shouldBeHere), presence, tostring(info.state), info.location,
            tostring(info.inGrace), tostring(info.inTransit), tostring(info.departing))
    end
    dbg("===== END ROSTER (%d scheduled) =====\n", #scheduled)
end

return { dumpCellRoster = dumpCellRoster }
