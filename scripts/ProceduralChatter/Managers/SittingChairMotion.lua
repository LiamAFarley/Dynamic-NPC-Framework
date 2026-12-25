





local core = require('openmw.core')
local util = require('openmw.util')
local storage = require('openmw.storage')
local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local SECTION_NAME = "PC_SeatChairHomes"

local STALE_SECONDS = 1.0

return function(SittingGlobal, runtime)
    local section = storage.globalSection(SECTION_NAME)
    local moved = {}


    local landing = {}
    local restoreStored = true
    local teleportOpts = { onGround = false }

    local function place(chair, position, rotation)
        teleportOpts.rotation = rotation
        return Utils.tryTeleport(chair, chair.cell, position, teleportOpts)
    end

    local function remember(chair, npcId)
        local id = chair.id
        local home = moved[id]
        if not home then
            local sent = landing[id]
            if sent and sent.frame == core.getSimulationTime() then
                home = { chair = chair, position = sent.position, rotation = sent.rotation }
            else
                home = { chair = chair, position = chair.position, rotation = chair.rotation }
            end
            landing[id] = nil
            moved[id] = home
            local rz, ry, rx = chair.rotation:getAnglesZYX()
            section:set(id, {
                x = home.position.x, y = home.position.y, z = home.position.z,
                rz = rz, ry = ry, rx = rx,
            })
        end
        home.npcId = npcId
        home.at = core.getSimulationTime()
        return home
    end

    local function sendHome(id)
        local home = moved[id]
        if not home then return end
        if Utils.isObjValid(home.chair) and not place(home.chair, home.position, home.rotation) then

            home.at = nil
            return
        end
        landing[id] = { position = home.position, rotation = home.rotation, frame = core.getSimulationTime() }
        moved[id] = nil
        section:set(id, nil)
    end

    local function sendAllHome()
        for id in pairs(moved) do sendHome(id) end
    end

    local function adoptStored()
        restoreStored = false

        local world = require('openmw.world')
        for id, row in pairs(section:asTable()) do
            if not moved[id] then
                local chair = world.getObjectByFormId("FormId:" .. id)
                if chair and Utils.isObjValid(chair) then
                    moved[id] = {
                        chair = chair,
                        position = util.vector3(row.x, row.y, row.z),
                        rotation = util.transform.rotateZ(row.rz) * util.transform.rotateY(row.ry)
                            * util.transform.rotateX(row.rx),
                    }
                else
                    section:set(id, nil)
                end
            end
        end
    end


    local function onSeatPose(ev, chair)
        if not Utils.isObjValid(chair) then return end
        if ev.chairHome then
            sendHome(chair.id)
            return
        end
        local home = remember(chair, ev.npcId)
        local s, c = math.sin(ev.seatYaw), math.cos(ev.seatYaw)
        local dx, dy = home.position.x - ev.seatX, home.position.y - ev.seatY
        local lx, ly = dx * c - dy * s, dx * s + dy * c
        local cs, cc = math.sin(ev.chairYaw), math.cos(ev.chairYaw)
        local mx = lx * cc + ly * cs + ev.chairX
        local my = -lx * cs + ly * cc + ev.chairY
        place(chair, util.vector3(ev.seatX + mx * c + my * s, ev.seatY - mx * s + my * c, home.position.z),
            util.transform.rotateZ(ev.chairYaw) * home.rotation)
    end

    function SittingGlobal.onSeatChairRelease(ev)
        if not (ev and ev.npcId) then return end
        for id, home in pairs(moved) do
            if home.npcId == ev.npcId then sendHome(id) end
        end
    end


    function SittingGlobal.restoreMovedChairs()
        if restoreStored then adoptStored() end
        sendAllHome()
    end

    local function tick()
        if restoreStored then
            adoptStored()
            sendAllHome()
            return
        end
        if next(moved) == nil then return end
        local now = core.getSimulationTime()
        for id, home in pairs(moved) do
            if not home.at or now - home.at > STALE_SECONDS then sendHome(id) end
        end
    end

    local function reset()
        for id in pairs(moved) do moved[id] = nil end
        landing = {}
        restoreStored = true
    end

    return { onSeatPose = onSeatPose, tick = tick, reset = reset }
end
