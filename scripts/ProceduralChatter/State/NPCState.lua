
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")





























local util               = require('openmw.util')
local storage            = require('openmw.storage')
local types              = require('openmw.types')
local core               = require('openmw.core')
local PCIntentStore      = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local TrackPolicy        = require('scripts.ProceduralChatter.Shared.TrackPolicy')
local SequenceRunQuery    = require('scripts.ProceduralChatter.Sequences.SequenceRunQuery')
local SequenceRoutineHold = require('scripts.ProceduralChatter.Sequences.SequenceRoutineHold')
local Returns            = require('scripts.ProceduralChatter.Chooser.Returns')

local NPCState           = {}




local states             = {}
local meta               = {}
local _stateCache        = {}

local PERSISTENT_STATES  = {
    sitting = true,


    pending_sleep = true,



    sleeping = true,



    conversation = true,




    traveling_to_seat = true,
    traveling_to_destination = true,
    at_destination = true,
    at_home = true,

    traveling_home = true,
    departing = true,
    transitioning = true,
    arriving = true,
    returning = true,
}





local _homeStore         = storage.globalSection('PC_NativeOrigins')
local _homeCache         = {}


local _homeGeneration    = 0
NPCState.NATIVE_ORIGIN_GENERATION_KEY = "__pc_native_origin_generation"

local NATIVE_ORIGIN_MOVES_KEY = "__pc_native_origin_moves"
local readHomeStore      = require("scripts.ProceduralChatter.Shared.FrameMemo").getter(_homeStore)

local function homeMoves()
    return tonumber(readHomeStore(NATIVE_ORIGIN_MOVES_KEY)) or 0
end

local function persistedHomeGeneration()
    return tonumber(_homeStore:get(NPCState.NATIVE_ORIGIN_GENERATION_KEY)) or 0
end

local function ensureHomeGenerationPersisted()
    if _homeStore:get(NPCState.NATIVE_ORIGIN_GENERATION_KEY) == nil then
        _homeStore:set(NPCState.NATIVE_ORIGIN_GENERATION_KEY, _homeGeneration)
    end
end


function NPCState.getNativeOriginGeneration()
    return persistedHomeGeneration()
end



function NPCState.loadStoredNativeOriginData(npcId)
    if npcId == nil then return nil end
    local data = _homeStore:getCopy(tostring(npcId))
    if type(data) ~= "table" then return nil end
    if (tonumber(data.generation) or 0) ~= persistedHomeGeneration() then return nil end
    return data
end








local _stateStore        = storage.globalSection('PC_NPCStates')
local _stateVersionStore = storage.globalSection('PC_NPCStateVersions')
local _cooldownStore     = storage.globalSection('PC_NPCCooldowns')
local readStateVersionStore = require("scripts.ProceduralChatter.Shared.FrameMemo").getter(_stateVersionStore)

local function storeSet(section, key, value)
    section:set(key, value)
end

local function cacheSet(npcId, state, version)
    _stateCache[tostring(npcId)] = { state = state, version = version }
end

local function cacheGet(npcId)
    return _stateCache[tostring(npcId)]
end

local function cacheInvalidate(npcId)
    _stateCache[tostring(npcId)] = nil
end

local function readStateVersion(key)
    return tonumber(readStateVersionStore(key)) or 0
end




local function commitStoredState(key, persistentValue)
    local newVersion = readStateVersion(key) + 1
    _stateStore:set(key, persistentValue)
    _stateVersionStore:set(key, newVersion)
    return newVersion
end

local function isHostileByDefault(actor)
    if not actor then return false end
    local fight = types.Actor.stats.ai.fight(actor)
    if not fight then return false end
    local value = fight.base or fight.current
    return value ~= nil and value >= 80
end

local function currentCellNameForProfile(npc)
    local cell = npc.cell
    if not cell then return "" end
    local name = cell.name or ""
    if cell.isExterior == true then
        name = string.format("Exterior: %d, %d", cell.gridX or 0, cell.gridY or 0)
    end
    return name
end




function NPCState.currentCellNameForProfile(npc)
    return currentCellNameForProfile(npc)
end



function NPCState.nativeOriginMatchesCurrent(homeCellName, npc)
    if not homeCellName or homeCellName == "" then return false end
    return string.lower(tostring(homeCellName)) == string.lower(tostring(currentCellNameForProfile(npc)))
end




function NPCState.loadPersistedNativeCell(npc)
    if not npc then return nil end
    local data = NPCState.loadStoredNativeOriginData(npc.id)
    if not data then return nil end
    local cellName = data.cellName or ""
    if cellName == "" then return nil end
    return cellName
