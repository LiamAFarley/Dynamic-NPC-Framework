

local core = require("openmw.core")
local self = require("openmw.self")
local I = require("openmw.interfaces")
local ConversationManager = require("scripts.ProceduralChatter.Managers.ConversationManager")

local WAIT_TIME_EPS = 30
local waitActive = false
local dialogueActive = false
local waitStartGameTime = nil
local wrappedThisWait = false
local cleanupStarted = false
local lastProgressTime = nil
local waitSerial = 0
local waitToken = nil
local skipPostWaitConversationCooldown = false



local scanQuietPending = false


local virtualWaitActive = false

local function isWaitRestMode(mode)
    return mode == "Wait" or mode == "Rest"
end

local function isDialogueMode(mode)
    return mode == "Dialogue"
end

local function clearAllSubtitles()
    self:sendEvent("ProceduralChatter_ClearSubtitle", {})
end

local function progressWait(startGameTime, endGameTime)
    if not cleanupStarted then
        cleanupStarted = true
        clearAllSubtitles()
        if ConversationManager.wrapUpInstant("wait") > 0 then skipPostWaitConversationCooldown = true end
    end
    if lastProgressTime == endGameTime then return end
    lastProgressTime = endGameTime
    core.sendGlobalEvent("PC_WaitProgress", {
        token = waitToken, startGameTime = startGameTime, endGameTime = endGameTime,
    })
end

local function triggerWaitWrapUp(startGameTime, endGameTime)
    if wrappedThisWait then return end
    local finishTime = endGameTime or core.getGameTime()
    if not waitToken then
        waitSerial = waitSerial + 1
        waitToken = tostring(finishTime) .. ':' .. tostring(waitSerial)
    end
    progressWait(startGameTime or finishTime, finishTime)
    wrappedThisWait = true
    scanQuietPending = true
    print("[ProceduralChatter] Wait time elapsed \226\128\148 instant wrap-up; final reconciliation after cleanup.")
    core.sendGlobalEvent("PC_WaitTimeElapsed", {
        token = waitToken,
        startGameTime = startGameTime or finishTime,
        endGameTime = finishTime,
    })
end

local function setWaitActive(active)
    if waitActive == active then return end
    waitActive = active
    if active then
        waitStartGameTime = core.getGameTime()
        wrappedThisWait = false
        cleanupStarted, lastProgressTime = false, nil
        waitSerial = waitSerial + 1
        waitToken = tostring(waitStartGameTime) .. ':' .. tostring(waitSerial)
        skipPostWaitConversationCooldown = false
        print("[ProceduralChatter] Wait/Rest menu opened — pausing conversations/activities/sitting assignment.")
    else
        print("[ProceduralChatter] Wait/Rest menu closed.")
        if not wrappedThisWait then
            skipPostWaitConversationCooldown = false
            local endGameTime = core.getGameTime()
            if waitStartGameTime and endGameTime - waitStartGameTime > WAIT_TIME_EPS then
                triggerWaitWrapUp(waitStartGameTime, endGameTime)
            end
        end
        waitStartGameTime = nil
    end
    core.sendGlobalEvent("PC_WaitMenuState", { active = active })
end



local function beginVirtualWait()
    if waitActive or virtualWaitActive then return false end
    virtualWaitActive = true
    I.Controls.overrideMovementControls(true)
    clearAllSubtitles()
    if ConversationManager.wrapUpInstant("wait") > 0 then skipPostWaitConversationCooldown = true end
    print("[ProceduralChatter] Stepped wait started — pausing conversations/activities.")
    return true
end

local function endVirtualWait()
    if not virtualWaitActive then return end
    virtualWaitActive = false
    I.Controls.overrideMovementControls(false)
    scanQuietPending = true
    print("[ProceduralChatter] Stepped wait finished.")
end



local function runSimulatedWaitCycle(startGameTime, endGameTime)
    if waitActive or virtualWaitActive then return false end
    setWaitActive(true)
    triggerWaitWrapUp(startGameTime, endGameTime)
    setWaitActive(false)
    return true
end

local function setDialogueActive(active)
    if dialogueActive == active then return end
    dialogueActive = active
    if active then
        print("[ProceduralChatter] Dialogue menu opened — pausing new conversation/activity/sitting/sleep scans.")
    else
        print("[ProceduralChatter] Dialogue menu closed.")
    end
    core.sendGlobalEvent("PC_DialogueMenuState", { active = active })
    ConversationManager.setDialogueMenuActive(active)
end

local function updateUiState()
    local mode = I.UI.getMode()
    setWaitActive(isWaitRestMode(mode))
    setDialogueActive(isDialogueMode(mode))
    local now = core.getGameTime()
    if waitActive and waitStartGameTime and now - waitStartGameTime > WAIT_TIME_EPS then
        progressWait(waitStartGameTime, now)
    end
end

local function onUiModeChanged(data)
    if data and data.newMode then
        setWaitActive(isWaitRestMode(data.newMode))
        setDialogueActive(isDialogueMode(data.newMode))
    end
end

local function isWaitActive()
    return waitActive or virtualWaitActive
end

local function isDialogueActive()
    return dialogueActive
end

local function getSkipPostWaitCooldown()
    return skipPostWaitConversationCooldown
end

local function setSkipPostWaitCooldown(value)
    skipPostWaitConversationCooldown = value
end




local function consumeScanQuietPending()
    local pending = scanQuietPending
    scanQuietPending = false
    return pending
end

return {
    WAIT_TIME_EPS = WAIT_TIME_EPS,
    onUiModeChanged = onUiModeChanged,
    updateUiState = updateUiState,
    isWaitActive = isWaitActive,
    isDialogueActive = isDialogueActive,
    getSkipPostWaitCooldown = getSkipPostWaitCooldown,
    setSkipPostWaitCooldown = setSkipPostWaitCooldown,
    consumeScanQuietPending = consumeScanQuietPending,
    clearAllSubtitles = clearAllSubtitles,
    triggerWaitWrapUp = triggerWaitWrapUp,
    beginVirtualWait = beginVirtualWait,
    endVirtualWait = endVirtualWait,
    runSimulatedWaitCycle = runSimulatedWaitCycle,
}
