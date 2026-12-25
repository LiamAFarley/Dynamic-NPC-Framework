

local I = require("openmw.interfaces")
local InputBindingMigration = require("scripts.ProceduralChatter.Core.InputBindingMigration")

local SCHEDULE_BROWSER_BINDING_ID = "ProceduralChatter_ScheduleBrowser"

I.Settings.registerPage({
    key = "ProceduralChatter",
    l10n = "ProceduralChatter",
    name = "Dynamic NPC Framework",
    description = "Conversations, schedules, companions and exclusions."
})

I.Settings.registerGroup({
    key = "01_Settings_Chatter_General",
    page = "ProceduralChatter",
    l10n = "ProceduralChatter",
    name = "General Settings",
    permanentStorage = true,
    settings = {
        {
            key = "01_ChatterEnabled",
            renderer = "checkbox",
            name = "Conversations",
            description = "NPCs talk to each other.",
            default = true,
        },
        {
            key = "16_SchedulesEnabled",
            renderer = "checkbox",
            name = "Schedules",
            description =
            "NPCs follow a daily schedule: they go home, to work and to the tavern. If disabled, they stay where the game placed them.",
            default = true,
        },
        {
            key = "02_AudioEnabled",
            renderer = "checkbox",
            name = "Enable Audio",
            description =
            "If disabled, conversations will be text-only (using calculated durations). Useful for prototyping.",
            default = true,
        },
        {
            key = "03_SubtitleTextSize",
            renderer = "number",
            name = "Subtitle Text Size",
            description = "Base font size for floating subtitles.",
            default = 18,
            min = 12,
            max = 72,
            integer = true,
        },
        {
            key = "04_SubtitleMode",
            renderer = "select",
            name = "Subtitle Mode",
            description = "How conversation text should be displayed.",
            default = "Floating",
            argument = {
                l10n = "ProceduralChatter",
                items = { "None", "Regular", "Floating", "Both" }
            }
        },

        {
            key = "06_MaxLineLength",
            renderer = "number",
            name = "Max Subtitle Length",
            description = "Maximum characters per subtitle page. Longer text will be split into timed chunks.",
            default = 60,
            min = 10,
            max = 200,
            integer = true,
        },
        {
            key = "09_SubtitleFadeStart",
            renderer = "number",
            name = "Subtitle Fade Start Dist",
            description = "Distance at which subtitles begin to fade out.",
            default = 300,
            min = 100,
            integer = true,
        },
        {
            key = "10_SubtitleFadeEnd",
            renderer = "number",
            name = "Subtitle Fade End Dist",
            description = "Distance at which subtitles are fully invisible. (Should be > Fade Start)",
            default = 1000,
            min = 200,
            integer = true,
        },
        {
            key = "11_MinTimer",
            renderer = "number",
            name = "Min Time Between Chats (s)",
            description = "Minimum delay before an NPC can start a new conversation.",
            default = 10,
            min = 1,
            integer = true,
        },
        {
            key = "12_MaxTimer",
            renderer = "number",
            name = "Max Time Between Chats (s)",
            description = "Maximum delay before an NPC can start a new conversation.",
            default = 30,
            min = 5,
            integer = true,
        },
        {
            key = "13_LineRepeatCooldownHours",
            renderer = "number",
            name = "Dialogue Snippet Repeat Cooldown (game hours)",
            description =
            "In-game hours before the same non-generic snippet line can play again. Applies to smalltalk, rumors, and future snippet categories. Greetings, goodbyes, and generic fallback lines are exempt.",
            default = 24,
            min = 0,
            max = 168,
            integer = true,
        },
        {
            key = "14_EnableDoorSounds",
            renderer = "checkbox",
            name = "Enable Door Transition Sounds",
            description = "Play a door opening/closing sound effect when NPCs pass between cells.",
            default = true,
        },
        {
            key = "15_DoorSoundCooldown",
            renderer = "number",
            name = "Door Sound Cooldown (s)",
            description = "Minimum delay in seconds before a door can play another transition sound.",
            default = 1.0,
            min = 0.1,
            max = 5.0,
        },
    }
})

