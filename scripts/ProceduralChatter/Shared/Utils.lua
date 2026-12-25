
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local Utils = {}
local core = require('openmw.core')
local Context = require('scripts.ProceduralChatter.Shared.Context')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")

local CellIdentity = require('scripts.ProceduralChatter.Shared.CellIdentity')
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

Utils.cellIdentity = CellIdentity.key
Utils.sameCellIdentity = CellIdentity.same


function Utils.log(fmt, ...)
    if select('#', ...) > 0 then
        PCLog.debug(fmt, ...)
    else
        PCLog.debug(fmt)
    end
end


function Utils.isObjValid(obj)
    if not obj then return false end
    local isValid = obj.isValid
    return isValid ~= nil and isValid(obj) == true
end



local gameObjectIsValid = nil
local gameObjectTeleport = nil



function Utils.isGameObjectValid(obj)
    if not obj then return false end
    if type(obj) ~= "userdata" then return Utils.isObjValid(obj) end
    local isValid = gameObjectIsValid
    if not isValid then
        isValid = obj.isValid
        gameObjectIsValid = isValid
    end
    return isValid(obj) == true
end





function Utils.stableOffset(id, interval)
    local s = tostring(id or "")
    local hash = 0
    for i = 1, #s do
        hash = (hash * 31 + string.byte(s, i)) % 2147483647
    end
    return (hash * 0.6180339887498949) % 1 * interval
end






function Utils.normalizeTeleportCell(cellOrName)
    local meta = { missing = false, exteriorWorldspace = false }
    if cellOrName == nil then
        meta.missing = true
        return nil, meta
    end
    if type(cellOrName) == "string" then
        if cellOrName == "" then
            meta.exteriorWorldspace = true
            return "", meta
        end
        if cellOrName:match("^Exterior:%s*%-?%d+,%s*%-?%d+") then
            meta.exteriorWorldspace = true
            return "", meta
        end
        return cellOrName, meta
    end

    local isExterior = cellOrName.isExterior
    meta.exteriorWorldspace = (isExterior == true)
    return cellOrName, meta
end





local function shouldClearConversationForTeleport(obj, cell, opts)
    if not obj then return false end
    if opts and opts.forceClearConversation then return true end
    if cell == nil then return false end

    local targetIsExterior = false
    local targetCellName = nil
    if type(cell) == "string" then
        if cell == "" then
            targetIsExterior = true
        else
            targetCellName = string.lower(cell)
        end
    else
        local isExt = cell.isExterior
        if isExt == true then
            targetIsExterior = true
        else
            targetCellName = string.lower(cell.name or "")
            if not targetCellName or targetCellName == "" then

                targetIsExterior = true
                targetCellName = nil
            end
        end
    end

    local currentCellName = nil
    local currentIsInterior = false
    local current = obj.cell
    if current then
        currentIsInterior = not current.isExterior
        currentCellName = string.lower(current.name or "")
    end

    if targetIsExterior then

        return currentIsInterior
    end



    if not targetCellName or targetCellName == "" then return false end
    if not currentCellName then return false end
    return targetCellName ~= currentCellName
end

local function clearConversationBeforeTeleport(obj)
    if not obj then return end
    obj:sendEvent("PC_ClearMovementState", { preserveSchedule = true, resetHTN = true })
    core.sendGlobalEvent("PC_SetBusy", { npc = obj, npcId = obj.id, busy = false })
end







local scratchTeleportOpts = {}

local function buildTeleportOpts(opts)
    if opts == nil then return nil end
    if type(opts) ~= "table" then return opts end
    if opts.rotation == nil and opts.onGround == nil then

        if getmetatable(opts) ~= nil then return opts end
        return nil
    end
    scratchTeleportOpts.rotation = opts.rotation
    scratchTeleportOpts.onGround = opts.onGround
    return scratchTeleportOpts
end

local teleportListener = nil


