




local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local Gates = require("scripts.ProceduralChatter.Chooser.Gates")
local LiveGates = require("scripts.ProceduralChatter.Chooser.LiveGates")
local Views = require("scripts.ProceduralChatter.Chooser.Views")
local Posture = require("scripts.ProceduralChatter.Chooser.Posture")
local Returns = require("scripts.ProceduralChatter.Chooser.Returns")
local Roster = require("scripts.ProceduralChatter.Chooser.Roster")

local types = require('openmw.types')

local Offer = {}



function Offer.refusal(npc)
    local compiled = Views.now(Views.current(npc))
    if ActivityNpcUtils.isGuard(npc) and not compiled.guardActivity then return "guard" end
    if Blacklist.isActorBlacklisted(npc, "activity") then
        return Blacklist.getLastRejectionReason() or "blacklisted"
    end
    if not compiled.activityOn then return "profile_disabled" end
    return nil
end


function Offer.context(npc, now, restingFree)
    local id = npc.id
    local isSitting, isSdpSitting = Posture.read(npc)
    local npcRecord = types.NPC.record(npc)
    local context = {
        npc = npc,
        isSitting = isSitting,
        isSdpSitting = isSdpSitting,
        isLeaning = require("scripts.ProceduralChatter.Managers.LeanGlobal").isSettled(id),
        isExterior = npc.cell.isExterior,
        period = TimeService.getPeriod(),
        npcRecord = npcRecord,
        npcClass = npcRecord and tostring(npcRecord.class) or nil,
        isGuard = ActivityNpcUtils.isGuard(npc),

        othersFree = Roster.othersAtRest(id, now, restingFree),
    }

    context.ended = Returns.held(id)
    return context
end


function Offer.list(context)
    return LiveGates.prepare(context, Views.current(context.npc))
end

function Offer.newRejectCounts()
    return Gates.newRejectCounts()
end



function Offer.evaluate(list, context, validActs, rejectCounts, only)
    return LiveGates.evaluate(list, context, validActs, rejectCounts, only)
end


function Offer.nothingThisHour(considered, rejectCounts)
    return rejectCounts.fixed == considered
end



function Offer.options(validActs, context)
    local options, byScene = {}, {}
    local forms = context.forms or {}
    for _, act in ipairs(validActs) do
        local weight = act.frequency or 1.0
        local same = byScene[act.sequenceRef]
        if same then
            if weight > same.weight then same.entry, same.weight, same.forms = act, weight, forms[act] end
        else
            local option = { entry = act, weight = weight, forms = forms[act] }
            options[#options + 1] = option
            byScene[act.sequenceRef] = option
        end
    end
    return options
end

return Offer
