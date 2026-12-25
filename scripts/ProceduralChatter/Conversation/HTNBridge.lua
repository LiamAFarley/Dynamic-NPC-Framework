

local core = require("openmw.core")

local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local Context = require("scripts.ProceduralChatter.Shared.Context")
local nearby = Context.nearby
local HTNBridge = {}




function HTNBridge.resolveActorHandle(actor, npcId)
    if Utils.isObjValid(actor) then return actor end
    if not npcId then return nil end
    if not nearby then return Utils.resolveActorHandle(nil, npcId) end
    local wanted = tostring(npcId)
    for _, candidate in ipairs(nearby.actors) do
        if Utils.isObjValid(candidate) and tostring(candidate.id) == wanted then
            return candidate
        end
    end
    return nil
end

function HTNBridge.requestIntentWrite(npcId, key, value, opts)
    if not npcId or not key then return false, "invalid_request" end
    opts = opts or {}
    if value ~= nil and Block.isBlocked(npcId) then return false, "blocked" end






    core.sendGlobalEvent("PC_HTNIntentWrite", {
        npcId = npcId,
        key = key,
        value = value,
        merge = opts.merge == true,
        npc = Utils.isObjValid(opts.actor) and opts.actor or nil,
    })

    return true, "queued_global_event"
end

return HTNBridge
