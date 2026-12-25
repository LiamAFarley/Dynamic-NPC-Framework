



local AudienceFocus = {}
local module = nil

function AudienceFocus.get()
    module = module or require("scripts.ProceduralChatter.Local.AudienceFocusLocal")
    return module
end

function AudienceFocus.loaded()
    return module
end

return AudienceFocus
