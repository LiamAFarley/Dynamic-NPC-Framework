

local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local Release = require('scripts.ProceduralChatter.Managers.BehaviorRelease')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Config = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local Manager = {}
local controlled = {}
local released = {}

local function reply(ev, event)
    local actor = Utils.resolveActorHandle(ev.actor, ev.npcId)
    if Utils.isObjValid(actor) then
        actor:sendEvent(event, { npcId = ev.npcId, token = ev.token })
    end
end

function Manager.onExternalControlDetected(ev)
    if not ev or not ev.npcId or not ev.token then return end
    if require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').owns(ev.npcId) then
        reply(ev, 'PC_ExternalControlReleasedAccepted')
        return
    end
    if not Config.EXTERNAL_AI_TAKEOVER_ENABLED then
        reply(ev, 'PC_ExternalControlReleasedAccepted')
        return
    end
    local id = tostring(ev.npcId)
    if released[id] and released[id] >= ev.token then
        reply(ev, 'PC_ExternalControlReleasedAccepted')
        return
    end
    if controlled[id] and controlled[id] > ev.token then return end
    local first = controlled[id] == nil
    controlled[id] = ev.token
    Block.setReason(id, 'external_ai', true)
    if first then
        Release.releaseAll(id, Utils.resolveActorHandle(ev.actor, id), 'external_ai_takeover')
    end
    reply(ev, 'PC_ExternalControlAccepted')
end

function Manager.onExternalControlReleased(ev)
    if not ev or not ev.npcId then return end
    local id = tostring(ev.npcId)
    if controlled[id] and ev.token ~= controlled[id] then return end
    controlled[id] = nil
    released[id] = math.max(released[id] or 0, ev.token or 0)
    Block.setReason(id, 'external_ai', false)
    require('scripts.ProceduralChatter.Chooser.Endings').ended(id, 'takeover_released')
    reply(ev, 'PC_ExternalControlReleasedAccepted')

end

function Manager.onDisabled()
    for id, token in pairs(controlled) do
        Manager.onExternalControlReleased({ npcId = id, token = token })
    end
end

function Manager.resetRuntimeState()
    controlled = {}
    released = {}
end

return Manager
