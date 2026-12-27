








local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")
local ChooserConfig = require("scripts.ProceduralChatter.Data.Config.ChooserConfig")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")
local Endings = require("scripts.ProceduralChatter.Chooser.Endings")
local Free = require("scripts.ProceduralChatter.Chooser.Free")
local Roster = require("scripts.ProceduralChatter.Chooser.Roster")
local Recent = require("scripts.ProceduralChatter.Chooser.Recent")
local Rest = require("scripts.ProceduralChatter.Chooser.Rest")
local Returns = require("scripts.ProceduralChatter.Chooser.Returns")
local Offer = require("scripts.ProceduralChatter.Chooser.Offer")
local CellAccess = require("scripts.ProceduralChatter.Chooser.CellAccess")
local Views = require("scripts.ProceduralChatter.Chooser.Views")
local ActorIndex = require("scripts.ProceduralChatter.Shared.ActorIndex")
local SpatialIdentity = require("scripts.ProceduralChatter.Spatial.SpatialIdentity")
local Policy = require("scripts.ProceduralChatter.Chooser.Policy")
local Start = require("scripts.ProceduralChatter.Chooser.Start")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")



local Urges = require("scripts.ProceduralChatter.Chooser.Urges")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")

local core = require('openmw.core')
local types = require('openmw.types')
local world = require('openmw.world')

local Chooser = {}

local deciding = nil
local pending = {}
local queued = {}
local owed = {}
local everyone = nil
local atOnce = false
local rosterCell = nil
local cellKey = nil
local cellMismatch = nil
local freshlyActive = {}
local sweepAt = 0
local rosterLogAt = 0



local REST_FIRST = { sequence_cancelled = true, arrived = true, arrival_walk = true }

