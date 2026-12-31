



































local JSONScheduleManager = {}
local TrackCompiler = require("scripts.ProceduralChatter.Schedule.Track.TrackCompiler")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")



local GeneratedScheduleManager
local function getGeneratedScheduleManager()
    if not GeneratedScheduleManager then
        GeneratedScheduleManager = require("scripts.ProceduralChatter.Schedule.GeneratedScheduleManager")
    end
    return GeneratedScheduleManager
end
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ProfileDataLoader = require("scripts.ProceduralChatter.Profiles.ProfileDataLoader")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")






local DAY_INDEX_TO_JSON = {
    [0] = "Sunday",
    [1] = "Monday",
    [2] = "Tuesday",
    [3] = "Wednesday",
    [4] = "Thursday",
    [5] = "Friday",
    [6] = "Saturday",
}

local function getDayName(dayIndex)
    if dayIndex == nil then return nil end
    return DAY_INDEX_TO_JSON[dayIndex % 7]
end





local scheduleData = {}
local loaded = false


local ABSENT = {}
local effectiveSchedules = {}
local compiledSchedules = {}


local snapshotCache = nil



local lastSnapshot, lastWeekQuarter, lastGeneration = nil, nil, nil
local dirtySnapshotRecords = {}


local changesAt, changingIn = {}, {}


local ahead, aheadOf, aheadQueue = {}, nil, {}

local askedHourly = {}

local builtVariants = {}


local effectiveTimeKey = nil


local effectiveSources = {}
local getCurrentAssignmentFromEntry
local injectProfileOnlySchedules
local compileScheduleEntry
local buildDefaultStretches
local assignmentFromCompiled
local lastEndedFromCompiled





local ENDPOINT_EPSILON_HOURS = 1 / 60



local function ensureLoaded()
    if loaded then return end
    loaded = true

    scheduleData = {}
    local t = FrameTiming.mark()
    injectProfileOnlySchedules()
    FrameTiming.part("schedule.inject", t)
end


