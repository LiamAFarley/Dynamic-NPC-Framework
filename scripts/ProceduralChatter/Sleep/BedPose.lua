







local BedClipLoader = require("scripts.ProceduralChatter.Data.Loaders.BedClipLoader")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local BedClipVariants = require("scripts.ProceduralChatter.Shared.BedClipVariants")
local FurnitureProfiles = require("scripts.ProceduralChatter.Data.Furniture.FurnitureProfiles")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local world = require('openmw.world')
local types = require('openmw.types')

local BedPose = {}

local function slotGeometry(bed, slotIndex)
    local record = bed.type.record(bed)
    local model = record and record.model and string.lower(record.model):gsub("\\", "/")
    local baked = model and BedClipLoader.geometry(model)
    if not baked then return nil end
    local slots = FurnitureProfiles.getSlots(bed, "sleep")
    local slot = slots and (slots[slotIndex or 1] or slots[1])
    return slot and slot.slotId and baked.slots[slot.slotId], baked
end


local function flatExits(exits)
    if type(exits) ~= "table" then return nil end
    local out, n = {}, 0
    for _, exit in ipairs(exits) do
        local p = exit.position
        if p then
            out[n + 1], out[n + 2], out[n + 3] = p.x, p.y, p.z
            n = n + 3
        end
    end
    return n > 0 and out or nil
end



local PILLOW_MIN_HEIGHT, PILLOW_REACH, PILLOW_BAND = 3, 24, 18

local PILLOW_THICK = 8.5

local HAMMOCK_DEEP = 9.5

local function loosePillow(bed, x, y, top, reach)
    local tWalk = FrameTiming.mark()
    local items = bed.cell:getAll(types.Miscellaneous)
    FrameTiming.part("walk.BedPose.loosePillow", tWalk)
    if WorkCounters.on then WorkCounters.walk("BedPose.loosePillow", bed.cell, "Miscellaneous", #items) end
    for _, item in ipairs(items) do
        local id = item.recordId
        if string.find(id, "pillow", 1, true) or string.find(id, "cushion", 1, true) then
            local p = item.position
            local dx, dy = p.x - x, p.y - y
            if dx * dx + dy * dy < reach * reach and math.abs(p.z - top) < PILLOW_BAND then return true end
        end
    end
    return false
end


function BedPose.isBunk(bed)
    local _, baked = slotGeometry(bed, 1)
    return baked ~= nil and baked.bedType == "bunk"
end

function BedPose.apply(intent, bed, npc, slotIndex, exits)
    local seated = intent.seatedPos

    if not Utils.isObjValid(bed) and intent.bedId then
        bed = world.getObjectByFormId('FormId:' .. tostring(intent.bedId))
    end
    if not (seated and Utils.isObjValid(bed) and Utils.isObjValid(npc)) then return end
    local geo, baked = slotGeometry(bed, slotIndex)
    if not geo then return end
    local scale = bed.scale
    local _, height = BedClipVariants.actor(npc)
    local top = bed.position.z + geo.top * scale
    local flat = flatExits(exits)

    local hammock = baked.bedType == "hammock" or geo.sling == true

    local floorBed = baked.bedType == "bedroll"
    if not floorBed and not hammock and flat then
        local floor = flat[3]
        for i = 6, #flat, 3 do floor = math.max(floor, flat[i]) end
        local headroom = geo.overhead and geo.overhead * scale / height
        floorBed = top - floor < BedClipVariants.FLOOR_BED_BELOW * height
            and (not headroom or headroom >= BedClipVariants.STANDING_ROOM)
    end
    local name = floorBed and BedClipVariants.FLOOR.pose or hammock and BedClipVariants.HAMMOCK_POSE
        or BedClipVariants.pickPose(npc.id)
    local pose = BedClipLoader.poses()[name]
    if not pose then return end
    intent.profileZ = seated.z
    seated.z = top + pose.rest * height

    local yaw = seated.yaw or 0
    local headX = seated.x + (pose.headX * math.cos(yaw) + pose.headY * math.sin(yaw)) * height
    local headY = seated.y + (-pose.headX * math.sin(yaw) + pose.headY * math.cos(yaw)) * height
    local modelled = (geo.pillow or 0) * scale / height
    local group = pose.group
    local deep = hammock and (geo.headRise or 0) * scale / height >= HAMMOCK_DEEP
    if hammock then
        group = deep and pose.hammockHigh or pose.hammock
    elseif modelled >= PILLOW_THICK then
        group = pose.pillowHigh
    elseif modelled >= PILLOW_MIN_HEIGHT or loosePillow(bed, headX, headY, top, PILLOW_REACH * height) then
        group = pose.pillow
    end
    intent.sleepPose = name
    intent.sleepGroup = group
    intent.bedGeo = {
        top = top, onFloor = floorBed or nil, bunk = baked.bedType == "bunk" or nil, exits = flat,
        sling = hammock or nil, slingDeep = deep or nil,
        left = geo.left * scale, right = geo.right * scale, foot = geo.foot * scale,
        railL = geo.railL * scale, railR = geo.railR * scale, footboard = geo.footboard * scale,
        sitRailL = (geo.sitRailL or geo.railL) * scale, sitRailR = (geo.sitRailR or geo.railR) * scale,

        overhead = not hammock and geo.overhead and geo.overhead * scale or nil,
        drop = geo.floor * scale,
        railUp = geo.railUp and geo.railUp * scale or nil,
    }
end

return BedPose
