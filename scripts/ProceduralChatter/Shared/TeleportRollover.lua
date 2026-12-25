








local core = require('openmw.core')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local TeleportRollover = {}

local DEFAULT_SECONDS = 2
local pending = {}
local applying = nil

local function abandon(npcId, request, reason)
    pending[npcId] = nil
    local logFn = reason == 'superseded' and PCLog.debug or PCLog.warn
    logFn('[TeleportRollover] %s placement abandoned npc=%s reason=%s',
        tostring(request.owner and request.owner.label), tostring(npcId), tostring(reason))
    if request.owner and request.owner.onAbandoned then request.owner.onAbandoned(reason) end
end

local function teleport(actor, cell, pos, opts)
    applying = actor.id
    local ok, err = Utils.tryTeleport(actor, cell, pos, opts)
    applying = nil
    return ok, err
end



Utils.setTeleportListener(function(npcId)
    local request = npcId ~= applying and pending[npcId]
    if request then abandon(npcId, request, 'superseded') end
end)





function TeleportRollover.place(actor, cell, pos, opts, owner)
    local previous = actor and pending[actor.id]
    if previous then abandon(actor.id, previous, 'superseded') end
    local ok, err = teleport(actor, cell, pos, opts)
    if ok then
        if owner and owner.onLanded then owner.onLanded(actor) end
        return 'placed'
    end
    if not Utils.isTeleportInFlight(err) then return 'failed', err end
    pending[actor.id] = {
        actor = actor, cell = cell, pos = pos, opts = opts, owner = owner,
        deadline = core.getSimulationTime() + (owner and owner.seconds or DEFAULT_SECONDS),
    }
    PCLog.debug('[TeleportRollover] %s placement rolls over npc=%s',
        tostring(owner and owner.label), tostring(actor.id))
    return 'deferred'
end

function TeleportRollover.isPending(npcId)
    return pending[npcId] ~= nil
end

function TeleportRollover.cancel(npcId)
    pending[npcId] = nil
end


function TeleportRollover.tick()
    if next(pending) == nil then return end
    local now = core.getSimulationTime()
    local due = {}
    for npcId, request in pairs(pending) do due[npcId] = request end
    for npcId, request in pairs(due) do
        local actor = Utils.resolveActorHandle(request.actor, npcId)
        if not actor then
            abandon(npcId, request, 'actor_unavailable')
        elseif request.owner and request.owner.canApply and not request.owner.canApply(actor) then
            abandon(npcId, request, 'ownership_changed')
        elseif now > request.deadline then
            abandon(npcId, request, 'rollover_timeout')
        else
            local ok, err = teleport(actor, request.cell, request.pos, request.opts)
            if ok then
                pending[npcId] = nil
                if request.owner and request.owner.onLanded then request.owner.onLanded(actor) end
            elseif not Utils.isTeleportInFlight(err) then
                abandon(npcId, request, err)
            end
        end
    end
end

function TeleportRollover.resetRuntimeState()
    pending = {}
end

return TeleportRollover