end

function NPCState.saveNativeOrigin(npc)
    if isHostileByDefault(npc) then return end

    if require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').isSpawned(npc.id) then return end
    local key = tostring(npc.id)
    local cellName = currentCellNameForProfile(npc)
    local cached = _homeCache[key]
    if cached and cached.generation == _homeGeneration then return end
    if NPCState.loadStoredNativeOriginData(npc.id) then return end
    NPCState.writeNativeOrigin(npc)
end


function NPCState.moveNativeOrigin(npc)
    NPCState.writeNativeOrigin(npc)
    _homeStore:set(NATIVE_ORIGIN_MOVES_KEY, (tonumber(_homeStore:get(NATIVE_ORIGIN_MOVES_KEY)) or 0) + 1)
end

function NPCState.writeNativeOrigin(npc)
    local key = tostring(npc.id)
    local cellName = currentCellNameForProfile(npc)
    local pos = npc.position
    local fwd = npc.rotation * util.vector3(0, 1, 0)
    local yaw = math.atan2(fwd.x, fwd.y)
    ensureHomeGenerationPersisted()
    _homeStore:set(key, { x = pos.x, y = pos.y, z = pos.z, yaw = yaw, cellName = cellName, generation = _homeGeneration })
    _homeCache[key] = { pos = pos, rot = npc.rotation, cellName = cellName, generation = _homeGeneration,
        moves = homeMoves() }
end



local function profileNativeCell(npc, native, x, y)
    if native.cell then return native.cell end
    if npc.cell and npc.cell.isExterior == true then
        return string.format("Exterior: %d, %d", math.floor(x / 8192), math.floor(y / 8192))
    end
    return currentCellNameForProfile(npc)
end

local function getProfileNativeOrigin(npc)
    local ProfileResolver = require('scripts.ProceduralChatter.Profiles.ProfileResolver')
    local native = ProfileResolver.getNativePositionOverride({
        actor = npc,
        actorRecordId = string.lower(tostring(npc.recordId or "")),
        cell = npc.cell,
        cellName = currentCellNameForProfile(npc),
    })
    if type(native) ~= "table" then return nil end
    local pos = native.position
    if type(pos) ~= "table" then return nil end
    local x = tonumber(pos.x or pos[1])
    local y = tonumber(pos.y or pos[2])
    local z = tonumber(pos.z or pos[3])
    if not x or not y or not z then return nil end
    local cellName = profileNativeCell(npc, native, x, y)
    local yaw = tonumber(native.yaw) or 0
    return cellName, util.vector3(x, y, z), util.transform.rotateZ(yaw)
end




function NPCState.loadNativeOrigin(npc, effective)
    local key = tostring(npc.id)



    if effective and effective.nativePosition then
        local np = effective.nativePosition
        local pos = np.position
        if pos then
            local x = tonumber(pos.x or pos[1])
            local y = tonumber(pos.y or pos[2])
            local z = tonumber(pos.z or pos[3])
            if x and y and z then
                local cellName = profileNativeCell(npc, np, x, y)
                local yaw = tonumber(np.yaw) or 0
                return cellName, util.vector3(x, y, z), util.transform.rotateZ(yaw)
            end
        end
    end


    local profileCell, profilePos, profileRot = getProfileNativeOrigin(npc)
    if profilePos then
        return profileCell, profilePos, profileRot
    end

    local cached = _homeCache[key]
    if cached and cached.generation == _homeGeneration and cached.moves == homeMoves() then
        return cached.cellName or "", cached.pos, cached.rot
    end
    local data = NPCState.loadStoredNativeOriginData(key)
    if not data then return nil, nil, nil end
    local pos = util.vector3(data.x, data.y, data.z)
    local rot = util.transform.rotateZ(data.yaw or 0)
    local cellName = data.cellName or ""
    _homeCache[key] = { pos = pos, rot = rot, cellName = cellName, generation = _homeGeneration, moves = homeMoves() }
    return cellName, pos, rot
end

