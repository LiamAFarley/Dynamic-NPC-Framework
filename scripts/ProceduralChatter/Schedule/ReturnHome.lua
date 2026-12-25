


local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local JSONScheduleManager = require('scripts.ProceduralChatter.Schedule.JSONScheduleManager')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')

local ReturnHome = {}


local waiting = {}


function ReturnHome.isSentOut(npc, recordId)
    local home = NPCState.loadPersistedNativeCell(npc)
    local here = ScheduleUtils.cellIdentity(npc.cell)
    if not home or ScheduleUtils.sameCellIdentity(home, here) then return false end
    for _, cell in ipairs(JSONScheduleManager.getScheduleCells(recordId)) do
        if ScheduleUtils.sameCellIdentity(cell, here) then return true end
    end
    return false
end


function ReturnHome.isSeen(npc)
    return Observation.isObserved(npc) or Observation.isCellLoaded(NPCState.loadPersistedNativeCell(npc))
end

function ReturnHome.take(npc, recordId, source)
    local cell, pos, rot = NPCState.loadNativeOrigin(npc)
    local ok, err = Utils.tryTeleport(npc, cell, pos, { rotation = rot })
    if not ok then
        PCLog.warn("[ReturnHome] npc=%s not taken home: %s", recordId, tostring(err))
        return
    end
    if not npc.enabled and Registry.canEnable(npc) then
        npc.enabled = true
        Registry.markEnabled(npc, true)
    end
    PCLog.info("[ReturnHome] npc=%s taken home to '%s' (%s)", recordId, tostring(cell), source)
end


function ReturnHome.onSchedulesOff(ids, onTheWay)
    waiting = {}
    for _, id in ipairs(ids) do waiting[id] = onTheWay[id] == true end
    ReturnHome.sweep()
end

function ReturnHome.onSchedulesOn()
    waiting = {}
end


function ReturnHome.sweep()
    for id, onTheWay in pairs(waiting) do
        local npc = Registry.resolve(id)
        local recordId = npc and string.lower(npc.recordId)
        if not npc or require('scripts.ProceduralChatter.State.BehaviorBlock').isBlocked(id)
            or not NPCState.loadPersistedNativeCell(npc)
            or not onTheWay and not ReturnHome.isSentOut(npc, recordId) then
            waiting[id] = nil
        elseif not ReturnHome.isSeen(npc) then
            waiting[id] = nil
            require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(id, npc, 'schedules_off')
            ReturnHome.take(npc, recordId, 'schedules_off')
        end
    end
end

function ReturnHome.resetRuntimeState()
    waiting = {}
end
require('scripts.ProceduralChatter.Shared.RuntimeReset').register('ReturnHome.resetRuntimeState', ReturnHome.resetRuntimeState)

return ReturnHome
