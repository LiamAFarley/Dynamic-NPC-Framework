


return function(Relocator, C)
    local Config = C.Config
    local RelocatorState = C.RelocatorState
    local ScheduleUtils = C.ScheduleUtils
    local Materializer = C.Materializer
    local SmoothDeparture = C.SmoothDeparture
    local SmoothArrival = C.SmoothArrival
    local DistanceArrivalGate = C.DistanceArrivalGate
    local PCLog = C.PCLog
    local dbg = C.dbg
    local DoorChain  = require('scripts.ProceduralChatter.Schedule.DoorRouter.Chain')

    local function chainEntersAhead(record, cellIdentity)
        return DoorChain.timeTo(record, cellIdentity, ScheduleUtils.nowSeconds()) ~= nil
    end

    function Relocator.notePlayerCell(cellIdentity)
        DistanceArrivalGate.notePlayerCell(RelocatorState, cellIdentity)
    end

    function Relocator.materialiseActiveForCell(cellIdentity, forceInstant)
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return 0
        end
        if not cellIdentity or cellIdentity == '' then return 0 end
        local count = 0

        for npcId, trans in pairs(RelocatorState.activeTransitions) do
            if not C.Block.isBlocked(npcId)
                and trans.dest and ScheduleUtils.sameCellIdentity(trans.dest.destCellName, cellIdentity) then
                if not forceInstant and DistanceArrivalGate.create(RelocatorState, npcId, cellIdentity, "transition") then
                    goto next_transition
                end
                local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId,
                    ScheduleUtils.canonicalIdentityString(trans.dest.destCellName))
                if not mayForce then
                    dbg("materialiseActiveForCell: skip forced transition handoff npc=%s policy=%s",
                        tostring(npcId), tostring(forceReason))
                else
                    dbg("materialiseActiveForCell: forcing transition door handoff npc=%s", tostring(npcId))
                    local npc = ScheduleUtils.findNpcById(npcId)
                    if ScheduleUtils.isValidNpc(npc) then
                        trans.npc = npc
                        SmoothArrival.onTransitionComplete({ npc = npc, forced = true,
                            reason = "cell_entry_handoff", operationId = trans.operationId })
                        count = count + 1
                    end
                end
            end
            ::next_transition::
        end

        for npcId, dep in pairs(RelocatorState.activeDepartures) do
            if not C.Block.isBlocked(npcId)
                and dep.mode == "dispatch" and dep.dest
                and ScheduleUtils.sameCellIdentity(dep.dest.destCellName, cellIdentity) then
                if not forceInstant and DistanceArrivalGate.create(RelocatorState, npcId, cellIdentity, "departure") then
                    goto next_departure
                end
                local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId,
                    ScheduleUtils.canonicalIdentityString(dep.dest.destCellName))
                if not mayForce then
                    dbg("materialiseActiveForCell: skip forced departure handoff npc=%s policy=%s",
                        tostring(npcId), tostring(forceReason))
                else
                    dbg("materialiseActiveForCell: forcing departure door handoff npc=%s", tostring(npcId))
                    local npc = ScheduleUtils.findNpcById(npcId)
                    if ScheduleUtils.isValidNpc(npc) then
                        dep.npc = npc
                        SmoothDeparture.onDepartureReachedDoor({ npc = npc, _dep = dep,
                            forced = true, reason = "cell_entry_handoff",
                            operationId = dep.operationId })
                        count = count + 1
                    end
                end
            end
            ::next_departure::
        end



        if not forceInstant then
            for kind, ledger in pairs({ departure = RelocatorState.activeDepartures,
                transition = RelocatorState.activeTransitions }) do
                for npcId, record in pairs(ledger) do
                    local _, leg = DoorChain.timeTo(record, cellIdentity, ScheduleUtils.nowSeconds())
                    if leg and leg < #record.doorChain and not C.Block.isBlocked(npcId) then
                        DistanceArrivalGate.create(RelocatorState, npcId, cellIdentity, kind)
                    end
                end
            end
        end

        return count
    end

    function Relocator.dematerialiseActiveAwayFromCell(cellIdentity, isExterior)
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return 0
        end
        if not cellIdentity or cellIdentity == '' then return 0 end

        if isExterior then return 0 end
        local count = 0

        for npcId, trans in pairs(RelocatorState.activeTransitions) do
            local destName = trans.dest and trans.dest.destCellName or ""



            local chain = trans.doorChain
            local crossing = chain and chain[tonumber(trans.legIndex) or 0]
            if not C.Block.isBlocked(npcId)
                and not Relocator.isDistanceArrivalGated(npcId)
                and not ScheduleUtils.sameCellIdentity(destName, cellIdentity)
                and not (crossing and ScheduleUtils.sameCellIdentity(crossing.fromCell, cellIdentity))
                and not chainEntersAhead(trans, cellIdentity) then
                local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId,
                    ScheduleUtils.canonicalIdentityString(destName))
                if not mayForce then
                    dbg("dematerialiseActiveAway: skip forced transition handoff npc=%s policy=%s",
                        tostring(npcId), tostring(forceReason))
                else
                    dbg("dematerialiseActiveAway transition npc=%s dest='%s' current='%s'",
                        tostring(npcId), tostring(destName), tostring(cellIdentity))
                    local npc = ScheduleUtils.findNpcById(npcId)
                    if ScheduleUtils.isValidNpc(npc) then
                        trans.npc = npc
                        SmoothArrival.onTransitionComplete({ npc = npc, forced = true,
                            reason = "cell_entry_handoff", operationId = trans.operationId })
                        count = count + 1
                    end
                end
            end
        end

        for npcId, dep in pairs(RelocatorState.activeDepartures) do
            if not C.Block.isBlocked(npcId) and not Relocator.isDistanceArrivalGated(npcId)
                and dep.mode == "dispatch" and dep.dest and not chainEntersAhead(dep, cellIdentity) then
                local destIdentity = ScheduleUtils.canonicalIdentityString(dep.dest.destCellName)
                if destIdentity == nil or not ScheduleUtils.sameCellIdentity(destIdentity, cellIdentity) then
                    local mayForce, forceReason = RelocatorState.mayForceAfterSmoothAttempt(npcId, destIdentity)
                    if not mayForce then
                        dbg("dematerialiseActiveAway: skip forced departure handoff npc=%s policy=%s",
                            tostring(npcId), tostring(forceReason))
                    else
                        dbg("dematerialiseActiveAway departure npc=%s mode=%s dest='%s' current='%s'",
                            tostring(npcId), tostring(dep.mode), tostring(dep.dest.destCellName), tostring(cellIdentity))
                        local npc = ScheduleUtils.findNpcById(npcId)

                        if ScheduleUtils.isValidNpc(npc)
                            and not ScheduleUtils.sameCellIdentity(ScheduleUtils.cellIdentity(npc.cell), cellIdentity) then
                            dep.npc = npc
                            SmoothDeparture.onDepartureReachedDoor({ npc = npc, _dep = dep,
                                forced = true, reason = "cell_entry_handoff",
                                operationId = dep.operationId })
                            count = count + 1
                        end
                    end
                end
            end
        end

        return count
    end

    function Relocator.onPlayerEnteredCell(cellIdentity, prevCellName, isExterior)
        if not Config.SCHEDULE_MOVEMENT_ENABLED then
            return
        end


        if not cellIdentity or cellIdentity == '' then return end

        DistanceArrivalGate.onPlayerCellChanged(RelocatorState, cellIdentity)




        local matchingIds = {}
        local graceCount = 0
        local dumpEnabled = PCLog.isEnabled(Config.LOG_LEVEL_DEBUG or 4)
        if dumpEnabled then
            dbg("onPlayerEnteredCell cell='%s' prev='%s' exterior=%s",
                tostring(cellIdentity), tostring(prevCellName), tostring(isExterior))
            dbg("=== graceTable dump ===")
        end
        for npcId, entry in pairs(RelocatorState.graceTable) do
            graceCount = graceCount + 1
            local destName = entry.dest and entry.dest.destCellName or "nil"
            local matches = ScheduleUtils.sameCellIdentity(destName, cellIdentity)
            if dumpEnabled then
                dbg("  [grace] npc=%s dest='%s' match=%s handleValid=%s module=%s",
                    tostring(npcId), destName, tostring(matches), tostring(ScheduleUtils.isValidNpc(entry.npc)),
                    tostring(entry.moduleName))
            end
            if matches then
                matchingIds[#matchingIds + 1] = npcId
            end
        end
        if dumpEnabled then
            dbg("=== graceTable count=%d matching=%d ===", graceCount, #matchingIds)
        end

        for i = 1, #matchingIds do
            Relocator.materialiseSingleNpc(matchingIds[i], cellIdentity)
        end




        for npcId, entry in pairs(RelocatorState.pendingAdmissions) do
            if entry.destinationIdentity
                and not ScheduleUtils.sameCellIdentity(entry.destinationIdentity, cellIdentity) then
                Relocator.cancelAdmission(npcId, "player_entered_different_cell")
            end
        end
    end

    function Relocator.onNavmeshSnapResolved(ev)
        if not ev or not ev.requestId then return end
        local request = RelocatorState.pendingNavmeshRequests[ev.requestId]
        if not request then return end
        RelocatorState.pendingNavmeshRequests[ev.requestId] = nil

        local npcId = request.npcId
        if C.Block.isBlocked(npcId) then


            dbg("onNavmeshSnapResolved CONSUMED (external-control-suspended) npc=%s req=%s",
                tostring(npcId), tostring(ev.requestId))
            return
        end
        local entry = request.entry
        if not entry then return end
        local currentEntry = RelocatorState.graceTable[npcId]
        if currentEntry ~= entry or entry._navmeshRequestId ~= ev.requestId then
            dbg("onNavmeshSnapResolved: ignoring stale request req=%s npc=%s",
                tostring(ev.requestId), tostring(npcId))
            return
        end
        entry._navmeshRequestId = nil

        local destCellName = request.destCellName or (entry.dest and entry.dest.destCellName)
        if not ScheduleUtils.playerIsInCell(destCellName) then
            dbg("onNavmeshSnapResolved DEFER npc=%s req=%s player left dest='%s'",
                tostring(npcId), tostring(ev.requestId), tostring(destCellName))
            return
        end

        local npc = ScheduleUtils.findNpcById(npcId)
        if not ScheduleUtils.isValidNpc(npc) then
            dbg("onNavmeshSnapResolved: npc=%s not in loaded cells; deferring materialisation", tostring(npcId))
            return
        end



        local snapAccepted = ev.snapAccepted == true
        local finalPos
        if entry.dest and entry.dest.doorInsidePos then
            finalPos = request.slotPos or entry.dest.doorInsidePos
            snapAccepted = false
        elseif snapAccepted and ev.snappedPosition then
            finalPos = ev.snappedPosition
        else
            finalPos = request.slotPos or request.doorInsidePos
        end

        dbg("deferred materialise npc=%s req=%s finalPos=%s snapAccepted=%s",
            tostring(npcId), tostring(ev.requestId), tostring(finalPos), tostring(snapAccepted))
        local didMaterialise = Materializer.materialiseNpcAt(npc, npcId, entry, finalPos)
        if didMaterialise then
            RelocatorState.graceTable[npcId] = nil
        end
    end
end