I.Settings.registerGroup({
    key = "02_Settings_Companion_Dialogue",
    page = "ProceduralChatter",
    l10n = "ProceduralChatter",
    name = "Companion Dialogue",
    permanentStorage = true,
    settings = {
        {
            key = "01_CompanionDialogueEnabled",
            renderer = "checkbox",
            name = "Enable Companion Dialogue",
            description = "Allow declared companions to speak custom voiced lines and banter with each other.",
            default = true,
        },
        {
            key = "02_CompanionIntervalMin",
            renderer = "number",
            name = "Random Comment Interval Min (s)",
            description = "Minimum seconds between ambient companion comments or banter.",
            default = 10,
            min = 10,
            max = 300,
            integer = true,
        },
        {
            key = "03_CompanionIntervalMax",
            renderer = "number",
            name = "Random Comment Interval Max (s)",
            description = "Maximum seconds between ambient companion comments or banter.",
            default = 30,
            min = 10,
            max = 600,
            integer = true,
        },
        {
            key = "04_CompanionSubtitleMode",
            renderer = "select",
            name = "Companion Subtitle Mode",
            description =
            "How companion dialogue text is displayed. 'Both' is recommended since companions may be off-screen.",
            default = "Both",
            argument = {
                l10n = "ProceduralChatter",
                items = { "None", "Regular", "Floating", "Both" }
            }
        },
        {
            key = "05_CompanionRepeatCooldownHours",
            renderer = "number",
            name = "Repeat Cooldown (game hours)",
            description =
            "In-game hours before the same companion line can play again. Prevents repeats while staying in one place. Persists across saves.",
            default = 48,
            min = 0,
            max = 168,
            integer = true,
        },
    }
})

I.Settings.registerGroup({
    key = "05_Settings_Blacklist_Whitelist",
    page = "ProceduralChatter",
    l10n = "ProceduralChatter",
    name = "Blacklist & Whitelist",
    permanentStorage = true,
    settings = {
        {
            key = "01_UserNpcBlacklist",
            renderer = "textLine",
            name = "NPC Blacklist",
            description =
            "Record IDs of NPCs that the mod should ignore entirely. Separate with commas, semicolons, pipes, or newlines.",
            default = "",
        },
        {
            key = "02_UserFurnitureBlacklist",
            renderer = "textLine",
            name = "Furniture Blacklist",
            description = "Record IDs or model paths of furniture that should never be used for sitting/sleeping.",
            default = "",
        },
        {
            key = "03_UserCellBlacklist",
            renderer = "textLine",
            name = "Cell Blacklist",
            description =
            "Cell names where all of the mod's behaviour is disabled. Use semicolons, pipes, or newlines (cell names may contain commas).",
            default = "",
        },
        {
            key = "04_UserFurnitureWhitelist",
            renderer = "textLine",
            name = "Furniture Whitelist",
            description = "Record IDs or model paths that are allowed for whitelistOnly furniture profiles.",
            default = "",
        },
        {
            key = "05_VerifiedLocationsOnly",
            renderer = "checkbox",
            name = "Verified Locations Only for Fallback Profiles",
            description =
            "When enabled, unprofiled furniture only generates fallback sitting in verified cells. Author-defined profiles still work everywhere.",
            default = true,
        },
        {
            key = "06_AllowModMerchants",
            renderer = "checkbox",
            name = "Allow Mod Merchants To Sit And Walk",
            description =
            "Merchants from mods have no authored shop hours, so by default they never sit or walk to conversations/activities. Enable to let them behave like other NPCs. Publicans and transit NPCs stay blocked.",
            default = false,
        },
    }
})


InputBindingMigration.ensureBindingId(
    "07_Settings_Schedule_Browser",
    "01_BrowserHotkey",
    SCHEDULE_BROWSER_BINDING_ID,
    "PC_ScheduleBrowser")
I.Settings.registerGroup({
    key = "07_Settings_Schedule_Browser",
    page = "ProceduralChatter",
    l10n = "ProceduralChatter",
    name = "Schedule Browser",
    permanentStorage = true,
    settings = {
        { key = "01_BrowserHotkey", renderer = "inputBinding",
          name = "Open Schedule Browser",
          description = "Bind a key or button to browse NPC schedules. Requires UIToolkit.",
          default = SCHEDULE_BROWSER_BINDING_ID,
          argument = { key = "PC_ScheduleBrowser", type = "trigger" } },
    },
})
