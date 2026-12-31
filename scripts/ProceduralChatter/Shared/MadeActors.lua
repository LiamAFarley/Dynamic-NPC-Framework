


local MadeActors = {}
local handles = {}

function MadeActors.hold(actor)
    handles[actor.id] = actor
end

function MadeActors.find(id)
    local actor = handles[id]
    return actor and actor:isValid() and actor or nil
end

function MadeActors.resetRuntimeState()
    handles = {}
end

return MadeActors