function NPCState.persistNativeWander(data)
    if not data or not data.wander or data.wander.type ~= "Wander" then return end
    local npc = data.npc
    local npcId = data.npcId or (npc and npc.id)
    if not npcId then return end

    local key = tostring(npcId)
    local stored = NPCState.loadStoredNativeOriginData(npcId)
    local currentCell = data.cellName
    if not currentCell and npc then currentCell = currentCellNameForProfile(npc) end
    local storedCell = stored and stored.cellName or currentCell
    local liveIntent = PCIntentStore.get(npcId) or {}
    local liveState = NPCState.get(npcId)
    local liveOwned = liveIntent.scheduleWander or liveIntent.nativeWander
        or liveIntent.assignedSeat or liveIntent.assignedBed
        or liveIntent.wakeRequest or liveIntent.convPartner or liveIntent.convReturn
        or liveIntent.waitWrapUp or liveIntent.scheduleDeparture
        or liveIntent.pendingArrivalWalk or liveIntent.pendingTransitionWalk
        or liveIntent.pendingExteriorTravel or liveIntent.sequenceAction
        or liveIntent.seatedSequence
        or NPCState.isInTransit(npcId)
        or liveState == "sitting" or liveState == "sleeping"
        or liveState == "conversation" or liveState == "hostile"
    if liveOwned then return end



    if stored and stored.wander and stored.wander.type == "Wander" then return end
    if storedCell and currentCell and string.lower(tostring(storedCell))
        ~= string.lower(tostring(currentCell)) then return end
    if data.pcOwned == true or data.scheduleOwned == true
        or data.source ~= "engine_native_capture" then return end
    local canonical = WanderPackage.captureNative(data.wander)
    if not canonical then return end
    local out
    if stored then
        out = {
            x = stored.x,
            y = stored.y,
            z = stored.z,
            yaw = stored.yaw,
            cellName = stored.cellName,
            generation = stored.generation,
        }
    else
        local pos = data.position
        if not pos and npc then
            pos = npc.position
        end
        if not pos then return end
        local yaw = data.yaw or 0
        if npc and not data.yaw then
            local fwd = npc.rotation * util.vector3(0, 1, 0)
            yaw = math.atan2(fwd.x, fwd.y)
        end
        out = {
            x = pos.x,
            y = pos.y,
            z = pos.z,
            yaw = yaw,
            cellName = data.cellName,
            generation = _homeGeneration,
        }
    end

    if (not out.cellName or out.cellName == "") and npc then
        out.cellName = currentCellNameForProfile(npc)
    end

    out.wander = {
        type = canonical.type,
        distance = canonical.distance,
        durationHours = canonical.durationHours,
        idle = canonical.idle,
        isRepeat = canonical.isRepeat,
    }

    ensureHomeGenerationPersisted()
    _homeStore:set(key, out)
    local pos = util.vector3(out.x, out.y, out.z)
    local rot = util.transform.rotateZ(out.yaw or 0)
    _homeCache[key] = {
        pos = pos,
        rot = rot,
        cellName = out.cellName or "",
        generation = out.generation or _homeGeneration,
        moves = homeMoves(),
    }
end



