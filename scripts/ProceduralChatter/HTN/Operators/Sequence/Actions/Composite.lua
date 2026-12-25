











local core = require('openmw.core')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local EngineSimulation = require("scripts.ProceduralChatter.Local.EngineSimulation")



local function getRegistry()
    return require("scripts.ProceduralChatter.Local.SequenceActionRegistry")
end

local DEFAULT_CHILD_TIMEOUT = 60

local Composite = {}
Composite.__index = Composite

function Composite.new(mode)
    return setmetatable({ mode = mode, children = {}, finished = false }, Composite)
end

function Composite:_startChild(child, ctx)
    local registry = getRegistry()
    local handler, err = registry.create(child.action)
    if not handler then
        return nil, "unsupported_child:" .. tostring(child.action)
    end
    local nextChild = self.mode == "group" and self.children[(self.index or 1) + 1] or nil
    local ok, startErr = handler:start(ctx, child.payload or {}, { next = nextChild and nextChild.action })
    if not ok then
        return nil, "child_start_failed:" .. tostring(child.action) .. ":" .. tostring(startErr)
    end
    child.handler = handler
    if self.mode == "group" then
        handler.onEnded = function() self:_onChildEnded(child) end
    end
    child.startedAt = core.getSimulationTime()
    child.timeout = tonumber(child.payload and child.payload.timeout) or DEFAULT_CHILD_TIMEOUT
    return true
end

function Composite:_stopChildren()
    for _, child in ipairs(self.children) do
        if child.handler then
            child.handler:stop()
            child.handler = nil
        end
        child.done = true
    end
end

function Composite:start(ctx, payload)
    local spec = payload and (payload[ self.mode ])
    local items = spec and spec.items
    if type(items) ~= "table" or #items == 0 then
        return nil, "empty_composite"
    end
    self.items = items
    self.ctx = ctx



    self.completion = (payload and payload.completion == "first") and "first" or "all"
    self.children = {}
    local claimed = {}
    local channels = { moveTo = 'motion', orient = 'motion', pose = 'animation', animate = 'animation', speak = 'voice' }
    for i, item in ipairs(items) do
        if type(item) ~= "table" or type(item.action) ~= "string" then
            return nil, "invalid_child:" .. tostring(i)
        end
        local channel = channels[item.action]
        if self.mode ~= 'parallel' or not channel or not claimed[channel] then
            if channel then claimed[channel] = true end
            self.children[#self.children + 1] = { action = item.action, payload = item.payload, id = item.id }
        end
    end
    self.index = 1
    if payload.holdForNext then

        for i, child in ipairs(self.children) do
            local plays
            if self.mode == "group" then
                plays = i == #self.children
            else
                plays = child.action == "animate" or child.action == "group"
            end
            if plays and type(child.payload) == "table" then child.payload.holdForNext = true end
        end
    end
    if self.mode == "group" then
        local ok, err = self:_startChild(self.children[1], ctx)
        if not ok then return nil, err end
    else
        for _, child in ipairs(self.children) do
            local ok, err = self:_startChild(child, ctx)
            if not ok then


                self:_stopChildren()
                return nil, err
            end
        end
    end
    return true
end

function Composite:_advanceGroup()
    local nextIndex = (self.index or 1) + 1
    self.index = nextIndex
    local child = self.children[nextIndex]
    if not child then
        self.finished = true
        return "done"
    end
    local ok, err = self:_startChild(child, self.ctx)
    if not ok then
        return "failed", err
    end
    return "running"
end



function Composite:_onChildEnded(child)
    if self.children[self.index or 1] ~= child or not child.handler then return end
    local nextChild = self.children[(self.index or 1) + 1]
    if not nextChild or nextChild.action ~= "animate" then return end
    child.handler.finished = true
    child.handler:stop()
    child.handler = nil
    child.done = true
    local status, err = self:_advanceGroup()
    if status == "failed" then
        self.pendingFailure = err or "child_start_failed"
    end
end

function Composite:update(now)
    if self.pendingFailure then
        local err = self.pendingFailure
        self.pendingFailure = nil
        return "failed", err
    end
    if self.mode == "group" then
        local child = self.children[self.index or 1]
        if not child then
            self.finished = true
            return "done"
        end
        local status, err = child.handler:update(now)
        if status == "done" then
            child.handler:stop()
            child.handler = nil
            child.done = true
            return self:_advanceGroup()
        elseif status == "failed" then
            child.handler:stop()
            child.handler = nil
            child.done = true
            return "failed", err or ("child_failed:" .. tostring(child.action))
        end
        if EngineSimulation.isFrozen() then child.startedAt = now end
        if now - child.startedAt > child.timeout then
            child.handler:stop()
            child.handler = nil
            child.done = true
            return "failed", "child_timeout:" .. tostring(child.action)
        end
        return "running"
    end

    local remaining = 0
    local failure, failureErr
    local firstDone = false
    for _, child in ipairs(self.children) do
        if not child.done then
            local status, err = child.handler:update(now)
            if status == "done" then
                child.done = true
                child.handler:stop()
                child.handler = nil
                firstDone = true
            elseif status == "failed" and not failure then
                failure, failureErr = child, err or ("child_failed:" .. tostring(child.action))
            end
            if not child.done then
                if EngineSimulation.isFrozen() then child.startedAt = now end
                if now - child.startedAt > child.timeout then
                    if not failure then
                        failure, failureErr = child, "child_timeout:" .. tostring(child.action)
                    end
                else
                    remaining = remaining + 1
                end
            end
        end
    end
    if failure then
        PCLog.debug("[SequenceComposite] parallel child failed id=%s action=%s err=%s",
            tostring(failure.id), tostring(failure.action), tostring(failureErr))
        self:_stopChildren()
        return "failed", failureErr
    end
    if self.completion == "first" and firstDone then


        self:_stopChildren()
        self.finished = true
        return "done"
    end
    if remaining == 0 then
        self.finished = true
        return "done"
    end
    return "running"
end

function Composite:updateVisuals(ctx, dt)
    local targetYaw, seatOffset = nil, nil
    for _, child in ipairs(self.children) do
        if child.handler and not child.done then
            if child.handler.updateVisuals then
                child.handler:updateVisuals(ctx, dt)
            end


            targetYaw = targetYaw or child.handler.targetYaw or child.handler.orientTargetYaw
            seatOffset = seatOffset or child.handler.seatOffset
        end
    end
    self.targetYaw, self.seatOffset = targetYaw, seatOffset
end

function Composite:stop()
    self.targetYaw, self.seatOffset = nil, nil
    self:_stopChildren()
end

return Composite
