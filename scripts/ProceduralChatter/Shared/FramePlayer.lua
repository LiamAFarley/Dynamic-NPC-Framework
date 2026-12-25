










local world = nil

local FramePlayer = {}

local frame = 0
local player, playerFrame = nil, -1
local cell, cellFrame = nil, -1

function FramePlayer.begin()
    frame = frame + 1
end


function FramePlayer.frame()
    return frame
end

function FramePlayer.get()
    if playerFrame ~= frame then
        if not world then world = require('openmw.world') end
        player = world.players[1]
        playerFrame = frame
    end
    return player
end

function FramePlayer.cell()
    if cellFrame ~= frame then
        local p = FramePlayer.get()
        cell = p and p.cell or nil
        cellFrame = frame
    end
    return cell
end

function FramePlayer.resetRuntimeState()
    frame = frame + 1
    player, cell = nil, nil
end

return FramePlayer
