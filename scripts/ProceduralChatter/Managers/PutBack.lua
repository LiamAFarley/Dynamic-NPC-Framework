






local core = require('openmw.core')
local storage = require('openmw.storage')
local types = require('openmw.types')
local util = require('openmw.util')
local world = require('openmw.world')
local Block = require('scripts.ProceduralChatter.State.BehaviorBlock')
local NPCState = require('scripts.ProceduralChatter.State.NPCState')
local PCIntentStore = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local PCLog = require('scripts.ProceduralChatter.Shared.PCLog')
local Registry = require('scripts.ProceduralChatter.Schedule.Background.RefRegistry')
local ScheduleUtils = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local Utils = require('scripts.ProceduralChatter.Shared.Utils')

local PutBack = {}

local BATCH = 12
local ANSWER_FRAMES = 40
local MOVE_TRIES = 20
local DOOR_SECONDS = 8
local BELOW = util.vector3(0, 0, 4000)

local ASTRAY = 256
local MOVING = { 'scheduleDeparture', 'pendingArrivalWalk', 'pendingTransitionWalk', 'pendingExteriorTravel',
    'journeyWalk' }

local stage = nil
local queue, waiting, landing, missing, doorsUntil = {}, {}, {}, 0, nil
local loadedCells = {}

local function load(cellKey)
    if not cellKey or cellKey == '' or loadedCells[cellKey] then return end
    loadedCells[cellKey] = true
    local cell = require('scripts.ProceduralChatter.Schedule.ColdNpcResolver').loadCell(cellKey)
    if cell then cell:getAll(types.NPC) end
end

local function scheduleCells(recordId)
    return require('scripts.ProceduralChatter.Schedule.JSONScheduleManager').getScheduleCells(recordId)
end

local function find(id, origin)
    local npc = Registry.resolve(id)
    if npc then return npc end
    load(origin.cellName)
    npc = Registry.resolve(id)
    local row = Registry.get(id)
    if npc or not (row and row.recordId) then return npc end
    for _, cellKey in ipairs(scheduleCells(row.recordId)) do load(cellKey) end
    return Registry.resolve(id)
end

local function isAstray(npc, origin)
    if types.NPC.record(npc).mwscript then return false end
    local dx, dy, dz = npc.position.x - origin.x, npc.position.y - origin.y, npc.position.z - origin.z
    local reach = (origin.wander and tonumber(origin.wander.distance) or 0) + ASTRAY
    return dx * dx + dy * dy + dz * dz > reach * reach
end



function PutBack.plan(npc, id, origin, active)
    local ownDisabled = not npc.enabled and Registry.canEnable(npc)
    if npc.count == 0 and not active or types.Actor.isDead(npc) or not (npc.enabled or ownDisabled) then return nil end
    if Block.isBlocked(id) or NPCState.isHostile(id) then return nil end
    local recordId, intents, state = string.lower(npc.recordId), PCIntentStore.get(id), NPCState.get(id)
    local moving = ownDisabled
    for _, key in ipairs(MOVING) do moving = moving or intents[key] ~= nil end
    local row = Registry.get(id)
    local touched = moving or next(intents) ~= nil or (state ~= nil and state ~= 'idle') or (row ~= nil and row.given ~= nil)
    local home
    if ScheduleUtils.sameCellIdentity(origin.cellName, ScheduleUtils.cellIdentity(npc.cell)) then
        local placed = require('scripts.ProceduralChatter.Profiles.ProfileDataLoader').mayHaveNativePosition(recordId)
        home = touched or placed or isAstray(npc, origin)
    else
        home = moving or require('scripts.ProceduralChatter.Schedule.ReturnHome').isSentOut(npc, recordId)
    end
    return { npc = npc, id = id, recordId = recordId, touched = touched or home, enable = ownDisabled,
        to = home and { cell = origin.cellName, position = util.vector3(origin.x, origin.y, origin.z),
            rotation = util.transform.rotateZ(origin.yaw or 0) } or nil }
end


local function origins()
    local placeOf = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore').placeOf
    local out = {}
    for id, row in pairs(storage.globalSection('PC_NativeOrigins'):asTable()) do
        local known = Registry.get(id)
        if type(row) ~= 'number' and not (known and placeOf(known.recordId)) then
            out[id] = NPCState.loadStoredNativeOriginData(id)
        end
    end
    return out
end