function NPCState.snapshotCell(cell)
    if not cell then return end
    local tWalk = FrameTiming.mark()
    local npcs = cell:getAll(types.NPC)
    FrameTiming.part("walk.NPCState.snapshotCell", tWalk)
    if not npcs then return end
    if WorkCounters.on then WorkCounters.walk("NPCState.snapshotCell", cell, "NPC", #npcs) end
    for _, npc in ipairs(npcs) do
        if not isHostileByDefault(npc) then
            NPCState.saveNativeOrigin(npc)
        end
    end
end







function NPCState.set(npcId, state)
    local key = tostring(npcId)
    local persistentValue = PERSISTENT_STATES[state] and state or nil
    local newVersion = commitStoredState(key, persistentValue)
    states[key] = state
    cacheSet(key, state or "idle", newVersion)
end






function NPCState.get(npcId)
    local key = tostring(npcId)
    local currentVersion = readStateVersion(key)
    local cached = cacheGet(key)
    if cached and cached.version == currentVersion then
        return cached.state
    end

    local stored = _stateStore:get(key)
    local s = states[key]
    if stored and PERSISTENT_STATES[stored] then
        s = stored
        states[key] = stored
    else








        if PERSISTENT_STATES[s] or (cached and cached.version ~= currentVersion) then
            states[key] = nil
            s = nil
        end
    end
    local result = s or "idle"
    cacheSet(key, result, currentVersion)
    return result
end



function NPCState.clear(npcId)
    local key = tostring(npcId)
    local newVersion = commitStoredState(key, nil)
    states[key] = nil
    meta[npcId] = nil
    meta[key] = nil
    cacheSet(key, "idle", newVersion)
end


function NPCState.forgetCopy(npcId)
    local key = tostring(npcId)
    _stateStore:set(key, nil)
    _stateVersionStore:set(key, nil)
    states[key], meta[key] = nil, nil
    cacheInvalidate(key)
end





function NPCState.getMeta(npcId, key)
    return meta[npcId] and meta[npcId][key]
end








local function roleCooldownKey(npcId, key)
    return tostring(npcId) .. ":roleCooldown:" .. tostring(key or "role")
end

function NPCState.setRoleCooldown(npcId, key, untilGame)
    if not npcId or not untilGame then return end
    storeSet(_cooldownStore, roleCooldownKey(npcId, key), untilGame)
end

function NPCState.getRoleCooldown(npcId, key)
    if not npcId then return nil end
    local untilGame = _cooldownStore:get(roleCooldownKey(npcId, key))
    return tonumber(untilGame)
end


function NPCState.isRoleCooldownActive(npcId, key)
    local untilGame = NPCState.getRoleCooldown(npcId, key)
    if not untilGame then return false end
    return core.getGameTime() < untilGame
end









function NPCState.flush(liveIds)
    for npcId in pairs(states) do
        if not liveIds[npcId] then
            commitStoredState(tostring(npcId), nil)
            states[npcId] = nil
            meta[npcId]   = nil
            cacheInvalidate(npcId)
        end
    end
end


function NPCState.reset()
    states      = {}
    meta        = {}
    _stateCache = {}


end




function NPCState.resetForSaveLoad()
    NPCState.reset()
    _homeCache = {}

    _homeGeneration = persistedHomeGeneration()
end





function NPCState.isSitting(npcId) return NPCState.get(npcId) == "sitting" end

function NPCState.isSleeping(npcId) return NPCState.get(npcId) == "sleeping" end

function NPCState.isPendingSleep(npcId) return NPCState.get(npcId) == "pending_sleep" end



function NPCState.isHostile(npcId)
    return PCIntentStore.hasKey(npcId, "hostile")
end


function NPCState.isScheduled(npcId)
    local s = NPCState.get(npcId)
    if s == "traveling_to_destination"
        or s == "at_destination"
        or s == "traveling_home"
        or s == "at_home" then
        return true
    end


    return PCIntentStore.hasKey(npcId, "scheduleWander")
end


function NPCState.isInTransit(npcId)
    local s = NPCState.get(npcId)
    return s == "traveling_to_destination"
        or s == "traveling_home"
        or s == "pending_sleep"
        or s == "departing"
        or s == "transitioning"
        or s == "arriving"
        or s == "traveling_to_seat"
        or s == "walking"
        or s == "returning"
end



local function hasSequenceReturn(npcId)
    return PCIntentStore.hasKey(npcId, "sequenceReturn")
end




local function hasConversationReturn(npcId)
    return PCIntentStore.hasKey(npcId, "convReturn")
end

local SCHEDULE_MOVEMENT_KEYS = PCIntentStore.SCHEDULE_MOVEMENT_KEYS
local arrivalHandoffs = storage.globalSection("PC_ScheduleArrivalHandoffs")

function NPCState.beginScheduleHandoff(npcId, token)
    arrivalHandoffs:set(tostring(npcId), token)
end

function NPCState.endScheduleHandoff(npcId, token)
    local key = tostring(npcId)
    local current = arrivalHandoffs:get(key)
    if not current or (token ~= nil and current ~= token) then return false end
    arrivalHandoffs:set(key, nil)
    return true
end

function NPCState.hasScheduleHandoff(npcId)
    return arrivalHandoffs:get(tostring(npcId)) ~= nil
end


function NPCState.scheduleMovementIntent(npcId)
    if NPCState.hasScheduleHandoff(npcId) then return "schedule_handoff" end
    for _, key in ipairs(SCHEDULE_MOVEMENT_KEYS) do
        if PCIntentStore.hasKey(npcId, key) then return key end
    end
    return nil
end


function NPCState.canActivity(npcId)
    if Block.isBlocked(npcId) then return false end
    if NPCState.scheduleMovementIntent(npcId) then return false end
    if PCIntentStore.hasKey(npcId, 'wakeRequest') then return false end

    if SequenceRunQuery.playsIn(npcId) then return false end
    if SequenceRoutineHold.isHeld(npcId) then return false end
    if hasSequenceReturn(npcId) then return false end
    if hasConversationReturn(npcId) then return false end
    if PCIntentStore.hasKey(npcId, "attend") then return false end
    if PCIntentStore.hasKey(npcId, "floorSleep") then return false end
    if NPCState.isHostile(npcId) then return false end
    local s = NPCState.get(npcId)
    if s == "sequence" then



        return true
    end
    return s == "idle"
        or s == "sitting"
        or s == "leaning"
        or s == "at_destination"
        or s == "at_home"
end


function NPCState.hasRunOwnedLean(npcId)
    local lean = PCIntentStore.getKey(npcId, "leanHold")
    return lean ~= nil and lean.runId ~= nil
        and tostring(lean.runId) == SequenceRunQuery.owningRunIdForNpc(npcId)
end

local function sitAllowed(npcId, forActivity, forFloorSleep)
    if Block.isBlocked(npcId) then return false end


    if not forActivity and Returns.held(npcId) then return false end
    if NPCState.scheduleMovementIntent(npcId) then return false end










    if PCIntentStore.hasKey(npcId, "assignedBed") then return false end
    if TrackPolicy.sleeping(npcId) and not TrackPolicy.sleepsSeated(npcId) then return false end

    if PCIntentStore.hasKey(npcId, "floorSleep") then return false end

    if not forActivity and not forFloorSleep and PCIntentStore.hasKey(npcId, "leanHold") then return false end
    if SequenceRunQuery.playsIn(npcId) and not (forFloorSleep and NPCState.hasRunOwnedLean(npcId)) then return false end
    if SequenceRoutineHold.isHeld(npcId) then return false end
    if hasSequenceReturn(npcId) then return false end
    if hasConversationReturn(npcId) then return false end
    if NPCState.isHostile(npcId) then return false end
    local s = NPCState.get(npcId)
    if s == "sequence" then return true end
    return s == "idle"
        or s == "at_destination"
        or s == "at_home"
        or s == "pending_conversation"
        or ((forActivity or forFloorSleep) and s == "leaning")
end

function NPCState.canSit(npcId)
    return sitAllowed(npcId, false)
end



function NPCState.canTakeActivitySeat(npcId)
    return sitAllowed(npcId, true)
end

function NPCState.canFloorSleep(npcId)
    return sitAllowed(npcId, false, true)
end


function NPCState.canSleep(npcId)
    if Block.isBlocked(npcId) then return false end
    if NPCState.scheduleMovementIntent(npcId) then return false end


    do
        local intent = PCIntentStore.get(npcId)
        if intent and (intent.attend
            or (intent.assignedSeat and intent.assignedSeat.attendanceWindowId)) then
            return false
        end
    end
    if SequenceRunQuery.playsIn(npcId) and not NPCState.hasRunOwnedLean(npcId) then return false end
    if SequenceRoutineHold.isHeld(npcId) then return false end
    if hasSequenceReturn(npcId) then return false end
    if hasConversationReturn(npcId) then return false end
    if NPCState.isHostile(npcId) then return false end
    local s = NPCState.get(npcId)
    if s == "sequence" then return true end

    return s == "idle"
        or s == "sitting"
        or s == "leaning"
        or s == "at_destination"
        or s == "at_home"
        or s == "pending_conversation"
        or s == "pending_sleep"
end



function NPCState.canConverse(npcId)
    if Block.isBlocked(npcId) then return false end
    if NPCState.scheduleMovementIntent(npcId) then return false end

    if PCIntentStore.hasKey(npcId, 'wakeRequest') then return false end
    if SequenceRunQuery.playsIn(npcId) and not SequenceRunQuery.allowsConversation(npcId) then
        return false
    end

    if PCIntentStore.hasKey(npcId, 'sequenceReturn') then return false end
    if SequenceRoutineHold.isHeld(npcId) then return false end
    if NPCState.isHostile(npcId) then return false end


    if PCIntentStore.hasKey(npcId, "attend") then return false end

    if PCIntentStore.hasKey(npcId, "floorSleep") then return false end
    local s = NPCState.get(npcId)
    if s == "sequence" then return true end

    return s == "idle"
        or s == "sitting"
        or s == "leaning"
        or s == "at_destination"
        or s == "at_home"
        or s == "pending_conversation"
        or s == "conversation"
end


function NPCState.canWalkTo(npcId)
    if Block.isBlocked(npcId) then return false end
    if NPCState.isHostile(npcId) then return false end
    local s = NPCState.get(npcId)
    return s == "idle"
        or s == "sitting"
        or s == "at_destination"
        or s == "at_home"
        or s == "conversation"
        or s == "pending_conversation"
end





function NPCState.clearAllNativeOrigins()
    _homeGeneration = _homeGeneration + 1
    ensureHomeGenerationPersisted()
    _homeStore:set(NPCState.NATIVE_ORIGIN_GENERATION_KEY, _homeGeneration)
    _homeCache = {}
    print("[NPCState] clearAllNativeOrigins: generation=" .. _homeGeneration
        .. "; all native homes will be re-captured on next NPC activation")
end

return NPCState
