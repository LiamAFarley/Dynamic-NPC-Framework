# Dynamic NPC Framework

Complex scheduling system for OpenMW 0.52 lua. Supports dynamically generated schedules for all NPCs including a variety of fully animated interactions, quest reactive dialogue, and rumors, as well as manually authored schedules for NPCs.

## Core Features

- Creates schedules for all exterior NPCs, gives interior NPCs a whole set of activities to perform ranging from animated transactions with publicans, to class specific smithing/enchanting etc animations. Eating, sleeping, sitting etc. are fully animated including sitting down and entering bed animations.
- Quest stage restrictions should naturally disable the mod for followers and quest NPCs that need to be handled by MWScript. This includes NPCs that are moved or disabled by quests. This is manually integrated in the game files so it cannot automatically extend this to mods and I've tried to carefully avoid specific stages that would conflict without blindly blocking quest or scripted NPCs.
- A simple teardown system allows the mod to be disabled if game breaking interactions occur. 


## Required mods

| Mod | Notes |
|---|---|
| [Rubicon either sandboxed or undsandboxed is fine](http://nexusmods.com/morrowind/mods/58557) | enables required table extensions for FluadHTN.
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

   Banjo Kazooie voices: unpack `Dynamic_NPC_Framework_Chatter_Voices_1.zip` (2,177 MB) after and let it overwrite all the audio. You'll need to download the voice extra voice pack for music but you can probably skip the core voices.
   
2. In the launcher, Data Files, Data Directories: add the folders of the required mods, then this one **below all of them**.
3. Under Content Files turn on `UIToolkit.omwscripts`, `Dynamic_NPC_Framework_Props.esp`, `ProceduralChatter_Travellers.esp` and `Dynamic_NPC_Framework.omwscripts`.
4. Leave the `.omwscripts` and plugins of all the other required mods **off**: `odaihtn.omwscripts`, `Daily Chores.omwscripts`, `Eating Habits.omwscripts`, the plugins of Sermons and Preachers. Only their files are used, incompatible if you actually enable the scripts.

5. Settings, Visuals, Animations: turn on **Use additional animation sources** and **Smooth animation transitions**, the usual.
   ```
   [Game]
   use additional anim sources = true
   smooth animation transitions = true
   ```

Unless notified updates will be to this code and not the asset files, follow the discord for asset updates. I can additionally post dates at which assets are updated on this github.

**If you're using a save that was running the previous version clean your save with Procedural_Chatter_Cleanup.zip before loading it with this mod. The steps are in its README.txt.**

## Specific Features:
- Exterior NPCs get generated schedules that send them to religious places, taverns, their homes, and stores
- Animated and aligned activities: NPCs now can use and place objects for their activities, they buy food and set it down on the table, they pick up objects while shopping and inspect them, they lean on tables, Merchants hand over the goods to NPCs, publicans hand over drinks, and much much more.
- Animated furniture interactions: NPCs pull out chairs to get in, climb over benches and stools, turn around to sit down. No more rough lerps. Same deal with beds including bunk beds.
- Quest reactive blacklists: Now NPCs activities and schedules for all main game and PTR content should be properly disabled for specific quest stages or follower status.
- Quest reactive dialogue: A plethora of new dialogue that reacts to almost all the major quests in the main game and PTR. It's mostly garbage lol. It's meant to test how having like thousands of dialogue options and quest states works.
- NPC Profiles: You can author complex schedules from defining what activities or furniture interactions are enabled in any particular cell. You can also manually defined out specific complex sequences of activities or actions instead of just altering pools. Set specific chairs or beds.  

## Performance

Performance varies, a ton of complex scripts have certain limitations. I address these by baking as much stuff as possible so it has a one time cost. Loading NPCs with a ton of scripts and loading a ton of animations is still expensive.

| Scenario | Latency | Reason |
|---|---|---|
| Idle in Balmora | 0.4 ms on average (Rubic0n), 0.6 ms with OpenMW's own LuaJIT | People decide, plan and walk. Peaks in regular gameplay don't go above 3ms 99 percent of the time on my PC. Max frames tend to rarely be above 5 ms. |
| Start of the game, loading a save | behind the loading screen, then a short fade from black hiding similar costs to interior visits | All schedules, scenes, lines and seat measurements are read once. |
| First visit to an interior | up to 60 ms, in the first two frames, under the loading screen | Its chairs, beds, counters, doors and standing places are baked. Results are cheaply loaded again in the future. |
| New people come into the loaded area or walking into new NPC full cells| 8 to 23 ms for a dozen people, on top of what OpenMW itself needs for the new cells | Each of them starts a script. I don't have a good way of handling relatively instant reactions for stuff and loading all the required NPC scripts. |

Everything has had extensive optimization attempts including baking and caching as much information as possible. Basically on first entrances into cells and towns you'll have minor to occasionally major spikes but then subsequent play should be incredibly cheap.


## Settings

Options, Scripts, **Dynamic NPC Framework**: conversations, schedules and voices on or off, subtitles, times between talks, door sounds, companion dialogue, and people, furniture and places to leave alone. **Schedule Browser** gives you a menu that shows
where anybody is supposed to be from both generated and manually created schedules.

Under **Troubleshooting**:

- Debug logging is on by default since this is an alpha stage where bugs are likely. Performance is better with it off you can change it in settings
- **Put Everything Back And Switch Off** sends everybody back to where the game had them, undoes what the mod changed and keeps it switched off. Should leave quest moved NPCs, dead, and disabled NPCs alone.

## Bugs

[Open an issue](https://github.com/LiamAFarley/Dynamic-NPC-Framework/issues/new/choose). Follow the instructions so I can try to understand or reproduce it.

## Custom content

Schedules, scenes, lines, companions and exclusions are JSON files, and any mod can bring its own: [docs/ADDING_CONTENT.md](docs/ADDING_CONTENT.md).

## Acknowledgements / credits

Files of Sit Down, Please!, OpenMW Lua Parry, Animated Morrowind, OAAB_Data, RR Mod Series, the Comberry Bush and Ingredient Replacer, Bards of Bardenfell and Dynamic Conversations. Thanks to their authors.

- Savakaarlsang and Max Yari: SitDownPlease
- Tauer: Dynamic Conversations MWSE
- FoxUnder: Daily Chores, Eating Habits dependencies.
- SaintJ: a block used for sparring 
- S9T9K: Demo voice assets
- dubiousNPC: Dubious_animation_Repo
- Animated Morrowind: Props and a few animations
- Ewoklord: additional province dialogue
- Von Djangos/Von Wolfe: original dialogue and immersion mods that inspired this, + bard/sermon mods this directly loads from.
