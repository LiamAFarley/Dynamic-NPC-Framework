




local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")

local SittingEviction = {}

local function sequenceManager()
    return require("scripts.ProceduralChatter.Managers.SequenceManager")
end

local function sittingGlobal()
    return require("scripts.ProceduralChatter.Managers.SittingGlobal")
end






function SittingEviction.evict(npc, reason, opts)
    local npcId = npc.id
    local SequenceManager = sequenceManager()
    if not (opts and opts.now) and SequenceRunQuery.playsIn(npcId)
        and SequenceManager.windDown(npcId, reason, "evict") then
        return
    end
    local runId, anchor = SequenceManager.roleTeardownAnchor(npcId)
    if not runId then anchor = SequenceManager.resolveTeardownAnchor(npc, {}) end

    if SequenceRunQuery.playsIn(npcId) then
        SequenceManager.cancelForNpc(npcId, reason)
    else
        require("scripts.ProceduralChatter.Managers.ActivityManager").clearForNpc(npc, reason)
    end
    local function settle(ok, why)
        if ok and SequenceManager.writePoseReturn(npcId, runId, anchor) then
            SittingLog.info("[SittingGlobal] evicted npc=%s walks back anchor=%s", tostring(npc.recordId),
                anchor and tostring(anchor.source) or "none")
            return
        end
        SittingLog.info("[SittingGlobal] evicted npc=%s handed back stood=%s why=%s", tostring(npc.recordId),
            tostring(ok), tostring(why))
        require("scripts.ProceduralChatter.Chooser.Endings").ended(npcId, "evicted")
    end
    local accepted, why = sittingGlobal().requestStand(npc, { reason = reason, onResult = settle })
    if not accepted then settle(false, why) end
end




function SittingEviction.giveUpHeldSeat(npc, reason)
    local npcId = npc.id
    SittingLog.info("[SittingGlobal] held seat given up npc=%s reason=%s", tostring(npc.recordId), tostring(reason))
    sittingGlobal().releaseSeatHold(npcId, reason)
    if SequenceRunQuery.playsIn(npcId) then sequenceManager().cancelForNpc(npcId, reason) end
end

return SittingEviction
