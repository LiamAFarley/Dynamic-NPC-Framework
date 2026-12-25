





local core = require('openmw.core')
local world = require('openmw.world')

local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ConversationManager = require("scripts.ProceduralChatter.Managers.ConversationManager")
local Free = require("scripts.ProceduralChatter.Chooser.Free")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Roster = require("scripts.ProceduralChatter.Chooser.Roster")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local Urges = require("scripts.ProceduralChatter.Chooser.Urges")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local Company = {}


local ASKED_SECONDS = 12

local reach, askedUntil = 0, 0
local waiting
local retryAt = 0


function Company.onWanted(ev)
    reach, askedUntil = ev.reach, core.getSimulationTime() + ASKED_SECONDS
end

local function near(npc)
    return Utils.isObjValid(npc) and (npc.position - world.players[1].position):length() <= reach
end

local function somebodyElseNear(npcId)
    for id, row in pairs(Roster.all()) do
        if id ~= npcId and near(row.npc) and not Blacklist.isConversationBlacklisted(row.npc) then return true end
    end
    return false
end


function Company.wait(npc, now)
    if waiting == npc.id then
        waiting, retryAt = nil, now + UrgeConfig.TALK_DUE_SECONDS
    elseif waiting then
        if Roster.hasWalkRest(waiting) then return nil end
        local row = Roster.get(waiting)
        if row and row.restEnd and row.restEnd > now and Utils.isObjValid(row.npc) and Free.check(row.npc) then
            return near(npc) and UrgeConfig.REST_MIN_SECONDS or nil
        end
        waiting = nil
    end
    if now > askedUntil or now < retryAt or not near(npc) or not somebodyElseNear(npc.id)
        or not ConversationManager.canStartConversation(npc) then
        return nil
    end
    waiting = npc.id
    local seconds = UrgeConfig.REST_MIN_SECONDS + UrgeConfig.COMPANY_WAIT_SECONDS * Urges.level(npc.id, "company")
    PCLog.debug("[Chooser] waits for company npc=%s seconds=%.1f", tostring(npc.recordId), seconds)
    return seconds
end

function Company.reset()
    askedUntil, waiting, retryAt = 0, nil, 0
end

return Company
