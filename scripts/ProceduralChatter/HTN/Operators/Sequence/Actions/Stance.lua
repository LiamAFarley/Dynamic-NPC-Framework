




local types = require('openmw.types')
local selfActor = require('openmw.self')
local WeaponKind = require('scripts.ProceduralChatter.Local.WeaponKind')

local Stance = {}
Stance.__index = Stance

local STANCES = {
    weapon = types.Actor.STANCE.Weapon,
    none = types.Actor.STANCE.Nothing,
}

function Stance.new()
    return setmetatable({ finished = false }, Stance)
end

function Stance:start(ctx, payload)
    local wanted = STANCES[string.lower(tostring(payload.stance or ""))]
    if wanted == nil then
        return nil, "invalid_stance"
    end
    self.wanted = wanted
    if payload.equipBest == true and wanted == types.Actor.STANCE.Weapon then
        WeaponKind.armMelee(selfActor)
    end
    types.Actor.setStance(selfActor, wanted)
    return true
end

function Stance:update(now)
    if types.Actor.getStance(selfActor) == self.wanted then
        self.finished = true
        return "done"
    end
    types.Actor.setStance(selfActor, self.wanted)
    return "running"
end

function Stance:stop() end

return Stance
