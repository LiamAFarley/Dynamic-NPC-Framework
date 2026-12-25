





local core = require('openmw.core')
local world = require('openmw.world')

local Endings = require("scripts.ProceduralChatter.Chooser.Endings")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Roster = require("scripts.ProceduralChatter.Chooser.Roster")
local Returns = require("scripts.ProceduralChatter.Chooser.Returns")
local Company = require("scripts.ProceduralChatter.Chooser.Company")

local Rest = {}

local earliest = math.huge
local partWay = false


function Rest.setPartWay(on)
    partWay = on
end




function Rest.begin(npc, seconds, why, drawn)
    if partWay and drawn then seconds = seconds * math.random() end
    local row = Roster.row(npc)

    if Returns.write(npc.id) then
        Roster.oweWalkRest(npc.id, seconds)
        row.restEnd, row.standDown, row.owner = nil, nil, "sequenceReturn"
        PCLog.debug("[Chooser] rest npc=%s seconds=%.1f (after the walk home)", tostring(npc.recordId), seconds)
        return
    end
    local now = core.getSimulationTime()
    row.restEnd, row.standDown, row.owner = now + seconds, nil, nil
    if row.restEnd < earliest then earliest = row.restEnd end

    if Roster.anotherAtRest(npc.id, now) then
        world.players[1]:sendEvent("PC_ConversationScanReset", { reason = "rest" })
    end
    PCLog.debug("[Chooser] rest npc=%s seconds=%.1f%s", tostring(npc.recordId), seconds,
        why and (" (" .. why .. ")") or "")
end


function Rest.update(now)
    if now < earliest then return end
    earliest = math.huge
    for id, row in pairs(Roster.all()) do
        local restEnd = row.restEnd
        if restEnd then
            if restEnd <= now then
                row.restEnd = nil
                Endings.ended(id, "rest_over")
            elseif restEnd < earliest then
                earliest = restEnd
            end
        end
    end
end

function Rest.reset()
    earliest = math.huge
    partWay = false
    Company.reset()
end

return Rest
