








local PositionRecorder = {}

local world = require("openmw.world")



local logPrint = (_G.PC_ORIGINAL_PRINT) or print

local recordings = {}

local function getPlayerSnapshot()
    local player = world.players[1]
    if not player then
        return nil, "no player available"
    end

    local cell = player.cell

    local cellName = "?"
    local isExterior = false
    local gridX, gridY = nil, nil
    if cell then
        cellName = cell.name or "?"
        isExterior = cell.isExterior
        if isExterior then
            gridX = cell.gridX
            gridY = cell.gridY
        end
    end

    local pos = player.position
    if not pos then
        return nil, "unable to read player position"
    end

    local yaw = player.rotation:getYaw()

    return {
        cell = cellName,
        gridX = gridX,
        gridY = gridY,
        isExterior = isExterior,
        x = pos.x,
        y = pos.y,
        z = pos.z,
        yaw = yaw,
    }
end

local function formatCell(entry)
    if entry.isExterior and entry.gridX ~= nil and entry.gridY ~= nil then
        return string.format("%s [%d,%d]", entry.cell, entry.gridX, entry.gridY)
    end
    return entry.cell
end




function PositionRecorder.record(name)
    name = (name ~= nil and tostring(name) ~= "") and tostring(name)
        or string.format("recording_%d", #recordings + 1)

    local snap, err = getPlayerSnapshot()
    if not snap then
        logPrint(string.format("[PositionRecorder] Failed to record '%s': %s", name, tostring(err)))
        return false
    end

    local entry = {
        name = name,
        cell = snap.cell,
        gridX = snap.gridX,
        gridY = snap.gridY,
        isExterior = snap.isExterior,
        x = snap.x,
        y = snap.y,
        z = snap.z,
        yaw = snap.yaw,
    }

    table.insert(recordings, entry)

    logPrint(string.format(
        "[PositionRecorder] Recorded '%s' (#%d): cell=%s, pos=[%.4f, %.4f, %.4f], yaw=%.4f",
        entry.name, #recordings, formatCell(entry), entry.x, entry.y, entry.z, entry.yaw
    ))

    return true
end


function PositionRecorder.dump()
    if #recordings == 0 then
        logPrint("[PositionRecorder] No recorded positions.")
        return
    end

    logPrint(string.format("[PositionRecorder] Dumping %d recorded position(s):", #recordings))
    for i, r in ipairs(recordings) do
        logPrint(string.format(
            "  [%d] %s: cell=%s, pos=[%.4f, %.4f, %.4f], yaw=%.4f",
            i, r.name, formatCell(r), r.x, r.y, r.z, r.yaw
        ))
    end
end


function PositionRecorder.clear()
    recordings = {}
    logPrint("[PositionRecorder] Cleared all recorded positions.")
end

return PositionRecorder
