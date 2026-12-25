

return {

    urges = {
        hunger = { hours = 6 },
        thirst = { hours = 3 },
        company = { hours = 2 },
        work = { hours = 4 },
    },

    MAX_OPTIONS = 6,
    FLOOR = 0.15,
    GAIN = 6,

    COMPANY_PAIR_BONUS = 150,



    consumes = { meal = "hunger", snack = "hunger", drink = "thirst" },
    consumeShare = { snack = 0.3 },




    REST_BASE = 0.3,
    REST_GAIN = 1.5,
    REST_MIN_SECONDS = 5,
    REST_SPAN_SECONDS = 20,


    TALK_DUE_SECONDS = 45,
    COMPANY_WAIT_SECONDS = 25,
}
