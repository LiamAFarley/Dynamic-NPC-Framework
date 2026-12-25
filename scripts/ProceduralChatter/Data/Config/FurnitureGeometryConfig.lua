

local Config = {
    sitMode = 'authored_primary',
    sleepMode = 'authored_primary',
    testModels = {},
    contractVersion = 3,
}

function Config.mode(interaction)
    local mode = interaction == 'sleep' and Config.sleepMode or Config.sitMode
    assert(mode == 'legacy' or mode == 'authored_primary' or mode == 'authored_fallback',
        'Invalid furniture geometry mode: ' .. tostring(mode))
    return mode
end

return Config
