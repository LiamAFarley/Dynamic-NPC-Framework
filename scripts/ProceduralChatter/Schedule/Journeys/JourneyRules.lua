

local Rules = {}


local WALK_PACE = 300

function Rules.finite(n)
    return type(n) == 'number' and n == n and n ~= math.huge and n ~= -math.huge
end

local function nonnegative(n, label)
    assert(Rules.finite(n) and n >= 0, label .. ' must be finite and nonnegative')
end

function Rules.validateTransition(def, variants, recurring)
    assert(type(def.id) == 'string' and def.id ~= '', 'transition id required')
    assert(type(def.revision) == 'string' and def.revision ~= '', 'transition revision required')
    if not recurring or def.quest ~= nil then
        assert(type(def.quest) == 'string' and def.quest ~= '', 'quest required')
    end
    assert(type(variants) == 'table' and type(variants[def.variant]) == 'table', 'unknown schedule variant')
    assert(type(def.route) == 'string' and def.route:match('^[%w_-]+$'), 'invalid route id')
    assert(def.attachment == nil or def.attachment == 'route_start' or def.attachment == 'current_position', 'invalid attachment policy')
    local dep = def.departure or {}
    nonnegative(dep.delayGameHours or 0, 'delayGameHours')
    assert(dep.stayPolicy == nil or dep.stayPolicy == 'hold' or dep.stayPolicy == 'schedule', 'invalid stay policy')
    if dep.nextDayAtHour ~= nil then
        assert(Rules.finite(dep.nextDayAtHour) and dep.nextDayAtHour >= 0 and dep.nextDayAtHour < 24, 'invalid next-day departure hour')
        assert(dep.delayGameHours == nil and dep.hours == nil, 'nextDayAtHour replaces delay/hour-window fields')
    end
    if dep.exitRoutes then
        assert(type(dep.exitRoutes)=='table', 'exitRoutes must map source cells to door chains')
        for cellKey,chain in pairs(dep.exitRoutes) do
            assert(type(cellKey)=='string' and type(chain)=='table' and #chain>0, 'invalid exit route')
            local current=cellKey
            for _,leg in ipairs(chain) do
                assert(leg.kind=='walk' or leg.kind=='door', 'invalid exit leg')
                assert(type(leg.cellKey)=='string' and type(leg.position)=='table', 'exit target required')
                for _,axis in ipairs({'x','y','z'}) do assert(Rules.finite(leg.position[axis]), 'invalid exit position') end
                if leg.kind=='walk' then assert(leg.cellKey==current, 'exit walk changes cells')
                else
                    assert(leg.sourceCellKey==current and type(leg.sourcePosition)=='table', 'exit door source required')
                    for _,axis in ipairs({'x','y','z'}) do assert(Rules.finite(leg.sourcePosition[axis]), 'invalid exit source position') end
                end
                current=leg.cellKey
            end
            assert(current:match('^Exterior: %-?%d+, %-?%d+$'), 'exit chain must reach exterior')
        end
    end
    if dep.hours then
        assert(#dep.hours == 2, 'departure hours require [start,end]')
        for _, h in ipairs(dep.hours) do
            assert(Rules.finite(h) and h >= 0 and h < 24, 'invalid departure hour')
        end
        assert(dep.hours[1] ~= dep.hours[2], 'empty departure window')
    end
    if not recurring or def.quest ~= nil then
        assert(def.stage ~= nil or def.stageMin ~= nil or def.stages ~= nil, 'explicit quest stage predicate required')
    else
        assert(def.stage == nil and def.stageMin == nil and def.stageMax == nil
            and def.stages == nil and def.excludeStages == nil, 'stage predicate requires quest')
    end
    for _, key in ipairs({'stage', 'stageMin', 'stageMax'}) do
        if def[key] ~= nil then nonnegative(def[key], key) end
    end
    if def.stageMin and def.stageMax then assert(def.stageMin <= def.stageMax, 'reversed quest range') end
    for _, key in ipairs({'stages', 'excludeStages'}) do
        if def[key] then
            assert(type(def[key]) == 'table' and #def[key] > 0, 'empty stage list')
            for _, stage in ipairs(def[key]) do nonnegative(stage, key) end
        end
    end
end

function Rules.matches(def, stage)
    if not Rules.finite(stage) then return false end
    if def.stage and stage ~= def.stage then return false end
    if def.stageMin and stage < def.stageMin then return false end
    if def.stageMax and stage > def.stageMax then return false end
    if def.stages then
        local found = false
        for _, s in ipairs(def.stages) do if s == stage then found = true end end
        if not found then return false end
    end
    for _, s in ipairs(def.excludeStages or {}) do if s == stage then return false end end
    return true
end



function Rules.newTrip(source, def, now)
    local dep = def.departure or {}
    local hours = dep.delayGameHours or 0
    local deadline = dep.nextDayAtHour ~= nil and
        (math.floor(now/86400)+1)*86400 + dep.nextDayAtHour*3600 or now+hours*3600
    local members = {}
    for slot, member in ipairs(source.members) do
        members[slot] = {slot = slot, recordId = member.recordId, animal = member.animal, npcId = member.npcId,
            spot = member.spots and member.spots[def.variant],
            progressGameSeconds = 0, legIndex = 1, generation = 0}
    end
    return {
        sourceId = source.id, kind = source.kind, transitionId = def.id,
        definitionRevision = def.revision, desiredVariant = def.variant,
        departureNotBeforeGameSeconds = deadline, stayPolicy = dep.stayPolicy or 'hold',
        members = members,
    }
end

local function clone(value)
    if type(value) ~= 'table' then return value end
    local result={}
    for k,v in pairs(value) do result[k]=clone(v) end
    return result
end



function Rules.buildAttachment(route, def, cellKey, p)
    local prefix={{kind='walk',cellKey=cellKey,position={x=p.x,y=p.y,z=p.z},elapsedGameMinutes=0}}
    local exits=(def.departure or {}).exitRoutes or {}
    local chain=exits[cellKey]
    if not cellKey:match('^Exterior:') and not chain then return nil,'exit_route_unavailable' end
    local elapsed,pace=0,route.unitsPerGameMinute or WALK_PACE
    for _,step in ipairs(chain or {}) do
        local previous=prefix[#prefix]
        local leg=clone(step)
        if leg.kind=='walk' then
            if leg.cellKey~=previous.cellKey then return nil,'exit_walk_cell_mismatch' end
            elapsed=elapsed+math.sqrt((leg.position.x-previous.position.x)^2+
                (leg.position.y-previous.position.y)^2+(leg.position.z-previous.position.z)^2)/pace
        elseif leg.kind=='door' then
            if leg.sourceCellKey~=previous.cellKey then return nil,'exit_door_source_mismatch' end
            for _,axis in ipairs({'x','y','z'}) do
                if leg.sourcePosition[axis]~=previous.position[axis] then return nil,'exit_door_approach_missing' end
            end
        else return nil,'exit_leg_invalid' end
        leg.elapsedGameMinutes=elapsed
        prefix[#prefix+1]=leg
    end
    local last=prefix[#prefix]
    local join
    if def.attachment=='current_position' then
        join=Rules.currentPositionAttachment(route,last.cellKey,last.position)
        if not join then return nil,'attachment_unavailable' end
    else join={legIndex=1,progressGameSeconds=0} end
    return {legs=prefix,roadStartIndex=join.legIndex,roadStartGameMinutes=join.progressGameSeconds/60,
        prefixGameMinutes=elapsed}
end


local function withSpot(route, spot)
    local result={schemaVersion=route.schemaVersion,revision=route.revision,mode=route.mode,legs={},points={}}
    for i,leg in ipairs(route.legs) do result.legs[i]=leg end
    for i,point in ipairs(route.points) do result.points[i]=point end
    local last=route.legs[#route.legs]
    local p={x=spot.position[1],y=spot.position[2],z=spot.position[3]}
    local length=math.sqrt((p.x-last.position.x)^2+(p.y-last.position.y)^2+(p.z-last.position.z)^2)
    local index,elapsed=#route.legs+1,last.elapsedGameMinutes+length/(route.unitsPerGameMinute or WALK_PACE)
    result.legs[index]={kind='walk',cellKey=spot.cell,position=p,yaw=spot.yaw,elapsedGameMinutes=elapsed}
    result.points[#result.points+1]={legIndex=index,cellKey=spot.cell,position=p,yaw=spot.yaw,elapsedGameMinutes=elapsed}
    return result
end


function Rules.routeForMember(route, m)
    if m.spot then return withSpot(route, m.spot) end
    local a=m.routeAttachment
    if not a then return route end
    local result={schemaVersion=route.schemaVersion,revision=route.revision,mode=route.mode,legs=clone(a.legs),points={}}
    local offset=a.prefixGameMinutes-a.roadStartGameMinutes
    local prefixCount=#result.legs
    for i=a.roadStartIndex,#route.legs do
        local leg=clone(route.legs[i]); leg.elapsedGameMinutes=leg.elapsedGameMinutes+offset
        result.legs[#result.legs+1]=leg
    end
    local first=result.legs[1]
    result.points[1]={legIndex=1,cellKey=first.cellKey,position=first.position,elapsedGameMinutes=0}
    for _,pin in ipairs(route.points) do
        if pin.legIndex>=a.roadStartIndex then
            local copy=clone(pin); copy.legIndex=prefixCount+pin.legIndex-a.roadStartIndex+1
            copy.elapsedGameMinutes=copy.elapsedGameMinutes+offset
            if copy.elapsedGameMinutes>0 or route.schemaVersion == 2 then
                result.points[#result.points+1]=copy
            end
        end
    end
    return result
end

function Rules.departureReady(row, def, now)
    if now < row.departureNotBeforeGameSeconds then return false, 'stay_delay' end
    local hours = (def.departure or {}).hours
    if hours then
        local h = (now / 3600) % 24
        local inside = hours[1] < hours[2] and h >= hours[1] and h < hours[2]
            or hours[1] > hours[2] and (h >= hours[1] or h < hours[2])
        if not inside then return false, 'departure_window' end
    end
    return true
end

function Rules.elapsed(row, now)
    return (row.progressGameSeconds or 0) +
        (row.clockAtGameSeconds and math.max(0, now - row.clockAtGameSeconds) or 0)
end

function Rules.rebase(row, now, progress, running)
    row.progressGameSeconds = progress
    row.clockAtGameSeconds = running and now or nil
end


function Rules.discreteLeg(route, minimumLeg)
    if route.schemaVersion ~= 2 then return nil end
    for i=minimumLeg,#route.legs do
        if route.legs[i].kind ~= 'walk'
            or (i > minimumLeg and route.legs[i].background == 'immediate') then
            return i
        end
    end
    return nil
end



function Rules.comesBy(route, from, to, near)
    if not route.stretches then
        local stretches, last = {}, nil
        for _, point in ipairs(route.points) do
            local at = point.elapsedGameMinutes * 60
            if not last or last.cellKey ~= point.cellKey then
                if last then last.to = at end
                last = {cellKey=point.cellKey, from=at, to=math.huge}
                stretches[#stretches+1] = last
            end
        end
        route.stretches = stretches
    end
    for _, stretch in ipairs(route.stretches) do
        if stretch.from > to then return false end
        if stretch.to > from and near(stretch.cellKey) then return true end
    end
    return false
end

function Rules.checkpoint(route, progress, minimumLeg)
    local selected
    local boundary = Rules.discreteLeg(route, minimumLeg) or #route.legs + 1
    for _, point in ipairs(route.points) do
        if point.elapsedGameMinutes * 60 <= progress and point.legIndex >= minimumLeg
            and point.legIndex < boundary then
            selected = point
        end
    end
    return selected
end



function Rules.currentPositionAttachment(route, cellKey, p)
    if not cellKey:match('^Exterior: %-?%d+, %-?%d+$') then return nil end
    local best, distanceSquared
    for i=2,#route.legs do
        local a,b=route.legs[i-1],route.legs[i]
        if b.elapsedGameMinutes > 15 or a.kind ~= 'walk' or b.kind ~= 'walk'
            or not a.cellKey:match('^Exterior:') or not b.cellKey:match('^Exterior:') then break end
        local dx,dy,dz=b.position.x-a.position.x,b.position.y-a.position.y,b.position.z-a.position.z
        local lengthSquared=dx*dx+dy*dy+dz*dz
        local t=lengthSquared > 0 and math.max(0,math.min(1,
            ((p.x-a.position.x)*dx+(p.y-a.position.y)*dy+(p.z-a.position.z)*dz)/lengthSquared)) or 0
        local x,y,z=a.position.x+t*dx,a.position.y+t*dy,a.position.z+t*dz
        local distance=(p.x-x)^2+(p.y-y)^2+(p.z-z)^2
        if distance <= 2048^2 and (not distanceSquared or distance < distanceSquared) then
            distanceSquared=distance
            best={legIndex=i,progressGameSeconds=(a.elapsedGameMinutes+t*(b.elapsedGameMinutes-a.elapsedGameMinutes))*60}
        end
    end
    return best
end


function Rules.slice(route, from, step)
    local legs={}
    local start=route.legs[from].elapsedGameMinutes
    local i=from
    while route.legs[i] do
        local leg=route.legs[i]
        local elapsed=math.abs(leg.elapsedGameMinutes-start)
        local index=#legs+1
        legs[index]={legIndex=index,kind='walk',cellKey=leg.cellKey,position=leg.position,elapsedGameMinutes=elapsed}
        i=i+step
    end
    return {schemaVersion=route.schemaVersion,revision=route.revision,mode=route.mode,
        unitsPerGameMinute=route.unitsPerGameMinute,legs=legs,points=legs}
end

local function position(p)
    assert(type(p) == 'table', 'position required')
    for _, axis in ipairs({'x', 'y', 'z'}) do assert(Rules.finite(p[axis]), 'invalid position') end
end

local function cellPosition(cell, p)
    local gx, gy = cell:match('^Exterior: (%-?%d+), (%-?%d+)$')
    if gx then
        assert(math.floor(p.x/8192)==tonumber(gx) and math.floor(p.y/8192)==tonumber(gy), 'exterior position/cell mismatch')
    elseif cell:match('^[Ee]xterior:') then
        error('noncanonical exterior cell key')
    end
end





function Rules.expandPath(route)
    local pace = route.unitsPerGameMinute
    assert(Rules.finite(pace) and pace > 0, 'unitsPerGameMinute required')
    local legs, distance = {}, 0
    local lastX, lastY, lastKey
    local function point(p)
        assert(type(p) == 'table' and Rules.finite(p[1]) and Rules.finite(p[2]) and Rules.finite(p[3]), 'invalid path point')
        local gx, gy = math.floor(p[1]/8192), math.floor(p[2]/8192)
        if gx ~= lastX or gy ~= lastY then lastX, lastY, lastKey = gx, gy, string.format('Exterior: %d, %d', gx, gy) end
        return lastKey, {x=p[1], y=p[2], z=p[3]}
    end
    local function walk(path, from)
        assert(type(path) == 'table' and #path > 0, 'path required')
        for i = from, #path do
            local cellKey, position = point(path[i])
            local p, q = path[i], path[i - 1]
            if q then distance = distance + math.sqrt((p[1]-q[1])^2 + (p[2]-q[2])^2 + (p[3]-q[3])^2) end
            legs[#legs+1] = {legIndex=#legs+1, kind='walk', cellKey=cellKey, position=position, elapsedGameMinutes=distance/pace}
        end
    end
    walk(route.path, 1)
    if route.ship then
        local _, master = point(route.ship.position)
        local first = #legs + 1
        if route.ship.aboard then
            local aboard = {route.path[#route.path]}
            for _, p in ipairs(route.ship.aboard) do aboard[#aboard+1] = p end
            walk(aboard, 2)
        end
        local quay = legs[#legs]
        local cellKey, landing = point((route.onward or {})[1])
        legs[#legs+1] = {legIndex=#legs+1, kind='service', mode='boat', providerRecordId=route.ship.record, providerPosition=master,
            sourceCellKey=quay.cellKey, sourcePosition=quay.position, cellKey=cellKey, position=landing,
            elapsedGameMinutes=quay.elapsedGameMinutes}
        legs[first].boards = #legs
        walk(route.onward, 2)
    end

    return {schemaVersion=route.ship and 2 or 1, revision=route.revision, mode=route.mode, unitsPerGameMinute=pace,
        legs=legs, points=legs}
end


local BOARDING_RANGE = 4000

function Rules.validateRoute(route)
    assert(route.schemaVersion == 1 or route.schemaVersion == 2, 'unsupported journey route version')
    assert(type(route.revision) == 'string', 'route revision required')
    assert(route.mode == 'timed' or route.mode == 'waypoint', 'invalid route mode')
    assert(type(route.legs) == 'table' and #route.legs > 0, 'full walking geometry required')
    local previousTime = 0
    for i, leg in ipairs(route.legs) do
        assert(leg.kind == 'walk' or leg.kind == 'door'
            or (route.schemaVersion == 2 and leg.kind == 'service'), 'unsupported route leg')
        assert(type(leg.cellKey) == 'string' and leg.cellKey ~= '', 'cellKey required')
        position(leg.position)
        cellPosition(leg.cellKey,leg.position)
        nonnegative(leg.elapsedGameMinutes, 'leg time')
        assert(leg.elapsedGameMinutes >= previousTime, 'nonmonotonic leg time')
        previousTime = leg.elapsedGameMinutes
        if leg.navigation ~= nil then
            assert(leg.kind == 'walk' and (leg.navigation == 'local' or leg.navigation == 'road'), 'invalid walk navigation')
        end
        if leg.background ~= nil then
            assert(route.schemaVersion == 2 and leg.kind == 'walk'
                and leg.navigation == 'local' and leg.background == 'immediate', 'invalid immediate background walk')
        end
        if leg.yaw ~= nil then assert(Rules.finite(leg.yaw), 'invalid arrival yaw') end
        if leg.kind == 'door' or leg.kind == 'service' then
            assert(i > 1 and leg.sourceCellKey == route.legs[i - 1].cellKey, 'door source mismatch')
            assert(route.legs[i - 1].kind == 'walk', 'walk before crossing')
            position(leg.sourcePosition)
            cellPosition(leg.sourceCellKey,leg.sourcePosition)
            local p = route.legs[i - 1].position
            for _, axis in ipairs({'x', 'y', 'z'}) do
                assert(p[axis] == leg.sourcePosition[axis], 'walk to source before crossing')
            end
            if leg.kind == 'service' then
                assert(leg.mode == 'boat' or leg.mode == 'silt_strider', 'invalid service mode')
                assert(type(leg.providerRecordId) == 'string' and leg.providerRecordId ~= '', 'service provider required')
                position(leg.providerPosition)

                if leg.sourceCellKey:match('^Exterior: ') then
                    local dx, dy = leg.providerPosition.x - p.x, leg.providerPosition.y - p.y
                    assert(dx * dx + dy * dy <= BOARDING_RANGE * BOARDING_RANGE, 'the provider is nowhere near')
                else
                    cellPosition(leg.sourceCellKey,leg.providerPosition)
                end
                if leg.providerRadius ~= nil then
                    assert(Rules.finite(leg.providerRadius) and leg.providerRadius > 0 and leg.providerRadius <= 2048, 'invalid provider radius')
                end
                assert(leg.elapsedGameMinutes == route.legs[i - 1].elapsedGameMinutes, 'service has no travel delay')
                assert(leg.durationGameMinutes == nil or leg.durationGameMinutes == 0, 'service durations are unsupported')
            end
        elseif i > 1 and leg.cellKey ~= route.legs[i - 1].cellKey then
            assert(leg.cellKey:match('^Exterior: %-?%d+, %-?%d+$')
                and route.legs[i - 1].cellKey:match('^Exterior: %-?%d+, %-?%d+$'), 'interior walk crosses cells')
        end
    end
    assert(route.legs[1].kind == 'walk' and route.legs[1].elapsedGameMinutes == 0, 'route starts at an attachment vertex at time zero')
    assert(type(route.points) == 'table' and #route.points > 0, 'placement checkpoints required')
    previousTime = -1
    local previousLeg = 0
    for _, point in ipairs(route.points) do
        local leg = route.legs[point.legIndex]
        assert(leg and point.legIndex >= previousLeg, 'invalid checkpoint leg index')
        assert(point.elapsedGameMinutes == leg.elapsedGameMinutes, 'checkpoint time differs from geometry')
        assert(point.elapsedGameMinutes > previousTime
            or (route.schemaVersion == 2 and point.elapsedGameMinutes == previousTime
                and point.legIndex > previousLeg), 'checkpoint times must increase')
        assert(point.cellKey == leg.cellKey, 'checkpoint cell mismatch')
        position(point.position)
        for _, axis in ipairs({'x', 'y', 'z'}) do
            assert(point.position[axis] == leg.position[axis], 'checkpoint must be a geometry vertex')
        end
        previousTime, previousLeg = point.elapsedGameMinutes, point.legIndex
    end
    assert(route.points[#route.points].legIndex == #route.legs, 'final checkpoint required')
end



Rules.VERTEX_HEIGHT_BAND = 300

function Rules.reachedVertex(pos, target, radius)
    local dx, dy = pos.x - target.x, pos.y - target.y
    return dx*dx + dy*dy <= radius*radius and math.abs(pos.z - target.z) <= Rules.VERTEX_HEIGHT_BAND
end

return Rules
