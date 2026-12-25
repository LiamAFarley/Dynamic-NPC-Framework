

local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local SittingLog = require("scripts.ProceduralChatter.Shared.SittingLog")
local SittingEviction = require("scripts.ProceduralChatter.Managers.SittingEviction")
local world

return function(SittingGlobal)


    function SittingGlobal.evictAmbientSitter(holderId, claimantId, stool, reason)
        if SequenceRunQuery.playsIn(holderId) then return false end
        local holderActor = Utils.resolveActorHandle(nil, holderId)
        if not (holderActor and Utils.isObjValid(holderActor)) then return false end
        SittingLog.info("[SittingGlobal] %s stool=%s holder=%s claimant=%s",
            tostring(reason), tostring(stool and stool.recordId), tostring(holderId), tostring(claimantId))


        local cp = PCIntentStore.getKey(holderId, "convPartner")
        if cp and cp.partnerId then
            PCIntentStore.clearKey(cp.partnerId, "convPartner")
        end
        if cp then
            PCIntentStore.clearKey(holderId, "convPartner")
            if not world then world = require('openmw.world') end
            local player = world.players[1]
            if player then
                player:sendEvent("PC_SequenceEndConversation", {
                    npcIds = { holderId },
                    reason = "seat_eviction",
                })
            end
        end
        SittingEviction.evict(holderActor, reason)
        return true
    end

    return {}
end
