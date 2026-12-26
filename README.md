# Dynamic NPC Framework

Gives the people of Morrowind a day of their own, in OpenMW 0.52. They go home at night and sleep in their beds, keep shop, eat and drink in the tavern, work, pray, practise and talk to each other, with voices.
This is a test release.

## What to expect

- Nearly everybody in the towns of Vvardenfell, Mournhold and Solstheim, and in those of Tamriel Rebuilt, Project Cyrodiil and Skyrim: Home of the Nords when they are installed. Some have a day written for them, the others get one generated and keep it.
- What you see is walked: to the door, the chair, the bed. What happens elsewhere is worked out, so people are where they should be when you arrive.
- Merchants are at their counter by day and in bed at night. Publicans and travel services are always there.
- Quests come first. People a quest needs are left alone while it needs them, and people a quest has moved are not brought back.
- It is meant for a save in progress as much as for a new game.

## Required mods

| Mod | Notes |
|---|---|
| [FluadHTN - The AI Framework](https://www.nexusmods.com/morrowind/mods/52111) | Once called OdaiHTN. **Load it before this mod**, which patches a few small things in it. |
| [Daily Chores](https://www.nexusmods.com/morrowind/mods/60161) | Newer than 2.6. That one lacks eleven of the animations used here. |
| [Eating Habits](https://www.nexusmods.com/morrowind/mods/59350) | |
| [Sermons and Preachers - vanilla edit](https://www.nexusmods.com/morrowind/mods/53294) | |
| [Jammings Off](https://www.nexusmods.com/morrowind/mods/44523) | The file with only the `xbase_anim*.nif`. No later mod may replace them: with the larger standard skeletons people do not fit narrow stairs. |
| [UIToolkit](https://www.nexusmods.com/morrowind/mods/60303) | Only for the schedule browser. |

Supported, not needed: the three province mods above, and two companions who have lines of their own here, Julan (Julan Ashlander Companion) and Arvesa (Arvesa - An Armiger's Tale).
The songs of Bards of Bardenfell and the voices of Dynamic Conversations are inside.

## Install

1. Download this repository (Code, Download ZIP) and unpack it into a folder of its own. It holds the code.
   The large files come as zips, from the Discord post. Unpack them into the same folder, beside `scripts`:
   - `Dynamic_NPC_Framework_Voices_1.zip` (2,643 MB)
   - `Dynamic_NPC_Framework_Animations_and_Meshes_1.zip` (99 MB)
   - `Dynamic_NPC_Framework_Songs_and_Extra_Voices_1.zip` (274 MB)

   Chatter in the style of Banjo-Kazooie instead of the AI voices: unpack `Dynamic_NPC_Framework_Chatter_Voices_1.zip` (2,177 MB) after them and let it overwrite.
2. In the launcher, Data Files, Data Directories: add the folders of the required mods, then this one **below all of them**.
3. Under Content Files turn on `UIToolkit.omwscripts`, `Dynamic_NPC_Framework_Props.esp` and `Dynamic_NPC_Framework.omwscripts`.
4. Leave the `.omwscripts` and plugins of all the other required mods **off**: `odaihtn.omwscripts`, `Daily Chores.omwscripts`, `Eating Habits.omwscripts`, the plugins of Sermons and Preachers. Only their files are used. Turned on, they
   would steer the same people.
5. Settings, Visuals, Animations: turn on **Use additional animation sources**, or nobody is animated. **Smooth animation transitions** is worth having too. In `settings.cfg`:

   ```
   [Game]
   use additional anim sources = true
   smooth animation transitions = true
   ```

An update is a new copy of the code over the old one. The zips stay, unless a number above has changed.

## Performance

Most frames cost next to nothing; a few cost much. Time for all scripts of this mod in one frame, on the author's computer with rubic0n's LuaJIT (below):

| When | How long | Why |
|---|---|---|
| Standing in Balmora | 0.4 ms on average, 0.6 ms with OpenMW's own LuaJIT | People decide, plan and walk. |
| Start of the game, loading a save | behind the loading screen, then a short fade from black | All schedules, scenes, lines and seat measurements are read once. |
| First visit to an interior | up to 60 ms, in the first two frames, under the loading screen | Its chairs, beds, counters, doors and standing places are measured. The save keeps the result, so the next visit costs little. |
| New people come into the loaded area, above all walking through a town | 8 to 23 ms for a dozen people, on top of what OpenMW itself needs for the new cells | Each of them starts a script. OpenMW offers no way around that. |

In between, little by little and at most about 1 ms a frame, the interiors behind the doors near you are read ahead, so that entering them costs less.

[rubic0n's LuaJIT](https://www.nexusmods.com/morrowind/mods/58557) is recommended, not needed.

## Settings

Options, Scripts, **Dynamic NPC Framework**: conversations, schedules and voices on or off, subtitles, times between talks, door sounds, companion dialogue, and people, furniture and places to leave alone. **Schedule Browser** gives you a key that shows
where anybody is supposed to be.

Under **Troubleshooting**:

- **Debug Logging** writes everything the mod does to `openmw.log`. It is off by default and costs frame time, so turn it off again after use. Warnings and errors are always written.
- **Put Everything Back And Switch Off** sends everybody back to where the game had them, undoes what the mod changed and keeps it switched off. The dead stay dead, and people a quest has moved stay there. Use it when something is stuck (turn it on, wait for
  the message, turn it off), and before you remove the mod: turn it on, wait for the message, save, remove the mod, and answer Yes when OpenMW
  asks about the missing files.

## Something wrong?

[Open an issue](https://github.com/LiamAFarley/Dynamic-NPC-Framework/issues/new/choose). It asks for what happened, your mod list and `openmw.log` (Documents/My Games/OpenMW). If you can make it happen again, do it with Debug Logging on.

## Adding your own

Schedules, scenes, lines, companions and exclusions are JSON files, and any mod can bring its own: [docs/ADDING_CONTENT.md](docs/ADDING_CONTENT.md).

## Inside

Files of Sit Down, Please!, OpenMW Lua Parry, Animated Morrowind, OAAB_Data, RR Mod Series, the Comberry Bush and Ingredient Replacer, Bards of Bardenfell and Dynamic Conversations. Thanks to their authors.
