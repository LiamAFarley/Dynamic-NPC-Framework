
local core = require('openmw.core')
local Client = {}
local counter, pending, cached, search = 0, {}, {}, nil

function Client.request(kind, args, callback)
    local old = pending[kind]
    pending[kind] = nil
    if old then old.callback(nil, { superseded = true }) end
    counter = counter + 1
    local nonce = tostring(counter) .. ':' .. tostring(core.getRealTime())
    pending[kind] = { nonce = nonce, callback = callback, sent = core.getRealTime() }
    core.sendGlobalEvent('PC_UIScheduleQuery', { nonce = nonce, kind = kind, args = args or {} })
end

function Client.onResult(event)
    local request = pending[event.kind]
    if not request or request.nonce ~= event.nonce then return end
    pending[event.kind] = nil
    if event.ok then cached[event.kind] = event.payload end
    request.callback(event.ok and event.payload or nil, event.error)
end

function Client.debounce(callback)
    search = { at = core.getRealTime() + 0.15, callback = callback }
end

function Client.cancel(kind)
    local request = pending[kind]
    pending[kind] = nil
    if request then request.callback(nil, { superseded = true }) end
end

function Client.cancelDebounce() search = nil end


function Client.onFrame()
    local now = core.getRealTime()
    if search and now >= search.at then
        local callback = search.callback
        search = nil
        callback()
    end
    local expired = {}
    for kind, request in pairs(pending) do
        if now - request.sent > 10 then expired[#expired + 1] = kind end
    end
    for _, kind in ipairs(expired) do
        local request = pending[kind]
        pending[kind] = nil
        request.callback(nil, 'Schedule query timed out. Try Refresh.')
    end
end

function Client.reset()
    local old = pending
    pending, cached, search = {}, {}, nil

    for _, request in pairs(old) do request.callback(nil, { superseded = true }) end
end

return Client
