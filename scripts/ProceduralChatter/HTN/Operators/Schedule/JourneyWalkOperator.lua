
local mc = require('scripts.sb_htn.Utils.middleclass')
local IOperator = require('scripts.sb_htn.Operators.IOperator')
local Status = require('scripts.sb_htn.Tasks.ETaskStatus')
local core = require('openmw.core')
local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')
local selfActor = require('openmw.self')
local ai = require('scripts.ProceduralChatter.Local.BehaviorControl').interfaces.AI
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Bridge = require('scripts.ProceduralChatter.State.HTN.HTNActivityBridge')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local NPCCommon = require('scripts.ProceduralChatter.Local.NPCCommon')
local WaypointRoute = require('scripts.ProceduralChatter.Local.WaypointRoute')
local WalkRoute = require('scripts.ProceduralChatter.Local.WalkRoute')
local EngineSimulation = require('scripts.ProceduralChatter.Local.EngineSimulation')
local NavPath = require('scripts.ProceduralChatter.Local.NavPath')
local Operator = mc.class('JourneyWalkOperator',IOperator)



local PASS_DIST, ANIMAL_PASS_DIST = 150, 190

local PASS_LEAST, ANIMAL_PASS_LEAST = 40, 90




local STRAIGHT_REACH = 600
local ROUND_FACTOR, ROUND_UNITS = 1.5, 150
local CHEST = util.vector3(0, 0, 60)
local TURN_RATE = 4
local TURN_FIRST = 1
local STALL_SECONDS, STALL_UNITS = 1, 20
local GIVE_UP_SECONDS = 3
local AGAIN_SECONDS = 4

function Operator:travel()
    self.dest=WaypointRoute.target(self.split,self.target)

    local active=ai.getActivePackage()
    if active and (active.type == 'Combat' or active.type == 'Pursue') then return end

    if NPCCommon.followState() then return end
    ai.removePackages('Wander')
    ai.removePackages('Travel')
    ai.startPackage({type='Travel',destPosition=self.dest,isRepeat=false})
    Bridge.armTargetedTravel(self.dest,'journey_walk',100)
end

function Operator:isBreakAhead(npc)
    local distance=(self.target-npc.position):length()
    if distance > STRAIGHT_REACH then return false end
    local way=NavPath.dryLength(npc,self.target)
    if way and way <= distance*ROUND_FACTOR+ROUND_UNITS then return false end
    return not nearby.castRay(npc.position+CHEST,self.target+CHEST,
        {collisionType=nearby.COLLISION_TYPE.World+nearby.COLLISION_TYPE.Door}).hit
end

function Operator:setStraight(on)
    if self.straight and not on then
        selfActor.controls.movement=0
        selfActor.controls.yawChange=0
    end
    self.straight=on
end


function Operator:watchProgress(npc)
    local now,distance=core.getSimulationTime(),(npc.position-self.target):length()
    if EngineSimulation.isWalkHalted() or distance < self.nearest-STALL_UNITS then
        self.nearest,self.gainedAt=math.min(self.nearest,distance),now
    elseif self.straight then
        if now-self.gainedAt >= GIVE_UP_SECONDS then
            self:setStraight(false)
            self.straightAgainAt=now+AGAIN_SECONDS
            self:travel()
        end
    elseif now >= self.straightAgainAt and now-self.gainedAt >= STALL_SECONDS then
        self.gainedAt=now
        self:setStraight(self:isBreakAhead(npc))
    end
end


function Operator:UpdateVisuals(_ctx, dt)
    if not self.straight then return end
    if EngineSimulation.isWalkHalted() then
        selfActor.controls.movement=0
        selfActor.controls.yawChange=0
        return
    end
    local to=self.target-selfActor.position
    local turn=util.normalizeAngle(math.atan2(to.x,to.y)-selfActor.rotation:getYaw())
    selfActor.controls.run=false
    selfActor.controls.sideMovement=0
    selfActor.controls.movement=math.abs(turn) <= TURN_FIRST and 1 or 0
    selfActor.controls.yawChange=util.clamp(turn,-TURN_RATE*dt,TURN_RATE*dt)
end

function Operator:stopWalking()
    self:setStraight(false)
    if not self.walking then return end
    self.walking=false
    ai.removePackages('Travel')
    Bridge.clearTargetedTravel()
    Bridge.restoreHello()
end

function Operator:allowTime(ctx)
    self.deadline=core.getSimulationTime()+math.max(90,(ctx.npc.position-self.target):length()/80+30)
end