function Utils.tryTeleport(obj, cell, pos, opts)
    if obj and Block.isBlocked(obj.id) then return false, "foreign_control" end
    if not obj then
        return false, "Object is not available"
    end
    if not Utils.isGameObjectValid(obj) then
        return false, "Object is not available"
    end
    if cell == nil then
        return false, "missing cell"
    end
    local normalized = cell
    if type(cell) == "string" then
        normalized = Utils.normalizeTeleportCell(cell)
    end
    if shouldClearConversationForTeleport(obj, normalized, opts) then
        clearConversationBeforeTeleport(obj)
    end
    local teleportOpts = buildTeleportOpts(opts)


    local teleport = gameObjectTeleport
    if type(obj) ~= "userdata" then
        teleport = obj.teleport
    elseif not teleport then
        teleport = obj.teleport
        gameObjectTeleport = teleport
    end
    local ok, err = pcall(teleport, obj, normalized, pos, teleportOpts)
    if ok and teleportListener then teleportListener(obj.id) end
    return ok, err
end



function Utils.setTeleportListener(fn)
    teleportListener = fn
end




function Utils.isTeleportInFlight(err)
    return tostring(err):lower():find("already in the process of teleporting", 1, true) ~= nil
end


function Utils.teleportCellString(cell)
    local normalized, meta = Utils.normalizeTeleportCell(cell)
    if meta.missing then return nil end
    if meta.exteriorWorldspace then return "" end
    if type(normalized) == "string" then return normalized end
    return normalized.name
end








function Utils.requestTeleport(npc, cell, pos, opts)
    if npc and Block.isBlocked(npc.id) then return false end
    if not npc or not pos then return false end
    if cell == nil then
        cell = npc.cell
    end
    local cellString = Utils.teleportCellString(cell)
    if not cellString then return false end
    core.sendGlobalEvent("PC_Teleport", {
        npc = npc,
        npcId = npc.id,
        cell = cellString,
        from = npc.position,
        position = pos,
        rotation = opts and opts.rotation,
        stopMovement = opts and opts.stopMovement,
        forceClearConversation = opts and opts.forceClearConversation,
        reason = opts and opts.reason,
        returnSessionId = opts and opts.returnSessionId,
        returnTimestamp = opts and opts.returnTimestamp,
        returnWaitResolved = opts and opts.returnWaitResolved,
    })
    return true
end

function Utils.lerp(a, b, t)
    return a + (b - a) * t
end

function Utils.mergeTable(base, patch)
    local merged = {}
    if type(base) == "table" then
        for k, v in pairs(base) do merged[k] = v end
    end
    for k, v in pairs(patch or {}) do merged[k] = v end
    return merged
end







local NO_ACTORS = {}

local function lowerCellKey(cell)
    local identity = CellIdentity.key(cell)
    return identity and string.lower(identity)
end



