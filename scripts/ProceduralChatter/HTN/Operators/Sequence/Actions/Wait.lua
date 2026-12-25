




local core = require('openmw.core')

local Wait = {}
Wait.__index = Wait

function Wait.new()
    return setmetatable({ finished = false }, Wait)
end

function Wait:start(ctx, payload)
    if payload["until"] ~= nil then
        return nil, "unsupported_wait_until"
    end
    local seconds = tonumber(payload.seconds) or 0
    if seconds < 0 then return nil, "invalid_seconds" end
    self.deadline = core.getSimulationTime() + seconds
    return true
end

function Wait:update(now)
    if now >= self.deadline then
        self.finished = true
        return "done"
    end
    return "running"
end

function Wait:stop() end

return Wait
