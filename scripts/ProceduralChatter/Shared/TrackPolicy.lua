

local storage = require('openmw.storage')
local core = require('openmw.core')
local section = storage.globalSection('PC_ScheduleTrack')
local Policy = {}

function Policy.goal(id)
    local row = section:getCopy(tostring(id))
    if not row or row.stepState == 'complete' or row.stepState == 'fallback' then return nil end
    local now = core.getGameTime() / 60
    if now < (row.startMinute or 0) or now >= (row.teardownDeadline or row.endMinute or 0) then return nil end
    return row
end


function Policy.rowServes(system, row)
    if not row then return true end
    if row.kind == 'free' then


        local where = row.segment and row.segment.where
        return not (system == 'attend' and where and where.position)
    end
    if system == 'sleep' then return row.kind == 'sleep' end
    if system == 'sitting' then

        if row.kind == 'sleep' then return row.sleepsSeated == true end
        local segment = row.segment or {}
        return (segment.posture ~= nil and segment.posture.seatPool ~= nil) or (segment.layers and segment.layers.startAfter == 'seated') or false
    end
    if system == 'attend' then return row.attending == true end
    return false
end

function Policy.serves(system, id)
    return Policy.rowServes(system, Policy.goal(id))
end

function Policy.snapAllowed(id)
    local row = Policy.goal(id)
    if not row then return nil end
    return row.allowInstant ~= false and (row.snapAt ~= nil
        or core.getGameTime() / 60 >= (row.sleepFromMinute or row.startMinute) + (row.segment.warmupMinutes or 0))
end


function Policy.seatsFirst(segment)
    local pool = segment.posture and segment.posture.seatPool
    return pool ~= nil or (segment.layers ~= nil and segment.layers.startAfter == 'seated'), pool
end


function Policy.seatWanted(id)
    local row = Policy.goal(id)
    return row ~= nil and row.kind == 'free' and Policy.seatsFirst(row.segment or {})
        and not (row.seatMinute and core.getGameTime() / 60 < row.seatMinute + row.quantum)
end

function Policy.sleeping(id)
    local row = Policy.goal(id)
    return row ~= nil and row.kind == 'sleep'
end


function Policy.sleepsSeated(id)
    local row = Policy.goal(id)
    return row ~= nil and row.kind == 'sleep' and row.sleepsSeated == true
end

return Policy
