# Dynamic NPC Framework

Complex scheduling system for OpenMW 0.52 lua. Supports dynamically generated schedules for all NPCs including a variety of fully animated interactions, quest reactive dialogue, and rumors, as well as manually authored schedules for NPCs.

## Core Features

- Creates schedules for all exterior NPCs, gives interior NPCs a whole set of activities to perform ranging from animated transactions with publicans, to class specific smithing/enchanting etc animations. Eating, sleeping, sitting etc. are fully animated including sitting down and entering bed animations.
- Quest stage restrictions should naturally disable the mod for followers and quest NPCs that need to be handled by MWScript. This includes NPCs that are moved or disabled by quests. This is manually integrated in the game files so it cannot automatically extend this to mods and I've tried to carefully avoid specific stages that would conflict without blindly blocking quest or scripted NPCs.
- A simple teardown system allows the mod to be disabled if game breaking interactions occur. 


## Required mods

| Mod | Notes |
|---|---|
| [Rubicon either sandboxed or undsandboxed is fine (http://nexusmods.com/morrowind/mods/58557)] | enables required table extensions for FluadHTN.
| [FluadHTN - The AI Framework](https://www.nexusmods.com/morrowind/mods/52111) | **Load it before this mod**, which patches a few small things in it since the current version has issues in OpenMW. |
| [Daily Chores](https://www.nexusmods.com/morrowind/mods/60161) | Latest version |
| [Eating Habits](https://www.nexusmods.com/morrowind/mods/59350) | |
| [Sermons and Preachers - vanilla edit](https://www.nexusmods.com/morrowind/mods/53294) | |
| [Jammings Off](https://www.nexusmods.com/morrowind/mods/44523) | The file with only the `xbase_anim*.nif`. No later mod may replace them: with the larger standard skeletons people do not fit narrow stairs. |
| [UIToolkit](https://www.nexusmods.com/morrowind/mods/60303) | Only for the schedule browser. |

Supported, not needed: PTR, and Julan and Arvesa have demo files for follower banter.
The songs of Bards of Bardenfell and the voices of Dynamic Conversations are inside. Please let me know if you'd like them removed. They're only in the drive temporarily for testing, official release will go back to requiring the mods separately and integrating them with a script. Please download and endorse them if you enjoy this.

## Install

1. Download this repository (Code, Download ZIP) and unpack it into a folder of its own. It holds the code.
   The large files come as zips, from the Discord post. Unpack them into the same folder, beside `scripts`:
   - `Dynamic_NPC_Framework_Voices_1.zip` (2,643 MB)
   - `Dynamic_NPC_Framework_Animations_and_Meshes_1.zip` (99 MB)
   - `Dynamic_NPC_Framework_Songs_and_Extra_Voices_1.zip` (274 MB)

   Banjo Kazooie voices: unpack `Dynamic_NPC_Framework_Chatter_Voices_1.zip` (2,177 MB) after and let it overwrite.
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

Unless notified updates will be to this code and not the asset files, follow the discord for asset updates. I can additionally post dates at which assets are updated on this github.

## Performance

Performance varies, a ton of complex scripts have certain limitations. I address these by baking as much stuff as possible so it has a one time cost. Loading NPCs with a ton of scripts and loading a ton of animations is still expensive.

| When | How long | Why |
|---|---|---|
| Idle in Balmora | 0.4 ms on average (Rubic0n), 0.6 ms with OpenMW's own LuaJIT | People decide, plan and walk. |
| Start of the game, loading a save | behind the loading screen, then a short fade from black hiding similar costs to interior visits | All schedules, scenes, lines and seat measurements are read once. |
| First visit to an interior | up to 60 ms, in the first two frames, under the loading screen | Its chairs, beds, counters, doors and standing places are baked. Results are cheaply loaded again in the future. |
| New people come into the loaded area or walking into new NPC full cells| 8 to 23 ms for a dozen people, on top of what OpenMW itself needs for the new cells | Each of them starts a script. I don't have a good way of handling relatively instant reactions for stuff and loading all the required NPC scripts. |

Everything has had extensive optimization attempts including baking and caching as much information as possible. Basically on first entrances into cells and towns you'll have minor to occasionally major spikes but then subsequent play should be incredibly cheap.


## Settings

Options, Scripts, **Dynamic NPC Framework**: conversations, schedules and voices on or off, subtitles, times between talks, door sounds, companion dialogue, and people, furniture and places to leave alone. **Schedule Browser** gives you a menu that shows
where anybody is supposed to be from both generated and manually created schedules.

Under **Troubleshooting**:

- **Debug Logging** writes everything the mod does to `openmw.log`. It is off by default and costs frame time, so turn it off again after use. Warnings and errors are always written.
- **Put Everything Back And Switch Off** sends everybody back to where the game had them, undoes what the mod changed and keeps it switched off. Should leave quest moved NPCs, dead, and disabled NPCs alone.

## Bugs

[Open an issue](https://github.com/LiamAFarley/Dynamic-NPC-Framework/issues/new/choose). Follow the instructions so I can try to understand or reproduce it.

## Custom content

Schedules, scenes, lines, companions and exclusions are JSON files, and any mod can bring its own: [docs/ADDING_CONTENT.md](docs/ADDING_CONTENT.md).

## Inside

Files of Sit Down, Please!, OpenMW Lua Parry, Animated Morrowind, OAAB_Data, RR Mod Series, the Comberry Bush and Ingredient Replacer, Bards of Bardenfell and Dynamic Conversations. Thanks to their authors.
