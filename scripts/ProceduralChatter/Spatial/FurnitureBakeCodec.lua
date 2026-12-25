























local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")

local FurnitureBakeCodec = {}


FurnitureBakeCodec.PAYLOAD_VERSION = 1

FurnitureBakeCodec.SEAT_PAYLOAD_VERSION = 1


FurnitureBakeCodec.ROW_SCHEMA_VERSION = 1




FurnitureBakeCodec.POSITION_TOLERANCE = 0.01
FurnitureBakeCodec.YAW_TOLERANCE = 0.001
FurnitureBakeCodec.SCALE_TOLERANCE = 0.001


FurnitureBakeCodec.KEY_REJECT_REASONS = {
    locked_route_door_unknown_key = true,
    key_api_unavailable = true,
    inventory_unavailable = true,
    inventory_key_lookup_unavailable = true,
}




FurnitureBakeCodec.ROUTE_REJECT_REASONS = {
    locked_route_door_unknown_key = true,
    locked_route_door_missing_key = true,
    key_api_unavailable = true,
    inventory_unavailable = true,
    inventory_key_lookup_unavailable = true,
    approach_too_far_from_navmesh = true,
    approach_navmesh_behind_collision = true,
    no_nearest_navmesh = true,
    no_ranked_candidates = true,
}



FurnitureBakeCodec.SEAT_STATIC_MEMBER_REASONS = {
    ray_clearance = true,
    ground_missing = true,
    ground_progress = true,
    navmesh_progress = true,
    navmesh_far = true,
}



function FurnitureBakeCodec.isStaticSeatRejectReason(reason)
    if type(reason) ~= "string" or reason == "" then return false end
    if reason == "no_own_surface_hit" or reason == "unresolvable_geometry" then return true end
    if reason == "no_approachable_position" then return true end
    if reason:match("^vertical_sanity_%d+$") then return true end



    if reason == "static_fwd_blocked" or reason == "static_back_blocked"
        or reason == "static_left_blocked" or reason == "static_right_blocked"
        or reason == "static_down_blocked" then
        return true
    end
    return false
end

local WINNER_SOURCES = {
    static_fan = true,
    profile_approach = true,
    actor_origin = true,
    actor_position = true,
}





