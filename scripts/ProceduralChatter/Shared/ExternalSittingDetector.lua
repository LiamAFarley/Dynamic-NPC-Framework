











local ExternalSittingDetector = {}

local Context = require("scripts.ProceduralChatter.Shared.Context")
local anim = Context.animation

local SDP_MARKER_FIELDS = {


    "sdpIsSitting",
    "isSitting",
    "sdp_sitting",
}


local SDP_SIT_ANIMATION_GROUPS = {
    "sit",
    "sitting",
    "sitidle",
    "sitdown",
    "sdsit",
    "sdsitidle",
}

local function normalizeRecordId(actor)
    return string.lower(tostring(actor.recordId or ""))
end



local function detectByMarker(actor)
    for _, field in ipairs(SDP_MARKER_FIELDS) do
        if actor[field] == true then return true end
    end
    return false
end


local function detectByAnimation(actor)

    if not anim or not anim.hasAnimation(actor) then return false end

    for _, group in ipairs(SDP_SIT_ANIMATION_GROUPS) do
        if anim.isPlaying(actor, group) == true then return true end
    end
    return false
end




function ExternalSittingDetector.isSdpSittingNpc(actor)
    if not actor then return false end
    local rid = normalizeRecordId(actor)
    if rid == "" then return false end
    if rid == "player" then return false end

    if detectByMarker(actor) then return true end
    if detectByAnimation(actor) then return true end
    return false
end

return ExternalSittingDetector
