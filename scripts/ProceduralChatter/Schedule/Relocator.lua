
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")
local WanderPackage = require("scripts.ProceduralChatter.Shared.WanderPackage")





local world            = require('openmw.world')
local util             = require('openmw.util')
local core             = require('openmw.core')

local Config           = require('scripts.ProceduralChatter.Data.Config.ScheduleConfig')
local NPCState         = require('scripts.ProceduralChatter.State.NPCState')
local OccupancyTracker = require('scripts.ProceduralChatter.Schedule.OccupancyTracker')
local PCIntentStore    = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Blacklist        = require('scripts.ProceduralChatter.Managers.Blacklist')

local RelocatorState   = require('scripts.ProceduralChatter.Schedule.RelocatorState')
local ScheduleUtils    = require('scripts.ProceduralChatter.Shared.ScheduleUtils')
local TimeService      = require('scripts.ProceduralChatter.Shared.TimeService')
local ExteriorReturn   = require('scripts.ProceduralChatter.Schedule.ExteriorReturn')
local Materializer     = require('scripts.ProceduralChatter.Schedule.Materializer')
local SmoothDeparture  = require('scripts.ProceduralChatter.Schedule.SmoothDeparture')
local SmoothArrival    = require('scripts.ProceduralChatter.Schedule.SmoothArrival')
local AdmissionPacer   = require('scripts.ProceduralChatter.Schedule.AdmissionPacer')
local DistanceArrivalGate = require('scripts.ProceduralChatter.Schedule.DistanceArrivalGate')
local PCLog            = require('scripts.ProceduralChatter.Shared.PCLog')
local ArrivalDiagnostics = require('scripts.ProceduralChatter.Debug.ArrivalDiagnostics')

local Relocator        = {}
local pendingStandDepartures = {}
local STAND_SETTLE_LIMIT_SECONDS = 15

local function dbg(fmt, ...)
    PCLog.debug("[Relocator] " .. fmt, ...)
end

local function warn(fmt, ...)
    PCLog.warn("[Relocator] " .. fmt, ...)
end




local function resolvePostTeleportNpc(npcId, destinationIdentity)
    local refreshed = ScheduleUtils.findNpcById(npcId)
    if not ScheduleUtils.isValidNpc(refreshed) then return nil end
    if destinationIdentity and refreshed.cell
        and not ScheduleUtils.sameCellIdentity(
            ScheduleUtils.cellIdentity(refreshed.cell), destinationIdentity) then
        return nil
    end
    return refreshed
end

local function setPendingExteriorReturn(npcId, opts)
    RelocatorState.pendingExteriorReturns[npcId] = {
        createdAt = ScheduleUtils.nowSeconds(),
        wanderPackage = opts and opts.wanderPackage or nil,
        static = opts and opts.static or nil,
    }
end

local function skipSdpStatic(npc)
    if not npc then return false end
    if Config.SITTING_GLOBAL_ENABLED ~= false then return false end
    if Blacklist.isSdpStaticSittingNpc(npc) then
        dbg("SKIP SDP static sitting npc=%s", tostring(npc.id))
        return true
    end
    return false
end



local function deferUntilStanding(npc, method, args, destination)
    local pending = pendingStandDepartures[npc.id]
    if pending then
        pending.method, pending.args, pending.destination = method, args, destination
        return true
    end
    local SittingGlobal = require('scripts.ProceduralChatter.Managers.SittingGlobal')
    if SittingGlobal.isDepartureReady(npc.id) then
        return false
    end
    pending = { method = method, args = args, destination = destination }
    pendingStandDepartures[npc.id] = pending
    local accepted, refusal = SittingGlobal.requestStand(npc, { departure = true, onResult = function(ok, reason)
        pending.reported = true
        if ok then
            pending.settleBy = core.getSimulationTime() + STAND_SETTLE_LIMIT_SECONDS
        else
            pending.failure = reason or "failed"
        end
    end })
    if not accepted then pending.reported, pending.failure = true, refusal or "refused" end
    dbg("smooth departure waiting for stand placement npc=%s", tostring(npc.id))
    return true
end

local Observation = require('scripts.ProceduralChatter.Shared.ScheduleObservation')
function Relocator.isPlayerObservingNpc(npc)
    return Observation.isObserved(npc)
end





function Relocator.isExternalControlSuspended(npcId)
    return Block.isBlocked(npcId)
end







local context = {
    Block = Block,
    WanderPackage = WanderPackage,
    world = world,
    util = util,
    Config = Config,
    NPCState = NPCState,
    OccupancyTracker = OccupancyTracker,
    PCIntentStore = PCIntentStore,
    Blacklist = Blacklist,
    RelocatorState = RelocatorState,
    ScheduleUtils = ScheduleUtils,
    TimeService = TimeService,
    ExteriorReturn = ExteriorReturn,
    Materializer = Materializer,
    SmoothDeparture = SmoothDeparture,
    SmoothArrival = SmoothArrival,
    AdmissionPacer = AdmissionPacer,
    DistanceArrivalGate = DistanceArrivalGate,
    PCLog = PCLog,
    ArrivalDiagnostics = ArrivalDiagnostics,
    pendingStandDepartures = pendingStandDepartures,
    dbg = dbg,
    warn = warn,
    resolvePostTeleportNpc = resolvePostTeleportNpc,
    setPendingExteriorReturn = setPendingExteriorReturn,
    skipSdpStatic = skipSdpStatic,
    deferUntilStanding = deferUntilStanding,
}

require('scripts.ProceduralChatter.Schedule.Relocation.Dispatch')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.Admission')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.Departure')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.ExteriorTravel')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.Presence')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.Runtime')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.Lifecycle')(Relocator, context)
require('scripts.ProceduralChatter.Schedule.Relocation.Trips')(Relocator, context)

return Relocator
