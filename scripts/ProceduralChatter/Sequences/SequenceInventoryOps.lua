









local types = require('openmw.types')
local world = require('openmw.world')
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local Ledger = require("scripts.ProceduralChatter.Sequences.SequenceInventoryLedger")

local Ops = {}

local function actorOf(npcId)
    if not npcId then return nil end
    return world.getObjectByFormId("FormId:" .. tostring(npcId))
end

local function inventoryOf(actor)
    return types.Actor.inventory(actor)
end

local function countOf(actor, recordId)
    if not actor then return 0 end
    return tonumber(inventoryOf(actor):countOf(recordId)) or 0
end



function Ops.resolveRecordId(def, step, run)
    if step.recordId then return step.recordId end
    local poolId = step.pool
    if not poolId then return nil end
    local spec = def.itemPools and def.itemPools[poolId]
    if type(spec) ~= "table" or type(spec.records) ~= "table" or #spec.records == 0 then
        return nil, "pool_invalid:" .. tostring(poolId)
    end
    local pickKey = "pool:" .. tostring(step.id)
    run.choices = run.choices or {}
    if run.choices[pickKey] then return run.choices[pickKey], nil, false end
    local total = 0
    for i = 1, #spec.records do
        total = total + (tonumber(spec.weights and spec.weights[i]) or 1)
    end
    local roll = math.random() * total
    local acc = 0
    local picked = spec.records[1]
    for i = 1, #spec.records do
        acc = acc + (tonumber(spec.weights and spec.weights[i]) or 1)
        if roll <= acc then
            picked = spec.records[i]
            break
        end
    end
    run.choices[pickKey] = picked
    return picked, nil, true
end

local function initialState(run)
    return run.pendingInventory
end


function Ops.parkUnknown(run, reason)
    local pending = initialState(run)
    if not pending then return end
    Ledger.setState(pending.key, "commit_unknown", {
        runId = run.runId, actionId = pending.actionId, recordId = pending.recordId,
        count = pending.count, reason = reason or "unverified",
    })
    run.pendingInventory = nil
end





function Ops.apply(run, def, step, participants)



    local policy = def.inventoryPolicy or "disabled"
    if policy == "disabled" then
        return "skipped", nil, false
    end
    local recordId, resolveErr, choicesChanged = Ops.resolveRecordId(def, step, run)
    if not recordId then
        return "failed", resolveErr or "record_unresolved", choicesChanged == true
    end
    local count = tonumber(step.count) or 1
    if count < 1 then return "failed", "invalid_count", choicesChanged == true end

    local toRole = step.to or (step.action == "inventory.grant" and step.role) or nil
    local fromRole = step.from or step.role
    local suffix = tostring(toRole or fromRole or "any")
    local key = Ledger.tokenKey(run.runId, step.id, suffix)
    local existing = Ledger.get(key)
    if existing then
        if existing.state == "committed" then return "committed", nil, choicesChanged == true end
        return "failed", "inventory_commit_" .. tostring(existing.state), choicesChanged == true
    end

    local toActor = toRole and participants[toRole] and actorOf(participants[toRole].npcId) or nil
    local fromActor = fromRole and participants[fromRole] and actorOf(participants[fromRole].npcId) or nil

    local pending = {
        key = key, actionId = step.id, action = step.action, recordId = recordId, count = count,
        toRole = toRole, fromRole = fromRole,
    }



    local mutate = nil
    if step.action == "inventory.grant" then
        if not toActor then return "failed", "recipient_not_loaded", choicesChanged == true end
        pending.toBefore = countOf(toActor, recordId)
        mutate = function()
            local obj = world.createObject(recordId, count)
            if not obj then error("create_failed") end
            obj:moveInto(inventoryOf(toActor))
        end
    elseif step.action == "inventory.remove" then
        if not fromActor then return "failed", "source_not_loaded", choicesChanged == true end
        pending.fromBefore = countOf(fromActor, recordId)
        if pending.fromBefore < count then
            return "failed",
                "inventory_insufficient:" .. tostring(recordId) .. ":" .. tostring(pending.fromBefore),
                choicesChanged == true
        end
        mutate = function()
            local item = inventoryOf(fromActor):find(recordId)
            if not item then error("item_missing") end
            item:remove(count)
        end
    elseif step.action == "inventory.transfer" then
        if not toActor then return "failed", "recipient_not_loaded", choicesChanged == true end
        pending.toBefore = countOf(toActor, recordId)
        pending.fromBefore = fromRole and fromActor and countOf(fromActor, recordId) or 0
        if fromRole and fromActor and pending.fromBefore < count then
            if policy == "strict" or pending.fromBefore > 0 then




                return "failed",
                    "inventory_insufficient:" .. tostring(recordId) .. ":" .. tostring(pending.fromBefore),
                    choicesChanged == true
            end
        end
        mutate = function()
            local moved = false
            if fromActor then
                local item = inventoryOf(fromActor):find(recordId)
                if item then
                    local movedStack = (pending.fromBefore > count) and item:split(count) or item
                    movedStack:moveInto(inventoryOf(toActor))
                    moved = true
                end
            end
            if not moved then
                local obj = world.createObject(recordId, count)
                if not obj then error("create_failed") end
                obj:moveInto(inventoryOf(toActor))
            end
            PCLog.debug("[SequenceInventoryOps] transfer %s x%d from=%s to=%s moved=%s",
                tostring(recordId), count, tostring(fromRole or "nil"), tostring(toRole or "nil"),
                tostring(moved))
        end
    else
        return "failed", "unsupported_inventory_action", choicesChanged == true
    end




    Ledger.setState(key, "pending", {
        runId = run.runId, actionId = step.id, recordId = recordId, count = count,
        toRole = toRole, fromRole = fromRole,
    })



    local ok, err = pcall(mutate)
    pending.attempts = 0
    run.pendingInventory = pending
    if not ok then
        local reason = "mutation_failed:" .. tostring(err)
        Ops.parkUnknown(run, reason)
        return "failed", "inventory_commit_unknown:" .. reason, choicesChanged == true
    end
    return "pending", nil, choicesChanged == true
