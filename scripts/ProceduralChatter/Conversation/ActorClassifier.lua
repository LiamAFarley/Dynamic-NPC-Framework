

local types = require("openmw.types")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local ServicePolicy = require("scripts.ProceduralChatter.Managers.ServicePolicy")

local ActorClassifier = {}




local BLACKLIST_IDS = {}

function ActorClassifier.isGuardActor(actor)
    if not actor then return false end
    local record = types.NPC.record(actor)
    if not record then return false end
    return require('scripts.ProceduralChatter.Shared.GuardRule').isGuard(record)
end

function ActorClassifier.isServiceProvider(actor)
    local services = types.NPC.record(actor).services
    if not services then return false end
    for _, v in pairs(services) do
        if v then return true end
    end
    return false
end

function ActorClassifier.isWalkBlacklisted(actor, policy)
    if policy and policy.allowWalk == false then return true end
    if not actor then return false end
    local rec = types.NPC.record(actor)
    if not rec then return false end


    if not NPCState.canWalkTo(actor.id) then return true end


    if BLACKLIST_IDS[string.lower(rec.id)] then return true end




    if ServicePolicy.isAlwaysBlocked(actor) or ServicePolicy.isExteriorMerchant(actor)
        or ServicePolicy.isBlockedModMerchant(actor) then return true end

    if Blacklist.isConversationTravelBanned(actor) then return true end


    if Blacklist.isActorBlacklisted(actor, "conversationWalk") then return true end

    return false
end

return ActorClassifier
