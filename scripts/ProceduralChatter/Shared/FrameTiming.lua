




local FrameTiming = {}
FrameTiming.__index = FrameTiming

local function realNow()
    return require('openmw.core').getRealTime()
end



function FrameTiming.new(label, on, slowMs)
    return setmetatable({ on = on == true, label = label, slowMs = slowMs or 2.0, parts = {}, total = 0,
        sim = nil }, FrameTiming)
end


function FrameTiming:begin()
    if not self.on then return end
    if self.total >= self.slowMs or (self.traceEvent and self.parts[self.traceEvent]) then
        local names = {}
        for name in pairs(self.parts) do names[#names + 1] = name end
        table.sort(names, function(a, b) return self.parts[a] > self.parts[b] end)
        local out = {}
        for i = 1, math.min(#names, 40) do out[#out + 1] = string.format("%s=%.2f", names[i], self.parts[names[i]]) end
        local label = type(self.label) == "function" and self.label() or self.label
        require("scripts.ProceduralChatter.Shared.PCLog").always("[FrameTiming] %s %s frame sim=%.3f total=%.2f %s",
            tostring(label), self.total >= self.slowMs and "slow" or "event", self.sim or -1, self.total, table.concat(out, " "))
    end
    self.parts, self.total = {}, 0
    self.sim = require('openmw.core').getSimulationTime()
end


function FrameTiming:start()
    if not self.on then return nil end
    return realNow()
end


function FrameTiming:stop(name, t0)
    if not self.on then return nil end
    local now = realNow()
    local ms = (now - t0) * 1000
    self.parts[name] = (self.parts[name] or 0) + ms
    self.total = self.total + ms
    return now
end


function FrameTiming:detail(name, t0)
    if not self.on then return nil end
    local now = realNow()
    local key = "+" .. name
    self.parts[key] = (self.parts[key] or 0) + (now - t0) * 1000
    return now
end

local current = nil


function FrameTiming.setCurrent(timer)
    current = timer
end

function FrameTiming.getCurrent()
    return current
end


function FrameTiming.mark()
    if current == nil then return nil end
    return current:start()
end


function FrameTiming.part(name, t0)
    if current == nil or t0 == nil then return nil end
    return current:detail(name, t0)
end


function FrameTiming:wrap(handlers)
    if not self.on then return handlers end
    local out = {}
    for name, fn in pairs(handlers) do
        local function finish(t0, ...)
            self:stop(name, t0)
            return ...
        end
        out[name] = function(...)
            return finish(realNow(), fn(...))
        end
    end
    return out
end

return FrameTiming
