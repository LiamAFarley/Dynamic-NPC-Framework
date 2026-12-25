


local core              = require('openmw.core')
local SleepState        = require("scripts.ProceduralChatter.Sleep.State")
local SleepConfig       = require("scripts.ProceduralChatter.Sleep.Config")
local ScheduleConfig    = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local NPCState          = require("scripts.ProceduralChatter.State.NPCState")
local PCIntentStore     = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local TimeService       = require("scripts.ProceduralChatter.Shared.TimeService")
local Utils             = require("scripts.ProceduralChatter.Shared.Utils")
local Eligibility       = require("scripts.ProceduralChatter.Sleep.Eligibility")
local WakeStagger       = require("scripts.ProceduralChatter.Sleep.WakeStagger")
local PCLog             = require("scripts.ProceduralChatter.Shared.PCLog")
local ProfileResolver   = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local SleepWindow       = require("scripts.ProceduralChatter.Sleep.SleepWindow")

return function(WakeController)
    local WakePolicy = {}

    local wakeRoster, wakeRosterCell, wakeRosterAt, wakeCursor = {}, nil, 0, 1

    local NIGHT_START       = 23
    local NIGHT_END         = 5


    local function buildProfileContext(npc, cell)
        local targetCell = cell or (npc and npc.cell)
        local cellName = targetCell and (targetCell.name or "") or ""
        local isExterior = targetCell and targetCell.isExterior == true or false
        local gridX = targetCell and targetCell.gridX or nil
        local gridY = targetCell and targetCell.gridY or nil
        return {
            actor = npc,
            actorRecordId = npc and string.lower(tostring(npc.recordId or "")) or "",
            cell = targetCell,
            cellName = cellName,
            isExterior = isExterior,
            gridX = gridX,
            gridY = gridY,
            dayIndex = TimeService.getDayIndex(),
            hour = TimeService.getHour(),
            subsystem = "sleep",
        }
    end

    local function getWakeHourForNpc(npc, cell)
        if not npc then return SleepConfig.WAKE_HOUR end
        local effective = ProfileResolver.resolve(buildProfileContext(npc, cell))
        local policy = effective and effective.systems and effective.systems.sleep
        local wakeHour = policy and tonumber(policy.wakeHour) or nil
        if wakeHour and wakeHour >= 0 and wakeHour < 23 then return wakeHour end
        return SleepWindow.wakeHour(npc.id, cell or npc.cell)
    end


    local function intervalCrossesNight(prevHour, hour)
        if TimeService.isInWindow(NIGHT_START, NIGHT_END, prevHour)
            or TimeService.isInWindow(NIGHT_START, NIGHT_END, hour) then
            return true
        end
        if hour < prevHour then
            return true
        end
        return prevHour < NIGHT_START and hour >= NIGHT_START
    end

    function WakePolicy.pruneAbandonedWakes()
        local now = core.getSimulationTime()
        for npcId, row in pairs(SleepState.wakingNpcs) do
            row.startedAt = row.startedAt or now
            local req = PCIntentStore.getKey(npcId, 'wakeRequest')
            local timeout = req and req.returnToAnchor and 60 or 15
            if not req or now - row.startedAt >= timeout then


                SleepState.wakingNpcs[npcId] = nil
                if not req and NPCState.get(npcId) == 'waking' then NPCState.clear(npcId) end
                local npc = Utils.resolveActorHandle(row.npc, npcId)
                if npc then
                    if req then npc:sendEvent('PC_HTNIntentDirty', {})
                    else npc:sendEvent('PC_RestoreHello', {}) end
                end
            end
        end
    end

    function WakePolicy.isWakeWindow(hour)
        hour = hour or TimeService.getHour()
        return hour >= SleepConfig.WAKE_HOUR and hour < 23
    end






    function WakePolicy.smoothDeadline(npc, cell)
        local wake = npc and PCIntentStore.getKey(npc.id, 'wakeRequest')
        if wake and tonumber(wake.smoothUntil) then return tonumber(wake.smoothUntil) end
        if npc then
            local deadline, row = require('scripts.ProceduralChatter.Schedule.Track.TrackDirector').teardownDeadlineFor(npc)
            if row and row.kind == 'sleep' then return deadline end
        end
        local wakeHour, hour = getWakeHourForNpc(npc, cell), TimeService.getHour()
        local blockEnd = core.getGameTime() / 60 - ((hour - wakeHour) % 24) * 60
        local bedHour = npc and SleepWindow.bedHour(npc.id, cell or npc.cell) or SleepConfig.BED_HOUR
        if TimeService.isInWindow(bedHour, wakeHour, hour) then blockEnd = blockEnd + 1440 end
        return blockEnd + ScheduleConfig.SCHEDULE_GRACE_DURATION * 60
    end

    function WakePolicy.shouldSnapToHome(npc, cell, _hour, deadline)
        return core.getGameTime() / 60 >= (deadline or WakePolicy.smoothDeadline(npc, cell))
    end


    local singleNpc = {}

    function WakePolicy.wakeOverdueSleepers(cell, hour, reason, onlyNpc)
        if not cell or not hour or hour >= 23 then return end
        local count = 0
        local npcs
        if onlyNpc then
            singleNpc[1] = onlyNpc
            npcs = singleNpc
        else
            npcs = Eligibility.collectCellNpcs(cell)
        end

        for _, npc in ipairs(npcs) do
            if not Eligibility.isPlayerActor(npc) then
                local npcId = npc.id
                local assignedBed = PCIntentStore.getKey(npcId, "assignedBed")
                local wakeRequest = PCIntentStore.getKey(npcId, "wakeRequest")
                local hasAssignedBed = assignedBed ~= nil
                local isTrackedBed = SleepState.bedNpcs[npcId] ~= nil
                local isWaking = wakeRequest ~= nil or SleepState.wakingNpcs[npcId] ~= nil or NPCState.get(npcId) == "waking"
                    or WakeStagger.isPending(npcId)
                local isOrphanedSleepState = not hasAssignedBed
                    and not isTrackedBed
                    and not isWaking
                    and (NPCState.isSleeping(npcId) or NPCState.isPendingSleep(npcId))
                if isWaking then

                elseif hasAssignedBed or isTrackedBed then
                    local wakeHour = getWakeHourForNpc(npc, cell)






                    local freshClaim = false
                    local claimTime = type(assignedBed) == "table" and tonumber(assignedBed.gameTime) or nil
                    if claimTime then
                        local sinceWake = ((hour - wakeHour) % 24) * 3600
                        freshClaim = claimTime > (core.getGameTime() - sinceWake)
                    end
                    if hour >= wakeHour and not freshClaim
                        and not require('scripts.ProceduralChatter.Shared.TrackPolicy').sleeping(npcId) then
                        count = count + 1
                        WakeController.forceWake(npcId, false, WakePolicy.shouldSnapToHome(npc, cell, hour), { npc = npc })
                    end
                elseif isOrphanedSleepState then
                    count = count + 1
                    NPCState.clear(npcId)
                    npc:sendEvent("PC_RestoreHello", {})
                    npc:sendEvent("PC_HTNIntentDirty", {})
                end
            end
        end

        if count > 0 then
            PCLog.debug(
                "[SleepManager] wakeOverdueSleepers: woke/cleared %d npc(s), hour=%.2f reason=%s",
                count, hour or TimeService.getHour(), tostring(reason))
        end
    end



    function WakePolicy.tickWakeWindow(cell, hour)
        if not cell then return end
        local key = require('scripts.ProceduralChatter.Spatial.SpatialIdentity').normalizeCellKey(cell)
        local now = core.getSimulationTime()
        if key ~= wakeRosterCell or (wakeCursor > #wakeRoster and now >= wakeRosterAt) then
            wakeRoster = Eligibility.collectCellNpcs(cell)
            wakeRosterCell, wakeRosterAt, wakeCursor = key, now + 5, 1
        end
        if wakeCursor > #wakeRoster then wakeCursor = 1 end
        local npc = wakeRoster[wakeCursor]
        wakeCursor = wakeCursor + 1
        if Utils.isObjValid(npc) and require('scripts.ProceduralChatter.Spatial.SpatialIdentity').normalizeCellKey(npc.cell) == key then
            WakeController.wakeOverdueSleepers(cell, hour, 'round_robin', npc)
        end
    end


    function WakePolicy.resetRuntimeState()
        wakeRoster, wakeRosterCell, wakeRosterAt, wakeCursor = {}, nil, 0, 1
    end
    WakePolicy.getWakeHourForNpc = getWakeHourForNpc
    WakePolicy.intervalCrossesNight = intervalCrossesNight

    return WakePolicy
end
