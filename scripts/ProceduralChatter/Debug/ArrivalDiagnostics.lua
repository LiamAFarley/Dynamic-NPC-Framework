







local core = require("openmw.core")
local testbridge = false




local ArrivalDiagnostics = {}
local traceSerial = 0
local traces = {}
local deferredTerminals = {}
local captureEpoch = nil

local function clearCaptureState(epoch)


    traces = {}
    deferredTerminals = {}
    traceSerial = 0
    captureEpoch = epoch
end

local function syncCaptureEpoch()
    if not testbridge then
        return nil
    end
    local epoch = testbridge.getDiagnosticCaptureEpoch()
    if epoch ~= captureEpoch then
        clearCaptureState(epoch)
    end
    return epoch
end

local function markerCaptureActive()
    if not testbridge then
        return false
    end
    syncCaptureEpoch()
    return testbridge.isArrivalMarkerCaptureActive()
end

function ArrivalDiagnostics.isQuietCaptureActive()
    if not testbridge then
        return false
    end



    syncCaptureEpoch()
    return testbridge.isQuietDiagnosticCaptureActive()
end





function ArrivalDiagnostics.start()
    if not markerCaptureActive() then return nil end
    return {
        realMs = core.getRealTime() * 1000,
        epoch = captureEpoch,
    }
end

local function contextFor(actorId, arrivalId)
    local context = traces[actorId]
    if context and context.epoch == captureEpoch
        and (arrivalId == nil or context.arrivalId == arrivalId) then
        return context
    end
    return nil
end



function ArrivalDiagnostics.ensureTrace(owner, actorId, recordId, operationId,
    destination, admissionMode, recovered)
    if not markerCaptureActive() or type(actorId) ~= "string" then return nil end

    local arrivalId = nil
    if owner and captureEpoch ~= nil
        and owner._pcArrivalEpoch == captureEpoch
        and type(owner._pcArrivalId) == "string" then
        arrivalId = owner._pcArrivalId
    end
    if arrivalId == nil then
        traceSerial = traceSerial + 1
        arrivalId = actorId .. ":" .. (recovered and "recovered:" or "") .. tostring(traceSerial)
        if owner then
            owner._pcArrivalId = arrivalId
            owner._pcArrivalEpoch = captureEpoch
        end
    end

    local context = contextFor(actorId, arrivalId)
    if not context then
        context = {
            actorId = actorId,
            recordId = recordId,
            operationId = operationId,
            arrivalId = arrivalId,
            epoch = captureEpoch,
            destination = destination,
            admissionMode = admissionMode,
            recovered = recovered == true,
            finalized = false,
        }
        traces[actorId] = context
    else
        context.recordId = context.recordId or recordId
        context.operationId = context.operationId or operationId
        context.destination = context.destination or destination
        context.admissionMode = context.admissionMode or admissionMode
    end
    return arrivalId
end

local function timerValue(startToken)
    if type(startToken) ~= "table" then return nil end
    if startToken.epoch ~= nil and startToken.epoch ~= captureEpoch then
        return nil
    end
    return startToken.realMs
end



function ArrivalDiagnostics.emit(startToken, phase, outcome, actorId, recordId,
    operationId, arrivalId, destination, admissionMode)
    local startMs = timerValue(startToken)
    if startMs == nil then return false end
    if not markerCaptureActive() then return false end
    if arrivalId ~= nil and not contextFor(actorId, arrivalId) then
        return false
    end

    local endMs = core.getRealTime() * 1000
    local marker = {
        actorId = actorId,
        phase = phase,
        outcome = outcome,
        startRealMs = startMs,
        endRealMs = endMs,
        durationMs = endMs - startMs,
    }
    if recordId ~= nil then marker.recordId = recordId end
    if operationId ~= nil then marker.operationId = operationId end
    if arrivalId ~= nil then marker.arrivalId = arrivalId end
    if destination ~= nil then marker.destination = destination end
    if admissionMode ~= nil then marker.admissionMode = admissionMode end
    return testbridge.recordArrivalMarker(marker) == true
end

local function contextValues(actorId)
    local context = traces[actorId]
    if not context then return nil end
    return context.recordId, context.operationId, context.arrivalId,
        context.destination, context.admissionMode
end

function ArrivalDiagnostics.finalize(startToken, actorId, outcome)
    if timerValue(startToken) == nil or type(actorId) ~= "string" then return false end
    local context = traces[actorId]
    if not context or context.epoch ~= captureEpoch or context.finalized then return false end
    context.finalized = true
    local ok = ArrivalDiagnostics.emit(startToken, "arrival_finalized", outcome,
        actorId, contextValues(actorId))
    traces[actorId] = nil
    deferredTerminals[actorId] = nil
    return ok
end

function ArrivalDiagnostics.cancel(startToken, actorId, outcome)
    if timerValue(startToken) == nil or type(actorId) ~= "string" then return false end
    local context = traces[actorId]
    if not context or context.epoch ~= captureEpoch then return false end
    context.finalized = true
    local ok = ArrivalDiagnostics.emit(startToken, "arrival_finalized", outcome,
        actorId, contextValues(actorId))
    traces[actorId] = nil
    deferredTerminals[actorId] = nil
    return ok
end

function ArrivalDiagnostics.deferFinalize(startToken, actorId, outcome)
    if timerValue(startToken) == nil or type(actorId) ~= "string"
        or not contextFor(actorId) then
        return false
    end
    deferredTerminals[actorId] = {
        startToken = startToken,
        outcome = outcome,
        epoch = captureEpoch,
    }
    return true
end

function ArrivalDiagnostics.finalizeDeferred(actorId)
    local deferred = deferredTerminals[actorId]
    if not deferred then return false end
    deferredTerminals[actorId] = nil
    if deferred.epoch ~= captureEpoch then return false end
    return ArrivalDiagnostics.finalize(deferred.startToken, actorId, deferred.outcome)
end

return ArrivalDiagnostics
