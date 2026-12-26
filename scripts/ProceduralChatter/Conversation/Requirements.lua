

local types = require("openmw.types")
local core = require("openmw.core")

local Context = require("scripts.ProceduralChatter.Shared.Context")
local world = Context.world
local playerSelf = Context.self
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local RegionResolver = require("scripts.ProceduralChatter.Shared.RegionResolver")

local Requirements = {}

function Requirements.getPlayerQuestStage(questId)
    if world then
        local player = world.players[1]
        if not player then return nil end
        local quests = types.Player.quests(player)
        local q = quests and quests[questId]
        return q and q.stage or 0
    end


    if not playerSelf then return nil end
    local quests = types.Player.quests(playerSelf)
    local q = quests and quests[questId]
    return q and q.stage or 0
end

function Requirements.check(actor, target, reqs, debugId, forceLog, silent)
    if not reqs then return true end

    local function logReq(msg)


        if silent then return end
        if forceLog then
            if debugId then
                print("[DEBUG] Checking " .. debugId .. ": " .. msg)
            else
                print(msg)
            end
        end
    end

    if not actor or not actor:isValid() then return false end
    local actorRecord = (reqs.race or reqs.gender or reqs.raceSexPairs or reqs.class or reqs.faction or reqs.offersAny
        or reqs.beast ~= nil) and types.NPC.record(actor) or nil

    if reqs.beast ~= nil then
        local race = actorRecord and types.NPC.races.records[actorRecord.race]
        if (race ~= nil and race.isBeast == true) ~= (reqs.beast == true) then return false end
    end

    if reqs.offersAny then
        local services = actorRecord and actorRecord.servicesOffered
        local wanted = type(reqs.offersAny) == "string" and { reqs.offersAny } or reqs.offersAny
        if type(wanted) ~= "table" then return false end
        local matched = false
        for _, service in ipairs(wanted) do
            if services and services[service] == true then
                matched = true
                break
            end
        end
        if not matched then return false end
    end


    if reqs.blacklist then
        local actorId = string.lower(actor.recordId or "")
        local blList = type(reqs.blacklist) == "table" and reqs.blacklist or { reqs.blacklist }
        for _, blEntry in ipairs(blList) do
            if actorId == string.lower(blEntry) then
                logReq( "Rejected (Blacklist): " .. tostring(actor.recordId))
                return false
            end
        end
    end



    if reqs.race then
        local reqRaces = type(reqs.race) == "table" and reqs.race or { reqs.race }
        local actorRace = string.lower(actorRecord.race)
        local hasPositive = false
        local matchedPositive = false

        for _, reqRace in ipairs(reqRaces) do
            local negate = false
            if reqRace:sub(1, 1) == "!" then
                negate = true
                reqRace = reqRace:sub(2)
            else
                hasPositive = true
            end

            local targetRace = string.lower(reqRace)
            local matches = (actorRace == targetRace)

            if negate then
                if matches then
                    logReq(
                        "Rejected (Race Negation Match): " ..
                        tostring(actorRecord.race) .. " is excluded by !" .. reqRace)
                    return false
                end
            else
                if matches then
                    matchedPositive = true
                end
            end
        end

        if hasPositive and not matchedPositive then
            logReq(
                "Rejected (Race Mismatch): " .. tostring(actorRecord.race) .. " vs " .. table.concat(reqRaces, ", "))
            return false
        end
    end


    local isMale = actorRecord and actorRecord.isMale
    if reqs.gender == "m" and not isMale then
        logReq( "Rejected (Gender Mismatch: Expected Male)")
        return false
    end
    if reqs.gender == "f" and isMale then
        logReq( "Rejected (Gender Mismatch: Expected Female)")
        return false
    end



    if reqs.raceSexPairs then
        local actorRace = string.lower(actorRecord.race)
        local matched = false
        for _, pair in ipairs(reqs.raceSexPairs) do
            local raceMatch = true
            local genderMatch = true
            if pair.race then
                raceMatch = (actorRace == string.lower(pair.race))
            end
            if pair.gender then
                if pair.gender == "m" then
                    genderMatch = isMale
                elseif pair.gender == "f" then
                    genderMatch = not isMale
                end
            end
            if raceMatch and genderMatch then
                matched = true
                break
            end
        end
        if not matched then
            logReq(
                "Rejected (Race/Sex Pair Mismatch): " .. tostring(actorRecord.race) .. " " .. (isMale and "m" or "f"))
            return false
        end
    end


    if reqs.class then

        local actorClass = string.lower(actorRecord.class):gsub("^%s*(.-)%s*$", "%1")

        local requiredClasses = type(reqs.class) == "table" and reqs.class or { reqs.class }
        local passed = false

        for _, rawReq in ipairs(requiredClasses) do

            local reqClass = string.lower(rawReq):gsub("^%s*(.-)%s*$", "%1")


            if reqClass == "commoner" then
                passed = true
                break



            elseif reqClass == "thief" then
                local fIds = types.NPC.getFactions(actor)
                if fIds then
                    for _, fid in ipairs(fIds) do
                        if string.lower(fid) == "thieves guild" then
                            local r = types.NPC.getFactionRank(actor, fid)
                            if r and r > 0 then
                                passed = true
                                break
                            end
                        end
                    end
                end
                if passed then break end
            elseif actorClass == reqClass then
                passed = true
                break
            end
        end

        if not passed then
            local reqStr = table.concat(requiredClasses, ", ")
            logReq(
                "Rejected (Class Mismatch): Actor='" .. actorClass .. "' vs Required='" .. reqStr .. "'")
            return false
        end
    end





    if reqs.faction then
        local factionList = reqs.faction
        local isArray = type(factionList) == "table"
        if not isArray then
            factionList = { factionList }
        end


        local actorFactionLookup = {}
        local factionIds = types.NPC.getFactions(actor)
        if factionIds then
            for _, fid in ipairs(factionIds) do
                actorFactionLookup[string.lower(fid)] = fid
            end
        end

        local hasPositive = false
        local matchedPositive = false

        for _, fEntry in ipairs(factionList) do
            local targetFaction = fEntry
            local invert = false
            if string.sub(targetFaction, 1, 1) == "!" then
                targetFaction = string.sub(targetFaction, 2)
                invert = true
            else
                hasPositive = true
            end

            local effectiveRank = nil
            local targetLower = string.lower(targetFaction)
            if actorFactionLookup[targetLower] ~= nil then
                effectiveRank = types.NPC.getFactionRank(actor, actorFactionLookup[targetLower])
            end

            if effectiveRank == nil then

                local name = string.lower(actorRecord.name)
                local id = string.lower(actor.recordId)
                if string.find(name, targetLower, 1, true) or string.find(id, targetLower, 1, true) then
                    effectiveRank = 0
                end
            end

            if invert then

                if effectiveRank ~= nil then
                    logReq( "Rejected (Faction Mismatch: Invert " .. targetFaction .. ")")
                    return false
                end
            else

                if effectiveRank ~= nil then
                    matchedPositive = true
                end
            end
        end


        if hasPositive and not matchedPositive then
            logReq( "Rejected (Faction Mismatch: none of required factions)")
            return false
        end
    end


    if reqs.location then
        local actorCell = actor.cell
        local cell = actorCell and (actorCell.name ~= "" and actorCell.name or actorCell.displayName) or ""
        cell = cell or ""
        local cellNorm = string.lower(cell):gsub("'", "-")
        local requiredLocs = type(reqs.location) == "table" and reqs.location or { reqs.location }
        local found = false

        for _, loc in ipairs(requiredLocs) do
            local locNorm = string.lower(loc):gsub("'", "-")
            if locNorm:find("%S") and string.find(cellNorm, locNorm, 1, true) then
                found = true; break
            end
        end

        if not found then
            logReq(
                "Rejected (Location Mismatch): User in '" ..
                cell .. "', Needed '" .. table.concat(requiredLocs, ",") .. "'")
            return false
        end
    end


    if reqs.region then
        local requiredRegions = type(reqs.region) == "table" and reqs.region or { reqs.region }
        local hasPositive = false
        local matchedPositive = false

        for _, reg in ipairs(requiredRegions) do
            local targetRegion = reg
            local invert = false
            if string.sub(targetRegion, 1, 1) == "!" then
                targetRegion = string.sub(targetRegion, 2)
                invert = true
            else
                hasPositive = true
            end

            local matches = RegionResolver.matches(actor, targetRegion)
            if invert then
                if matches then
                    logReq( "Rejected (Region Negation Match): " .. targetRegion)
                    return false
                end
            else
                if matches then
                    matchedPositive = true
                end
            end
        end

        if hasPositive and not matchedPositive then
            local specificRegion, province = RegionResolver.getActorRegionInfo(actor)
            logReq(
                "Rejected (Region Mismatch): Actor region='" ..
                tostring(specificRegion) ..
                "', province='" .. tostring(province) .. "', Needed '" .. table.concat(requiredRegions, ",") .. "'")
            return false
        end
    end


    if reqs.weather then
        local weatherRecord = core.weather.getCurrent(actor.cell)

        if not weatherRecord then

            logReq( "Rejected (Weather: no weather data, likely interior)")
            return false
        end

        local required = string.lower(reqs.weather)
        local current  = string.lower(weatherRecord.recordId)
        if current ~= required then
            logReq( "Rejected (Weather: current='" .. current .. "', required='" .. required .. "')")
            return false
        end
    end


    if reqs.time then
        local hour = TimeService.getHour()
        local minH = reqs.time.min
        local maxH = reqs.time.max
        local inside = hour >= minH and hour < maxH
        if minH > maxH then inside = hour >= minH or hour < maxH end
        if not inside then
            logReq(
                string.format("Rejected (Time: hour=%.1f, required=[%s,%s))", hour, tostring(minH), tostring(maxH)))
            return false
        end
    end


    if reqs.target then
        if not target then
            logReq( "Rejected (Target Req but no Target)")
            return false
        end
        if not Requirements.check(target, nil, reqs.target, debugId, forceLog, silent) then
            logReq( "Rejected (Target Condition Failed)")
            return false
        end
    end

    if reqs.initiator then
        if not Requirements.check(actor, target, reqs.initiator, debugId, forceLog, silent) then
            logReq( "Rejected (Initiator Condition Failed)")
            return false
        end
    end


    if reqs.quest then
        local questList = reqs.quest

        if type(questList) == "table" and questList.id then
            questList = { questList }
        end
        for _, qreq in ipairs(questList) do
            local stage = Requirements.getPlayerQuestStage(qreq.id)
            if stage == nil then
                logReq( string.format("Rejected (Quest '%s' not found)", qreq.id))
                return false
            end
            if qreq.min and stage < qreq.min then
                logReq(
                    string.format("Rejected (Quest '%s' stage=%d, required >= %d)", qreq.id, stage, qreq.min))
                return false
            end
            if qreq.max and stage > qreq.max then
                logReq(
                    string.format("Rejected (Quest '%s' stage=%d, required <= %d)", qreq.id, stage, qreq.max))
                return false
            end
        end
    end

    return true
end

return Requirements
