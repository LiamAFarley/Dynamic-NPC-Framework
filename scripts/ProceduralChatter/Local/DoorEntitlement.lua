





local RuntimeReset = require("scripts.ProceduralChatter.Shared.RuntimeReset")

local DoorEntitlement = { held = false }

function DoorEntitlement.set(entitled)
    DoorEntitlement.held = entitled == true
end

RuntimeReset.register("DoorEntitlement", function() DoorEntitlement.held = false end)

return DoorEntitlement
