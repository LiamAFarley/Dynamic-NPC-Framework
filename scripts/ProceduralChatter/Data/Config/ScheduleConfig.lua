





return {

    GRACE_WINDOW_SECONDS                    = 30,
    ARRIVAL_DIST                            = 200,
    SCAN_RANGE_DOORS                        = 8192,



    SCHEDULE_GRACE_DURATION                 = 1,
    SCHEDULE_EXIT_HOLD                      = 0.125,
    SCHEDULE_TRAVEL_DURATION                = 0.5,

    NAVMESH_SNAP_RADIUS                     = 64,


    SIT_SHORTLIST_SIZE                      = 6,
    SIT_ROUTE_RANK_SIZE                     = 32,
    SIT_SCAN_DISTANCE                       = 10240,


    SIT_Z_SQUARE_SCALE                      = 0.06,


    LEAN_SCAN_DISTANCE                      = 10240,
    LEAN_Z_SQUARE_SCALE                     = 0.06,


    STUCK_CHECK_INTERVAL                    = 0.5,
    STUCK_MOVE_THRESHOLD                    = 30,
    STUCK_WINDOW                            = 5.0,
    ESCAPE_ATTEMPTS_MAX                     = 2,


    TARGETED_TRAVEL_UNSTUCK_ENABLED         = true,
    TARGETED_TRAVEL_NUDGE_COOLDOWN          = 1.5,
    TARGETED_TRAVEL_MAX_NUDGES              = 3,
    TARGETED_TRAVEL_PACKAGE_GRACE           = 2.0,



    TARGETED_TRAVEL_NO_GAIN_LIMIT           = 60.0,



    EXTERNAL_DETECT_STREAK                  = 2,


    SIT_ARRIVE_DIST                         = 40,
    SIT_STOOL_ARRIVE_DIST                   = 50,
    SIT_APPROACH_STUCK_MULTIPLIER           = 2,
    SIT_APPROACH_STUCK_SECONDS              = 2.5,
    SIT_APPROACH_PROGRESS_EPSILON           = 5,
    SIT_APPROACH_TIMEOUT                    = 25.0,


    MORNING_BATCH_SIZE                      = 8,


    SAFE_PLACE_MAX_OCCUPANCY                = 6,
    GRID_SPACING                            = 74,
    DOOR_ARRIVAL_SPACING                    = 64,

    DOOR_ARRIVAL_FORWARD                    = 40,





    TAVERN_WINDOW_START                     = 18,
    TAVERN_WINDOW_END                       = 22,
    HOME_WINDOW_START                       = 22,
    HOME_WINDOW_END                         = 7,
    WAKE_HOUR                               = 6,
    LEAVE_HOME_HOUR                         = 8,





    DEBUG_MODE                              = false,


    FRAME_TIMING                            = false,
    LOG_LEVEL_NONE                          = 0,
    LOG_LEVEL_ERROR                         = 1,
    LOG_LEVEL_WARN                          = 2,
    LOG_LEVEL_INFO                          = 3,
    LOG_LEVEL_DEBUG                         = 4,
    LOG_LEVEL                               = 2,
    ACTIVITY_MANAGER_ENABLED                = false,
    SLEEP_MANAGER_ENABLED                   = false,
    SITTING_GLOBAL_ENABLED                  = false,
    SCHEDULE_ENABLED                        = false,
    BACKGROUND_TELEPORT_MAX_PER_FRAME        = 50,


    BACKGROUND_FRAME_BUDGET_MS               = 1.5,

    RECONCILE_FRAME_BUDGET_MS                = 2,
    SCHEDULE_MOVEMENT_ENABLED               = false,
    EXTERNAL_ANIMATION_RESERVATION_ENABLED  = false,
    EXTERNAL_AI_TAKEOVER_ENABLED            = false,






    SPATIAL_OBSERVATION_ENABLED             = true,
    SPATIAL_BACKGROUND_FURNITURE            = true,




    SPATIAL_BAKE_BUDGET_COUNT               = 1,
    SPATIAL_BAKE_BUDGET_MS                  = 12,



    IDLE_CACHE_READS                        = true ,
    IDLE_CACHE_WRITES                       = true ,
    IDLE_PROACTIVE_ENABLED                  = true ,
    IDLE_BAKE_BUDGET_MS                     = 0,
    IDLE_CENSUS_VENUE                       = false,


    INTERIOR_BAKE_AT_ENTRY                  = true,




    ESTIMATED_WALK_SPEED                    = 80,





    SCHEDULE_ARRIVAL_ETA_SPEED              = 230,
    JOURNEY_STALL_GAME_HOURS                = 6,




    SCHEDULE_CHAIN_CLIMB_FACTOR             = 2.0,
    SCHEDULE_CHAIN_DETOUR_FACTOR            = 1.3,



    SCHEDULE_ADMISSION_PACING_ENABLED       = true,
    SCHEDULE_ADMISSION_MIN_DELAY            = 2.0,
    SCHEDULE_ADMISSION_MAX_DELAY            = 18.0,
    SCHEDULE_ADMISSION_MIN_SPACING          = 2.0,
    SCHEDULE_ADMISSION_MAX_PER_FRAME        = 1,



    SCHEDULE_FORCE_COLD_NPC_LOAD_ENABLED    = false,
    SCHEDULE_DISTANCE_ARRIVAL_ENABLED       = true,
    SCHEDULE_DISTANCE_ARRIVAL_MIN_SPACING   = 0.5,
    SCHEDULE_DISTANCE_ARRIVAL_MAX_HOLD      = 20.0,


    SCHEDULE_DISTANCE_ARRIVAL_FOLLOW_MAX_HOLD = 90.0,
    SCHEDULE_DISTANCE_ARRIVAL_MAX_PER_FRAME = 1,



    SCHEDULE_DEPARTURE_STAGGER_ENABLED       = true,
    SCHEDULE_DEPARTURE_STAGGER_MIN           = 0,
    SCHEDULE_DEPARTURE_STAGGER_MAX           = 12,


    ENABLE_DOOR_SOUNDS                      = true,
    DOOR_SOUND_COOLDOWN                     = 1.0,

    CONVERSATION_RANGE                      = 1500,
    CONVERSATION_WALKING_ARRIVAL_DIST       = 100,
    CONVERSATION_STATIC_ARRIVAL_DIST        = 250,
}
