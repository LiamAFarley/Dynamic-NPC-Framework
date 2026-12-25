

local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")

local ProfileDiagnostics = {}

local function count(t)
    local n = 0
    for _ in pairs(t or {}) do n = n + 1 end
    return n
end

local function join(list, sep)
    local out = {}
    for _, v in ipairs(list or {}) do out[#out + 1] = tostring(v) end
    return table.concat(out, sep or ",")
end

local function setToList(set)
    local list = {}
    for k in pairs(set or {}) do list[#list + 1] = k end
    table.sort(list)
    return list
end

function ProfileDiagnostics.dumpForContext(ctx)
    ctx = ctx or {}
    if not ctx.hour then ctx.hour = TimeService.getHour() end
    if not ctx.dayIndex then ctx.dayIndex = TimeService.getDayIndex() end
    if not ctx.period then ctx.period = TimeService.getPeriod(ctx.hour) end
    local effective = ProfileResolver.resolve(ctx)
    print(string.format("[ProfilePolicy] cell='%s' hour=%.2f day=%d",
        tostring(ctx.cellName or (ctx.cell and ctx.cell.name) or ""),
        tonumber(ctx.hour) or 0,
        tonumber(ctx.dayIndex) or 0))
    print("[ProfilePolicy] mergePath: " .. join(effective.mergePath or {}, " -> "))
    for _, subsystem in ipairs({ "activity", "sit", "sleep", "conversation", "schedule" }) do
        local policy = effective.systems and effective.systems[subsystem] or {}
        local suffix = ""
        if subsystem == "activity" then
            local pool = ProfileResolver.getActivityPoolFromEffective(effective)
            suffix = string.format(" poolSize=%d", count(pool))
        elseif subsystem == "conversation" then
            suffix = string.format(" allowWalk=%s allowInitiate=%s",
                tostring((effective.conversation or {}).allowWalk ~= false),
                tostring((effective.conversation or {}).allowInitiate ~= false))
        end
        print(string.format("[ProfilePolicy] %s enabled=%s%s", subsystem, tostring(policy.enabled ~= false), suffix))
    end
    local sit = effective.furniture and effective.furniture.sit or {}
    print(string.format("[ProfilePolicy] sit allowedProfiles={%s} deniedProfiles={%s}",
        join(setToList(sit.allowedProfiles), ","),
        join(setToList(sit.deniedProfiles), ",")))
    print(string.format("[ProfilePolicy] wanderRadius=%s sittingRadius=%s",
        tostring(effective.wanderRadius), tostring(effective.sittingRadius)))
    local arrival = effective.arrivalPolicy or {}
    print(string.format("[ProfilePolicy] arrivalPolicy target=%s random=%s center=%s radius=%s grid=%sx%s spacing=%s",
        tostring(arrival.arrivalTarget and arrival.arrivalTarget.position),
        tostring(arrival.useRandomNavmeshArrival == true),
        tostring(arrival.arrivalSampleCenter and arrival.arrivalSampleCenter.position),
        tostring(arrival.arrivalSearchRadius),
        tostring(arrival.arrivalGridWidth),
        tostring(arrival.arrivalGridHeight),
        tostring(arrival.arrivalGridSpacing)))
end

return ProfileDiagnostics
