

















local NPCState       = require("scripts.ProceduralChatter.State.NPCState")
local PCLog          = require("scripts.ProceduralChatter.Shared.PCLog")

local SCHEDULE_LABELS = {
    idle = true, departing = true, transitioning = true, arriving = true,
    traveling_to_destination = true, at_destination = true, traveling_home = true, at_home = true,
}

local function dbg(fmt, ...)
    PCLog.debug("[Scheduler] " .. fmt, ...)
end






local activeModule = nil



local assignments = {}
local directArrivals = {}





local Scheduler = {}



function Scheduler.registerModule(module)
    if not module or not module.id then return end
    activeModule = module
    dbg("Registered module: %s", module.id)
end




function Scheduler.getAssignment(npcId)
    local a = assignments[npcId]
    if a and a.directTeleport then
        local Utils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
        local now = Utils.nowSeconds()
        a.directTeleportAt = a.directTeleportAt or now
        if not Utils.canonicalIdentityString(a.dest and a.dest.destCellName)
            or now - a.directTeleportAt >= 60 then
            a.directTeleport, a.directTeleportAt = nil, nil
            directArrivals[npcId] = nil
            NPCState.endScheduleHandoff(npcId, "direct")
            require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, "activated")
            dbg("retired invalid/expired directTeleport npc=%s", tostring(npcId))
        end
    end
    return a
end

function Scheduler.markDirectArrival(npcId, assignment)
    assignment.directTeleport = true
    assignment.directTeleportAt = require('scripts.ProceduralChatter.Shared.ScheduleUtils').nowSeconds()
    assignment.arrivalDelivered = nil
    assignment.phase = "at_destination"
    directArrivals[npcId] = true
    NPCState.beginScheduleHandoff(npcId, "direct")
    NPCState.set(npcId, assignment.phase)
end

function Scheduler.expireDirectArrivals()
    for npcId in pairs(directArrivals) do
        Scheduler.getAssignment(npcId)
    end
end





function Scheduler.registerAssignment(npcId, moduleName, dest, npcObj, opts)
    opts = opts or {}
    local phase = opts.phase or (opts.directTeleport and "at_destination" or "traveling_to_destination")
    dbg("registerAssignment npc=%s module=%s dest='%s' npcValid=%s directTeleport=%s phase=%s",
        tostring(npcId), tostring(moduleName), tostring(dest and dest.destCellName or "?"),
        tostring(npcObj ~= nil), tostring(opts.directTeleport == true), tostring(phase))
    assignments[npcId] = {
        moduleName     = moduleName,
        phase          = phase,
        dest           = dest,
    }
    if opts.directTeleport then
        Scheduler.markDirectArrival(npcId, assignments[npcId])
    else
        directArrivals[npcId] = nil
        NPCState.endScheduleHandoff(npcId, "direct")
        NPCState.set(npcId, phase)
    end
end



function Scheduler.releaseAssignment(npcId, reason)
    local a = assignments[npcId]
    if not a then
        dbg("releaseAssignment SKIP npc=%s (no assignment)", tostring(npcId))
        return
    end
    dbg("releaseAssignment npc=%s module=%s reason=%s",
        tostring(npcId), tostring(a.moduleName), tostring(reason or "unspecified"))
    if activeModule then
        local npc = require('scripts.ProceduralChatter.Shared.ScheduleUtils').findNpcById(npcId)
        if npc then
            activeModule.onDepart(npc, a)
            dbg("onDepart ok npc=%s", tostring(npcId))
        else
            dbg("onDepart SKIP no npc object npc=%s", tostring(npcId))
        end
    end
    assignments[npcId] = nil
    directArrivals[npcId] = nil
    NPCState.endScheduleHandoff(npcId, "direct")
    NPCState.clear(npcId)
    dbg("releaseAssignment DONE npc=%s", tostring(npcId))
end









function Scheduler.clearAssignment(npcId, reason)
    directArrivals[npcId] = nil
    NPCState.endScheduleHandoff(npcId, "direct")
    if assignments[npcId] then
        assignments[npcId] = nil

        if SCHEDULE_LABELS[NPCState.get(npcId)] then NPCState.clear(npcId) end
        dbg("clearAssignment DONE npc=%s reason=%s",
            tostring(npcId), tostring(reason or "unspecified"))
    else
        dbg("clearAssignment SKIP npc=%s (no assignment)", tostring(npcId))
    end
    if activeModule then
        activeModule.onAssignmentCleared(npcId, reason)
    end
    return true
end



function Scheduler.onArrivedDoor(ev)
    if not ev or not ev.npc then
        dbg("onArrivedDoor ABORT no npc")
        return
    end
    local npcId = ev.npc.id
    local a = assignments[npcId]
    if not a then
        dbg("onArrivedDoor SKIP no assignment npc=%s", tostring(npcId))
        return
    end
    dbg("onArrivedDoor npc=%s module=%s", tostring(npcId), tostring(a.moduleName))
    if a.arrivalDelivered then return end
    a.arrivalDelivered = true
    a.directTeleport, a.directTeleportAt = nil, nil
    directArrivals[npcId] = nil
    NPCState.endScheduleHandoff(npcId, "direct")
    a.phase = "at_destination"
    NPCState.set(npcId, "at_destination")
    if activeModule then
        activeModule.onArrived(ev.npc, a.dest, ev)
    end
end






function Scheduler.resetRuntimeState()
    assignments = {}
    directArrivals = {}
end

return Scheduler
