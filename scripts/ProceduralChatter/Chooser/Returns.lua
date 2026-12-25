




local Returns = {}

local function log(...)
    require("scripts.ProceduralChatter.Shared.PCLog").debug(...)
end

local held = {}
local open = false

function Returns.setOpen(on)
    open = on == true
end

function Returns.isOpen()
    return open
end



function Returns.hold(npcId, entry)
    if not open then return false end
    held[npcId] = entry
    return true
end


function Returns.held(npcId)
    return held[npcId]
end


function Returns.write(npcId, npc)
    local entry = held[npcId]
    if not entry then return false end
    held[npcId] = nil
    local written = entry.write(npc)
    log("[Chooser] return npc=%s written=%s", tostring(npcId), tostring(written))
    return written
end



function Returns.drop(npcId, why)
    local entry = held[npcId]
    if not entry then return end
    held[npcId] = nil
    if entry.release then entry.release() end
    log("[Chooser] return npc=%s dropped (%s)", tostring(npcId), why or "a task started here")
end

function Returns.ids()
    local ids = {}
    for npcId in pairs(held) do ids[#ids + 1] = npcId end
    return ids
end


function Returns.writeAll()
    for _, npcId in ipairs(Returns.ids()) do Returns.write(npcId) end
end

function Returns.reset()
    held = {}
end

return Returns