local function isFiniteNumber(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end



local function optionalFiniteNumber(value)
    local number = tonumber(value)
    if isFiniteNumber(number) then return number end
    return nil
end



local function optionalString(value)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

local function isFiniteVector(value)
    return type(value) == "table"
        and isFiniteNumber(value.x) and isFiniteNumber(value.y) and isFiniteNumber(value.z)
end


local function plainVector(value)
    if value == nil then return nil end
    local valueType = type(value)
    if valueType ~= "table" and valueType ~= "userdata" then return nil end
    local x, y, z = tonumber(value.x), tonumber(value.y), tonumber(value.z)
    if not (isFiniteNumber(x) and isFiniteNumber(y) and isFiniteNumber(z)) then return nil end
    return { x = x, y = y, z = z }
end
FurnitureBakeCodec.plainVector = plainVector


local function firstProblem(value, depth)
    if depth > 24 then return "", "nesting_too_deep" end
    local t = type(value)
    if t == "number" then
        if not isFiniteNumber(value) then return "", "non_finite_number" end
    elseif t == "table" then
        for k, v in pairs(value) do
            local kt = type(k)
            if kt ~= "string" and kt ~= "number" then return "", "invalid_key_type_" .. kt end
            local path, problem = firstProblem(v, depth + 1)
            if path then return "." .. tostring(k) .. path, problem end
        end
    elseif t ~= "nil" and t ~= "string" and t ~= "boolean" then
        return "", "invalid_type_" .. t
    end
    return nil
end



local function scanPlainData(value, path)
    local below, problem = firstProblem(value, 0)
    if below then return false, (path or "payload") .. below, problem end
    return true
end
FurnitureBakeCodec.scanPlainData = scanPlainData

local function isArrayLike(value)
    if type(value) ~= "table" then return false end
    local n = 0
    for k in pairs(value) do
        if type(k) ~= "number" or k % 1 ~= 0 or k < 1 then return false end
        if k > n then n = k end
    end
    return n == #value
end

local function plainAnimationOffset(value)
    if type(value) ~= "table" then return nil end
    local out = nil
    for _, key in ipairs({ "finalRightOffset", "finalForwardOffset", "finalZOffset", "yawOffset" }) do
        local number = tonumber(value[key])
        if isFiniteNumber(number) then
            out = out or {}
            out[key] = number
        end
    end
    return out
end






function FurnitureBakeCodec.bedIdentity(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    return SpatialIdentity.furnitureSlotKey(
        cellKey, tostring(objectId), interaction or "sleep",
        profileId, tonumber(slotIndex) or 1, targetHash)
end



function FurnitureBakeCodec.seatIdentity(cellKey, objectId, interaction, profileId, slotIndex, targetHash)
    return SpatialIdentity.furnitureSlotKey(
        cellKey, tostring(objectId), interaction or "sit",
        profileId, tonumber(slotIndex) or 1, targetHash)
end














function FurnitureBakeCodec.encodeBed(result, context)
    if type(result) ~= "table" then return nil, "missing_result" end
    if type(context) ~= "table" then return nil, "missing_context" end
    local cellKey = SpatialIdentity.normalizeCellKey(context.cellKey)
    if not cellKey then return nil, "invalid_cell_key" end

    local object = context.object
    if type(object) ~= "table" then return nil, "missing_object" end
    local objectId = object.objectId ~= nil and tostring(object.objectId) or ""
    if objectId == "" then return nil, "missing_object_id" end
    local objectPosition = plainVector(object.position)
    if not objectPosition then return nil, "invalid_object_position" end
    local objectYaw = tonumber(object.yaw)
    if not isFiniteNumber(objectYaw) then return nil, "invalid_object_yaw" end
    local objectScale = tonumber(object.scale)
    if not isFiniteNumber(objectScale) then return nil, "invalid_object_scale" end

    local winner = context.winner
    local winnerOut = nil
    if winner ~= nil then
        if type(winner) ~= "table" then return nil, "invalid_winner" end
        local source = tostring(winner.source or "static_fan")
        if not WINNER_SOURCES[source] then return nil, "unknown_winner_source" end
        if source == "actor_position" then


            return nil, "winner:actor_position"
        end
        winnerOut = {
            source = source,
            exitId = winner.exitId and tostring(winner.exitId) or nil,
            exitIndex = tonumber(winner.exitIndex),
            position = plainVector(winner.position),
        }
    end

    local surface = result.surface
    if type(surface) ~= "table" then return nil, "missing_surface" end
    local surfaceHit = plainVector(surface.hitPosition)
    if not surfaceHit then return nil, "invalid_surface_hit" end
    local surfaceMethod = tostring(surface.method or "raycast")
    if surfaceMethod ~= "raycast" and surfaceMethod ~= "fallback" and surfaceMethod ~= 'authored' then
        return nil, "invalid_surface_method"
    end

    local pose = result.pose
    if type(pose) ~= "table" then return nil, "missing_pose" end
    local posePosition = plainVector(pose.position)
    if not posePosition then return nil, "invalid_pose_position" end
    local poseYaw = tonumber(pose.yaw)
    if not isFiniteNumber(poseYaw) then return nil, "invalid_pose_yaw" end

    local exits = result.exits
    if type(exits) ~= "table" or not isArrayLike(exits) then return nil, "invalid_exits" end
    local exitsOut = {}
    for i = 1, #exits do
        local entry = exits[i]
        if type(entry) ~= "table" then return nil, "exit_not_table" end
        local position = plainVector(entry.position)
        if not position then return nil, "invalid_exit_position" end
        exitsOut[i] = {
            id = tostring(entry.id or ("exit_" .. i)),
            position = position,
            score = tonumber(entry.score) or 0,
            farEnough = entry.farEnough == true,
            horizontalDistance = tonumber(entry.horizontalDistance),
            wallPenalty = tonumber(entry.wallPenalty),
            provenance = tostring(entry.provenance or "raycast_geometry"),


            tier = entry.tier ~= nil and tostring(entry.tier) or nil,
        }
    end

    local ring = result.ring
    if type(ring) ~= "table" then return nil, "missing_ring" end

    local rejects = nil
    if type(context.rejects) == "table" then
        rejects = {}
        for i = 1, #context.rejects do
            local entry = context.rejects[i]
            if type(entry) == "table" then
                rejects[i] = {
                    reason = entry.reason and tostring(entry.reason) or nil,
                    geometryReject = entry.geometryReject,
                }
            elseif type(entry) == "string" then
                rejects[i] = { reason = entry }
            end
        end
    end

    local payload = {
        payloadVersion = FurnitureBakeCodec.PAYLOAD_VERSION,
        cellKey = cellKey,
        object = {
            objectId = objectId,
            recordId = object.recordId and tostring(object.recordId) or "",
            contentFile = object.contentFile and tostring(object.contentFile) or nil,
            model = object.model and tostring(object.model) or "",
            position = objectPosition,
            yaw = objectYaw,
            scale = objectScale,
        },
        interaction = tostring(context.interaction or "sleep"),
        slotIndex = tonumber(context.slotIndex) or 1,
        slotId = context.slotId and tostring(context.slotId) or nil,
        profileId = tostring(context.profileId or ""),
        surface = {
            hitPosition = surfaceHit,
            localZ = tonumber(surface.localZ),
            method = surfaceMethod,
            fallback = surface.fallback == true,
            validatedZ = tonumber(surface.validatedZ),
        },
        final = {
            position = posePosition,
            yaw = poseYaw,
            animationId = tostring(pose.animationId or "slee8"),
            animationOffset = plainAnimationOffset(pose.animationOffset),
        },
        exits = exitsOut,
        ring = {
            expected = tonumber(ring.expected),
            attempted = tonumber(ring.attempted),
            projected = tonumber(ring.projected),
            missed = tonumber(ring.missed),
            aboveMattress = tonumber(ring.aboveMattress),
            floor = tonumber(ring.floor),
            complete = ring.complete == true,



            overheadSkipped = optionalFiniteNumber(ring.overheadSkipped),
            descentExhausted = optionalFiniteNumber(ring.descentExhausted),
            insetAttempted = optionalFiniteNumber(ring.insetAttempted),
            insetAccepted = optionalFiniteNumber(ring.insetAccepted),
            rayCount = optionalFiniteNumber(ring.rayCount),
            floorCeilingZ = optionalFiniteNumber(ring.floorCeilingZ),



            floorKeyRecordId = optionalString(ring.floorKeyRecordId),
            floorKeyZ = optionalFiniteNumber(ring.floorKeyZ),
            floorKeyRays = optionalFiniteNumber(ring.floorKeyRays),
            floorKeyStatus = optionalString(ring.floorKeyStatus),
            supportRejected = optionalFiniteNumber(ring.supportRejected),






            winnerGate = optionalString(ring.winnerGate),
            navExitId = optionalString(ring.navExitId),
            navQueries = optionalFiniteNumber(ring.navQueries),
            navMs = optionalFiniteNumber(ring.navMs),
            navSnapHorizontal = optionalFiniteNumber(ring.navSnapHorizontal),
            navSnapVertical = optionalFiniteNumber(ring.navSnapVertical),
        },
        winner = winnerOut,
        rejects = rejects,
    }

    local ok, reason = FurnitureBakeCodec.validateBedPayload(payload)
    if not ok then return nil, reason end
    return payload
end






local function plainObjectBlock(object)
    if type(object) ~= "table" then return nil, "missing_object" end
    local objectId = object.objectId ~= nil and tostring(object.objectId) or ""
    if objectId == "" then return nil, "missing_object_id" end
    local position = plainVector(object.position)
    if not position then return nil, "invalid_object_position" end
    local yaw = tonumber(object.yaw)
    if not isFiniteNumber(yaw) then return nil, "invalid_object_yaw" end
    local scale = tonumber(object.scale)
    if not isFiniteNumber(scale) then return nil, "invalid_object_scale" end
    return {
        objectId = objectId,
        recordId = object.recordId and tostring(object.recordId) or "",
        contentFile = object.contentFile and tostring(object.contentFile) or nil,
        model = object.model and tostring(object.model) or "",
        position = position,
        yaw = yaw,
        scale = scale,
    }
end

local function plainFanMember(entry)
    if type(entry) ~= "table" then return nil, "fan_member_not_table" end
    local position = plainVector(entry.approachPos)
    if not position then return nil, "invalid_fan_approach" end
    return {
        id = tostring(entry.id or ""),
        group = entry.group == "fallback" and "fallback" or "sameGround",
        approachPos = position,
        groundDelta = tonumber(entry.groundDelta),
        navGroundDelta = tonumber(entry.navGroundDelta),
        rayClearance = tonumber(entry.rayClearance),
    }
end



local function plainSeatReject(entry)
    if type(entry) ~= "table" then return nil end
    local reason = tostring(entry.reason or "")
    if not FurnitureBakeCodec.SEAT_STATIC_MEMBER_REASONS[reason] then return nil end
    local out = { id = entry.id and tostring(entry.id) or nil, reason = reason }
    for _, key in ipairs({ "clearance", "required", "progress", "rayClearance" }) do
        local number = tonumber(entry[key])
        if isFiniteNumber(number) then out[key] = number end
    end
    return out
end









function FurnitureBakeCodec.encodeSeat(result, context)
    if type(result) ~= "table" then return nil, "missing_result" end
    if type(context) ~= "table" then return nil, "missing_context" end
    local cellKey = SpatialIdentity.normalizeCellKey(context.cellKey)
    if not cellKey then return nil, "invalid_cell_key" end
    local object, objectErr = plainObjectBlock(context.object)
    if not object then return nil, objectErr end

    local winner = context.winner
    if type(winner) ~= "table" then return nil, "winner:missing" end
    local source = tostring(winner.source or "")
    if source ~= "static_fan" and source ~= "actor_origin" then return nil, "winner:source" end
    local candidateId = winner.candidateId ~= nil and tostring(winner.candidateId) or ""
    if candidateId == "" then return nil, "winner:candidate_id" end
    local winnerPosition = plainVector(winner.position)
    if not winnerPosition then return nil, "winner:position" end

    local fan = result.fan
    if type(fan) ~= "table" or not isArrayLike(fan) then return nil, "invalid_fan" end
    if #fan == 0 then return nil, "fan:empty" end
    local fanOut = {}
    local fanIds = {}
    for i = 1, #fan do
        local member, memberErr = plainFanMember(fan[i])
        if not member then return nil, memberErr end
        if member.id == "" then return nil, "fan:id" end
        fanIds[member.id] = true
        fanOut[i] = member
    end
    if not fanIds[candidateId] then return nil, "winner:not_in_fan" end

    local rejects = nil
    if type(result.rejects) == "table" then
        local out = {}
        for i = 1, #result.rejects do
            local entry = plainSeatReject(result.rejects[i])
            if entry then out[#out + 1] = entry end
        end
        if #out > 0 then rejects = out end
    end

    local hitPos = plainVector(result.hitPos)
    if not hitPos then return nil, "invalid_hit_pos" end
    local facing = plainVector(result.facingDirection)
    if not facing then return nil, "invalid_facing" end
    local finalPos = plainVector(result.finalPos)
    if not finalPos then return nil, "invalid_final_pos" end
    local finalYaw = tonumber(result.finalYaw)
    if not isFiniteNumber(finalYaw) then return nil, "invalid_final_yaw" end
    local animationId = tostring(result.animationId or "")
    if animationId == "" then return nil, "missing_animation_id" end

    local payload = {
        payloadVersion = FurnitureBakeCodec.SEAT_PAYLOAD_VERSION,
        cellKey = cellKey,
        object = object,
        interaction = "sit",
        slotIndex = tonumber(context.slotIndex) or tonumber(result.slotIndex) or 1,
        slotId = context.slotId and tostring(context.slotId) or nil,
        profileId = tostring(context.profileId or result.profileId or ""),
        targetHash = context.targetHash and tostring(context.targetHash) or nil,
        seatType = tostring(result.seatType or "stool"),
        surfaceMode = tostring(result.surfaceMode or "surface"),
        rotationMode = result.rotationMode and tostring(result.rotationMode) or nil,
        zOffset = tonumber(result.zOffset),
        fwdOffset = tonumber(result.fwdOffset),
        scale = tonumber(result.scale),
        tableTop = tonumber(result.tableTop),
        tableEdge = tonumber(result.tableEdge),
        tableReachNear = tonumber(result.tableReachNear),
        tableReachFar = tonumber(result.tableReachFar),
        serveAt = plainVector(result.serveAt),
        hitPos = hitPos,
        facing = facing,
        exit = plainVector(result.exitPos),
        final = {
            position = finalPos,
            yaw = finalYaw,
            animationId = animationId,
            animationOffset = plainAnimationOffset(result.animationOffset),
        },
        fan = fanOut,
        fanCount = #fanOut,
        fanComplete = true,
        winner = {
            source = source,
            candidateId = candidateId,
            group = winner.group == "fallback" and "fallback" or "sameGround",
            position = winnerPosition,
        },
        rejects = rejects,
    }

    local ok, reason = FurnitureBakeCodec.validateSeatPayload(payload)
    if not ok then return nil, reason end
    return payload
end




function FurnitureBakeCodec.encodeSeatReject(context)
    if type(context) ~= "table" then return nil, "missing_context" end
    local cellKey = SpatialIdentity.normalizeCellKey(context.cellKey)
    if not cellKey then return nil, "invalid_cell_key" end
    local object, objectErr = plainObjectBlock(context.object)
    if not object then return nil, objectErr end
    local reason = tostring(context.reason or "")
    if not FurnitureBakeCodec.isStaticSeatRejectReason(reason) then
        return nil, "actor_reject:" .. reason
    end
    local payload = {
        payloadVersion = FurnitureBakeCodec.SEAT_PAYLOAD_VERSION,
        status = "rejected",
        reason = reason,
        cellKey = cellKey,
        object = object,
        interaction = "sit",
        slotIndex = tonumber(context.slotIndex) or 1,
        slotId = context.slotId and tostring(context.slotId) or nil,
        profileId = tostring(context.profileId or ""),
        targetHash = context.targetHash and tostring(context.targetHash) or nil,
        seatType = context.seatType and tostring(context.seatType) or nil,
        surfaceMode = context.surfaceMode and tostring(context.surfaceMode) or nil,
    }
    local ok, err = FurnitureBakeCodec.validateSeatPayload(payload)
    if not ok then return nil, err end
    return payload
end












function FurnitureBakeCodec.validateSeatPayload(payload)
    if type(payload) ~= "table" then return false, "payload:not_table" end
    local plainOk, badPath, problem = scanPlainData(payload, "payload")
    if not plainOk then return false, string.format("%s:%s", badPath, problem) end

    local object = payload.object
    if type(object) ~= "table" then return false, "object:missing" end
    if type(object.objectId) ~= "string" or object.objectId == "" then
        return false, "object:object_id"
    end
    if not isFiniteVector(object.position) then return false, "object:position" end
    if not isFiniteNumber(object.yaw) then return false, "object:yaw" end
    if not isFiniteNumber(object.scale) then return false, "object:scale" end

    if payload.interaction ~= "sit" then return false, "interaction" end
    if not isFiniteNumber(payload.slotIndex) or payload.slotIndex < 1 then
        return false, "slot_index"
    end
    if type(payload.profileId) ~= "string" then return false, "profile_id" end



    if payload.status == "rejected" then
        if not FurnitureBakeCodec.isStaticSeatRejectReason(payload.reason) then
            return false, "reject_reason:not_static"
        end
        return true
    end
    if payload.status ~= nil and payload.status ~= "valid" then return false, "status" end
    if not SpatialIdentity.normalizeCellKey(payload.cellKey) then return false, "cell_key" end

    local fan = payload.fan
    if type(fan) ~= "table" or not isArrayLike(fan) then return false, "fan:not_array" end
    if #fan == 0 then return false, "fan:empty" end
    if payload.fanComplete ~= true then return false, "fan:incomplete" end
    if tonumber(payload.fanCount) ~= #fan then return false, "fan:count_mismatch" end
    local fanIds = {}
    for i = 1, #fan do
        local member = fan[i]
        if type(member) ~= "table" then return false, "fan:member_not_table" end
        if type(member.id) ~= "string" or member.id == "" then return false, "fan:id" end
        if member.group ~= "sameGround" and member.group ~= "fallback" then return false, "fan:group" end
        if not isFiniteVector(member.approachPos) then return false, "fan:approach" end
        fanIds[member.id] = true
    end

    local winner = payload.winner
    if type(winner) ~= "table" then return false, "winner:missing" end
    local source = winner.source
    if source == "actor_position" then return false, "winner:actor_position" end
    if source ~= "static_fan" and source ~= "actor_origin" then return false, "winner:source" end
    if type(winner.candidateId) ~= "string" or winner.candidateId == "" then
        return false, "winner:candidate_id"
    end
    if not fanIds[winner.candidateId] then return false, "winner:not_in_fan" end
    if not isFiniteVector(winner.position) then return false, "winner:position" end
    if source == "actor_origin" then


        if payload.fanComplete ~= true or tonumber(payload.fanCount) ~= #fan then
            return false, "winner:actor_origin_without_fan"
        end
    end

    if not isFiniteVector(payload.hitPos) then return false, "hit_pos" end
    if not isFiniteVector(payload.facing) then return false, "facing" end
    local final = payload.final
    if type(final) ~= "table" then return false, "final:missing" end
    if not isFiniteVector(final.position) then return false, "final:position" end
    if not isFiniteNumber(final.yaw) then return false, "final:yaw" end
    if type(final.animationId) ~= "string" or final.animationId == "" then
        return false, "final:animation_id"
    end
    if payload.exit ~= nil and not isFiniteVector(payload.exit) then return false, "exit" end

    if type(payload.rejects) == "table" then
        for i = 1, #payload.rejects do
            local entry = payload.rejects[i]
            if type(entry) ~= "table" then return false, "rejects:entry_not_table" end
            local reason = entry.reason
            if type(reason) ~= "string" or reason == "" then return false, "rejects:reason" end
            if entry.geometryReject == false then
                return false, "non_geometry_reject:" .. tostring(reason)
            end
            if not FurnitureBakeCodec.SEAT_STATIC_MEMBER_REASONS[reason] then
                return false, "reject:" .. tostring(reason)
            end
        end
    end
    if FurnitureBakeCodec.ROUTE_REJECT_REASONS[payload.rejectReason] then
        return false, "reject:" .. tostring(payload.rejectReason)
    end

    return true
end
















function FurnitureBakeCodec.validateBedPayload(payload)
    if type(payload) ~= "table" then return false, "payload:not_table" end
    local plainOk, badPath, problem = scanPlainData(payload, "payload")
    if not plainOk then return false, string.format("%s:%s", badPath, problem) end

    local object = payload.object
    if type(object) ~= "table" then return false, "object:missing" end
    if type(object.objectId) ~= "string" or object.objectId == "" then
        return false, "object:object_id"
    end
    if not isFiniteVector(object.position) then return false, "object:position" end
    if not isFiniteNumber(object.yaw) then return false, "object:yaw" end
    if not isFiniteNumber(object.scale) then return false, "object:scale" end

    if payload.interaction ~= "sleep" then return false, "interaction" end
    if not isFiniteNumber(payload.slotIndex) or payload.slotIndex < 1 then
        return false, "slot_index"
    end
    if type(payload.profileId) ~= "string" then return false, "profile_id" end

    local surface = payload.surface
    if type(surface) ~= "table" then return false, "surface:missing" end
    if not isFiniteVector(surface.hitPosition) then return false, "surface:hit_position" end
    if not isFiniteNumber(surface.validatedZ) then return false, "surface:validated_z" end
    if surface.method ~= "raycast" and surface.method ~= "fallback" and surface.method ~= 'authored' then
        return false, "surface:method"
    end

    local final = payload.final
    if type(final) ~= "table" then return false, "final:missing" end
    if not isFiniteVector(final.position) then return false, "final:position" end
    if not isFiniteNumber(final.yaw) then return false, "final:yaw" end
    if type(final.animationId) ~= "string" or final.animationId == "" then
        return false, "final:animation_id"
    end

    local exits = payload.exits
    if type(exits) ~= "table" or not isArrayLike(exits) then return false, "exits:not_array" end
    if #exits == 0 then return false, "exits:empty" end
    local exitIds = {}
    for i = 1, #exits do
        local entry = exits[i]
        if type(entry) ~= "table" then return false, "exits:entry_not_table" end
        if type(entry.id) ~= "string" or entry.id == "" then return false, "exits:id" end
        if not isFiniteVector(entry.position) then return false, "exits:position" end
        if not isFiniteNumber(entry.score) then return false, "exits:score" end
        exitIds[entry.id] = true
    end

    local winner = payload.winner
    if winner ~= nil then
        if type(winner) ~= "table" then return false, "winner:not_table" end
        local source = winner.source
        if source == "actor_position" then return false, "winner:actor_position" end
        if source ~= "static_fan" and source ~= "profile_approach" and source ~= "actor_origin" then
            return false, "winner:source"
        end
        if winner.exitId ~= nil and not exitIds[winner.exitId] then
            return false, "winner:not_in_fan"
        end
        if source == "actor_origin" then


            local fanComplete = type(payload.ring) == "table"
                and payload.ring.complete == true
                and tonumber(payload.ring.floor) == #exits
            if not fanComplete then
                return false, "winner:actor_origin_without_fan"
            end
        end
    end

    local ring = payload.ring
    if type(ring) ~= "table" then return false, "ring:missing" end
    if ring.expected ~= 8 then return false, "ring:expected" end
    if ring.attempted ~= 8 then return false, "ring:attempted" end
    if ring.complete ~= true then return false, "ring:incomplete" end
    if not (isFiniteNumber(ring.projected) and isFiniteNumber(ring.missed)
            and isFiniteNumber(ring.aboveMattress) and isFiniteNumber(ring.floor)) then
        return false, "ring:counts"
    end
    if ring.projected + ring.missed ~= ring.expected then return false, "ring:projection_mismatch" end
    if ring.aboveMattress + ring.floor ~= ring.projected then return false, "ring:floor_mismatch" end
    if ring.floor ~= #exits then return false, "ring:fan_reduced" end

    if type(payload.rejects) == "table" then
        for i = 1, #payload.rejects do
            local entry = payload.rejects[i]
            local reason = type(entry) == "table" and entry.reason or entry
            if type(entry) == "table" and entry.geometryReject == false then
                return false, "non_geometry_reject:" .. tostring(reason or "unknown")
            end
            if FurnitureBakeCodec.KEY_REJECT_REASONS[reason] then
                return false, "reject:" .. tostring(reason)
            end
        end
    end
    if FurnitureBakeCodec.KEY_REJECT_REASONS[payload.rejectReason] then
        return false, "reject:" .. tostring(payload.rejectReason)
    end

    return true
end





local function payloadFrom(rowOrPayload)
    if type(rowOrPayload) ~= "table" then return nil end
    if type(rowOrPayload.canonical) == "table" then return rowOrPayload.canonical end
    return rowOrPayload
end



function FurnitureBakeCodec.decodeBed(rowOrPayload)
    local payload = payloadFrom(rowOrPayload)
    if type(payload) ~= "table" then return nil, "missing_payload" end
    local ok, reason = FurnitureBakeCodec.validateBedPayload(payload)
    if not ok then return nil, reason end

    local exits = {}
    for i = 1, #payload.exits do
        local entry = payload.exits[i]
        exits[i] = {
            id = entry.id,
            position = { x = entry.position.x, y = entry.position.y, z = entry.position.z },
            score = entry.score,
            farEnough = entry.farEnough == true,
            horizontalDistance = entry.horizontalDistance,
            wallPenalty = entry.wallPenalty,
            provenance = entry.provenance,

            tier = entry.tier,
        }
    end

    return {
        source = "durable",
        cellKey = payload.cellKey,
        object = payload.object,
        interaction = payload.interaction,
        slotIndex = payload.slotIndex,
        slotId = payload.slotId,
        profileId = payload.profileId,
        surface = {
            hitPosition = payload.surface.hitPosition,
            localZ = payload.surface.localZ,
            method = payload.surface.method,
            fallback = payload.surface.fallback == true,
            validatedZ = payload.surface.validatedZ,
        },
        final = payload.final,
        exits = exits,


        ring = payload.ring,
        winner = payload.winner,
    }
end



function FurnitureBakeCodec.decodeSeat(rowOrPayload)
    local payload = payloadFrom(rowOrPayload)
    if type(payload) ~= "table" then return nil, "missing_payload" end
    local ok, reason = FurnitureBakeCodec.validateSeatPayload(payload)
    if not ok then return nil, reason end
    if payload.status == "rejected" then return nil, "rejected" end

    local fan = {}
    for i = 1, #payload.fan do
        local member = payload.fan[i]
        fan[i] = {
            id = member.id,
            group = member.group,
            approachPos = { x = member.approachPos.x, y = member.approachPos.y, z = member.approachPos.z },
            groundDelta = member.groundDelta,
            navGroundDelta = member.navGroundDelta,
            rayClearance = member.rayClearance,
        }
    end

    return {
        source = "durable",
        cellKey = payload.cellKey,
        object = payload.object,
        interaction = payload.interaction,
        slotIndex = payload.slotIndex,
        slotId = payload.slotId,
        profileId = payload.profileId,
        targetHash = payload.targetHash,
        seatType = payload.seatType,
        surfaceMode = payload.surfaceMode,
        rotationMode = payload.rotationMode,
        zOffset = payload.zOffset,
        fwdOffset = payload.fwdOffset,
        scale = payload.scale,
        tableTop = payload.tableTop,
        tableEdge = payload.tableEdge,
        tableReachNear = payload.tableReachNear,
        tableReachFar = payload.tableReachFar,
        serveAt = payload.serveAt,
        hitPos = payload.hitPos,
        facing = payload.facing,
        exit = payload.exit,
        final = payload.final,
        fan = fan,
        fanCount = payload.fanCount,
        fanComplete = payload.fanComplete == true,
        winner = payload.winner,
        rejects = payload.rejects,
    }
end





local function distanceSquared(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return dx * dx + dy * dy + dz * dz
end






local function matchesLiveObject(payload, live)
    if type(payload) ~= "table" or type(live) ~= "table" then return false, "bad_request" end
    local object = payload.object
    if type(object) ~= "table" then return false, "missing_object" end

    if tostring(live.objectId or "") ~= tostring(object.objectId or "") then
        return false, "object_id_mismatch"
    end
    if type(live.recordId) == "string" and live.recordId ~= ""
        and string.lower(live.recordId) ~= string.lower(tostring(object.recordId or "")) then
        return false, "record_id_mismatch"
    end
    if type(live.model) == "string" and live.model ~= ""
        and string.lower(live.model) ~= string.lower(tostring(object.model or "")) then
        return false, "model_mismatch"
    end
    local livePosition = plainVector(live.position)
    if not livePosition then return false, "missing_live_position" end
    if distanceSquared(livePosition, object.position)
        > (FurnitureBakeCodec.POSITION_TOLERANCE * FurnitureBakeCodec.POSITION_TOLERANCE) then
        return false, "transform_position_mismatch"
    end
    if isFiniteNumber(live.yaw) then
        local delta = math.abs(live.yaw - object.yaw)
        delta = delta % (2 * math.pi)
        if delta > math.pi then delta = 2 * math.pi - delta end
        if delta > FurnitureBakeCodec.YAW_TOLERANCE then
            return false, "transform_yaw_mismatch"
        end
    end
    if isFiniteNumber(live.scale) then
        if math.abs(live.scale - object.scale) > FurnitureBakeCodec.SCALE_TOLERANCE then
            return false, "transform_scale_mismatch"
        end
    end
    if live.profileId ~= nil then
        if tostring(live.profileId) ~= tostring(payload.profileId or "") then
            return false, "profile_mismatch"
        end
    end
    if live.slotIndex ~= nil then
        if tonumber(live.slotIndex) ~= tonumber(payload.slotIndex) then
            return false, "slot_mismatch"
        end
    end
    return true
end


function FurnitureBakeCodec.matchesLiveBed(payload, live)
    return matchesLiveObject(payload, live)
end




function FurnitureBakeCodec.matchesLiveSeat(payload, live)
    return matchesLiveObject(payload, live)
end









FurnitureBakeCodec.WORK_SPOT_VERSION = 1

local MAX_SPOTS_PER_OBJECT = 64

local function validateWorkSpotObject(entry, path)
    if type(entry) ~= "table" then return false, path .. ":not_table" end
    if type(entry.objectId) ~= "string" or entry.objectId == "" then return false, path .. ":object_id" end
    if type(entry.recordId) ~= "string" or entry.recordId == "" then return false, path .. ":record_id" end
    if not isFiniteVector(entry.position) then return false, path .. ":position" end
    if not isFiniteNumber(entry.yaw) then return false, path .. ":yaw" end
    if not isFiniteNumber(entry.scale) then return false, path .. ":scale" end
    if not isArrayLike(entry.spots) or #entry.spots > MAX_SPOTS_PER_OBJECT then return false, path .. ":spots" end
    for i, spot in ipairs(entry.spots) do
        if type(spot) ~= "table" or not (isFiniteNumber(spot.x) and isFiniteNumber(spot.y)
            and isFiniteNumber(spot.yaw) and isFiniteNumber(spot.top) and isFiniteNumber(spot.floor)) then
            return false, string.format("%s:spot[%d]", path, i)
        end
        if spot.top <= spot.floor then return false, string.format("%s:spot[%d]:height", path, i) end
    end
    return true
end

function FurnitureBakeCodec.validateWorkSpotPayload(payload)
    if type(payload) ~= "table" then return false, "payload:not_table" end
    if payload.version ~= FurnitureBakeCodec.WORK_SPOT_VERSION then return false, "payload:version" end
    if payload.interaction ~= "workSpot" then return false, "payload:interaction" end
    if type(payload.cellKey) ~= "string" or payload.cellKey == "" then return false, "payload:cell_key" end
    local plainOk, badPath, problem = scanPlainData(payload)
    if not plainOk then return false, string.format("%s:%s", badPath, problem) end
    return validateWorkSpotObject(payload.object, "object")
end



function FurnitureBakeCodec.encodeWorkSpotObject(cellKey, object, spots)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "invalid_cell_key" end
    local plainSpots = {}
    for i, spot in ipairs(spots or {}) do
        if i > MAX_SPOTS_PER_OBJECT then break end
        plainSpots[i] = {
            x = tonumber(spot.x), y = tonumber(spot.y), yaw = tonumber(spot.yaw),
            top = tonumber(spot.top), floor = tonumber(spot.floor),
        }
    end
    local payload = {
        version = FurnitureBakeCodec.WORK_SPOT_VERSION,
        interaction = "workSpot",
        cellKey = key,
        object = {
            objectId = tostring(object.objectId),
            recordId = object.recordId,
            position = plainVector(object.position),
            yaw = tonumber(object.yaw),
            scale = tonumber(object.scale),
            spots = plainSpots,
        },
    }
    local ok, err = FurnitureBakeCodec.validateWorkSpotPayload(payload)
    if not ok then return nil, err end
    return payload
end


function FurnitureBakeCodec.validateWorkSpotsCanonical(canonical)
    if type(canonical) ~= "table" then return false, "canonical:not_table" end
    if canonical.version ~= FurnitureBakeCodec.WORK_SPOT_VERSION then return false, "canonical:version" end
    if type(canonical.cellKey) ~= "string" or canonical.cellKey == "" then return false, "canonical:cell_key" end
    local plainOk, badPath, problem = scanPlainData(canonical, "canonical")
    if not plainOk then return false, string.format("%s:%s", badPath, problem) end
    if not isArrayLike(canonical.objects) then return false, "canonical:objects" end
    local seen = {}
    for i, entry in ipairs(canonical.objects) do
        local ok, err = validateWorkSpotObject(entry, string.format("objects[%d]", i))
        if not ok then return false, err end
        if seen[entry.objectId] then return false, string.format("objects[%d]:duplicate", i) end
        seen[entry.objectId] = true
    end
    return true
end



function FurnitureBakeCodec.workSpotObjectMatchesLive(entry, live)
    if string.lower(tostring(live.recordId or "")) ~= string.lower(tostring(entry.recordId or "")) then
        return false, "record_id_mismatch"
    end
    local livePosition = plainVector(live.position)
    if not livePosition then return false, "missing_live_position" end
    if distanceSquared(livePosition, entry.position)
        > FurnitureBakeCodec.POSITION_TOLERANCE * FurnitureBakeCodec.POSITION_TOLERANCE then
        return false, "transform_position_mismatch"
    end
    local delta = math.abs((tonumber(live.yaw) or 0) - entry.yaw) % (2 * math.pi)
    if delta > math.pi then delta = 2 * math.pi - delta end
    if delta > FurnitureBakeCodec.YAW_TOLERANCE then return false, "transform_yaw_mismatch" end
    if math.abs((tonumber(live.scale) or 1) - entry.scale) > FurnitureBakeCodec.SCALE_TOLERANCE then
        return false, "transform_scale_mismatch"
    end
    return true
end



function FurnitureBakeCodec.readWorkSpotsRow(section, cellKey, meta)
    local key = SpatialIdentity.normalizeCellKey(cellKey)
    if not key then return nil, "miss", "invalid_cell_key" end
    local identity = SpatialIdentity.workSpotsKey(key)
    local raw = section:getCopy(SpatialIdentity.entryKey("workSpots", identity))
    if type(raw) ~= "table" then return nil, "miss", "no_row" end
    if raw.kind ~= "workSpots" then return nil, "corrupt", "kind_mismatch" end
    if raw.schemaVersion ~= FurnitureBakeCodec.ROW_SCHEMA_VERSION then return nil, "corrupt", "schema_version" end
    if tostring(raw.identity or "") ~= identity then return nil, "corrupt", "identity_mismatch" end
    meta = meta or section:getCopy("meta")
    if type(meta) ~= "table" then return nil, "miss", "no_meta" end
    if raw.epoch ~= meta.activeEpoch then return nil, "stale", "epoch_mismatch" end
    if raw.loadOrderFingerprint ~= nil and raw.loadOrderFingerprint ~= meta.loadOrderFingerprint then
        return nil, "stale", "load_order_mismatch"
    end
    local expected = meta.resolverVersions and meta.resolverVersions.workSpot
    if expected ~= nil and raw.resolverVersion ~= expected then
        return nil, "stale", "resolver_version_mismatch"
    end
    local ok, reason = FurnitureBakeCodec.validateWorkSpotsCanonical(raw.canonical)
    if not ok then return nil, "corrupt", reason end
    return raw, "hit"
end

return FurnitureBakeCodec