local function enqueue(id)
    if queued[id] then return end
    queued[id] = true
    pending[#pending + 1] = id
end

local function absorb(endings)
    for _, ending in ipairs(endings) do
        if ending.all then
            local player = world.players[1]


            local sameCell = ending.reason == "entered_cell" and (everyone ~= nil or (rosterCell ~= nil
                and player.cell and NPCState.currentCellNameForProfile(player) == rosterCell))
            if not sameCell then



                everyone, pending, queued = ending.reason, {}, {}
                if ending.reason == "wait" or ending.reason == "loaded" then
                    owed = {}
                    Roster.forgetOwed()
                end
            end
        else
            if REST_FIRST[ending.reason] then owed[ending.id] = true end


            if ending.reason == "walk_home_failed" then Roster.takeWalkRest(ending.id) end
            enqueue(ending.id)
        end
    end
end

local function isInScope(npc)
    return Utils.isObjValid(npc) and types.NPC.objectIsInstance(npc) and not ActivityNpcUtils.isPlayerActor(npc)
        and CellIdentity.same(npc.cell, cellKey)
end

local function inScope(id, npc)
    if isInScope(npc) then
        return npc
    end
    Roster.drop(id)
    Views.drop(id)
    if Utils.isObjValid(npc) then
        Returns.write(id, npc)
    else
        Returns.drop(id, "actor_gone")
    end
    return nil
end


local function actorFor(id)
    local row = Roster.get(id)
    local npc = row and row.npc
    if not Utils.isObjValid(npc) then npc = Utils.resolveActorHandle(nil, id) end
    return inScope(id, npc)
end


local function ownerOf(npc)
    local id = npc.id
    if deciding and deciding.id == id then return "starting" end
    local free, owner = Free.check(npc)
    if free then return nil end
    return owner
end


local function restingFree(npc)
    return isInScope(npc) and (Free.check(npc))
end

local function nothing(npc, valid, reason)
    PCLog.debug("[Chooser] nothing npc=%s valid=%d reason=%s", tostring(npc.recordId), valid, tostring(reason))
end

local function standDown(npc, reason)
    if WorkCounters.on then WorkCounters.add("decision.standDown") end
    Returns.write(npc.id)
    Roster.standDown(npc, math.floor(TimeService.getHour()), reason)
    PCLog.debug("[Chooser] stand down npc=%s reason=%s", tostring(npc.recordId), reason)
end

local function finish(d)
    local npc = d.npc
    local valid = #d.validActs
    if WorkCounters.on then
        WorkCounters.add("entries.visited", d.considered)
        WorkCounters.add("entries.eligible", valid)
    end
    if valid == 0 then
        if ActivityNpcUtils.isDebugEnabled() then
            local rec = types.NPC.record(npc)
            local rejectCounts = d.rejectCounts
            ActivityNpcUtils.dbg(
                "NO_ASSIGN %-24s sitting=%s period=%s state=%s rejects{posture=%d,location=%d,class=%d,time=%d,disabled=%d,fixed=%d/%d}",
                (rec and rec.name) or npc.recordId or tostring(npc.id),
                tostring(d.context.isSitting),
                tostring(d.context.period),
                tostring(NPCState.get(npc.id)),
                rejectCounts.posture,
                rejectCounts.location,
                rejectCounts.class,
                rejectCounts.time,
                rejectCounts.disabled,
                rejectCounts.fixed,
                d.considered
            )
        end
        nothing(npc, 0, "no_valid_entries")

        if not d.context.isLeaning and Offer.nothingThisHour(d.considered, d.rejectCounts) then
            return standDown(npc, "nothing_on_offer")
        end

        return Start.carryOut(npc, Policy.weigh(npc, {}, d.context), d.context, d.cell, 0)
    end
    local tOptions = FrameTiming.mark()
    local options = Offer.options(d.validActs, d.context)
    FrameTiming.part("decide.options", tOptions)
    if WorkCounters.on then WorkCounters.add("entries.deduped", #options) end
    local tWeigh = FrameTiming.mark()
    local weighed = Policy.weigh(npc, options, d.context)
    FrameTiming.part("decide.weigh", tWeigh)



    local tStart = FrameTiming.mark()
    Start.carryOut(npc, weighed, d.context, d.cell, valid)
    FrameTiming.part("decide.start", tStart)
end


local function decideNow(npc, owner)
    local id = npc.id

    if not Roster.get(id) then Urges.ensure(id) end
    local row = Roster.row(npc)
    row.owner = owner
    if row.owner then


        Returns.write(id)
        return false
    end
    row.restEnd, row.standDown, row.wants = nil, nil, nil

    local walkRest = Roster.takeWalkRest(id)
    if walkRest then
        Rest.begin(npc, walkRest, "home")
        return true
    end

    local now = core.getSimulationTime()
    local times = row.decided
    if not times then
        times = {}
        row.decided = times
    end
    if #times == ChooserConfig.LOOP_DECISIONS and now - times[1] < ChooserConfig.LOOP_SECONDS then
        PCLog.error("[Chooser] loop npc=%s decisions=%d seconds=%.1f last=%s", tostring(npc.recordId),
            #times + 1, now - times[1], tostring(Endings.last(id)))
        row.decided = {}
        Rest.begin(npc, UrgeConfig.REST_MIN_SECONDS + UrgeConfig.REST_SPAN_SECONDS, "loop")
        return true
    end
    if #times == ChooserConfig.LOOP_DECISIONS then table.remove(times, 1) end
    times[#times + 1] = now

    if owed[id] then
        owed[id] = nil
        Rest.begin(npc, UrgeConfig.REST_MIN_SECONDS, "owed")
        return true
    end
    row.task = nil

    local tOffer = FrameTiming.mark()
    local refusal = Offer.refusal(npc)
    local tPart = FrameTiming.part("offer.refusal", tOffer)
    if refusal then
        standDown(npc, refusal)
        return true
    end
    local context = Offer.context(npc, now, restingFree)
    tPart = FrameTiming.part("offer.context", tPart)
    deciding = {
        npc = npc,
        id = id,
        cell = npc.cell,
        list = Offer.list(context),
        validActs = {},
        rejectCounts = Offer.newRejectCounts(),
        context = context,
    }
    tPart = FrameTiming.part("offer.list", tPart)
    local only = nil



    local d = deciding
    d.considered = Offer.evaluate(d.list, d.context, d.validActs, d.rejectCounts, only)
    FrameTiming.part("offer.evaluate", tPart)
    FrameTiming.part("decide.offer", tOffer)
    deciding = nil
    finish(d)
    return true
end

local function decide(npc, owner)
    if not WorkCounters.on then return decideNow(npc, owner) end
    local rec = WorkCounters.beginDecision(npc, true)
    local decided = decideNow(npc, owner)
    WorkCounters.endDecision(rec, decided and "decided" or "owned")
    return decided
end



local function preparePeers(limit)
    local t = FrameTiming.mark()
    Views.prepareCast(ActorIndex.all(), limit)
    t = FrameTiming.part("peers.cast", t)
    for _, row in pairs(Roster.all()) do
        if row.wants and Utils.isObjValid(row.npc) then Views.prepare(row.npc) end
    end
    FrameTiming.part("peers.roster", t)
end


local function decideNext(priority)
    while #pending > 0 do
        local id = table.remove(pending, priority or 1)
        queued[id] = nil
        local npc = actorFor(id)
        if npc then
            local owner = ownerOf(npc)
            if not owner then
                local t = FrameTiming.mark()
                preparePeers(1)
                t = FrameTiming.part("chooser.preparePeers", t)
                Views.prepare(npc)
                FrameTiming.part("chooser.prepareView", t)
            end
            local t = FrameTiming.mark()
            local decided = decide(npc, owner)
            FrameTiming.part("chooser.decide", t)
            if decided then return end
        end
        if priority then return end
    end
end



local function decideAll()
    preparePeers()
    local ids = pending
    pending, queued = {}, {}
    local npcs = {}
    for _, id in ipairs(ids) do
        local npc = actorFor(id)
        if npc then
            Views.prepare(npc)
            npcs[#npcs + 1] = npc
        end
    end
    Rest.setPartWay(true)
    for _, npc in ipairs(npcs) do decide(npc, ownerOf(npc)) end
    Rest.setPartWay(false)
end





function Chooser.warmInterior(cell)
    if not cell or cell.isExterior then return end
    if not (ScheduleConfig.ACTIVITY_MANAGER_ENABLED == true and ScheduleConfig.SITTING_GLOBAL_ENABLED == true) then
        return
    end
    local Settings = require("scripts.ProceduralChatter.Core.Global.Settings")
    if not (Settings.isSettingKnown("activitiesEnabled") and Settings.isSettingKnown("sittingEnabled")) then return end
    if Blacklist.isCellBlacklisted(cell.name or "", "activity", cell.isExterior, cell.gridX, cell.gridY) then return end
    local t = FrameTiming.mark()
    require("scripts.ProceduralChatter.Managers.SequenceManager").prepareTableEdges()
    local stage = FrameTiming.part("warm.edges", t)
    CellAccess.syncData()

    local access = CellAccess.view(cell)
    FrameTiming.part("warm.access", stage)
    local warmed = 0

    if access then
        local identity = CellIdentity.key(cell)
        local Forms = require("scripts.ProceduralChatter.Chooser.Forms")
        local seen = {}
        for _, npc in ipairs(ActivityNpcUtils.collectCellNpcs(cell)) do

            if Utils.isObjValid(npc) and types.NPC.objectIsInstance(npc) and not ActivityNpcUtils.isPlayerActor(npc)
                and CellIdentity.same(NPCState.currentCellNameForProfile(npc), identity) then
                local start = FrameTiming.mark()
                local view = Views.prepare(npc)
                FrameTiming.part("warm.views", start)
                if view and view.access == access then
                    Forms.warmSeats(npc, view, seen)
                    Forms.warmLean(npc, view, seen)
                    warmed = warmed + 1
                end
            end
        end
    end
    FrameTiming.part("warm", t)
    PCLog.debug("[Chooser] warmed room=%s npcs=%d seats=%d", tostring(cell.name), warmed,
        access and #access.seats or 0)
end


local function rebuild(reason)
    local player = world.players[1]
    local cell = player and player.cell
    Roster.reset()
    Rest.reset()
    deciding, cellKey, atOnce, cellMismatch = nil, nil, false, nil
    local fresh = freshlyActive
    freshlyActive = {}
    rosterCell = cell and NPCState.currentCellNameForProfile(player) or nil
    if not cell or Blacklist.isCellBlacklisted(cell.name or "", "activity", cell.isExterior, cell.gridX, cell.gridY) then
        pending, queued = {}, {}
        CellAccess.retain(nil)
        require("scripts.ProceduralChatter.Managers.LeanGlobal").retainGeometry(nil)
        Views.retain(nil)
        Returns.writeAll()
        return
    end
    cellKey = rosterCell



    local entry = reason == "entered_cell"
    local outdoors = cell.isExterior
    local restMin = outdoors and ChooserConfig.EXTERIOR_ENTRY_MIN_SECONDS or ChooserConfig.ENTRY_MIN_SECONDS
    local restSpread = outdoors and ChooserConfig.EXTERIOR_ENTRY_SPREAD_SECONDS or ChooserConfig.ENTRY_SPREAD_SECONDS
    for _, npc in ipairs(ActivityNpcUtils.collectCellNpcs(cell)) do
        Roster.row(npc)

        Urges.ensure(npc.id)
        local id = npc.id
        if (outdoors or entry and fresh[id]) and not queued[id] and not owed[id] and not Returns.held(id)
            and not Roster.hasWalkRest(id) and not ownerOf(npc) then
            Rest.begin(npc, restMin + math.random() * restSpread, "entry")
        else
            enqueue(id)
        end
    end
    if WorkCounters.on then WorkCounters.boundaryScope(reason, cellKey, Roster.count()) end

    ActorIndex.seed()
    local accessKey = SpatialIdentity.normalizeCellKey(cell)
    CellAccess.retain(accessKey)
    require("scripts.ProceduralChatter.Managers.LeanGlobal").retainGeometry(accessKey)
    Views.retain(accessKey)
    CellAccess.syncData()
    CellAccess.view(cell)
    for _, id in ipairs(Returns.ids()) do
        if not Roster.get(id) then Returns.write(id) end
    end
    atOnce = not entry

    if atOnce and reason ~= "entered_cell" then Chooser.warmInterior(cell) end
    PCLog.debug("[Chooser] roster rebuilt reason=%s cell=%s npcs=%d at_once=%s", reason, tostring(cellKey),
        Roster.count(), tostring(atOnce))
end



local function sweep(now)
    local player = world.players[1]
    local playerCell = player and player.cell and NPCState.currentCellNameForProfile(player) or rosterCell
    if playerCell ~= rosterCell then


        if cellMismatch ~= playerCell then
            cellMismatch = playerCell
            sweepAt = now + ChooserConfig.CELL_RECHECK_SECONDS
            return
        end
        PCLog.warn("[Chooser] lost cell=%s roster=%s", tostring(playerCell), tostring(rosterCell))
        return rebuild("lost_cell")
    end
    cellMismatch = nil

    for _, id in ipairs(Returns.ids()) do
        if not Roster.get(id) then Returns.write(id) end
    end
    local hour = math.floor(TimeService.getHour())
    for id, row in pairs(Roster.all()) do

        local npc = inScope(id, row.npc)
        if npc then
            if row.restEnd then

            elseif row.standDown then
                if row.standDown ~= hour then enqueue(id) end
            elseif not queued[id] then
                row.owner = ownerOf(npc)
                if not row.owner then
                    PCLog.warn("[Chooser] lost npc=%s last=%s", tostring(npc.recordId), tostring(Endings.last(id)))
                    enqueue(id)
                end
            end
        end
    end
    if now >= rosterLogAt then
        rosterLogAt = now + ChooserConfig.ROSTER_LOG_SECONDS
        PCLog.debug("[Chooser] roster %s", table.concat(Roster.lines(now), "; "))
    end
end



function Chooser.update(dialogueMenuActive)
    local now = core.getSimulationTime()
    Rest.update(now)
    local endings = Endings.take()
    if endings then absorb(endings) end
    if dialogueMenuActive then return end
    if everyone then
        local reason = everyone
        everyone = nil
        rebuild(reason)
    end
    if now >= sweepAt then
        sweepAt = now + ChooserConfig.SWEEP_SECONDS
        sweep(now)
        local sweptEndings = Endings.take()
        if sweptEndings then absorb(sweptEndings) end
    end
    if cellKey then CellAccess.refresh(cellKey) end
    if atOnce or #pending > 0 or next(freshlyActive) then
        local inRoster = NPCState.currentCellNameForProfile(world.players[1]) == rosterCell

        if inRoster and next(freshlyActive) then freshlyActive = {} end


        if (atOnce or #pending > 0) and not inRoster then return end
    end
    if atOnce then
        atOnce = false
        return decideAll()
    end
    if #pending > 1 then
        local handled = false
        for _, id in ipairs(Returns.ids()) do
            if queued[id] then
                for i, candidate in ipairs(pending) do
                    if candidate == id then
                        decideNext(i)
                        handled = true
                        break
                    end
                end
            end
        end
        if handled then return end
    end
    decideNext()
end


function Chooser.noteActive(npcId)

    if not ScheduleConfig.ACTIVITY_MANAGER_ENABLED then return end
    freshlyActive[npcId] = true
end



function Chooser.clearNpc(npcId, discardReturn)
    if not npcId then return end
    if discardReturn then Returns.drop(npcId, "taken") else Returns.write(npcId) end
    if deciding and deciding.id == npcId then deciding = nil end
end



function Chooser.clearAll()
    Returns.writeAll()
    deciding, pending, queued, owed, atOnce = nil, {}, {}, {}, false
    Roster.reset()
    Roster.forgetOwed()
    Rest.reset()
end


function Chooser.resetRuntimeState()
    Returns.reset()
    Recent.resetRuntimeState()
    deciding, pending, queued, owed, everyone, atOnce = nil, {}, {}, {}, nil, false
    rosterCell, cellKey, cellMismatch, sweepAt, rosterLogAt = nil, nil, nil, 0, 0
    freshlyActive = {}
    Roster.reset()
    Roster.forgetOwed()
    Rest.reset()
    Endings.resetRuntimeState()
    Endings.everyone("loaded")
end














return Chooser
