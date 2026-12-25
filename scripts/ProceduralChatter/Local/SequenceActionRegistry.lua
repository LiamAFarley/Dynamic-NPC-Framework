






local SequenceActionRegistry = {}

local prefix = "scripts.ProceduralChatter.HTN.Operators.Sequence.Actions."
local HANDLERS = {
    animate = "Animate",
    wait = "Wait",
    wander = "Wander",
    speak = "Speak",
    moveTo = "MoveTo",
    orient = "Orient",
    pose = "Pose",
    stance = "Stance",
    seatLean = "SeatPosture",
    ["prop.attach"] = "PropAttach",
    ["prop.clear"] = "PropClear",
    ["prop.equip"] = "PropEquip",
    ["prop.unequip"] = "PropUnequip",
    parallel = "Composite",
    group = "Composite",
}

function SequenceActionRegistry.create(action)
    local module = HANDLERS[action]
    if not module then
        return nil, "unsupported_action"
    end
    local handler = require(prefix .. module)
    if action == "parallel" or action == "group" then
        return handler.new(action)
    end
    return handler.new()
end

return SequenceActionRegistry