function Operator:beginTarget(ctx)
    local p=self.points[self.index]
    self.target=util.vector3(p.x,p.y,p.z)
    self:allowTime(ctx)
    if self.index == #self.points and self.payload.approachDoor then



        self:stopWalking()
        local intent={}
        for k,v in pairs(ctx.intent) do intent[k]=v end
        intent.scheduleDeparture={doorPos=p,timeout=45}
        self.doorContext=setmetatable({intent=intent,ownsDoorWalk=true},{__index=ctx})
        self.doorOperator=require('scripts.ProceduralChatter.HTN.Operators.Schedule.WalkToDoorOperator'):new()
        return self.doorOperator:Start(self.doorContext)
    end
    if not self.walking then
        self.walking=true
        ctx.npc:sendEvent('PC_SetScheduleControlled',{value=true})
        Bridge.suppressHello()
    end

    self.split=WaypointRoute.legs(ctx.npc,self.target)
    local following=self.points[self.index+1]
    if following then
        local apart=(util.vector3(following.x,following.y,following.z)-self.target):length()
        self.passDist=math.max(self.animal and ANIMAL_PASS_LEAST or PASS_LEAST,
            math.min(self.animal and ANIMAL_PASS_DIST or PASS_DIST,apart))
    end
    self:travel()
    self.nearest,self.gainedAt,self.straightAgainAt=(self.target-ctx.npc.position):length(),core.getSimulationTime(),0
    self:setStraight(self:isBreakAhead(ctx.npc))
    return Status.Continue
end


function Operator:attack(ctx)
    if not types.Actor.isInActorsProcessingRange(ctx.npc) then return end
    for _, list in ipairs({nearby.actors, nearby.players}) do
        for _, other in ipairs(list) do
            if other.id == self.payload.target and not types.Actor.isDead(other) then
                ai.startPackage({type='Combat',target=other,cancelOther=false})
                return
            end
        end
    end
end

function Operator:Start(ctx)
    self.payload=ctx.intent.journeyWalk
    if not self.payload then return Status.Failure end
    self.reported,self.walking,self.straight=false,false,false
    self.doorOperator,self.doorContext,self.split=nil,nil,nil
    if self.payload.hold then

        ai.removePackages('Wander')
        ai.removePackages('Travel')
        if self.payload.target then self:attack(ctx) end
        return Status.Continue
    end
    self.points=self.payload.waypoints or {self.payload.position}
    self.animal=types.Creature.objectIsInstance(ctx.npc)

    local cursor=Store.cursor(ctx.npc.id) or self.payload.legIndex
    self.index=math.max(1,math.min(#self.points,cursor-self.payload.legIndex+1))
    return self:beginTarget(ctx)
end

function Operator:event(ctx, success, fields)
    local ev={npcId=ctx.npc.id,key='journeyWalk',journeyId=self.payload.journeyId,
        routeRevision=self.payload.routeRevision,generation=self.payload.generation,
        legIndex=self.payload.legIndex}
    for k,v in pairs(fields) do ev[k]=v end
    core.sendGlobalEvent(success and 'PC_HTNIntentCompleted' or 'PC_HTNIntentFailed',ev)
end

function Operator:report(ctx, success, reason)
    if self.reported then return end
    self.reported=true
    self:event(ctx,success,{reason=reason})
end

function Operator:Update(ctx)
    local live=Intents.getKey(ctx.npc.id,'journeyWalk')
    if not live or live.generation ~= self.payload.generation or live.journeyId ~= self.payload.journeyId then
        return Status.Success
    end
    if self.payload.hold then return Status.Continue end
    if self.doorOperator then
        local status=self.doorOperator:Update(self.doorContext)
        if status==Status.Success then
            local outcome=self.doorContext.scheduleDoorOutcome
            self:report(ctx,outcome and outcome.reached==true,outcome and outcome.reason or 'door_walk_failed')
            return Status.Success
        elseif status==Status.Failure then
            self:report(ctx,false,self.doorOperator.failureReason or 'door_walk_failed')
            return Status.Success
        end
        return status
    end
    if self.index < #self.points then
        if Rules.reachedVertex(ctx.npc.position,self.target,self.passDist) then
            self:event(ctx,true,{partial=true,reachedLegIndex=self.payload.legIndex+self.index-1})
            self.index=self.index+1
            if self:beginTarget(ctx)==Status.Failure then
                self:report(ctx,false,'door_walk_failed')
                return Status.Success
            end
            return Status.Continue
        end
    elseif Rules.reachedVertex(ctx.npc.position,self.target,100) then
        self:report(ctx,true,'arrived')
        return Status.Success
    end
    if core.getSimulationTime() >= self.deadline then
        if not EngineSimulation.isWalkHalted() then
            self:report(ctx,false,'walk_timeout')
            return Status.Success
        end
        self:allowTime(ctx)
    end
    local package=ai.getActivePackage()
    local travelling=package ~= nil and package.type == 'Travel'
    if WaypointRoute.advance(self.split,ctx.npc,travelling) or not travelling or not package.destPosition
        or (package.destPosition-self.dest):length() > 1 and not WalkRoute.isGiven(package.destPosition) then
        self:travel()
    end
    if package and package.type ~= 'Travel' then self:setStraight(false) else self:watchProgress(ctx.npc) end
    return Status.Continue
end

function Operator:Stop(_ctx)
    if self.doorOperator then
        self.doorOperator:Stop(self.doorContext)
        self.doorOperator,self.doorContext=nil,nil
    end
    self:stopWalking()
end

function Operator:Abort(ctx)
    if self.payload and not self.payload.hold then self:report(ctx,false,'preempted') end
    return Status.Failure
end

return Operator
