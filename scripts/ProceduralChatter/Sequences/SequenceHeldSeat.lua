



local world = require('openmw.world')
local PCIntentStore = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local TargetResolver = require('scripts.ProceduralChatter.Sequences.SequenceTargetResolver')

local HeldSeat = {}


function HeldSeat.holds(def, npcId)
    if not (def and npcId) then return false end
    local seat = PCIntentStore.getKey(npcId, 'assignedSeat')
    if not (seat and seat.stoolId and not seat.sequenceRunId and NPCState.isSitting(npcId)) then return false end
    for _, stepId in ipairs(def.stepOrder or {}) do
        local step = def.stepById[stepId]
        if step and step.action == 'pose' and (step.posture or step.pose) == 'sit' then
            if step.seat == 'held' or not step.target then return false end
            local targetDef = def.targets and def.targets[tostring(step.target):match('^([^%.]+)')]
            if not (targetDef and type(targetDef.selector) == 'string') then return false end
            local actor = Utils.resolveActorHandle(nil, npcId)
            local stool = world.getObjectByFormId('FormId:' .. tostring(seat.stoolId))
            return actor ~= nil and stool ~= nil and stool:isValid()
                and TargetResolver.matchesPool(actor, stool, targetDef.selector)
        end
    end
    return false
end

return HeldSeat
