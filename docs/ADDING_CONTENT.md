# Adding content

What people do, say and avoid is data: JSON files under `scripts/ProceduralChatter/Data/`. Those folders are read from every mod in your load order, so put yours into a mod of your own, in files with names of
your own; nothing here has to be edited. Files are merged, and where two say something about the same thing, the later name in the alphabet wins.

- Record IDs, cell names and classes are compared without regard to upper and lower case.
- New files are seen after OpenMW is started again; for a change in a file, `reloadlua` in the console is enough.
- A mistake never stops the rest. Look for the name of your file in `openmw.log`.

| You want | Folder in `Data/` | All fields |
|---|---|---|
| Somebody or some place left alone | `Blacklists/` | [Blacklists](../scripts/ProceduralChatter/Data/Blacklists/SCHEMA.md) |
| A day for somebody, rules for a place, a quest that needs its people | `Profiles/` | [Profiles](../scripts/ProceduralChatter/Data/Profiles/SCHEMA.md), [schedule blocks](../scripts/ProceduralChatter/Schedule/Track/SCHEMA.md) |
| New lines | `Dialogue/Libraries/`, `Dialogue/VoiceData/` | [Lines](../scripts/ProceduralChatter/Data/Dialogue/Libraries/SCHEMA.md), [lengths](../scripts/ProceduralChatter/Data/Dialogue/VoiceData/SCHEMA.md) |
| A new thing to do | `Sequences/`, `Activities/` | [Scenes](../scripts/ProceduralChatter/Data/Sequences/SCHEMA.md), [steps](../scripts/ProceduralChatter/Data/Sequences/ACTIONS.md), [who and when](../scripts/ProceduralChatter/Data/Activities/SCHEMA.md) |
| A companion who talks | `CompanionDialogue/` | [Companions](../scripts/ProceduralChatter/Data/CompanionDialogue/SCHEMA.md) |
| Shops, taverns and temples of a new town | `ScheduleData/ScheduleGenerationData/` | [Places](../scripts/ProceduralChatter/Data/ScheduleData/ScheduleGenerationData/SCHEMA.md) |
| The right door of a building with several | `routing/mods/<your mod>/` | [Doors](../scripts/ProceduralChatter/Data/routing/SCHEMA.md) |
| A chair or bed that is sat on badly | `furnitureProfiles/<your mod>/` beside `scripts/` | below |

## Leave somebody alone

`Data/Blacklists/mymod.json`:

```json
{
  "bannedIds": { "my_quest_npc": true },
  "scheduleBannedIds": { "my_shopkeeper": true }
}
```

The first is never touched. The second still sits, talks and works, but goes nowhere.

## Give somebody a day

`Data/Profiles/NPCs/mymod.json`:

```json
{
  "npcs": {
    "dralosa athren": {
      "homeCell": "Balmora, Dralosa Athren's House",
      "schedule": {
        "mode": "replace",
        "patch": {
          "Monday": { "9-12": "Balmora, Dorisa Darvel: Bookseller", "19-23": "Balmora, Eight Plates" },
          "Friday": { "19-23": "Balmora, Eight Plates" }
        }
      }
    }
  }
}
```

Days are Monday (Morndas) to Sunday (Sundas). The hours left open, and the night, she spends in `homeCell`. How she gets there, which chair she takes and what she does there is worked out by the
mod. Anybody without a profile who lives in a town gets a generated day; a profile replaces it.

## A quest that needs its people

In the profile of the person, or of a place under `locations`. While the quest is between these stages she stays where the game has her:

```json
{
  "npcs": {
    "dralosa athren": {
      "questConditions": [
        { "quest": "MyMod_Quest", "stageMin": 10, "stageMax": 40,
          "entries": [ { "systems": { "schedule": { "enabled": false }, "activity": { "enabled": false } } } ] }
      ]
    }
  }
}
```

The systems are `schedule`, `activity`, `sit`, `sleep`, `conversation` and `sequence`.

## New lines

`Data/Dialogue/Libraries/mymod.json`:

```json
{
  "SmallTalk": { "Snippets": {
    "MyMod_Mudcrabs": {
      "conditions": { "location": "Balmora", "target": { "race": "!argonian" } },
      "chunks": {
        "Intro": { "speaker": 1, "lines": [ { "id": "MyMod_Mudcrabs_1", "text": "My brother swears he sold his boots to a mudcrab." } ], "next": "Reply" },
        "Reply": { "speaker": 2, "lines": [ { "id": "MyMod_Mudcrabs_2", "text": "Your brother drinks with the mudcrabs too." } ] }
      }
    }
  } }
}
```

Recordings lie at `sound/Vo/ProceduralChatter/<race>/<m or f>/<line id>.mp3`. Without one the line is a subtitle.

## A new thing to do

The scene, `Data/Sequences/mymod.json`:

```json
{
  "mymod_look_about": {
    "schemaVersion": 1,
    "posture": "stand",
    "roles": { "actor": { "required": true } },
    "steps": [
      { "id": "yawn", "role": "actor", "action": "animate", "animation": "pcidle_yawn_0", "mask": 15, "timeout": 10, "onFailure": "skip" },
      { "id": "done", "action": "release", "timeout": 5 }
    ]
  }
}
```

Who does it, where and when, `Data/Activities/mymod.json`:

```json
{
  "mymod_look_about": {
    "id": "mymod_look_about",
    "sequenceRef": "mymod_look_about",
    "location": "exterior",
    "frequency": 0.3,
    "class": ["commoner", "pauper"],
    "timeWindows": { "morning": true, "afternoon": true }
  }
}
```

This reaches everybody outdoors. Rooms have lists of their own: add to one with a location profile, `Data/Profiles/Locations/mymod.json`:

```json
{
  "locations": {
    "mymod_eight_plates": {
      "match": { "cells": ["Balmora, Eight Plates"] },
      "entries": [
        { "activities": { "mode": "add", "add": {
          "mymod_look_about": { "id": "mymod_look_about", "sequenceRef": "mymod_look_about", "frequency": 0.3 } } } }
      ]
    }
  }
}
```

Animations are ordinary `.kf` files in `animations/xbase_anim/`; the name in a scene is the animation group in the file. Longer scenes to learn from: `shore_fishing`, `eat_soup` and `enchant_item` in `Data/Sequences/`.

## A chair or bed

Seats are measured from the model, so most need nothing. For one that is sat on badly, add a line to `furnitureProfiles/<your mod>/chairProfiles.txt` with the header of
[ours](../furnitureProfiles/ProceduralChatter/chairProfiles.txt): offsets in units, separated by tabs. The format is that of Sit Down, Please!, whose files work here too.
