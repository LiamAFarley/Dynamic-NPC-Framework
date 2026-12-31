


local storage = require('openmw.storage')
local Registry = {}
local section = storage.globalSection('PC_ScheduleRefRegistry')

local rows, handles, byRecord

local function index(id, row)
    local rid = row and string.lower(tostring(row.recordId or "")) or ""
    if rid ~= "" then byRecord[rid] = id end
end

function Registry.rows()
    if not rows then
        rows, handles, byRecord = {}, {}, {}
        for id in pairs(section:asTable()) do
            rows[id] = section:getCopy(id)
            index(id, rows[id])
        end
    end
    return rows
end


function Registry.knownId(recordId)
    Registry.rows()
    return byRecord[string.lower(tostring(recordId or ""))]
end

function Registry.get(id)
    return Registry.rows()[tostring(id)]
end

function Registry.put(id, row)
    Registry.rows()[tostring(id)] = row
    index(tostring(id), row)
    section:set(tostring(id), row)
end

function Registry.learn(npc)
    local id = tostring(npc.id)
    local row = Registry.get(id)
    handles[id] = npc

    if require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').isSpawned(id) then
        return { recordId = string.lower(npc.recordId) }
    end
    if not row then
        local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
        row = { recordId = string.lower(npc.recordId),
            learnedCell = ScheduleUtils.cellIdentity(npc.cell),
            initiallyDisabled = not npc.enabled }
        Registry.put(id, row)
    end
    return row
end

function Registry.resolve(id)
    Registry.rows()
    local npc = handles[id]
    if npc and npc:isValid() then return npc end
    local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
    npc = ScheduleUtils.findNpcByFormId(id)
    if not npc and tostring(id):sub(1, 1) == '@' then
        npc = ScheduleUtils.findActiveNpcById(id)
    end
    handles[id] = npc
    return npc
end

function Registry.forgetHandle(id)
    if handles then handles[id] = nil end
end



function Registry.markEnabled(npc, enabled)
    local row = Registry.learn(npc)
    row.disabledBySchedule = not enabled or nil
    Registry.put(npc.id, row)
end

function Registry.canEnable(npc)
    local row = Registry.get(npc.id)
    return npc.enabled or (row ~= nil and row.disabledBySchedule == true)
end



local seeded = false



function Registry.resetRuntimeCache()
    rows = nil
    handles = nil
    byRecord = nil
    seeded = false
end

function Registry.seedNativeOrigins()
    if seeded then return end
    seeded = true
    local homes = storage.globalSection('PC_NativeOrigins')
    for id in pairs(homes:asTable()) do
        if tostring(id):sub(1, 5) ~= "__pc_" and not Registry.get(id) then
            local npc = Registry.resolve(id)
            if npc then Registry.learn(npc) end
        end
    end
end

return Registry
