

local core = require('openmw.core')
local world = require('openmw.world')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local BehaviorRelease = require('scripts.ProceduralChatter.Managers.BehaviorRelease')
local FollowerTakeover = {}
local handledPositiveReports = {}
local POSITIVE_REPORT_FRESHNESS = 6

local companions = {}


local function tellPlayer(npcId, recordId, present)
    if (companions[npcId] == true) == present then return end
    companions[npcId] = present or nil
    world.players[1]:sendEvent('PC_CompanionChanged', { npcId = npcId, recordId = recordId, present = present })
end

function FollowerTakeover.onFollowReport(ev)
    if not ev or not ev.npcId then return end
    local npcId = ev.npcId
    tellPlayer(npcId, ev.recordId, ev.following == true and ev.withPlayer == true)
    if ev.following ~= true then
        handledPositiveReports[npcId] = nil
        if Block.setReason(npcId, 'follower_takeover', false) then
            require('scripts.ProceduralChatter.Chooser.Endings').ended(npcId, 'takeover_released')
        end
        return
    end
    Block.setReason(npcId, 'follower_takeover', true)
    local now = core.getSimulationTime()
    local previous = handledPositiveReports[npcId]
    if previous and now - previous <= POSITIVE_REPORT_FRESHNESS then
        handledPositiveReports[npcId] = now
        return
    end
    local actor = Utils.resolveActorHandle(ev.actor, npcId)
    if BehaviorRelease.releaseAll(npcId, actor, 'follower_takeover') then
        handledPositiveReports[npcId] = now
    end
end

function FollowerTakeover.resetRuntimeState()
    handledPositiveReports = {}
    companions = {}
end

return FollowerTakeover
