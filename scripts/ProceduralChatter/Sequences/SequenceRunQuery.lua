








local storage = require("openmw.storage")

local SequenceRunQuery = {}

local section = storage.globalSection("PC_SequenceRuns")
local QUERY_KEY = "query"
local QUERY_VERSION_KEY = "qv"
local cache = { version = nil, view = nil }

local function emptyView()
    return { runIds = {}, npcRunIds = {}, owner = {}, converse = {}, released = {}, blocked = {}, sources = {} }
end

local function currentView()
    local version = section:get(QUERY_VERSION_KEY)
    if cache.view and cache.version == version then return cache.view end
    local view = section:getCopy(QUERY_KEY)
    if type(view) ~= "table" then
        view = emptyView()
    else
        view.runIds = view.runIds or {}
        view.npcRunIds = view.npcRunIds or {}
        view.owner = view.owner or {}
        view.converse = view.converse or {}
        view.released = view.released or {}
        view.blocked = view.blocked or {}
        view.sources = view.sources or {}
    end
    cache.version, cache.view = version, view
    return view
end

function SequenceRunQuery.isNpcActive(npcId)
    if not npcId then return false end
    return currentView().npcRunIds[tostring(npcId)] ~= nil
end


function SequenceRunQuery.activeRunIdForNpc(npcId)
    if not npcId then return nil end
    return currentView().npcRunIds[tostring(npcId)]
end



function SequenceRunQuery.owningRunIdForNpc(npcId)
    if not npcId then return nil end
    return currentView().owner[tostring(npcId)]
end



function SequenceRunQuery.isRunActive(runId)
    if not runId then return false end
    return currentView().runIds[tostring(runId)] == true
end


function SequenceRunQuery.runSource(runId)
    if not runId then return nil end
    return currentView().sources[tostring(runId)]
end



function SequenceRunQuery.playsIn(npcId)
    if not npcId then return false end
    return currentView().blocked[tostring(npcId)] == true
end




function SequenceRunQuery.isReleased(npcId)
    if not npcId then return false end
    local view = currentView()
    local id = tostring(npcId)
    return view.released[id] == true and view.blocked[id] ~= true
end



function SequenceRunQuery.allowsConversation(npcId)
    if not npcId then return false end
    return currentView().converse[tostring(npcId)] == true
end



function SequenceRunQuery.invalidate()
    cache.view = nil
end


function SequenceRunQuery.resetRuntimeCache()
    cache.version, cache.view = nil, nil
end

return SequenceRunQuery