local function copyTable(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copyTable(v) end
    return out
end








local function parseScheduleEntry(value)
    if type(value) == "table" then
        local cell = value.cell or value[1]
        if type(cell) ~= "string" or cell == "" then return nil end
        local graceDuration = tonumber(value.graceDuration) or ScheduleConfig.SCHEDULE_GRACE_DURATION
        if graceDuration < 0 then graceDuration = 0 end
        local exitHold = tonumber(value.exitHold)
        if exitHold and exitHold < 0 then exitHold = 0 end
        local travelDuration = tonumber(value.travelDuration)
        if travelDuration and travelDuration < 0 then travelDuration = 0 end
        local opts = {
            tag = type(value.tag) == "string" and value.tag ~= "" and value.tag or nil,
            segments = value.segments,
            seat = value.seat,
            resolveSubCell = value.resolveSubCell,
            allowInstant = value.allowInstant ~= false,
            graceDuration = graceDuration,
            exitHold = exitHold,
            travelDuration = travelDuration,


            isDefault = value.isDefault == true,
        }
        local routine = value.routine
        if type(routine) == "string" and routine ~= "" then
            opts.routine = routine
            local policy = type(value.routinePolicy) == "table" and value.routinePolicy or {}
            if (tonumber(policy.cycleDelay) or 0) > 0 then
                PCLog.warn("[JSONScheduleManager] routine=%s cell=%s cycleDelay=%s adds silence between cycles",
                    tostring(routine), tostring(cell), tostring(policy.cycleDelay))
            end
            local onLateArrival = tostring(policy.onLateArrival or "start_at_entry")
            if onLateArrival ~= "start_at_entry" and onLateArrival ~= "cancel" then
                onLateArrival = "start_at_entry"
            end
            local atBlockEnd = tostring(policy.atBlockEnd or "cancel")
            if atBlockEnd ~= "cancel" and atBlockEnd ~= "allow_completion" then
                atBlockEnd = "cancel"
            end
            opts.routinePolicy = {
                onLateArrival = onLateArrival,
                atBlockEnd = atBlockEnd,



                cycle = policy.cycle == true,
                every = math.max(0, math.floor(tonumber(policy.every) or 0)),
                intermission = (type(policy.intermission) == "string" and policy.intermission ~= "")
                    and policy.intermission or nil,
                intro = (type(policy.intro) == "string" and policy.intro ~= "")
                    and policy.intro or nil,


                cycleDelay = math.max(0, tonumber(policy.cycleDelay) or 0),
                role = (type(policy.role) == "string" and policy.role ~= "") and policy.role or nil,
            }





            for key, val in pairs(policy) do
                if opts.routinePolicy[key] == nil then
                    opts.routinePolicy[key] = val
                end
            end
        end
        return cell, opts
    end
    if type(value) == "string" and value ~= "" then
        return value, { allowInstant = true, graceDuration = ScheduleConfig.SCHEDULE_GRACE_DURATION }
    end
    return nil
end

local function mergeScheduleBlocks(result, patch)
    if type(patch) ~= "table" then return end
    for dayName, blocks in pairs(patch) do
        if type(blocks) == "table" then
            result[dayName] = result[dayName] or {}
            for timeBlock, cellName in pairs(blocks) do
                result[dayName][timeBlock] = copyTable(cellName)
            end
        end
    end
end

local function removeScheduleBlocks(result, remove)
    if type(remove) ~= "table" then return end
    for dayName, blocks in pairs(remove) do
        if type(blocks) == "table" and type(result[dayName]) == "table" then
            for _, timeBlock in ipairs(blocks) do
                result[dayName][timeBlock] = nil
            end
        end
    end
end


local function applyScheduleOverride(result, override)
    if type(override) ~= "table" then return result end
    local mode = string.lower(tostring(override.mode or "patch"))
    local replacement = override.schedule or override.Schedule or override.pool or override.entries
    if mode == "replace" then
        return copyTable(replacement or override.patch or {})
    end
    if mode == "add" then
        mergeScheduleBlocks(result, override.add or replacement or override.patch)
    elseif mode == "remove" then
        removeScheduleBlocks(result, override.remove)
    else
        mergeScheduleBlocks(result, override.patch or replacement)
        mergeScheduleBlocks(result, override.add)
        removeScheduleBlocks(result, override.remove)
    end
    return result
end



local parseExteriorAnchorId
local parseExteriorKey

local function deriveBaseExteriorFromProfile(npcProfile, recordId)
    if type(npcProfile) ~= "table" then return nil end
    if npcProfile.baseExterior then return tostring(npcProfile.baseExterior) end
    if npcProfile.BaseExterior then return tostring(npcProfile.BaseExterior) end

    local default = npcProfile.nativePositions and npcProfile.nativePositions.default
    if default and default.cell then
        local ext = parseExteriorKey(default.cell)
        if ext then return ext end
    end

    if type(npcProfile.exteriorAnchors) == "table" then
        for _, anchor in pairs(npcProfile.exteriorAnchors) do
            if anchor and anchor.cell then
                local ext = parseExteriorKey(anchor.cell)
                if ext then return ext end
            end
        end
    end

    local sched = npcProfile.schedule
    if type(sched) == "table" then
        local patch = sched.patch or sched.schedule or sched.entries or sched.pool or {}
        for _, blocks in pairs(patch) do
            if type(blocks) == "table" then
                for _, rawEntry in pairs(blocks) do
                    local cellName = parseScheduleEntry(rawEntry)
                    if cellName then
                        local anchorId = parseExteriorAnchorId(cellName)
                    if anchorId then
                        local anchor = ProfileResolver.getExteriorAnchor({ actorRecordId = recordId or "" }, anchorId)
                        if anchor and anchor.cell then
                            local ext = parseExteriorKey(anchor.cell)
                            if ext then return ext end
                        end
                        else
                            local ext = parseExteriorKey(cellName)
                            if ext then return ext end
                        end
                    end
                end
            end
        end
    end

    return nil
end






local function applyScheduleDefault(scheduleTable, defaultSpec)
    if type(scheduleTable) ~= "table" or type(defaultSpec) ~= "table" then return end
    local cellName = tostring(defaultSpec.cell or defaultSpec.destinationCell or "")
    if cellName == "" then return end
    local entry = { cell = cellName, isDefault = true, tag = defaultSpec.tag }
    if defaultSpec.anchor ~= nil then entry.anchor = defaultSpec.anchor end
    if defaultSpec.allowInstant ~= nil then entry.allowInstant = defaultSpec.allowInstant end
    if defaultSpec.graceDuration ~= nil then entry.graceDuration = defaultSpec.graceDuration end
    if defaultSpec.exitHold ~= nil then entry.exitHold = defaultSpec.exitHold end
    if defaultSpec.travelDuration ~= nil then entry.travelDuration = defaultSpec.travelDuration end
    for dayIndex = 0, 6 do
        local dayName = getDayName(dayIndex)
        if dayName then
            local day = scheduleTable[dayName]
            if type(day) ~= "table" then
                day = {}
                scheduleTable[dayName] = day
            end
            if day["0-24"] == nil then
                day["0-24"] = entry
            end
        end
    end
end


local function windowStart(hours)
    local from = string.match(tostring(hours), "^(%d+:?%d*)%s*%-%s*%d+:?%d*$")
    if not from then return nil end
    return string.find(from, ":") and from or from .. ":00"
end





local function profileHoursSchedule(npcProfile)
    local cellEntries = npcProfile.cellEntries
    if type(cellEntries) ~= "table" then return nil end
    local blocks, defaultCell, postCell = {}, nil, nil
    for cellName, entries in pairs(cellEntries) do
        if type(entries) == "table" and not string.find(string.lower(tostring(cellName)), "^exterior") then
            for _, entry in ipairs(entries) do
                local when, systems = entry.when, entry.systems
                local sleep = type(systems) == "table" and systems.sleep
                local onlyHours = type(when) == "table" and type(when.hours) == "table" and next(when, next(when)) == nil
                if onlyHours and type(entry.post) == "table" and (postCell == nil or cellName < postCell) then
                    postCell = cellName
                end
                if onlyHours and type(sleep) == "table" and sleep.enabled == true then
                    for _, hours in ipairs(when.hours) do
                        local from = windowStart(hours)
                        if from then
                            blocks[string.gsub(tostring(hours), "%s", "")] = {
                                cell = cellName, tag = "Sleep",
                                segments = { { at = from, ["do"] = { sleep = true } } },
                            }
                            defaultCell = defaultCell or cellName
                        end
                    end
                end
            end
        end
    end
    defaultCell = defaultCell or postCell
    if not defaultCell then return nil end



    for _, entry in ipairs(cellEntries[defaultCell] or {}) do
        local when, systems = entry.when, entry.systems
        local sit = type(systems) == "table" and systems.sit
        local onlyHours = type(when) == "table" and type(when.hours) == "table" and next(when, next(when)) == nil
        local post = type(entry.post) == "table" and entry.post
            or (type(sit) == "table" and sit.enabled == false and {}) or nil
        if onlyHours and post then
            for _, hours in ipairs(when.hours) do
                local from = windowStart(hours)
                local key = string.gsub(tostring(hours), "%s", "")
                if from and not blocks[key] then
                    blocks[key] = {
                        cell = defaultCell, tag = "Post",
                        segments = { { at = from, ["do"] = { free = true },
                            where = { native = true, static = post.static == true or nil } } },
                    }
                end
            end
        end
    end

    local week = {}
    for dayIndex = 0, 6 do week[getDayName(dayIndex)] = blocks end
    return { default = { cell = defaultCell }, schedule = week }
end


injectProfileOnlySchedules = function(recordIds)
    if not scheduleData then return end
    local loader = ProfileDataLoader
    if not loader then return end
    local t = FrameTiming.mark()
    loader.ensureLoaded()
    FrameTiming.part("schedule.profiles", t)
    local npcs = loader.getNpcs()
    if type(npcs) ~= "table" then return end
    local wanted = npcs
    if recordIds then
        wanted = {}
        for _, recordId in ipairs(recordIds) do wanted[recordId] = npcs[recordId] end
    end
    for recordId, npcProfile in pairs(wanted) do

        local vacant = npcProfile and npcProfile.made and recordId == npcProfile._key
        local authored = npcProfile and not vacant and not scheduleData[recordId] and not Blacklist.isDeclaredCompanion(recordId)
            and (npcProfile.schedule or profileHoursSchedule(npcProfile))
        if authored then
            local base = deriveBaseExteriorFromProfile(npcProfile, recordId)
            local scheduleTable = npcProfile.schedule and applyScheduleOverride({}, authored) or authored.schedule
            if type(authored) == "table" then


                local defaultSpec = authored.default
                if type(defaultSpec) ~= "table" and type(base) == "string" and base ~= "" then
                    defaultSpec = { cell = base }
                end
                applyScheduleDefault(scheduleTable, defaultSpec)
            end
            local entry = {
                Name = npcProfile.displayName or recordId,
                BaseExterior = base,
                ProfileOnly = true,
                homeCell = npcProfile.homeCell or npcProfile.home,
                Schedule = scheduleTable,
            }
            scheduleData[recordId] = entry
            if ScheduleConfig.DEBUG_MODE then
                print(string.format("[JSONScheduleManager] Injected profile-only schedule for %s baseExterior=%s",
                    recordId, tostring(base)))
            end
        end
    end
end

local function applyProfileOverrideToEntry(entry, override, homeCell)
    local effective = {}
    local replace = override and string.lower(tostring(override.mode)) == "replace"
    for k, v in pairs(entry) do
        if k == "Schedule" and entry.ProfileOnly and not override then
            effective.Schedule = v
        elseif k ~= "Schedule" or not replace then
            effective[k] = copyTable(v)
        end
    end
    if homeCell then effective.homeCell = homeCell end
    if override then
        effective.Schedule = applyScheduleOverride(effective.Schedule or {}, override)


        local defaultSpec = override.default
        if type(defaultSpec) ~= "table"
            and type(entry.BaseExterior) == "string" and entry.BaseExterior ~= "" then
            defaultSpec = { cell = entry.BaseExterior }
        end
        applyScheduleDefault(effective.Schedule, defaultSpec)
    end
    return effective
end



local validationEpoch = 0
local function currentTimeKey()
    return tostring(TimeService.getDayIndex()) .. ":" .. tostring(math.floor(TimeService.getHour() * 4) % 96)
        .. "#" .. tostring(validationEpoch)
end

local function resolveScheduleSource(recordId)

    if not ProfileDataLoader.getNpcs()[recordId] then return nil, nil end
    local policy = ProfileResolver.resolve({ actorRecordId = recordId, subsystem = "schedule" })
    return policy.schedule, policy.homeCell
end




local function setsScheduleSource(list)
    for _, block in ipairs(list or {}) do
        if type(block) == "table" and (block.schedule ~= nil or block.homeCell ~= nil) then return true end
    end
    return false
end

local function scheduleSourceVaries(npcProfile)
    if type(npcProfile) ~= "table" then return false end
    if setsScheduleSource(npcProfile.entries) then return true end
    for _, gate in ipairs(npcProfile.questConditions or {}) do
        if type(gate) == "table" and setsScheduleSource(gate.entries) then return true end
    end
    return false
end


local function build(entry, override, homeCell, revisions)
    local stage = FrameTiming.mark()
    local effective = applyProfileOverrideToEntry(entry, override, homeCell)
    stage = FrameTiming.part("effective.override", stage)
    local compiled = compileScheduleEntry(effective, revisions)
    FrameTiming.part("effective.compile", stage)
    return { entry = entry, homeCell = homeCell, effective = effective, compiled = compiled }
end



local function variantEntry(key, npcProfile, entry, override, homeCell, revisions)
    local own = builtVariants[key]
    if not own then
        own = {}
        builtVariants[key] = own
        for _, block in pairs(npcProfile.scheduleVariants) do
            local home = block.homeCell or homeCell
            if block.schedule then own[block.schedule] = build(entry, block.schedule, home, revisions) end
        end
    end
    local built = own[override]
    if not (built and built.entry == entry and built.homeCell == homeCell) then
        built = build(entry, override, homeCell, revisions)
        own[override] = built
    end
    return built
end






local function effectiveFor(key, entry, revisions)
    local cached = effectiveSchedules[key]
    local source = effectiveSources[key]
    local built = cached ~= nil and cached ~= ABSENT and source ~= nil
    if built and source.timeKey == effectiveTimeKey then return cached end
    local generation = ProfileDataLoader.getGeneration()
    if built and source.entry == entry and source.generation == generation and not source.varies then
        source.timeKey = effectiveTimeKey
        return cached
    end
    local stage = FrameTiming.mark()
    local override, homeCell = resolveScheduleSource(key)
    FrameTiming.part("effective.resolve", stage)
    if built and source.entry == entry and source.generation == generation
        and source.override == override and source.homeCell == homeCell then
        source.timeKey = effectiveTimeKey
        return cached
    end
    local npcProfile = ProfileDataLoader.getNpcs()[key]
    local places = override and npcProfile and npcProfile.scheduleVariants
    local made = places and variantEntry(key, npcProfile, entry, override, homeCell, revisions)
        or build(entry, override, homeCell, revisions)
    local effective, varies = made.effective, scheduleSourceVaries(npcProfile)
    effectiveSources[key] = { entry = entry, override = override, homeCell = homeCell, timeKey = effectiveTimeKey,
        generation = generation, varies = varies }
    askedHourly[key] = varies or nil
    effectiveSchedules[key], compiledSchedules[key] = effective, made.compiled or ABSENT
    return effective
end



local function ensureEffectiveTimeFresh()
    local key = currentTimeKey()
    if key == effectiveTimeKey then return end
    if effectiveTimeKey ~= nil then snapshotCache = nil end
    effectiveTimeKey = key
end

local function getEntry(recordId)
    ensureLoaded()
    ensureEffectiveTimeFresh()
    if not recordId then return nil end
    local key = string.lower(tostring(recordId))
    local cached = effectiveSchedules[key]
    local source = effectiveSources[key]
    if cached ~= nil and source and source.timeKey == effectiveTimeKey then
        if cached == ABSENT then return nil, nil end
        return cached, "effective"
    end

    local entry = scheduleData and scheduleData[key] or nil
    if not entry then
        entry = getGeneratedScheduleManager().getSchedule(key)
    end
    if not entry then
        effectiveSchedules[key], compiledSchedules[key] = ABSENT, ABSENT
        effectiveSources[key] = { timeKey = effectiveTimeKey }
        return nil, nil
    end
    return effectiveFor(key, entry), "effective"
end







function parseExteriorAnchorId(cellName)
    if not cellName then return nil end
    local anchorId = tostring(cellName):match("^ExteriorAnchor:%s*(.+)$")
    if not anchorId or anchorId == "" then return nil end
    return anchorId
end
local function isExteriorDestination(cellName)
    if not cellName then return false end

    if parseExteriorAnchorId(cellName) then return true end

    if cellName:find("Market:Exterior", 1, true) then return true end

    if cellName:match("^Exterior:%s*%-?%d+") then return true end
    return false
end

function parseExteriorKey(value)
    if not value then return nil end
    local xs, ys = tostring(value):match("Exterior:%s*(%-?%d+),%s*(%-?%d+)")
    if not xs or not ys then return nil end
    local gx, gy = tonumber(xs), tonumber(ys)
    if gx == nil or gy == nil then return nil end
    return string.format("Exterior: %d, %d", gx, gy)
end

local function normalizeExteriorKey(value)
    local key = parseExteriorKey(value)
    return key and string.lower(key) or nil
end

local function parseTimeBlock(timeBlock)
    if not timeBlock then return nil, nil end
    local first, last = tostring(timeBlock):match('^([%d:]+)%-([%d:]+)$')
    if not first then return nil, nil end
    local start, finish = TrackCompiler.minute(first), TrackCompiler.minute(last)
    if not start or not finish or start >= 1440 then return nil, nil end
    return start / 60, finish / 60
end

local function normalizeDestination(cellName)
    if not cellName then return nil end
    local anchorId = parseExteriorAnchorId(cellName)
    if anchorId then return "exterioranchor:" .. string.lower(tostring(anchorId)) end
    if isExteriorDestination(cellName) then return "__exterior__" end
    return string.lower(tostring(cellName))
end

local function blockEndsAtHour(startH, endH, hour)
    if not startH or not endH or startH == endH then return false end
    local normalizedEnd = endH == 24 and 0 or endH
    return normalizedEnd == hour
end

local function blockAgeAtHour(startH, hour)



    return (hour - startH) % 24
end

local function canBePreviousBlockOnDayOffset(dayOffset, startH, endH, currentStart)
    if not blockEndsAtHour(startH, endH, currentStart) then return false end
    if dayOffset ~= 0 then return true end



    if currentStart == 0 then return false end
    return true
end

local function copyAssignmentDetails(slot, hourInt)
    if not slot then return nil, nil, nil end
    local details = {
        timeBlock = slot.timeBlock,
        startHour = slot.startHour,
        endHour = slot.endHour,
        hourInt = math.floor(hourInt),
        quarterInt = math.floor(hourInt * 4),
        isContinuation = slot.isContinuation == true,
        exteriorAnchorId = slot.exteriorAnchorId,
        allowInstant = slot.allowInstant,
        graceDuration = slot.graceDuration,
        exitHold = slot.exitHold,
        travelDuration = slot.travelDuration,
        tag = slot.tag,
        routine = slot.routine,
        routinePolicy = slot.routinePolicy,
        track = slot.track,
        blockToken = tostring(slot.timeBlock) .. ":" .. tostring(slot.destIdentity),
    }
    details.isStartHour = (hourInt == slot.startHour and not details.isContinuation)
    return slot.cellName, slot.cellType, details
end

local function intervalEndAbsolute(interval, dayNumber)
    if not interval or not dayNumber then return nil end
    local startH, endH = interval.startHour, interval.endHour
    if not startH or not endH or startH == endH then return nil end
    if endH == 24 then
        return dayNumber * 24 + 24
    end
    if startH < endH then
        return dayNumber * 24 + endH
    end
    return (dayNumber + 1) * 24 + endH
end

local function sameDefaultStretch(slot, other)
    return other ~= nil and other.isDefault == true and other.destIdentity == slot.destIdentity
end

local function formatBlockHour(h)
    if h == math.floor(h) then return string.format("%d", h) end
    return string.format("%g", h)
end

local WEEK_QUARTERS = 96 * 7

local function slotAtWeekQuarter(days, w)
    local day = days[math.floor(w / 96) % 7]
    return day and day.quarterHours[w % 96]
end






buildDefaultStretches = function(days)
    local start = nil
    for w = 0, WEEK_QUARTERS - 1 do
        local slot = slotAtWeekQuarter(days, w)
        if not (slot and slot.isDefault and sameDefaultStretch(slot, slotAtWeekQuarter(days, (w - 1) % WEEK_QUARTERS))) then
            start = w
            break
        end
    end
    if not start then return end
    local runStart, runSlot = nil, nil
    local function close(endW)
        if not runSlot then return end
        local before = slotAtWeekQuarter(days, (runStart - 1) % WEEK_QUARTERS)
        local startHour, endHour = (runStart % 96) / 4, (endW % 96) / 4
        local timeBlock = formatBlockHour(startHour) .. "-" .. formatBlockHour(endHour)
        local stretch = {
            startW = runStart % WEEK_QUARTERS,
            length = endW - runStart,
            startHour = startHour,
            endHour = endHour,
            timeBlock = timeBlock,
            blockToken = timeBlock .. ":" .. tostring(runSlot.destIdentity),
            isContinuation = before ~= nil and before.destIdentity == runSlot.destIdentity,
        }
        local lastDay = nil
        for w = runStart, endW - 1 do
            local dayIndex = math.floor(w / 96) % 7
            if dayIndex ~= lastDay then
                lastDay = dayIndex
                local list = days[dayIndex].defaultStretches
                if not list then
                    list = {}
                    days[dayIndex].defaultStretches = list
                end
                list[#list + 1] = stretch
            end
        end
        runStart, runSlot = nil, nil
    end
    for w = start, start + WEEK_QUARTERS - 1 do
        local slot = slotAtWeekQuarter(days, w % WEEK_QUARTERS)
        if not (runSlot and sameDefaultStretch(runSlot, slot)) then
            close(w)
            if slot and slot.isDefault then runStart, runSlot = w, slot end
        end
    end
    close(start + WEEK_QUARTERS)
end

local function stretchAt(compiled, dayIndex, quarter)
    local d = (dayIndex or 0) % 7
    local list = compiled.days[d] and compiled.days[d].defaultStretches
    if not list then return nil end
    local w = d * 96 + quarter
    for i = 1, #list do
        local stretch = list[i]
        if (w - stretch.startW) % WEEK_QUARTERS < stretch.length then return stretch end
    end
    return nil
end

local function lastEndedInteriorInWindow(compiled, endpointDayIndex, endpointAbs, startAbs)
    if not compiled or not compiled.days or not endpointAbs or not startAbs then return nil end
    local endpointDayNumber = math.floor(endpointAbs / 24)
    local best = nil




    for dayOffset = -8, 0 do
        local dayIndex = (endpointDayIndex + dayOffset) % 7
        local day = compiled.days[dayIndex]
        local dayNumber = endpointDayNumber + dayOffset
        if day then
            for _, interval in ipairs(day.intervals or {}) do

                if interval.cellType == "interior" and not interval.isDefault then
                    local endAbs = intervalEndAbsolute(interval, dayNumber)
                    if endAbs and endAbs > startAbs + ENDPOINT_EPSILON_HOURS
                        and endAbs <= endpointAbs + ENDPOINT_EPSILON_HOURS
                        and (not best or endAbs > best.endAbs) then
                        best = {
                            cellName = interval.cellName,
                            timeBlock = interval.timeBlock,
                            startHour = interval.startHour,
                            endHour = interval.endHour,
                            allowInstant = interval.allowInstant,
                            graceDuration = interval.graceDuration,
                            exitHold = interval.exitHold,
                            travelDuration = interval.travelDuration,
                            endAbs = endAbs,
                        }
                    end
                end
            end
        end
    end



    local endpointQuarter = math.floor(endpointAbs * 4 + ENDPOINT_EPSILON_HOURS * 4)
    local function slotAt(q)
        local day = compiled.days[(endpointDayIndex + math.floor(q / 96) - endpointDayNumber) % 7]
        return day and day.quarterHours[q % 96]
    end
    for q = endpointQuarter, endpointQuarter - 96 * 8, -1 do
        local endAbs = q / 4
        if endAbs <= startAbs + ENDPOINT_EPSILON_HOURS or (best and endAbs <= best.endAbs) then break end
        local prev = slotAt(q - 1)
        if prev and prev.isDefault and prev.cellType == "interior" and not sameDefaultStretch(prev, slotAt(q)) then
            local first = q - 1
            while first > q - 96 * 7 and sameDefaultStretch(prev, slotAt(first - 1)) do first = first - 1 end
            best = {
                cellName = prev.cellName,
                timeBlock = prev.timeBlock,
                startHour = (first / 4) % 24,
                endHour = endAbs % 24,
                allowInstant = prev.allowInstant,
                graceDuration = prev.graceDuration,
                exitHold = prev.exitHold,
                travelDuration = prev.travelDuration,
                endAbs = endAbs,
            }
            break
        end
    end

    if not best then return nil end
    return {
        cellName = best.cellName,
        timeBlock = best.timeBlock,
        startHour = best.startHour,
        endHour = best.endHour,
        allowInstant = best.allowInstant,
        graceDuration = best.graceDuration,
        exitHold = best.exitHold,
        travelDuration = best.travelDuration,
        endAbs = best.endAbs,
        isEndpointBoundary = math.abs(best.endAbs - endpointAbs) <= ENDPOINT_EPSILON_HOURS,
    }
end

local function intervalIsContinuation(days, dayIndex, startHour, destIdentity)
    if startHour == nil or not destIdentity then return false end
    for _, dayOffset in ipairs({ 0, -1 }) do
        local day = days[((dayIndex or 0) + dayOffset) % 7]
        if day then
            for _, prev in ipairs(day.intervals or {}) do
                if canBePreviousBlockOnDayOffset(dayOffset, prev.startHour, prev.endHour, startHour)
                    and prev.destIdentity == destIdentity then
                    return true
                end
            end
        end
    end
    return false
end

local function sameValue(a, b)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k, v in pairs(a) do
        if not sameValue(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end



local function trackRevision(track, timeBlock, revisions)
    local prior = revisions and revisions[timeBlock]
    if prior and sameValue(prior.content, track) then return prior.revision end
    local revision = require('scripts.ProceduralChatter.Spatial.SpatialIdentity').hashValue(track)
    if revisions then
        local content = {}
        for key, value in pairs(track) do content[key] = value end
        revisions[timeBlock] = { content = content, revision = revision }
    end
    return revision
end



local function compileBlock(timeBlock, rawEntry, revisions)
    local startH, endH = parseTimeBlock(timeBlock)
    local cellName, entryOpts = parseScheduleEntry(rawEntry)
    if not (startH and endH and cellName and startH ~= endH) then return false end
    local segments = entryOpts.segments
    if not segments and entryOpts.routine then
        segments = {{ at = string.format('%d:%02d', math.floor(startH), (startH % 1) * 60),
            ['do'] = { perform = entryOpts.routine, role = entryOpts.routinePolicy.role } }}
    elseif not segments and entryOpts.seat then
        segments = {{ at = string.format('%d:%02d', math.floor(startH), (startH % 1) * 60),
            ['do'] = { free = true }, seat = entryOpts.seat }}
    end
    local track, trackError = TrackCompiler.compile(segments, startH, endH, entryOpts.resolveSubCell,
        entryOpts.graceDuration)
    if track then
        if entryOpts.routine then
            for _, segment in ipairs(track.segments) do
                if segment.kind == 'perform' and segment.ref == entryOpts.routine then
                    segment.routinePolicy = entryOpts.routinePolicy
                    break
                end
            end
        end
        local t = FrameTiming.mark()
        track.revision = trackRevision(track, timeBlock, revisions)
        FrameTiming.part("compile.hash", t)
    else
        PCLog.warn("[ScheduleTrack] rejected block=%s reason=%s", tostring(timeBlock), tostring(trackError))
    end
    return { startH = startH, endH = endH, cellName = cellName, opts = entryOpts, track = track,
        exterior = isExteriorDestination(cellName), anchorId = parseExteriorAnchorId(cellName),
        destIdentity = normalizeDestination(cellName) }
end



local function blockFor(memo, timeBlock, rawEntry, revisions)
    local seen = memo[timeBlock]
    if seen then
        for i = 1, #seen, 2 do
            if sameValue(seen[i], rawEntry) then return seen[i + 1] end
        end
    else
        seen = {}
        memo[timeBlock] = seen
    end
    local block = compileBlock(timeBlock, rawEntry, revisions)
    seen[#seen + 1] = rawEntry
    seen[#seen + 1] = block
    return block
end

local function claimQuarter(day, quarter, interval)
    local hour = quarter / 4
    local existing = day.quarterHours[quarter]



    local preferIncoming
    if not existing then
        preferIncoming = true
    elseif existing.isDefault and not interval.isDefault then
        preferIncoming = true
    elseif interval.isDefault and not existing.isDefault then
        preferIncoming = false
    elseif (interval.tag == "temple_service") ~= (existing.tag == "temple_service") then


        preferIncoming = interval.tag == "temple_service"
    else
        preferIncoming = blockAgeAtHour(interval.startHour, hour) < blockAgeAtHour(existing.startHour, hour)
    end
    if preferIncoming then day.quarterHours[quarter] = interval end
    return existing and 1 or 0
end

compileScheduleEntry = function(entry, revisions)
    if not entry or type(entry.Schedule) ~= "table" then
        return nil
    end

    local lastDay = 0
    for i = 1, 6 do
        if entry.Schedule[getDayName(i)] ~= entry.Schedule.Sunday then
            lastDay = 6
            break
        end
    end
    local days = {}
    for dayIndex = 0, lastDay do
        days[dayIndex] = { intervals = {}, hours = {}, quarterHours = {} }
    end

    local overlapCount = 0
    local memo = {}
    for dayIndex = 0, lastDay do
        local dayName = getDayName(dayIndex)
        local daySchedule = dayName and entry.Schedule[dayName] or nil
        local dayCompiled = days[dayIndex]
        if daySchedule then
            for timeBlock, rawEntry in pairs(daySchedule) do
                local block = blockFor(memo, timeBlock, rawEntry, revisions)
                if block then
                    local entryOpts = block.opts
                    local startH, endH = block.startH, block.endH
                    dayCompiled.intervals[#dayCompiled.intervals + 1] = {
                        timeBlock = timeBlock,
                        startHour = startH,
                        endHour = endH,
                        cellName = block.cellName,
                        cellType = block.exterior and "exterior" or "interior",
                        exteriorAnchorId = block.anchorId,
                        destIdentity = block.destIdentity,
                        allowInstant = entryOpts.allowInstant,
                        graceDuration = entryOpts.graceDuration,
                        exitHold = entryOpts.exitHold,
                        travelDuration = entryOpts.travelDuration,



                        isDefault = entryOpts.isDefault == true or (startH == 0 and endH == 24),
                        tag = entryOpts.tag,
                        routine = entryOpts.routine,
                        routinePolicy = entryOpts.routinePolicy,
                        track = block.track,
                        isContinuation = false,
                    }
                end
            end
        end
    end





    if lastDay == 0 then
        local first = days[0]
        for i = 1, 6 do
            days[i] = { intervals = first.intervals, hours = first.hours, quarterHours = first.quarterHours }
        end
    end
    for dayIndex = 0, lastDay do
        local day = days[dayIndex]
        for _, interval in ipairs(days[(dayIndex - 1) % 7].intervals) do
            local start, finish = interval.startHour, interval.endHour
            if finish < start then
                for quarter = 0, 95 do
                    if quarter / 4 >= finish then break end
                    overlapCount = overlapCount + claimQuarter(day, quarter, interval)
                end
            end
        end
        for _, interval in ipairs(day.intervals) do
            local start, finish = interval.startHour, interval.endHour
            for quarter = math.max(0, math.floor(start * 4)), 95 do
                local hour = quarter / 4
                if hour >= start then
                    if not (finish <= start or hour < finish) then break end
                    overlapCount = overlapCount + claimQuarter(day, quarter, interval)
                end
            end
        end
        for hour = 0, 23 do day.hours[hour] = day.quarterHours[hour * 4] end
    end

    if overlapCount > 0 and ScheduleConfig.DEBUG_MODE then
        print(string.format(
            "[JSONScheduleManager] schedule overlap latest-start count=%d",
            lastDay == 0 and overlapCount * 7 or overlapCount
        ))
    end


    for dayIndex = 0, lastDay do
        for _, interval in ipairs(days[dayIndex].intervals) do
            interval.isContinuation = intervalIsContinuation(
                days, dayIndex, interval.startHour, interval.destIdentity)
        end
    end

    local t = FrameTiming.mark()
    buildDefaultStretches(days)
    FrameTiming.part("compile.stretches", t)
    return { days = days }
end

local function ensureCompiled(recordId, entry)
    local key = string.lower(tostring(recordId or ""))
    local compiled = compiledSchedules[key]
    if compiled == ABSENT then return nil end
    if compiled ~= nil then return compiled end
    if not entry then return nil end
    compiled = compileScheduleEntry(entry)
    compiledSchedules[key] = compiled
    return compiled
end





local function applyDefaultStretch(compiled, dayIndex, quarter, slot, details)
    local stretch = stretchAt(compiled, dayIndex, quarter)
    if not stretch then return end
    details.startHour = stretch.startHour
    details.endHour = stretch.endHour
    details.timeBlock = stretch.timeBlock
    details.blockToken = stretch.blockToken
    details.isContinuation = stretch.isContinuation
    details.isStartHour = (quarter / 4 == details.startHour and not details.isContinuation)
end

assignmentFromCompiled = function(compiled, dayIndex, gameHour)
    if not compiled or not compiled.days then return nil, nil, nil end
    local day = compiled.days[(dayIndex or 0) % 7]
    if not day then return nil, nil, nil end
    local quarter = math.floor(gameHour * 4) % 96
    local slot = day.quarterHours[quarter]
    local cellName, cellType, details = copyAssignmentDetails(slot, quarter / 4)
    if details and slot.isDefault then
        applyDefaultStretch(compiled, dayIndex or 0, quarter, slot, details)
    end
    return cellName, cellType, details
end

lastEndedFromCompiled = function(compiled, dayIndex, gameHour, cellFilter)
    if not compiled or not compiled.days then return nil end
    local hourInt = math.floor(gameHour * 4) / 4 % 24
    local currentAbs = 24 + hourInt
    local loFilter = cellFilter and string.lower(tostring(cellFilter)) or nil
    if loFilter == "" then loFilter = nil end
    local best = nil

    for _, dayOffset in ipairs({ -1, 0 }) do
        local day = compiled.days[((dayIndex or 0) + dayOffset) % 7]
        if day then
            local dayBase = dayOffset < 0 and 0 or 24
            for _, interval in ipairs(day.intervals or {}) do


                if interval.cellType == "interior"
                    and not interval.isDefault
                    and interval.startHour
                    and interval.endHour
                    and interval.startHour ~= interval.endHour
                    and (loFilter == nil
                        or string.lower(tostring(interval.cellName or "")) == loFilter) then
                    local startH, endH = interval.startHour, interval.endHour
                    local endAbs = nil
                    if endH == 24 then
                        endAbs = dayBase + 24
                    elseif startH < endH then
                        endAbs = dayBase + endH
                    else
                        endAbs = dayBase + 24 + endH
                    end

                    if endAbs <= currentAbs
                        and (not best or endAbs > best.endAbs
                            or (endAbs == best.endAbs and dayOffset > best.dayOffset)) then
                        best = {
                            cellName = interval.cellName,
                            timeBlock = interval.timeBlock,
                            startHour = startH,
                            endHour = endH,
                            graceDuration = interval.graceDuration,
                            allowInstant = interval.allowInstant,
                            endAbs = endAbs,
                            dayOffset = dayOffset,
                        }
                    end
                end
            end
        end
    end



    local function slotAt(back)
        local q = math.floor(gameHour * 4) % 96 - back
        local d = (dayIndex or 0) + math.floor(q / 96)
        local day = compiled.days[d % 7]
        return day and day.quarterHours[q % 96]
    end
    for back = 0, 95 do
        local prev = slotAt(back + 1)
        local endAbs = currentAbs - back / 4
        if best and endAbs < best.endAbs then break end
        if prev and prev.isDefault and prev.cellType == "interior"
            and not sameDefaultStretch(prev, slotAt(back))
            and (loFilter == nil or string.lower(tostring(prev.cellName or "")) == loFilter) then
            local first = back + 1
            while first < 96 + back and sameDefaultStretch(prev, slotAt(first + 1)) do first = first + 1 end
            best = {
                cellName = prev.cellName,
                timeBlock = prev.timeBlock,
                startHour = (currentAbs - first / 4) % 24,
                endHour = endAbs % 24,
                graceDuration = prev.graceDuration,
                allowInstant = prev.allowInstant,
                endAbs = endAbs,
                dayOffset = 0,
            }
            break
        end
    end

    if not best then return nil end
    return {
        cellName = best.cellName,
        timeBlock = best.timeBlock,
        startHour = best.startHour,
        endHour = best.endHour,
        graceDuration = best.graceDuration,
        allowInstant = best.allowInstant,
        hourInt = hourInt,



        isFreshEndHour = (best.endAbs == currentAbs),
    }
end










function JSONScheduleManager.getHomeCell(recordId)
    local entry = getEntry(recordId)
    if type(entry) ~= "table" then return nil end
    return entry.homeCell or (entry.meta and entry.meta.homeOrShelter) or nil
end

function JSONScheduleManager.hasSchedule(recordId)
    ensureLoaded()
    if not recordId then return false end
    return getEntry(recordId) ~= nil
end




function JSONScheduleManager.fillsGaps(recordId)
    local entry = getEntry(recordId)
    if entry and entry.fillGaps == false then return false end
    local override = ProfileResolver.getScheduleOverride({
        actorRecordId = string.lower(tostring(recordId)), subsystem = "schedule" })
    return not (type(override) == "table" and override.fillGaps == false)
end


function JSONScheduleManager.isAuthored(recordId)
    ensureLoaded()
    if not recordId then return false end
    return scheduleData[string.lower(tostring(recordId))] ~= nil
end


function JSONScheduleManager.hasNightHome(recordId, targetCell)
    local entry = getEntry(recordId)
    local compiled = entry and ensureCompiled(recordId, entry)
    if not compiled then return false end
    for _, day in pairs(compiled.days) do
        for _, interval in ipairs(day.intervals) do
            if interval.cellType == 'interior' and string.lower(interval.cellName) ~= string.lower(targetCell or '') then
                for _, segment in ipairs(interval.track and interval.track.segments or {}) do
                    if segment.kind == 'sleep' then return true end
                end
                if interval.startHour >= 22 or interval.startHour == 0 then return true end
            end
        end
    end
    return false
end




function JSONScheduleManager.getScheduleCells(recordId)
    local entry = getEntry(recordId) or getGeneratedScheduleManager().getStoredSchedule(recordId)
    local out, seen = {}, {}
    local schedule = type(entry) == "table" and entry.Schedule or nil
    if type(schedule) == "table" then
        for _, dayBlocks in pairs(schedule) do
            if type(dayBlocks) == "table" then
                for _, dest in pairs(dayBlocks) do
                    local key = parseScheduleEntry(dest)
                    if key and key ~= "" and not key:match("^ExteriorAnchor:") and not seen[key] then
                        seen[key] = true
                        out[#out + 1] = key
                    end
                end
            end
        end
    end
    return out
end




















function JSONScheduleManager.parseExteriorAnchorId(cellName)
    return parseExteriorAnchorId(cellName)
end





getCurrentAssignmentFromEntry = function(entry, recordId, dayIndex, gameHour)
    if not entry or not entry.Schedule then return nil, nil, nil end
    local compiled = ensureCompiled(recordId, entry)
    return assignmentFromCompiled(compiled, dayIndex, gameHour)
end

function JSONScheduleManager.getCurrentAssignment(recordId, dayIndex, gameHour)
    ensureLoaded()
    if not recordId then return nil, nil end

    local entry = getEntry(recordId)
    if not entry then return nil, nil end
    return getCurrentAssignmentFromEntry(entry, recordId, dayIndex, gameHour)
end








function JSONScheduleManager.getLastEndedInteriorAssignment(recordId, dayIndex, gameHour)
    ensureLoaded()
    if not recordId then return nil end

    local entry = getEntry(recordId)
    if not entry or not entry.Schedule then return nil end
    local compiled = ensureCompiled(recordId, entry)
    return lastEndedFromCompiled(compiled, dayIndex, gameHour)
end



function JSONScheduleManager.getGapStartHour(recordId, dayIndex, gameHour)
    ensureLoaded()
    local entry = recordId and getEntry(recordId)
    local compiled = entry and entry.Schedule and ensureCompiled(recordId, entry)
    if not compiled or not compiled.days then return nil end
    local now = math.floor(gameHour * 4) % 96
    for back = 0, 95 do
        local quarter = now - back
        local day = compiled.days[((dayIndex or 0) + math.floor(quarter / 96)) % 7]
        if day and day.quarterHours[quarter % 96] then
            return back > 0 and (quarter + 1) % 96 / 4 or nil
        end
    end
    return nil
end






function JSONScheduleManager.getLastEndedInteriorAssignmentForCell(recordId, cellName, dayIndex, gameHour)
    ensureLoaded()
    if not recordId or not cellName or cellName == "" then return nil end

    local entry = getEntry(recordId)
    if not entry or not entry.Schedule then return nil end
    local compiled = ensureCompiled(recordId, entry)
    return lastEndedFromCompiled(compiled, dayIndex, gameHour, cellName)
end











function JSONScheduleManager.getWaitEndpointProjection(recordId, startGameTime, endGameTime, endDayIndex)
    ensureLoaded()
    if not recordId or tonumber(startGameTime) == nil or tonumber(endGameTime) == nil then
        return nil
    end
    local startAbs = tonumber(startGameTime) / 3600
    local endpointAbs = tonumber(endGameTime) / 3600
    if endpointAbs < startAbs then return nil end

    local entry = getEntry(recordId)
    if not entry or not entry.Schedule then return nil end
    local compiled = ensureCompiled(recordId, entry)
    local endpointHour = endpointAbs % 24
    local endpointDay = tonumber(endDayIndex)
    if endpointDay == nil then endpointDay = math.floor(endpointAbs / 24) % 7 end
    endpointDay = endpointDay % 7

    local cellName, cellType, details = assignmentFromCompiled(compiled, endpointDay, endpointHour)
    local lastEnded = lastEndedInteriorInWindow(compiled, endpointDay, endpointAbs, startAbs)
    local endpointMode
    if cellType == "interior" then

        local inWindow = details ~= nil and details.startHour ~= nil and (endpointHour - details.startHour) % 24
            < (tonumber(details.graceDuration) or ScheduleConfig.SCHEDULE_GRACE_DURATION)
        endpointMode = inWindow and "interior_start" or "interior_late"
    elseif lastEnded and lastEnded.isEndpointBoundary then
        endpointMode = "interior_end"
    elseif cellType == "exterior" then
        endpointMode = "exterior"
    else
        endpointMode = "exterior_gap"
    end

    return {
        cellName = cellName,
        cellType = cellType,
        details = details,
        endpointMode = endpointMode,
        startGameTime = tonumber(startGameTime),
        endGameTime = tonumber(endGameTime),
        startAbsHours = startAbs,
        endAbsHours = endpointAbs,
        lastEndedInterior = lastEnded,
        endpointIsInteriorStart = endpointMode == "interior_start",
        endpointIsInteriorLate = endpointMode == "interior_late",
        endpointIsInteriorEnd = endpointMode == "interior_end",
    }
end





function JSONScheduleManager.getBaseExteriorPos(recordId)
    ensureLoaded()
    if not recordId then return nil end
    local entry = getEntry(recordId)
    if not entry then return nil end
    local raw = entry.BaseExterior
    if not raw then return nil end

    local xs, ys = raw:match("Exterior:%s*(%-?%d+),%s*(%-?%d+)")
    if not xs or not ys then return nil end
    local gx = tonumber(xs)
    local gy = tonumber(ys)
    if not gx or not gy then return nil end
    local util = require("openmw.util")
    return util.vector3(gx * 8192 + 4096, gy * 8192 + 4096, 0)
end




function JSONScheduleManager.getBaseExterior(recordId)
    ensureLoaded()
    if not recordId then return nil end
    local entry = getEntry(recordId)
    return entry and entry.BaseExterior or nil
end

local function resolveExteriorTargetKey(recordId, entry, cellName, cellType, dayIndex, hour)
    local baseExteriorKey = normalizeExteriorKey(entry and entry.BaseExterior)
    if cellType == "interior" then
        return nil, baseExteriorKey
    end



    if cellType == "exterior" and cellName then
        local anchorId = parseExteriorAnchorId(cellName)
        if anchorId then
            local anchor = ProfileResolver.getExteriorAnchor(
                { actorRecordId = recordId or "", dayIndex = dayIndex, hour = hour }, anchorId)
            if anchor and anchor.cell then
                local resolved = normalizeExteriorKey(anchor.cell)
                if resolved then
                    return resolved, baseExteriorKey
                end
            end
            return baseExteriorKey, baseExteriorKey
        end
        local gridKey = normalizeExteriorKey(cellName)
        if gridKey then
            return gridKey, baseExteriorKey
        end

        return baseExteriorKey, baseExteriorKey
    end


    return baseExteriorKey, baseExteriorKey
end

local function lowerBucketKey(key)
    if not key or key == "" then return nil end
    return string.lower(tostring(key))
end

local function appendLower(map, loKey, recordId)
    if not loKey or not recordId then return end
    local bucket = map[loKey]
    if not bucket then
        bucket = {}
        map[loKey] = bucket
    end
    bucket[#bucket + 1] = recordId
end



local function assignmentShape(compiled, dayIndex, quarter)
    local day = compiled and compiled.days and compiled.days[dayIndex % 7]
    local slot = day and day.quarterHours[quarter]
    if not slot then return nil, nil, false end
    local stretch = slot.isDefault and stretchAt(compiled, dayIndex, quarter) or nil
    local startHour = stretch and stretch.startHour or slot.startHour
    local continuation
    if stretch then continuation = stretch.isContinuation else continuation = slot.isContinuation == true end
    return slot, stretch, (quarter / 4 == startHour) and not continuation
end

local function changes(key, weekQuarter)
    local was = changesAt[key]
    if was == weekQuarter then return end
    if was then changingIn[was][key] = nil end
    changesAt[key] = weekQuarter
    if not weekQuarter then return end
    changingIn[weekQuarter] = changingIn[weekQuarter] or {}
    changingIn[weekQuarter][key] = true
end


local function nextChange(compiled, dayIndex, quarter, slot, stretch, isStart)
    if not (compiled and compiled.days) then return nil end
    local now = dayIndex % 7 * 96 + quarter
    if isStart then return (now + 1) % WEEK_QUARTERS end
    local startHour = stretch and stretch.startHour or slot and slot.startHour
    for ahead = 1, WEEK_QUARTERS - 1 do
        local at = (now + ahead) % WEEK_QUARTERS
        local day, q = math.floor(at / 96), at % 96
        if compiled.days[day].quarterHours[q] ~= slot then return at end
        if slot and (q == 0 or q / 4 == startHour) then
            local _, otherStretch, starts = assignmentShape(compiled, day, q)
            if otherStretch ~= stretch or starts then return at end
        end
    end
    return nil
end



local function workOut(key, entry, effective, authored, previous, dayIndex, gameHour)
    local compiled = effective and effective.Schedule and ensureCompiled(key, effective) or nil
    local quarter = math.floor((tonumber(gameHour) or 0) * 4) % 96
    local slot, stretch, isStart = assignmentShape(compiled, dayIndex or 0, quarter)
    local profileOnly = entry.ProfileOnly == true

    local assignment = previous
    if not (assignment and assignment.entry == effective and assignment.profileOnly == profileOnly
            and assignment.authored == authored and assignment.slot == slot
            and assignment.stretch == stretch and assignment.isStart == isStart) then
        local cellName, cellType, details = getCurrentAssignmentFromEntry(
            effective, key, dayIndex, gameHour)
        local exteriorTargetKey, baseExteriorKey = resolveExteriorTargetKey(
            key, effective, cellName, cellType, dayIndex, gameHour)
        assignment = {
            profileOnly = profileOnly,


            authored = authored,
            entry = effective,
            hasSchedule = true,
            cellName = cellName,
            cellType = cellType,
            details = details,
            baseExteriorKey = baseExteriorKey,
            exteriorTargetKey = exteriorTargetKey,
            slot = slot,
            stretch = stretch,
            isStart = isStart,
            interiorBucket = cellType == "interior" and lowerBucketKey(cellName) or nil,
            exteriorBucket = lowerBucketKey(exteriorTargetKey),
            baseBucket = lowerBucketKey(baseExteriorKey),
        }
    end
    return assignment, nextChange(compiled, dayIndex or 0, quarter, slot, stretch, isStart)
end

local function assignmentFor(key, entry, authored, previous, dayIndex, gameHour, revisions)
    local stage = FrameTiming.mark()
    local effective = effectiveFor(key, entry, revisions)
    stage = FrameTiming.part("snapshot.effective", stage)
    local ready, assignment, following = ahead[key], nil, nil
    if ready and ready.effective == effective and ready.authored == authored
        and aheadOf == dayIndex % 7 * 96 + math.floor(gameHour * 4) % 96 then
        assignment, following = ready.assignment, ready.next
    else
        assignment, following = workOut(key, entry, effective, authored, previous, dayIndex, gameHour)
    end
    changes(key, following)
    FrameTiming.part("snapshot.assignment", stage)
    return assignment
end

local function shallowCopy(source)
    local out = {}
    for k, v in pairs(source) do out[k] = v end
    return out
end

local function moveBucket(map, from, to, recordId)
    if from then
        local kept = {}
        for _, id in ipairs(map[from]) do if id ~= recordId then kept[#kept + 1] = id end end
        map[from] = kept[1] and kept or nil
    end
    if to then
        local grown = {}
        for i, id in ipairs(map[to] or {}) do grown[i] = id end
        grown[#grown + 1] = recordId
        map[to] = grown
    end
end

local BUCKETS = { recordIdsByInteriorCell = "interiorBucket", recordIdsByExteriorTargetCell = "exteriorBucket",
    recordIdsByBaseExteriorCell = "baseBucket" }



local function patchedSnapshot(old, due, dayIndex, gameHour)
    local marked, revisions = dirtySnapshotRecords, {}
    dirtySnapshotRecords = {}
    local snapshot = nil
    local function changed(name)
        snapshot = snapshot or shallowCopy(old)
        if snapshot[name] == old[name] then snapshot[name] = shallowCopy(old[name]) end
        return snapshot[name]
    end
    local function look(key, was, kept)
        local entry = scheduleData[key]
        local authored = entry ~= nil
        entry = entry or getGeneratedScheduleManager().getSchedule(key)
        local now = entry and assignmentFor(key, entry, authored, kept, dayIndex, gameHour, revisions) or nil
        if not now then
            changes(key, nil)
            askedHourly[key] = nil
        end
        if now == was then return end
        changed("assignmentByRecordId")[key] = now
        for name, bucket in pairs(BUCKETS) do
            local from, to = was and was[bucket], now and now[bucket]
            if from ~= to then moveBucket(changed(name), from, to, key) end
        end
    end
    for key in pairs(marked) do look(key, old.assignmentByRecordId[key], nil) end
    for key in pairs(due) do
        local was = old.assignmentByRecordId[key]
        if not marked[key] then look(key, was, was) end
    end
    return snapshot or old
end


local function dueSince(from, weekQuarter)
    local steps = (weekQuarter - from) % WEEK_QUARTERS
    if steps > 96 then return nil end
    local due = shallowCopy(askedHourly)
    for step = 1, steps do
        for key in pairs(changingIn[(from + step) % WEEK_QUARTERS] or {}) do due[key] = true end
    end
    return due
end









function JSONScheduleManager.buildReconcileSnapshot(dayIndex, gameHour)
    ensureLoaded()
    ensureEffectiveTimeFresh()
    local hourInt = math.floor((tonumber(gameHour) or 0) * 4) / 4 % 24
    local started = FrameTiming.mark()
    if snapshotCache and snapshotCache.dayIndex == dayIndex and snapshotCache.hourInt == hourInt then
        if next(dirtySnapshotRecords) ~= nil then
            snapshotCache.snapshot = patchedSnapshot(snapshotCache.snapshot, {}, dayIndex, gameHour)
            lastSnapshot = snapshotCache.snapshot
            FrameTiming.part("snapshot.patch", started)
        end
        return snapshotCache.snapshot
    end
    local weekQuarter = (dayIndex or 0) % 7 * 96 + hourInt * 4
    local generation = ProfileDataLoader.getGeneration()
    local due = lastSnapshot and lastGeneration == generation and dueSince(lastWeekQuarter, weekQuarter)
    lastWeekQuarter, lastGeneration = weekQuarter, generation
    if due then
        lastSnapshot = patchedSnapshot(lastSnapshot, due, dayIndex, gameHour)
        snapshotCache = { dayIndex = dayIndex, hourInt = hourInt, snapshot = lastSnapshot }
        FrameTiming.part("schedule.snapshot", started)
        return lastSnapshot
    end
    changesAt, changingIn = {}, {}
    local assignmentByRecordId = {}
    local recordIdsByInteriorCell = {}
    local recordIdsByExteriorTargetCell = {}
    local recordIdsByBaseExteriorCell = {}
    local previous = lastSnapshot and lastSnapshot.assignmentByRecordId
    local revisions = {}

    local function emit(recordId, entry, authored)
        local key = string.lower(tostring(recordId or ""))
        if key == "" or assignmentByRecordId[key] then return end
        local assignment = assignmentFor(key, entry, authored,
            previous and not dirtySnapshotRecords[key] and previous[key] or nil, dayIndex, gameHour, revisions)
        assignmentByRecordId[key] = assignment
        appendLower(recordIdsByInteriorCell, assignment.interiorBucket, key)
        appendLower(recordIdsByExteriorTargetCell, assignment.exteriorBucket, key)
        appendLower(recordIdsByBaseExteriorCell, assignment.baseBucket, key)
    end


    for recordId, entry in pairs(scheduleData or {}) do
        emit(recordId, entry, true)
    end
    getGeneratedScheduleManager().forEachSchedule(function(recordId, schedule)
        emit(recordId, schedule, false)
    end)

    local snapshot = {
        assignmentByRecordId = assignmentByRecordId,
        recordIdsByInteriorCell = recordIdsByInteriorCell,
        recordIdsByExteriorTargetCell = recordIdsByExteriorTargetCell,
        recordIdsByBaseExteriorCell = recordIdsByBaseExteriorCell,
    }
    snapshotCache = { dayIndex = dayIndex, hourInt = hourInt, snapshot = snapshot }
    lastSnapshot = snapshot
    FrameTiming.part("schedule.snapshot", started)
    if next(dirtySnapshotRecords) ~= nil then dirtySnapshotRecords = {} end
    return snapshot
end



function JSONScheduleManager.prepareTurn(count)
    if not (lastSnapshot and snapshotCache) then return end
    local coming = (lastWeekQuarter + 1) % WEEK_QUARTERS
    if aheadOf ~= coming then
        ahead, aheadOf, aheadQueue = {}, coming, {}
        for key in pairs(changingIn[coming] or {}) do aheadQueue[#aheadQueue + 1] = key end
    end
    for _ = 1, math.min(count, #aheadQueue) do
        local key = table.remove(aheadQueue)
        local effective, authored = effectiveSchedules[key], scheduleData[key] ~= nil
        local entry = scheduleData[key] or getGeneratedScheduleManager().getSchedule(key)
        if entry and effective and effective ~= ABSENT then
            local assignment, following = workOut(key, entry, effective, authored, lastSnapshot.assignmentByRecordId[key],
                math.floor(coming / 96), coming % 96 / 4)
            ahead[key] = { effective = effective, authored = authored, assignment = assignment, next = following }
        end
    end
end



function JSONScheduleManager.revalidateEffectiveSchedules()
    validationEpoch = validationEpoch + 1
    snapshotCache = nil
    lastSnapshot = nil
end


function JSONScheduleManager.invalidateEffectiveSchedules(recordId)
    if recordId and tostring(recordId) ~= "" then
        local key = string.lower(tostring(recordId))
        effectiveSchedules[key] = nil
        compiledSchedules[key] = nil
        effectiveSources[key] = nil
        ahead[key] = nil
        dirtySnapshotRecords[key] = true
    else
        effectiveSchedules = {}
        compiledSchedules = {}
        effectiveSources = {}
        builtVariants, askedHourly = {}, {}
        ahead, aheadOf = {}, nil
        snapshotCache = nil
        lastSnapshot = nil
    end
end


function JSONScheduleManager.adoptProfiles(recordIds)
    ensureLoaded()
    injectProfileOnlySchedules(recordIds)
    for _, recordId in ipairs(recordIds) do JSONScheduleManager.invalidateEffectiveSchedules(recordId) end
end


function JSONScheduleManager.forgetProfiles(recordIds)
    ensureLoaded()
    for _, recordId in ipairs(recordIds) do
        scheduleData[recordId] = nil
        JSONScheduleManager.invalidateEffectiveSchedules(recordId)
    end
end

function JSONScheduleManager.invalidate()
    scheduleData = nil
    loaded = false
    builtVariants, askedHourly = {}, {}
    ahead, aheadOf = {}, nil
    effectiveSchedules = {}
    compiledSchedules = {}
    effectiveSources = {}
    snapshotCache = nil
    lastSnapshot = nil
    print("[JSONScheduleManager] Cache invalidated; will reload on next access")
end


function JSONScheduleManager.forEachEffectiveEntry(callback)
    ensureLoaded()
    local emitted = {}
    for recordId, entry in pairs(scheduleData or {}) do
        local key = string.lower(recordId)
        emitted[key] = true
        local override = ProfileResolver.getScheduleOverride({ actorRecordId = key, subsystem = "schedule" })
        callback(key, {
            name = entry.Name or key, city = entry.City,
            homeCell = entry.homeCell or JSONScheduleManager.getHomeCell(key),
            baseExterior = entry.BaseExterior,
            displayDefaultCell = override and override.displayDefaultCell,
            source = entry.ProfileOnly and "profile" or "baked",
        })
    end
    local generated = getGeneratedScheduleManager()
    generated.forEachSchedule(function(recordId)
        local key = string.lower(recordId)
        if emitted[key] then return end
        local info = generated.getEntryMeta(key) or {}
        info.source = "generated"
        info.name = info.name or key
        callback(key, info)
    end)
end


function JSONScheduleManager.getCompiledEntry(recordId)
    ensureLoaded()
    local entry = getEntry(recordId)
    return entry and ensureCompiled(recordId, entry) or nil
end

return JSONScheduleManager