function Utils.activeNpcsByCell()
    local world = Context.world
    local byCell = {}
    if not world then return byCell end
    local types = require('openmw.types')
    local player = world.players[1]
    local playerId = player and player.id or nil
    if WorkCounters.on then WorkCounters.scan("Utils.activeNpcsByCell", #world.activeActors) end
    for _, actor in ipairs(world.activeActors) do
        if actor.id ~= playerId and types.NPC.objectIsInstance(actor) then
            local key = lowerCellKey(actor.cell)
            if key then
                local list = byCell[key]
                if not list then
                    list = {}
                    byCell[key] = list
                end
                list[#list + 1] = actor
            end
        end
    end
    return byCell
end



function Utils.collectCellNpcs(cell, opts)
    opts = opts or {}
    local result = {}
    local seen = {}
    if not cell then return result end

    local types = require('openmw.types')
    local world = Context.world
    local player = world and world.players[1] or nil
    local playerId = player and player.id or nil
    local targetKey = lowerCellKey(cell)


    local tWalk = FrameTiming.mark()
    local cellActors = cell:getAll(types.NPC)
    FrameTiming.part("walk.Utils.collectCellNpcs", tWalk)
    if WorkCounters.on then WorkCounters.walk("Utils.collectCellNpcs", cell, "NPC", #cellActors) end
    if cellActors and targetKey then
        for _, npc in ipairs(cellActors) do
            if npc and npc.id and npc.id ~= playerId and not seen[npc.id]
                and lowerCellKey(npc.cell) == targetKey then
                seen[npc.id] = true
                result[#result + 1] = npc
            end
        end
    end




    if opts.useActiveActors ~= false and opts.activeByCell then
        for _, actor in ipairs((targetKey and opts.activeByCell[targetKey]) or NO_ACTORS) do
            if not seen[actor.id] then
                seen[actor.id] = true
                result[#result + 1] = actor
            end
        end
    elseif opts.useActiveActors ~= false then
        if world then
            local activeActors = world.activeActors
            if activeActors then
                if WorkCounters.on then WorkCounters.scan("Utils.collectCellNpcs", #activeActors) end
                for _, actor in ipairs(activeActors) do
                    local isNpc = types.NPC.objectIsInstance(actor)
                    if isNpc and actor and actor.id and actor.id ~= playerId and not seen[actor.id]
                        and targetKey and lowerCellKey(actor.cell) == targetKey then
                        seen[actor.id] = true
                        result[#result + 1] = actor
                    end
                end
            end
        end
    end

    return result
end



local function findById(list, wanted)
    if not list then return nil end
    for _, obj in ipairs(list) do
        if obj and tostring(obj.id) == wanted and Utils.isObjValid(obj) then
            return obj
        end
    end
    return nil
end




function Utils.resolveActorById(npcId)
    if not npcId then return nil end
    local wanted = tostring(npcId)
    local nearby = require('openmw.nearby')
    return findById(nearby.actors, wanted)
        or findById(nearby.activators, wanted)
        or findById(nearby.statics, wanted)
        or findById(nearby.doors, wanted)
        or findById(nearby.containers, wanted)
end








local AMBIGUOUS_RECORD = {}
local activeIndex = { sim = nil, game = nil, count = -1, byId = {}, byRecord = {} }

function Utils.resetActorLookup()
    activeIndex = { sim = nil, game = nil, count = -1, byId = {}, byRecord = {} }
end

local function indexActive(index, list)
    for _, candidate in ipairs(list) do
        if Utils.isGameObjectValid(candidate) then
            local id = tostring(candidate.id)
            if index.byId[id] == nil then index.byId[id] = candidate end
            local recordId = string.lower(tostring(candidate.recordId or ""))
            local known = index.byRecord[recordId]
            if known == nil then
                index.byRecord[recordId] = candidate
            elseif known ~= candidate then
                index.byRecord[recordId] = AMBIGUOUS_RECORD
            end
        end
    end
end

local function activeActorIndex(world)
    local actors = world.activeActors or {}
    local sim, game, count = core.getSimulationTime(), core.getGameTime(), #actors
    if activeIndex.sim ~= sim or activeIndex.game ~= game or activeIndex.count ~= count then
        activeIndex.sim, activeIndex.game, activeIndex.count = sim, game, count
        activeIndex.byId, activeIndex.byRecord = {}, {}
        if WorkCounters.on then WorkCounters.scan("Utils.activeActorIndex", count) end
        indexActive(activeIndex, actors)
        indexActive(activeIndex, world.players or {})
    end
    return activeIndex
end

function Utils.resolveActorHandle(actor, npcId)
    if Utils.isObjValid(actor) then return actor end
    if not npcId then return nil end


    if WorkCounters.on then WorkCounters.add("lookup.id") end

    local indexed = require('scripts.ProceduralChatter.Shared.ActorIndex').byId(npcId)
    if indexed then return indexed end
    local index = activeActorIndex(require('openmw.world'))
    local wantedId = tostring(npcId)
    local byId = index.byId[wantedId]
    if byId and Utils.isGameObjectValid(byId) then return byId end
    local byRecord = index.byRecord[string.lower(wantedId)]
    if byRecord and byRecord ~= AMBIGUOUS_RECORD and Utils.isGameObjectValid(byRecord) then return byRecord end
    return nil
end

return Utils
