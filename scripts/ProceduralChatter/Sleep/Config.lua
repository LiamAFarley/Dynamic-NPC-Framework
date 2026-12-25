




local SleepConfig              = {}






SleepConfig.BEDTIME_FROM       = 23
SleepConfig.BEDTIME_TO         = 24
SleepConfig.BEDTIME_BLOCK_MINUTES = 15
SleepConfig.SLEEP_HOURS        = 6

SleepConfig.BED_HOUR           = SleepConfig.BEDTIME_FROM % 24
SleepConfig.WAKE_HOUR          = (SleepConfig.BEDTIME_TO + SleepConfig.SLEEP_HOURS) % 24



SleepConfig.GUEST_FROM         = 3
SleepConfig.GUEST_TO           = 4
SleepConfig.GUEST_UNTIL        = 7

function SleepConfig.bedtimeBlocks()
    local range = (SleepConfig.BEDTIME_TO - SleepConfig.BEDTIME_FROM) % 24
    return math.floor(range * 60 / SleepConfig.BEDTIME_BLOCK_MINUTES) + 1
end
SleepConfig.WAKE_STAGGER_WINDOW = 10
SleepConfig.WAKE_STAGGER_BED_GAP = 4
SleepConfig.MAX_ASSIGN_DIST    = 999999
SleepConfig.BED_Z_OFFSET       = 19
SleepConfig.WAKE_LERP_DURATION = 0.65






SleepConfig.Z_SQUARE_SCALE     = 0.15

return SleepConfig
