


local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local CellIdentity = require("scripts.ProceduralChatter.Shared.CellIdentity")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local util = require('openmw.util')

local M = {}

function M.new(deps)

    local runtime = {}

    local IdleBakeCoordinator = nil


    local function resolveBakedAnchor(actor)
        if not IdleBakeCoordinator then
            IdleBakeCoordinator = require("scripts.ProceduralChatter.Spatial.Idle.IdleBakeCoordinator")
        end
        local resolved = IdleBakeCoordinator.resolveCellPosition(tostring(actor.id),
            NPCState.currentCellNameForProfile(actor), { npc = actor, existingOnly = true })
        if not (resolved and resolved.position) then return nil end
        return {
            x = resolved.position.x,
            y = resolved.position.y,
            z = resolved.position.z,
            yaw = tonumber(resolved.yaw),
            source = resolved.source or "baked_anchor",
        }
    end

    local function yawFromRotation(rot)
        if not rot then return nil end
        local fwd = rot * util.vector3(0, 1, 0)
        return math.atan2(fwd.x, fwd.y)
    end

    local function sameCellAs(actor, cellName)
        return CellIdentity.same(actor.cell, cellName)
    end



    local function resolveReturnAnchor(npcId, actor)
        local cellName, pos, rot = NPCState.loadNativeOrigin(actor)
        if pos and sameCellAs(actor, cellName) then
            return {
                x = pos.x,
                y = pos.y,
                z = pos.z,
                yaw = yawFromRotation(rot),
                source = "native_home",
            }
        end
        local arrival = PCIntentStore.getKey(npcId, "pendingArrivalWalk")
        local slot = arrival and arrival.slotPos
        if type(slot) == "table" and tonumber(slot.x) then


            local yaw = arrival and tonumber(arrival.yaw) or nil
            if yaw == nil then
                PCLog.debug("[SequenceManager] return anchor npc=%s source=declared_arrival has no yaw",
                    tostring(npcId))
            end
            return { x = slot.x, y = slot.y, z = slot.z, yaw = yaw, source = "declared_arrival" }
        end
        local baked = resolveBakedAnchor(actor)
        if baked then return baked end
        local pre = PCIntentStore.getKey(npcId, "preActivityPos")
        if type(pre) == "table" and tonumber(pre.x) and tonumber(pre.y) and tonumber(pre.z)
            and (pre.cellKey == nil or sameCellAs(actor, pre.cellKey)) then
            return { x = pre.x, y = pre.y, z = pre.z, yaw = tonumber(pre.yaw), source = "pre_activity" }
        end
        return nil
    end













    local function makeTeardownAnchor(actor, x, y, z, yaw, source)
        return {
            x = x,
            y = y,
            z = z,
            yaw = yaw,
            cellName = actor.cell and actor.cell.name or "",
            cellKey = NPCState.currentCellNameForProfile(actor),
            source = source,
        }
    end

    local function resolveTeardownAnchor(actor, def)
        local returnNative = string.lower(tostring(def.returnPolicy or "native")) ~= "origin"
        local visitorOrigin = string.lower(tostring(def.visitorPolicy or "wander")) == "origin"

        local cellName, pos, rot = NPCState.loadNativeOrigin(actor)
        local hasNative = pos ~= nil and sameCellAs(actor, cellName)

        local wantOrigin = (hasNative and not returnNative)
            or ((not hasNative) and visitorOrigin)
        if wantOrigin then
            local seat = PCIntentStore.getKey(actor.id, "assignedSeat")
            local entry = seat and seat.entryAnchor
            if type(entry) == "table" and tonumber(entry.x) and tonumber(entry.y) and tonumber(entry.z) then


                local exitYaw = seat and tonumber(seat.exitYaw) or nil
                if exitYaw == nil then
                    PCLog.debug("[SequenceManager] return anchor npc=%s source=origin_seat_exit has no exitYaw",
                        tostring(actor.id))
                end
                return makeTeardownAnchor(actor, tonumber(entry.x), tonumber(entry.y), tonumber(entry.z),
                    exitYaw, "origin_seat_exit")
            end
            local p = actor.position
            if p then
                return makeTeardownAnchor(actor, p.x, p.y, p.z,
                    yawFromRotation(actor.rotation), "origin")
            end
            return nil
        end

        if hasNative then
            return makeTeardownAnchor(actor, pos.x, pos.y, pos.z,
                yawFromRotation(rot), "native_home")
        end

        local baked = resolveBakedAnchor(actor)
        if baked then
            return makeTeardownAnchor(actor, baked.x, baked.y, baked.z, baked.yaw, baked.source)
        end
        PCLog.debug("[SequenceManager] return anchor npc=%s has no native position in cell=%s",
            tostring(actor.id), tostring(NPCState.currentCellNameForProfile(actor)))
        return nil
    end


    runtime.resolveReturnAnchor = resolveReturnAnchor
    runtime.resolveTeardownAnchor = resolveTeardownAnchor
    return runtime
end

return M