local function collect()
    require('scripts.ProceduralChatter.Schedule.Journeys.JourneyDirector').putAnimalsBack()
    local active = {}
    for _, actor in ipairs(world.activeActors) do active[actor.id] = true end
    for id, origin in pairs(origins()) do
        local npc = find(id, origin)
        if npc then
            local item = PutBack.plan(npc, id, origin, active[id])
            if item then
                item.active = active[id] == true
                if item.active or item.touched then queue[#queue + 1] = item end
            end
        else
            missing = missing + 1
            PCLog.warn('[PutBack] nobody found for %s, who belongs in "%s"', tostring(id), tostring(origin.cellName))
        end
    end
end

local function land(item)
    landing[item.id] = item
end

local function askItsScript(item)
    item.asked = true
    item.npc:sendEvent('PC_PutBack', { package = item.touched })
end

local function begin(item)
    local npc = item.npc
    require('scripts.ProceduralChatter.Managers.BehaviorRelease').releaseAll(item.id, npc, 'put_back')
    require('scripts.ProceduralChatter.Managers.Wardrobe').takeBack(npc)
    waiting[item.id] = item
    item.frames = 0
    if item.active then return askItsScript(item) end
    item.to = item.to or { cell = ScheduleUtils.cellIdentity(npc.cell), position = npc.position, rotation = npc.rotation }
    local player = world.players[1]
    local ok, err = Utils.tryTeleport(npc, player.cell, player.position - BELOW)
    if not ok then
        PCLog.warn('[PutBack] %s not fetched: %s', item.recordId, tostring(err))
        waiting[item.id] = nil
        return land(item)
    end
    if item.enable then npc.enabled = true end
end


function PutBack.onActorActive(actor)
    local item = waiting[actor.id]
    if item and not item.asked then askItsScript(item) end
end


function PutBack.onAnswer(ev)
    local item = waiting[ev.npcId]
    if not item then return end
    waiting[ev.npcId] = nil
    land(item)
end

local function moveLanding()
    for id, item in pairs(landing) do
        local ok, err = true, nil
        if item.to then
            ok, err = Utils.tryTeleport(item.npc, item.to.cell, item.to.position, { rotation = item.to.rotation })
        end
        item.tries = (item.tries or 0) + 1
        if ok or item.tries >= MOVE_TRIES then
            landing[id] = nil
            if ok and item.enable then item.npc.enabled = true end
            if ok then
                PCLog.debug('[PutBack] %s %s', item.recordId, item.to and 'is in ' .. item.to.cell or 'stays')
            else
                missing = missing + 1
                PCLog.warn('[PutBack] %s could not be put back to "%s": %s', item.recordId, tostring(item.to.cell), tostring(err))
            end
        end
    end
end

local function people()
    for _ = 1, math.min(BATCH, #queue) do begin(table.remove(queue)) end
    for id, item in pairs(waiting) do
        item.frames = item.frames + 1
        if item.frames > ANSWER_FRAMES then
            PCLog.warn('[PutBack] %s gave no answer', item.recordId)
            waiting[id] = nil
            land(item)
        end
    end
    moveLanding()
    return #queue == 0 and next(waiting) == nil and next(landing) == nil
end

local function things()
    if not doorsUntil then
        doorsUntil = core.getSimulationTime() + DOOR_SECONDS
        require('scripts.ProceduralChatter.Managers.SittingGlobal').restoreMovedChairs()
        require('scripts.ProceduralChatter.Sequences.SequenceHeldAssets').returnAll(load)
        require('scripts.ProceduralChatter.Managers.BeastClips').remove()
    end
    return require('scripts.ProceduralChatter.Schedule.DoorKeys').lockAll(load, core.getSimulationTime() > doorsUntil)
end

local function tell(event)
    world.players[1]:sendEvent('PC_PutBackProgress', event)
end


function PutBack.update(wanted, wipe)
    if not wanted then
        if stage == 'off' then

            for _, actor in ipairs(world.activeActors) do
                if types.NPC.objectIsInstance(actor) and not types.Player.objectIsInstance(actor) then
                    NPCState.saveNativeOrigin(actor)
                    Registry.learn(actor)
                end
            end
        end
        stage = nil
        return false
    end
    if stage == nil then
        if next(origins()) == nil then
            stage = 'off'
            tell({ off = true })
        else
            stage = 'dark'
            queue, waiting, landing, missing, doorsUntil, loadedCells = {}, {}, {}, 0, nil, {}
            tell({ begun = true })
        end
    elseif stage == 'dark' then
        stage = 'collect'
    elseif stage == 'collect' then
        collect()
        PCLog.warn('[PutBack] putting back %d people', #queue)
        stage = 'people'
    elseif stage == 'people' then
        if people() then stage = 'things' end
    elseif stage == 'things' and things() then
        local left = missing
        wipe()
        stage = 'off'
        PCLog.warn('[PutBack] done, %d not put back', left)
        tell({ done = true, missing = left })
    end
    return true
end

function PutBack.isRunning()
    return stage ~= nil
end

function PutBack.resetRuntimeState()
    stage = nil
    queue, waiting, landing, missing, doorsUntil, loadedCells = {}, {}, {}, 0, nil, {}
end
require('scripts.ProceduralChatter.Shared.RuntimeReset').register('PutBack.resetRuntimeState', PutBack.resetRuntimeState)

return PutBack
