




local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")

local Endings = {}

local queue = {}
local last = {}

local listener = function() end

function Endings.setListener(fn)
    listener = fn
end

function Endings.ended(npcId, reason)
    local id = tostring(npcId)
    last[id] = reason
    queue[#queue + 1] = { id = id, reason = reason }
    PCLog.debug("[Chooser] ending npc=%s reason=%s", id, reason)
    listener(id, reason)
end


function Endings.run(run, reason)
    local released = run.releasedRoles or {}
    for roleId, participant in pairs(run.participants or {}) do
        if participant.npcId and not released[roleId] then Endings.ended(participant.npcId, reason) end
    end
end


function Endings.everyone(reason)
    if WorkCounters.on then WorkCounters.boundary(reason) end
    queue[#queue + 1] = { all = true, reason = reason }
    PCLog.debug("[Chooser] ending npc=all reason=%s", reason)
end


function Endings.take()
    if #queue == 0 then return nil end
    local taken = queue
    queue = {}
    return taken
end

function Endings.last(npcId)
    return last[tostring(npcId)]
end

function Endings.resetRuntimeState()
    queue, last = {}, {}
end

return Endings