end



function Ops.verify(run)
    local pending = initialState(run)
    if not pending then return "idle" end
    local toActor = pending.toRole and actorOf(run.participants[pending.toRole]
        and run.participants[pending.toRole].npcId) or nil
    local fromActor = pending.fromRole and actorOf(run.participants[pending.fromRole]
        and run.participants[pending.fromRole].npcId) or nil
    local committed = true
    if pending.action == "inventory.grant" then
        local after = countOf(toActor, pending.recordId)
        committed = after >= (pending.toBefore or 0) + pending.count
        pending.toAfter = after
    elseif pending.action == "inventory.remove" then
        local after = countOf(fromActor, pending.recordId)
        committed = after <= (pending.fromBefore or 0) - pending.count
        pending.fromAfter = after
    elseif pending.action == "inventory.transfer" then
        local toAfter = countOf(toActor, pending.recordId)
        committed = toAfter >= (pending.toBefore or 0) + pending.count
        pending.toAfter = toAfter
        if committed and pending.fromRole and fromActor and (pending.fromBefore or 0) > 0 then
            local fromAfter = countOf(fromActor, pending.recordId)
            pending.fromAfter = fromAfter
            committed = fromAfter <= (pending.fromBefore or 0) - pending.count
        end
    end
    pending.attempts = (pending.attempts or 0) + 1
    if committed then
        Ledger.setState(pending.key, "committed", {
            runId = run.runId, actionId = pending.actionId, recordId = pending.recordId,
            count = pending.count, toRole = pending.toRole, fromRole = pending.fromRole,
            toBefore = pending.toBefore, toAfter = pending.toAfter,
            fromBefore = pending.fromBefore, fromAfter = pending.fromAfter,
        })
        PCLog.debug("[SequenceInventoryOps] commit %s action=%s toBefore=%s toAfter=%s fromBefore=%s fromAfter=%s",
            tostring(pending.recordId), tostring(pending.actionId), tostring(pending.toBefore),
            tostring(pending.toAfter), tostring(pending.fromBefore), tostring(pending.fromAfter))
        run.pendingInventory = nil
        return "committed"
    end


    if pending.attempts >= 2 then
        Ops.parkUnknown(run, "verify_mismatch")
        return "unverified"
    end
    return "waiting"
end

return Ops
