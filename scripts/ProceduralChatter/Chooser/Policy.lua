



local ActivityNpcUtils = require("scripts.ProceduralChatter.Shared.ActivityNpcUtils")
local SequenceManager = require("scripts.ProceduralChatter.Managers.SequenceManager")
local ChooserConfig = require("scripts.ProceduralChatter.Data.Config.ChooserConfig")
local UrgeConfig = require("scripts.ProceduralChatter.Data.Config.UrgeConfig")
local Urges = require("scripts.ProceduralChatter.Chooser.Urges")
local Recent = require("scripts.ProceduralChatter.Chooser.Recent")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")

local Policy = {}

local MAX_OPTIONS = 3

local SEATED_STAND_UP_WEIGHT = 0.3

local function drawWeight(option, context)
    local entry = option.entry
    local weight = option.weight
    if context.isSitting and ActivityNpcUtils.normalizePosture(entry.posture) == "stand"
        and not (entry.sequenceRef and SequenceManager.definitionReclaimsSeat(entry.sequenceRef)) then
        weight = weight * SEATED_STAND_UP_WEIGHT
    end
    return weight
end


local function drawInOrder(options, drawWeights, random, limit)
    local remaining = {}
    for i, option in ipairs(options) do remaining[i] = option end
    local ordered = {}
    while #ordered < limit and #remaining > 0 do
        local totalWeight = 0
        for _, w in ipairs(drawWeights) do totalWeight = totalWeight + w end
        local r = random() * totalWeight
        local idx = #remaining
        for i, w in ipairs(drawWeights) do
            r = r - w
            if r <= 0 then
                idx = i
                break
            end
        end
        table.remove(drawWeights, idx)
        ordered[#ordered + 1] = table.remove(remaining, idx)
    end
    return ordered
end

local function weights(_npc, options, context, random)
    local drawWeights = {}
    for i, option in ipairs(options) do drawWeights[i] = drawWeight(option, context) end
    return drawInOrder(options, drawWeights, random, MAX_OPTIONS)
end





local function startsInPlace(option, context)
    local entry = option.entry
    local posture = ActivityNpcUtils.normalizePosture(entry.posture)
    local ref = entry.sequenceRef
    if ref and SequenceManager.definitionIsFiller(ref) then return false end
    local form = option.forms and option.forms[1]
    if form and (form.needsMove or form.seat or form.lean and not form.lean.adopt) then return false end

    if context.isLeaning and not (form and form.lean) then return false end
    if form and form.definitionId then ref = form.definitionId end
    if ref and SequenceManager.definitionLeadsWithWalk(ref) then return false end
    if not context.isSitting then return posture ~= "sit" end
    if posture == "stand" then return false end
    return posture == "sit" or ref == nil or SequenceManager.definitionAllowsSeated(ref)
end













local function weighUrges(npc, options, context, random)
    local goals, goalWeights, marks = {}, {}, {}

    local levels = {}
    local function level(name)
        local value = levels[name]
        if value == nil then
            value = Urges.level(npc.id, name)
            levels[name] = value
        end
        return value
    end
    for _, option in ipairs(options) do
        local entry = option.entry
        local mark = ""
        local met, shares = Urges.forEntry(entry)
        local goal, weight = "pastime", nil
        if #met == 0 then
            weight = drawWeight(option, context)
        else
            local top = -1
            for _, name in ipairs(met) do
                local value = level(name) * (shares[name] or 1)
                if value > top then top, goal = value, name end
            end
            weight = option.weight * (UrgeConfig.FLOOR + UrgeConfig.GAIN * top)
        end
        weight = weight * Recent.factor(npc.id, entry)
        if startsInPlace(option, context) then
            weight = weight * ChooserConfig.POSE_BONUS
            mark = mark .. "P"
        end
        if Recent.sharesTag(npc.id, entry) then
            weight = weight * ChooserConfig.TAG_BONUS
            mark = mark .. "T"
        end
        local ways = goals[goal]
        if not ways then
            ways = {}
            goals[goal] = ways
        end
        ways[#ways + 1] = { option = option, weight = weight, goal = goal }
        goalWeights[goal] = (goalWeights[goal] or 0) + weight
        marks[#marks + 1] = entry.id .. ":" .. mark
    end
    local company = level("company")
    local wantsCompany = (context.othersFree or 0) > 0 and company or 0
    goalWeights.rest = UrgeConfig.REST_BASE + UrgeConfig.REST_GAIN * wantsCompany
    if PCLog.isEnabled(ScheduleConfig.LOG_LEVEL_DEBUG or 4) then
        local parts = {}
        for name, weight in pairs(goalWeights) do
            parts[#parts + 1] = string.format("%s=%.2f", name, weight)
        end
        table.sort(parts)
        PCLog.debug("[Chooser] order npc=%s sitting=%s leaning=%s company=%.2f others=%d ended=%s goals %s ways %s",
            tostring(npc.recordId), tostring(context.isSitting == true), tostring(context.isLeaning == true), company,
            context.othersFree or 0, context.ended and "task" or "no",
            table.concat(parts, " "), table.concat(marks, " "))
    end
    return {
        goals = goals,
        goalWeights = goalWeights,

        tries = UrgeConfig.MAX_OPTIONS,
        restSeconds = UrgeConfig.REST_MIN_SECONDS + UrgeConfig.REST_SPAN_SECONDS * company * random(),
    }
end


local function weighWeights(_npc, options, context)
    local ways, total = {}, 0
    for i, option in ipairs(options) do
        ways[i] = { option = option, weight = drawWeight(option, context), goal = "pastime" }
        total = total + ways[i].weight
    end
    return { goals = { pastime = ways }, goalWeights = { pastime = total, rest = 0 }, tries = MAX_OPTIONS,
        restSeconds = UrgeConfig.REST_MIN_SECONDS }
end

Policy.policies = {
    weights = weights,
}



function Policy.order(npc, options, context, random)
    return weights(npc, options, context, random or math.random)
end


function Policy.weigh(npc, options, context, random)
    if ChooserConfig.POLICY == "weights" then return weighWeights(npc, options, context) end
    return weighUrges(npc, options, context, random or math.random)
end




function Policy.rankRole(entry)
    if ChooserConfig.POLICY ~= "urges" or entry.meetsAll ~= true then return nil end
    local met = Urges.forEntry(entry)
    if #met == 0 then return nil end
    return function(_roleId, actor)
        return Urges.topLevel(actor.id, met)
    end
end

return Policy
