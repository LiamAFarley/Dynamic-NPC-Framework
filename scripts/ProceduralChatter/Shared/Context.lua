





local storage = require('openmw.storage')

local isGlobal = storage.allGlobalSections ~= nil

local function actorPackage(name)
    if not isGlobal then return require(name) end
end

return {
    isGlobal = isGlobal,
    isPlayer = storage.playerSection ~= nil,
    world = isGlobal and require('openmw.world') or nil,
    self = actorPackage('openmw.self'),
    nearby = actorPackage('openmw.nearby'),
    animation = actorPackage('openmw.animation'),
}
