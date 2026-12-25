
local WanderPackage = {}

local IDLE_KEYS = {}
for i = 2, 9 do IDLE_KEYS[#IDLE_KEYS + 1] = "idle" .. i end



function WanderPackage.copyIdle(idle)
    local out = {}
    local hasProbabilities = false
    for _, key in ipairs(IDLE_KEYS) do
        if idle and idle[key] ~= nil then


            out[key] = tonumber(idle[key]) or 0
            hasProbabilities = true
        end
    end
    if hasProbabilities then return out end
    local first = idle and tonumber(idle.min) or 2
    local last = idle and tonumber(idle.max) or 5
    for i = 2, 9 do out["idle" .. i] = i >= first and i <= last and 10 or 0 end
    return out
end




function WanderPackage.captureNative(pkg)
    if not pkg or pkg.type ~= "Wander" then return nil end
    local hours = pkg.durationHours
    if hours == nil then hours = pkg.duration end
    return {
        type = "Wander",
        distance = tonumber(pkg.distance) or 0,
        durationHours = tonumber(hours) or 0,
        idle = WanderPackage.copyIdle(pkg.idle),
        isRepeat = pkg.isRepeat ~= false,
    }
end




function WanderPackage.toAiPackage(pkg)
    local native = WanderPackage.captureNative(pkg)
    if not native then return nil end
    return {
        type = "Wander",
        distance = native.distance,
        duration = native.durationHours * 3600,
        idle = native.idle,
        isRepeat = native.isRepeat,
    }
end





function WanderPackage.selectStartPackage(pkg, authored)
    if pkg and pkg.durationHours ~= nil then
        return WanderPackage.toAiPackage(pkg)
    end
    return authored
end






function WanderPackage.matchesActiveCanonical(active, canonical)
    if not active or active.type ~= "Wander" then return false end
    if not canonical or canonical.durationHours == nil then return false end
    if tonumber(active.distance) ~= tonumber(canonical.distance) then return false end
    if tonumber(active.duration) ~= tonumber(canonical.durationHours) then return false end
    if (active.isRepeat ~= false) ~= (canonical.isRepeat ~= false) then return false end
    local idle = active.idle or {}
    local want = canonical.idle or {}
    for _, key in ipairs(IDLE_KEYS) do
        if (tonumber(idle[key]) or 0) ~= (tonumber(want[key]) or 0) then return false end
    end
    return true
end


function WanderPackage.canPersistNativeWander(opts)
    if not opts or opts.sameNativeCell ~= true then return false end
    if opts.source ~= "engine_native_capture" then return false end
    if opts.pcOwned == true or opts.scheduleOwned == true then return false end
    if opts.hasCanonical == true then return false end
    return true
end

return WanderPackage
