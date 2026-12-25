




local Recent = require("scripts.ProceduralChatter.Chooser.Recent")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local Urges = require("scripts.ProceduralChatter.Chooser.Urges")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local Credit = {}


local CREDITED_REASONS = { completed = true, released = true, wait_wrap_up = true }

local function credit(npcId, name, from, actor, share)
    Urges.met(npcId, name, share)
    if PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG) then
        actor = actor or Utils.resolveActorHandle(nil, npcId)
        PCLog.debug("[Chooser] credit npc=%s urge=%s from=%s",
            tostring(actor and actor.recordId or npcId), name, tostring(from))
    end
end

local function creditMeets(record, ev)
    for _, name in ipairs(record.meets) do
        if record.meetsAll then
            for _, participant in ipairs(ev.participants) do
                credit(participant.npcId, name, ev.definitionId)
            end
        else
            credit(record.starterId, name, ev.definitionId)
        end
    end
end



function Credit.forEntry(entry, starterId)
    local meets = Urges.declared(entry)
    if #meets == 0 then return nil end
    return { meets = meets, meetsAll = entry.meetsAll == true, starterId = tostring(starterId) }
end


function Credit.onRunFinished(ev)


    if ev.credit and ev.credit.meetsAll then
        for _, participant in ipairs(ev.participants) do
            Recent.note(participant.npcId, { sequenceRef = ev.definitionId })
        end
    end
    if not CREDITED_REASONS[ev.reason] then return end
    local byRole = {}
    for _, participant in ipairs(ev.participants) do
        byRole[participant.roleId] = { npcId = participant.npcId }
    end
    local consumerId = SequenceManager.definitionConsumerId(ev.definitionId, byRole)
    local waitSkipped = ev.reason == "wait_wrap_up"
    if consumerId and waitSkipped then
        SequenceManager.stampSkippedConsumption(ev.definitionId, byRole)
    end
    if consumerId then
        local kinds = SequenceManager.runConsumesKinds(ev.definitionId, ev.choices, ev.branchConsumes, waitSkipped)
        for _, kind in ipairs(kinds) do
            local urge = UrgeConfig.consumes[kind]
            if urge then
                credit(consumerId, urge, ev.definitionId, nil,
                    SequenceManager.definitionConsumeShare(ev.definitionId, kind) or UrgeConfig.consumeShare[kind])
            end
        end
    end
    if ev.credit then creditMeets(ev.credit, ev) end
end


function Credit.onConversationEnded(ev)
    if not ev.played then return end
    if ev.initiatorId then credit(ev.initiatorId, "company", "conversation") end
    if ev.targetId then credit(ev.targetId, "company", "conversation") end
end

return Credit
