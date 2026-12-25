# Dynamic NPC Framework

The people of Morrowind get a day of their own. They go home at night, sleep in their beds, open their stalls, sit down in the
tavern, order food and drink, work, pray, practise and talk to each other, with voices.

## You need

- **OpenMW 0.52**
- **OdaiHTN - The AI Framework**
- **Daily Chores**
- **Eating Habits**
- **UIToolkit**
- **Sermons and Preachers**
- **Jammings Off** (the `xbase_anim*.nif` files)

Tamriel Rebuilt is supported and not needed. So are two companions, who have lines of their own here: Julan (Julan Ashlander Companion) and Arvesa
(Arvesa - An Armiger's Tale).

## Install

0. This repository is the code. Unpack all of these into the same folder, beside `scripts`:

   - `Dynamic_NPC_Framework_Voices_1.zip` (2,643 MB)
   - `Dynamic_NPC_Framework_Animations_and_Meshes_1.zip` (99 MB)
   - `Dynamic_NPC_Framework_Songs_and_Extra_Voices_1.zip` (274 MB)

   The download link will be here soon. After an update of the code they stay as they are, unless a number here has changed.
1. Add every folder above as a data folder, and this one **after all of them**. It has three files that must win over OdaiHTN's.
2. Turn on these content files: `UIToolkit.omwscripts`, `Dynamic_NPC_Framework_Props.esp`,
   `Dynamic_NPC_Framework.omwscripts`.
3. Leave these **off**; only their files are used: `odaihtn.omwscripts`, `Daily Chores.omwscripts`, `Eating Habits.omwscripts`, and the plugins of
   Sermons and Preachers and of Bards of Bardenfell. Turned on, they would steer the same people.
4. In `settings.cfg`:

   ```
   [Game]
   use additional anim sources = true
   smooth animation transitions = true
   ```

   **Without the first line nobody is animated**, and OpenMW has it off by default. In the launcher it is Settings, Visuals, Animations.
5. Let no later mod replace the skeletons of Jammings Off. With the larger standard ones people do not fit narrow stairs.

## In the game

- Options, Scripts, **Dynamic NPC Framework**: conversations and schedules on or off, subtitles, sound, times between talks, people,
  furniture and places to leave alone.
- Schedules can be turned off at any time. Everybody goes back to where the game placed them, once you are not looking.
- The first visit to a place takes a moment longer: seats, beds and ways are worked out once and kept in the save.

## Something wrong?

Send `openmw.log` (in Documents/My Games/OpenMW), the first lines of `VERSION.txt`, where it was, who it was and what time it was in the game.
