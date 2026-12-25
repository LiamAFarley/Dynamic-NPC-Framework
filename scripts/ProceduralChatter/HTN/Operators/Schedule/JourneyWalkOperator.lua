
local mc = require('scripts.sb_htn.Utils.middleclass')
local IOperator = require('scripts.sb_htn.Operators.IOperator')
local Status = require('scripts.sb_htn.Tasks.ETaskStatus')
local core = require('openmw.core')
local util = require('openmw.util')
local ai = require('scripts.ProceduralChatter.Local.BehaviorControl').interfaces.AI
local Intents = require('scripts.ProceduralChatter.State.HTN.PCIntentStore')
local Bridge = require('scripts.ProceduralChatter.State.HTN.HTNActivityBridge')
local Store = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyStore')
local Rules = require('scripts.ProceduralChatter.Schedule.Journeys.JourneyRules')
local WaypointRoute = require('scripts.ProceduralChatter.Local.WaypointRoute')
local WalkRoute = require('scripts.ProceduralChatter.Local.WalkRoute')
local EngineSimulation = require('scripts.ProceduralChatter.Local.EngineSimulation')
local WalkToDoor = require('scripts.ProceduralChatter.HTN.Operators.Schedule.WalkToDoorOperator')
local Operator = mc.class('JourneyWalkOperator',IOperator)



local PASS_DIST = 150

function Operator:travel()
    self.dest=WaypointRoute.target(self.split,self.target)
    ai.removePackages('Wander')
    ai.removePackages('Travel')
    ai.startPackage({type='Travel',destPosition=self.dest,isRepeat=false})
    Bridge.armTargetedTravel(self.dest,'journey_walk',100)
end

function Operator:stopWalking()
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
        self.doorOperator=WalkToDoor:new()
        return self.doorOperator:Start(self.doorContext)
    end
    if not self.walking then
        self.walking=true
        ctx.npc:sendEvent('PC_SetScheduleControlled',{value=true})
        Bridge.suppressHello()
    end

    self.split=WaypointRoute.legs(ctx.npc,self.target)
    self:travel()
    return Status.Continue
end

function Operator:Start(ctx)
    self.payload=ctx.intent.journeyWalk
    if not self.payload then return Status.Failure end
    self.points=self.payload.waypoints or {self.payload.position}

    local row=Store.forActor(ctx.npc.id)
    local cursor=row and row.legIndex or self.payload.legIndex
    self.index=math.max(1,math.min(#self.points,cursor-self.payload.legIndex+1))
    self.reported,self.walking=false,false
    self.doorOperator,self.doorContext,self.split=nil,nil,nil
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
        if Rules.reachedVertex(ctx.npc.position,self.target,PASS_DIST) then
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
    if self.payload then self:report(ctx,false,'preempted') end
    return Status.Failure
end

return Operator
