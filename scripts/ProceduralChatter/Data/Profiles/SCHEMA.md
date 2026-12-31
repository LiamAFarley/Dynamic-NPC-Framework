# ProceduralChatter Profile Schema

Profile JSON files live under `scripts/ProceduralChatter/Data/Profiles/` and are loaded through the OpenMW VFS. Files whose base name starts with `_` are examples/templates and are ignored.

Each file may define any of these top-level objects:

```json
{
  "locations": {},
  "npcs": {},
  "pools": {},
  "presets": {},
  "tags": {}
}
```

Keys are matched case-insensitively. Hard blacklists still run before profiles and always win.

NPC `scheduleVariants` and `journeyTransitions` define save-bound quest-driven
stays and journeys. See [the journey runtime contract](../Journeys/SCHEMA.md).
`departure.delayGameHours` controls the post-quest stay; the destination variant
becomes active only after confirmed journey completion.
For repeating travel, NPC `schedule.journeys` supplies weekly departures using
the same routes and destination `scheduleVariants`. See
[weekly journey authoring](../Journeys/WEEKLY.md). Ordinary weekday/hour blocks
continue to describe local life at each stop; a weekly journey owns movement
between stops.
Location and NPC profiles may additionally declare profile-level blocks beside
`entries` (`interactionSlots`, `browseTargets`, `sermonAttendance`,
`gatheringAttendance`, `bindings`, `venueType`/`venue`); those apply whenever
the profile's `match` matches the cell.

## Location Profiles

```json
{
  "locations": {
    "balmora_south_wall_cornerclub": {
      "displayName": "Balmora, South Wall Cornerclub",
      "match": {
        "cells": ["Balmora, South Wall Cornerclub"],
        "cellPrefixes": ["Balmora, South Wall"],
        "gridCells": [{ "x": -3, "y": -2 }],
        "regions": ["Ascadian Isles Region"]
      },
      "entries": [
        {
          "when": { "hours": ["18-23"], "periods": ["evening"] },
          "systems": {
            "activity": { "enabled": true },
            "sit": { "enabled": true },
            "sleep": { "enabled": false },
            "conversation": { "enabled": true, "allowWalk": true },
            "schedule": { "enabled": true }
          },
          "activities": {
            "mode": "patch",
            "add": { "eating_snack": { "frequency": 4.0 } },
            "remove": ["eat_bread"]
          },
          "furniture": {
            "sit": {
              "allowedProfiles": ["sdp_barstool"],
              "deniedProfiles": ["sdp_throne"],
              "preferredTags": ["bar"]
            }
          },
          "wanderRadius": 512,
          "sittingRadius": 1024,
          "arrivalPolicy": {
            "useRandomNavmeshArrival": true,
            "arrivalTarget": { "position": [120, 240, 0], "yaw": 1.2 },
            "arrivalSampleCenter": { "position": [120, 240, 0] },
            "arrivalSearchRadius": 768,
            "arrivalGridWidth": 7,
            "arrivalGridHeight": 7,
            "arrivalGridSpacing": 128
          }
        }
      ]
    }
  }
}
```

`when.hours` ranges are `"H-H"` or `"H:MM-H:MM"` (bounds may mix, `24` ends at midnight, a range may wrap past midnight), so a window can open or close on a quarter hour (`"5:45-9"`).

`furniture.sit` lists (`allowed*` / `denied*` profiles, record IDs, models, tags, and `deniedFormIds` for single placed objects such as one chair) shape ambient sitting only. A schedule segment's `posture.seatPool` is a manual assignment: its actor is matched against the pool alone, so the pool may name a seat the ambient policy denies.

`arrivalTarget` is exact and takes precedence over random arrival. When `useRandomNavmeshArrival` is true and no exact target is present, the player script samples a bounded grid around `arrivalSampleCenter.position` or the NPC's current materialized position. `arrivalGridWidth`, `arrivalGridHeight`, and `arrivalGridSpacing` tune that grid; `arrivalSearchRadius` limits accepted candidates; `arrivalSampleMaxVertical` may override the default vertical snap range. Runtime clamps oversized or nonsensical values.

## `questConditions` - per-quest-stage schedules

`questConditions` is a list of quest gates. Each gate carries a quest id, an
optional stage bound, and the usual `entries` blocks. Gates are evaluated in
order and **the last matching gate wins for any given key**, so list the
narrowest/most specific stage bound first and the broadest fallback last.

```json
"npcs": {
  "tr_m2_amiro": {
    "displayName": "Amiro",
    "schedule": {
      "mode": "replace",
      "default": { "cell": "old ebonheart, guild of fighters" }
    },
    "questConditions": [
      {
        "quest": "TR_m2_FG_AkaStat",
        "stageMin": 50,
        "entries": [
          {
            "systems": { "schedule": { "enabled": false } },
            "wanderRadius": 0
          }
        ]
      }
    ]
  }
}
```

Stage bounds: `stage` (exact), `stageMin` (inclusive), `stageMax` (inclusive).
All three are optional but at least one is required for a gate to be
meaningful. An absent quest reads as stage `0`, so `"stageMax": 0` means "not
started yet" and `"stageMin": 1` means "underway".

`questConditions` supports only those three bounds. `journeyTransitions`
(`JourneyRules.validateTransition`) additionally accepts `stages` (a list of
accepted stages) and `excludeStages`. Do not mix the vocabularies: `stages` in
a `questConditions` gate is silently ignored, so the gate would match every
stage instead of the intended few.

`questConditions` runs **after** location profiles and NPC per-cell overrides,
so a quest gate always has the highest precedence for the keys it sets. That is
what makes a gate authoritative for `systems.schedule.enabled`, `homeCell` and
`wanderRadius`.

A gate on an NPC may also carry `cellEntries`, shaped like the NPC's own
`cellEntries` (cell name or `Exterior: gx, gy` to entry list). They apply after
the gate's plain `entries` and only in that cell (town rows before grid rows),
so a per-cell behaviour can change before and after a quest stage:

```json
"cellEntries": {
  "Firewatch, Ember Keep: Great Hall": [{ "systems": { "sit": { "enabled": true } } }]
},
"questConditions": [
  {
    "quest": "example_quest",
    "stageMin": 100,
    "cellEntries": {
      "Firewatch, Ember Keep: Great Hall": [{ "systems": { "sit": { "enabled": false } } }]
    }
  }
]
```

Full order for one NPC: location profiles (and their own quest gates) → NPC
base `entries` → NPC `cellEntries` → NPC quest gates, each gate's `entries` then
its `cellEntries`. Locations are defaults: an NPC's own profile always beats
them, so a base `sleep`/`sit` disable cannot be re-enabled by a location, and a
location quest gate does not beat an NPC base value either (use an NPC gate for
that). Location quest gates do not accept `cellEntries`; a location is already
cell-scoped.

### Generated NPC profiles

A generated schedule is a generated NPC profile. An actor with no authored NPC
profile and a generated schedule gets a policy half derived from that schedule
(`GeneratedTracks.profile`, read through `GeneratedScheduleManager.getGeneratedProfile`)
and resolved as its NPC base and `cellEntries` layers, in the shape above. An
authored NPC profile (any `npcs` row) wins entirely: the generated one is then
ignored, and whatever such an actor needs comes from its own profile.

The derived policy is the visit. Generation assigns it in advance, so once loaded a
generated visitor is indistinguishable from an authored profile allocating the same
pools. Each generated block is classified by its origin:

| Kind | Block |
|---|---|
| `service` | tagged `temple_service` (the Sunday service; attendance itself stays the encoded `perform`) |
| `evening` | the evening tavern block (`ScheduleGenerator.eveningBlockFor` key, cell `meta.eveningTavern`) |
| `shelter` | a `NIGHT_BLOCKS` block in `meta.homeOrShelter` for an actor with no `homeCell` |
| `shop` | tagged `shopping` (booked by `addShopping`) |

A block in the actor's own `homeCell` is never a visit. For each visit, the
visited cell's location `visitors` block for that kind is stamped onto the actor:

```json
"locations": { "some_shop": {
  "match": { "cells": ["Balmora, Some Shop"] },
  "entries": [ ... residents ... ],
  "visitors": {
    "shop": { "entries": [
      { "activities": { "mode": "replace", "pool": "interior_visitor_store" } },
      { "systems": { "sit": { "enabled": false }, "sleep": { "enabled": false } } } ] }
  }
} }
```

That yields `cellEntries: { "<cell>": [ ...those entries, each with when { days: [<day>],
hours: [<block hours>] } ] }` (a block past midnight splits onto the next day).

Rules for `visitors`:
- **Kinds** are `shop`, `evening`, `shelter` and `service`.
- **Entries** are ordinary profile entries without `when`.
- **When several location profiles match a cell,** the last-ranked one that declares a kind wins that kind whole.
- **A named pool** must exist; an unknown name is a load warning.
- **A place that declares nothing for a kind** gets the entries of a file's own top-level `visitors` (same shape), where
  `any` covers a kind without entries of its own. The interior generator writes it: a shop visit to a tavern that also
  trades is still a shop visit, and a kind of visit nobody wrote a list for only idles and talks.
- **`visitors`** is read only by the global VM's generation, is never applied by the location's own entries, and is
  stripped from the published bundle.

The interior activity generator writes a `visitors` block for every cell it covers. Authored venues declare their own
(`eight_plates.json`, `arrilles_tradehouse.json`).

A cell on the market list (`Data/ScheduleData/ScheduleGenerationData/markets.json`) gets the market block: the
`interior_visitor_market` pool; `systems.sequence.participate.deny` naming every shop visit, so a visitor is never
cast as a stall holder; and the entry fields `idleAnchors: false` and `wanderRadius`. With `idleAnchors: false` the
actor takes no baked standing spot (JSON and native anchors still apply): it arrives, wanders `wanderRadius` units
as its durable `scheduleWander`, and after each sequence wanders on from where it ended.

Nothing is stored: the profile is derived from the restored generated entry and the current profile data (re-derived
when the profile data generation changes), so it is correct after a load. It goes with the generated schedules on a
new game.

The generated layer is owned by the `Core/global.lua` script instance. The other global scripts that resolve profiles
read it through the `ProceduralChatter` interface (`getGeneratedProfile`; `Core/global.lua` registers it from
`Core/Global/Interface.lua`). Player and NPC VMs resolve without it.

When a resolved `sit` turns off for an actor holding an ambient seat (authored or
generated window opening, profile change), the sitting scan stands the actor up.

### Profile-hours schedules: sleep windows and posts

An NPC with no authored `schedule` and no baked/generated schedule gets one from
its interior `cellEntries` (`JSONScheduleManager.profileHoursSchedule`). Only
entries whose `when` holds `hours` and nothing else count:

- `systems.sleep.enabled: true` makes each window a `Sleep` block in that cell.
- `post` makes each window a `Post` block: a free segment with
  `where: { native = true }` that walks the actor to its own native position in
  that cell when the window opens, whatever it was doing.
  `"post": { "native": true, "static": true }` also holds the actor still there
  (a zero-radius wander) until the window closes, through its chores at the post;
  the block's end hands back the actor's own package.
- In the default cell of an actor with a sleep window, an hours-only window with
  `systems.sit.enabled: false` is a post too (a vendor's open hours), not static.

The default cell is the first sleep window's cell, else the declared post's cell.
Every other hour belongs to that cell. A static post pairs with a sit-off window
so the actor is not seated at the post:

```json
"cellEntries": { "ebonheart, six fishes": [
  { "when": { "hours": ["2-14"] }, "systems": { "sequence": { "lead": { "allow": ["sweep_and_wander"] } } } },
  { "when": { "hours": ["14-2"] }, "post": { "native": true, "static": true },
    "systems": { "sit": { "enabled": false }, "sequence": { "lead": { "allow": ["clean_tankard"] } } } }
] }
```

Lists merge by index (`deepMerge`), so windowed allow lists should cover
disjoint hours rather than override an unwindowed list. Generated publicans use
this form.

### Expressing a stage-dependent relocation

A quest that removes an NPC and sends them somewhere else is two gates: one
narrow gate for the post-removal world state, and the base `schedule` acting as
the fallback for everything before it. The broad gate must come last, because
last-match-wins.

```json
"scheduleVariants": {
  "still_here": {
    "schedule": { "mode": "replace", "default": { "cell": "akamora, guild of fighters" } }
  },
  "rehomed": {
    "schedule": { "mode": "replace", "default": { "cell": "old ebonheart, guild of fighters" } }
  }
},
"questConditions": [
  { "quest": "TR_m2_FG_AkaStat", "stageMin": 50,
    "entries": [ { "systems": { "schedule": { "enabled": true } } } ] }
]
```

`schedule.default` is the post-removal home and the gate re-enables the
schedule once the stage is reached. For an NPC who should *disappear* rather
than move, set `systems.schedule.enabled` to `false` in the gate instead, and
leave `schedule` absent so no fallback home exists.

### Journey transitions (quest-triggered relocation)

`scheduleVariants` also backs `journeyTransitions`, which physically walks the
NPC along a route to a destination cell and then applies the named variant:

```json
"scheduleVariants": {
  "home": {
    "schedule": { "mode": "replace", "default": { "cell": "Ald-ruhn, Tuveso Beleth: Smith" } }
  }
},
"journeyTransitions": [
  {
    "id": "koal_pilgrimage_return",
    "revision": "1",
    "quest": "HR_KoalCave",
    "stageMin": 100,
    "variant": "home",
    "route": "koal-cave-ald-ruhn-smith",
    "stayCell": "Koal Cave",
    "departure": { "delayGameHours": 48 }
  }
]
```

The transition is selected by `Rules.matches` against the player's stage for
`quest`. `route` must name a defined route and `variant` a defined entry in
`scheduleVariants`. `revision` is load-bearing: changing a transition or a
variant bumps it, and `JourneyDirector` suspends any in-flight journey whose
revision no longer matches, so an active walk is never torn down into a
half-applied new destination.

### Blocked-window shapes

An NPC who is only *temporarily* removed (arrested, detained, away on a job)
needs no gate that disables the schedule permanently. Use a bounded window:

```json
"questConditions": [
  { "quest": "HH_EbonyDelivery", "stageMin": 60, "stageMax": 60,
    "entries": [ { "systems": { "schedule": { "enabled": false } } } ] }
]
```

A single-stage window (`stageMin` == `stageMax`) blocks only that stage and
restores the schedule at the next one, which is the correct shape for an NPC
who is arrested and later returns.

### `questConditions` on a location profile

The same gate shape works on `locations.<key>`, which lets a **cell** react to
a quest the way an individual does:

```json
"locations": {
  "old ebonheart, fighters guild": {
    "match": { "cells": ["Old Ebonheart, Guild of Fighters"] },
    "questConditions": [
      {
        "quest": "TR_m2_FG_AkaStat",
        "stageMin": 50,
        "entries": [
          {
            "systems": { "conversation": { "enabled": false } },
            "activities": { "mode": "replace", "pool": {} }
          }
        ]
      }
    ]
  }
}
```

Use it for the aftermath of a quest in a place: the guild hall that closed
stops taking visitors, the temple that burned stops holding sermons, the
market that got closed off stops drawing a crowd.

**A location gate may not set `homeCell` or `schedule`.** Those two fields send
an NPC somewhere, so a gate setting either would relocate *every* NPC in the
cell. The loader warns and the validator rejects it. Gate on `systems`,
`activities`, `furniture` or `arrivalPolicy` instead — those change how the
place behaves, not where anyone goes. Relocating a specific person is an
`npcs.<id>` concern.

**Precedence.** Location gates are applied inside `applyLocationProfiles`, in
the same ranked order as every other location-keyed field (exact cell, grid,
region, then cell prefix), so a gate on a later-ranked profile beats an
earlier one. NPC-scope `questConditions` still apply *after* all of that and
therefore still win overall. To let one NPC opt out of a cell-wide gate, use
`inheritsLocationProfiles: false`, or give that NPC its own NPC-scope gate with
the opposite bound.

`stage`/`stageMin`/`stageMax` are the only bounds accepted here; `stages` and
`excludeStages` are journey-only and are rejected rather than ignored.

## NPC Profiles

```json
{
  "npcs": {
    "caius cosades": {
      "displayName": "Caius Cosades",
      "inheritsNpcProfiles": ["_bard_common"],   // entries from shared npcs/<id> templates, applied first
      // Template files must not start with '_' (ProfileDataLoader skips them).
            "inheritsLocationProfiles": true,
      "entries": [
        {
          "when": { "periods": ["night"] },
          "systems": { "sleep": { "enabled": true, "wakeHour": 8 } }
        }
      ],
      "cellEntries": {
        "Balmora, South Wall Cornerclub": [
          {
            "when": { "hours": ["18-22"] },
            "activities": {
              "mode": "replace",
              "pool": { "eating_snack": { "id": "eating_snack", "sequenceRef": "eating_snack", "frequency": 5.0 } }
            }
          }
        ]
      },
      "schedule": {
        "mode": "patch",
        "default": { "cell": "Balmora, Temple" },
        "patch": {
          "Sunday": {
            "10-12": "ExteriorAnchor: town_square",
            "14-16": "ExteriorAnchor: docks_static",
            "18-22": "Balmora, South Wall Cornerclub"
          }
        }
      },
      "exteriorAnchors": {
        "town_square": {
          "cell": "Exterior: -3, -2",
          "position": [1000, 2000, 0],
          "yaw": 1.5,
          "wanderPackage": { "type": "wander", "radius": 512 }
        },
        "docks_static": {
          "cell": "Exterior: -3, -2",
          "position": [1800, 2400, 0],
          "yaw": 3.1,
          "wanderPackage": { "type": "static" }
        }
      },
      "nativePositions": {
        "default": {
          "cell": "Exterior: -3, -2",
          "position": [0, 0, 0],
          "yaw": 0,
          "wanderPackage": { "type": "wander", "radius": 256 }
        }
      }
    }
  }
}
```

`ExteriorAnchor: anchor_id` schedule destinations are named exterior schedule stops. They are treated as exterior assignments, but resolve to the matching NPC `exteriorAnchors[anchor_id]` position and `wanderPackage`. This allows several distinct scheduled locations inside one exterior grid, such as wandering in a town square during one block and standing statically on docks during another.

`schedule.default` is a plain fallback location (`{ "cell": "<cell name>" }`,
including `ExteriorAnchor: <id>`) applied to every day and hour the profile does
not explicitly patch. It is filled in as a full-day `0-24` block for all seven
days. Any specific patch block wins that overlap, including a wrapping night
block after midnight. Use it so an NPC who only has a few patched blocks (or
none at all - a profile-only schedule) still has somewhere to be instead of
falling into an unassigned gap. Profile-only schedules with no assignment and no
default fall back to the authored `homeCell`, then the persisted first-sight
cell. The current cell's `nativePositions` row is a visit standing spot and is
not that home.

`nativePositions` are treated as profile-declared native homes. When an NPC is in a cell with a matching `nativePositions` entry, `NPCState.loadNativeOrigin` returns the declared position/rotation instead of the persisted first-seen position. This means activity/conversation return anchors, sleep fallback positions, and schedule return logic all use the JSON-defined spot. For interior schedule destinations, the NPC will also walk to the declared `nativePositions` spot after materialising and then apply its `wanderPackage` (`static` or `wander` radius).

`originCell` (optional) declares the cell the NPC's reference physically stands in — an interior cell name, an `Exterior: gx, gy` token, or an `ExteriorAnchor: id`. It is the cell the cold-NPC resolver force-loads first to learn a never-witnessed NPC's reference, so it should be the game's original placement (the ESM reference cell), not a scheduled destination. When absent, the resolver falls back to `schedule.default`, then `homeCell`, `nativePositions`, exterior anchors, and the authored schedule cells; a declared `originCell` that misses logs a warning if the NPC is found elsewhere.

`made` (optional boolean) marks a profile of a place in a group whose people the mod makes itself: its key is the place, not a record, and whoever holds the place goes by it. See [the journey runtime contract](../Journeys/SCHEMA.md).

`coldLoad` (optional boolean, default `false`) marks an NPC whose reference must be known before the player ever sees it. Flagged NPCs are resolved once each per playthrough, on the first update after a new game or a load (a record a save has not tried yet, and only when its plugin is loaded): the resolver looks the record up in the interior preload's cached NPC references, then loads its `originCell` and the other authored cells listed above, learns the reference and captures its native home. NPCs without the flag are never cell-loaded for discovery; they are learned on first sight or from the preload's cached references.

`wardrobe` (optional list of clothing record ids) is what an NPC owns and wears all day. What is missing from its
inventory is made and put on when it comes into the loaded area (`Managers/Wardrobe.lua`). For hours in other clothes, or
none of them, the block's sequence takes the outfit off (`prop.unequip` of `@outfit`) and the end of its run puts it back.

`worksOutdoors` (optional boolean, default `false`) lets a merchant who trades outdoors do activities there. Without it a
barter NPC in an exterior cell starts none and is cast in none, whatever its pools say
(`Managers/ServicePolicy.isActivityBlocked`). Give it a pool too: `NPCs/outdoor_smiths.json` names the outdoor cell in
`cellEntries`, replaces the table with the smith's own work and refuses every other scene.

### Schedule browser labels

Any object-form schedule block may include a free-form `tag` string. The browser
appends it to the location, for example `Balmora, Temple (Sermon)`. Tags describe
the authored block; they do not start a routine or change movement. They also
work on non-routine blocks and survive track decoration. Existing bard and
preacher profiles declare `Performance` and `Sermon` respectively; the browser
does not infer labels from NPC IDs or routine names.

```json
"schedule": {
  "mode": "patch",
  "displayDefaultCell": "Balmora, Temple",
  "patch": {
    "Sunday": {
      "9-14": { "cell": "Balmora, Temple", "tag": "Sermon", "routine": "sermon_rd" }
    }
  }
}
```

`schedule.fillGaps` (optional boolean, default `true`): hours the schedule leaves empty are filled
automatically. Today that means the automatic night sleep: an NPC whose schedule holds one thing (a lecture
from 14:00 to 16:00) still goes to bed at night in the interior it is in, or sleeps on a seat when no bed is
free. Set `"fillGaps": false` on a schedule that is complete as written and must get nothing generated
around it. A block that covers the night is never a gap: it sleeps only if it carries a sleep segment.

`schedule.displayDefaultCell` is a browser-only fallback for unassigned hours.
Use the NPC's actual native venue; it is not a relocation destination or a
substitute for the gameplay-affecting `schedule.default`. Profile-only gap
displays prefer `displayDefaultCell`, then the derived `baseExterior` (the
native exterior where the NPC waits between blocks), then an unambiguous saved
native cell, then `homeCell` — a sleep home (e.g. Vodunius Nuccius' house) must
not shadow the exterior he actually stands in during gaps. Generated/baked gaps
prefer `BaseExterior` (the normal between-block return destination), with
native/home information as fallback. No unknown gap is silently turned into a
new gameplay assignment. Exterior labels use the engine cell name plus grid
coordinates, e.g. `Seyda Neen (-2, -9)`.

An object-form schedule block may declare a fixed `seat` with numeric
`position`, `yaw`, `exitPosition`, optional `exitYaw`, and optional `animation`.
The schedule walks to its destination anchor before claiming the seat. The
sitting operators lerp from the standing approach into the exact seat pose,
hold that pose each frame for the block, and lerp back to `exitPosition` when
the block ends. This is useful for authored seats without a furniture object,
or for a chair the furniture solver rejects: the seat is assigned directly and
no furniture geometry or clearance check runs. A track segment may carry the
same `seat` object; on a `perform` segment with `layers.startAfter: "seated"`
the perform starts once the actor holds the seat. A segment `posture.seatPool`
likewise seats its actor in that pool without the `sit` subsystem: `sit` gates
ambient sitting only, so a profile can keep it off outside its seat segments and
the actor never takes another chair.

## Interaction Slots

Location profiles may declare named interaction slot sets used by sequence
targets. The location `match` block is inherited, so a slot set only resolves in
cells the containing profile matches. Slot sets may also live inside a
time-gated entry block and merge the same way as other entry fields.

```json
{
  "locations": {
    "balmora_temple_shrine": {
      "match": { "cells": ["Balmora, Temple"] },
      "interactionSlots": {
        "shrine_points": {
          "selector": { "type": ["Activator"], "recordId": ["furn_shrine_almsivi_01"], "maxDistance": 2048 },
          "slots": {
            "approach": { "offset": { "x": 96, "y": 0, "z": 0 } },
            "pose": { "offset": { "x": 0, "y": 48, "z": 0 }, "yawFromObject": true, "posture": "stand", "lerpSeconds": 0.5 }
          },
          "capacity": 2,
          "roles": ["pilgrim"],
          "tags": ["shrine"]
        }
      }
    }
  }
}
```

- `selector` accepts the same fields as definition-local sequence target
  selectors (`type`, `recordId`, `model`, `formId`/`formIds`, `tag`/`tags`, `maxDistance`, `excludeNear`/`includeNear` (lists of `{x,y,z,radius}`; include is a whitelist, empty = off),
  `enabledOnly` is implicit). Types are object types (`Static`, `Activator`,
  `Container`, `Door`, `Miscellaneous`, ...). `formId`/`formIds` (and `deniedFormIds`) name a placed object as `<plugin>:0x<its number in that plugin>`,
  e.g. `TR_Mainland.esm:0xa7821`, never by the engine's own id, which carries the load order. A seat named so is always baked: walls or furniture
  around it never refuse it.
- `slots` keys are slot names used by sequence steps (`target.slot`). `offset`
  is applied in the object's local frame unless `localSpace` is `false`.
  Facing rules: `yawFromObject` faces the object from the slot; `yawOffset` is
  relative to the object's yaw; `yaw` is absolute; default is the object's yaw.
  `reachScale` (0 to 1) lets a slot grow with its occupant: the offset from the object is multiplied by
  `1 + reachScale * (reach - 1)`, where reach is the occupant's object scale times its race's weight
  (the engine widens an NPC by weight), so a pair of fighters stands apart by what their builds reach.
- `capacity` defaults to 1. A sequence run claims the object while it owns the
  target; other runs skip a candidate at capacity or claim the next one.
- Definition-local `slots` override profile slots for the same target.
- Offsets are local to the object origin, which is often above the floor
  (e.g. `furn_com_rm_bookshelf_02` sits ~90 units above its base): authors must
  add a negative `z` so approach/pose points land on walkable floor, or the
  move step fails `move_stuck` at an unreachable point.
- Unknown selector/slot keys are ignored at runtime; the offline validator and
  the sequence compiler reject malformed definition-local entries.

## Semantic Bindings

Location profiles (and NPC profiles, where the owner defaults to that NPC) may
declare named **semantic bindings**. A binding names one owner and one purpose,
and selects one exact physical placement in the matched cell. It is the durable
record behind a hard/preferred placement: sequence targets and gathering lanes
cite a binding by name instead of re-scanning by record ID, and the resolved
physical row is what a reload re-selects.

```json
{
  "locations": {
    "seyda_neen_arrilles_tradehouse": {
      "match": { "cells": ["Seyda Neen, Arrille's Tradehouse"] },
      "bindings": {
        "publican_counter_seat": {
          "owner": { "type": "npc", "id": "arrille" },
          "purpose": "seat",
          "mode": "hard",
          "fallback": "ordinary_assignment",
          "stable": true,
          "selector": { "type": ["Activator", "Static"], "recordId": ["furn_de_p_stool_01"], "maxDistance": 1024 },
          "area": { "radius": 512, "zBand": 160 },
          "recordId": "furn_de_p_stool_01",
          "model": "meshes/f/furn_de_p_stool_01.nif",
          "yaw": 1.57,
          "yawTolerance": 0.1,
          "slot": 1,
          "postPackage": { "type": "static" }
        },
        "king_throne": {
          "owner": { "type": "role", "id": "king" },
          "purpose": "seat",
          "mode": "preferred",
          "fallback": "live",
          "selector": { "tag": ["throne"], "maxDistance": 2048 }
        }
      }
    }
  }
}
```

- `owner` — `{ "type": "npc"|"role"|"sequence"|"routine"|"sermon"|"gathering"|"idle",
  "id": "<record id / role id / definition id>" }`. On an NPC profile the owner
  defaults to `{ "type": "npc", "id": "<profile key>" }`.
- `purpose` — `"seat"`, `"bed"`, `"target"`, `"arrival"` or `"idle"`.
  `purpose` is the semantic lane; the furniture `interaction` (`sit`/`sleep`)
  stays the geometry lane. The two never collide.
  **Establishment today is `seat`/`bed` only**: those are the purposes a
  sequence target can record an exact physical row for. `target`/`arrival`/
  `gathering` bindings are readable by their consumers but have no producer
  yet (Phase 10 P10-1), so a sequence definition citing one is rejected at
  compile time rather than failing as `binding_unavailable` at run time.
- `mode` — `"hard"` (the binding wins; when unavailable the `fallback` decides)
  or `"preferred"` (ranks first; live assignment still owns the claim).
- `fallback` — `"live"`, `"ordinary_assignment"`, `"fail_step"` or `"door"`.
  A `hard` binding without an explicit fallback behaves as `fail_step` (the
  compiler/validator warn about the omission).
- `stable` — binding survives ambient re-ranking. Optional.
- `selector` — same vocabulary as sequence selectors (`type`, `recordId`,
  `model`, `formId`/`formIds`, `tag`/`tags`, `maxDistance`). Candidates are always validated
  against live objects; a record ID alone never identifies a placement.
- `area` — same shape as keyed browse areas: `{ "radius": n, "zBand": n }`
  around the profile/venue centre, `{ "min": {x,y,z}, "max": {x,y,z} }` absolute
  box, or `position` overriding the centre.
- `recordId` / `model` — optional extra exact constraints on the selected
  object (case-insensitive model compare).
- `yaw` / `yawTolerance` — optional absolute facing constraint; a candidate
  whose live yaw differs beyond the tolerance is rejected. `yawTolerance`
  defaults to `0.15` when a binding authors `yaw` without one (ranking-only;
  never gates durability).
- `slot` — optional furniture slot index (defaults to the lowest valid slot).
- `postPackage` — optional `{ "type": "static"|"wander"|"idle" }` package hint
  for the consuming lane.
- `placementKey` — optional. When present it must be an exact durable entry key
  (`entry:<kind>:<stableHash>`); it is never a substitute for live validation.

No binding may be written by record-ID-only matching: the store rejects a
binding row that does not carry an exact physical identity (cell, object, slot
and profile) discovered from a validated bake row. Bindings are invalidated
when the profiles dataset changes or the binding's own source fingerprint
changes; furniture geometry rows are never invalidated by a binding change.

## Venue Classification

Location profiles may declare a venue type plus an optional venue override block
for the venue-aware idle standing-position solver. Like `interactionSlots` and
`browseTargets`, these are **profile-level** (beside `entries`, not inside an
`entries[]` block) and apply whenever the profile's `match` matches the cell,
independent of time: a venue type is a property of the cell, not of the hour.

```json
{
  "locations": {
    "arrilles_tradehouse": {
      "match": { "cells": ["Seyda Neen, Arrille's Tradehouse"] },
      "venueType": "store",
      "venue": {
        "focalTags": ["shelf", "counter"],
        "faceFocal": true,
        "clusterMax": 1,
        "standZones": [{ "center": [0, 0, 0], "radius": 512, "weight": 2.0 }],
        "avoidTags": ["door", "stairs"]
      }
    }
  }
}
```

- `keeper` (a record id, beside `venueType`) names who serves in a venue: one with no publican by class, or one whose publican is not at the bar. While in a cell
  the profile matches by name (`match.cells`), that NPC's service role is "publican": they fill a sequence role that
  resolves `service: "publican"` and are barred by `excludeService: "publican"`. They are the only one there: a publican
  by class in the same cell serves nobody. Nothing else about the keeper changes; a publican's hours, post and bans are
  written into their profile by the generator where they stand in for one.
- `venueType` is one of `tavern | guild | store | home | temple | workshop |
  hall | generic` (case-insensitive). Unknown values are ignored and the cell
  falls back to the generator/census/generic layers.
- Precedence for the idle standing-position solver:
  1. authored `venueType` (this file) — explicit override, highest precedence;
  2. the schedule generator's own destination classification
     (`shopKeywords` / `tavernKeywords` / `militaryKeywords` /
     `tribunalTempleCells` / `imperialShrineCells` in
     `Data/ScheduleData/ScheduleGenerationData/`, plus home cells). This is the
     normal in-game source: the generator only assigns NPCs to cells it has
     classified, so a mapped destination needs no in-room object census;
  3. generic.
- On multiple matching profiles, the normal profile precedence applies
  (later-ranked profile wins), and the venue block deep-merges.
- `venue.*` fields are all optional and override the base grammar table for the
  venue type:
  - `focalTags` replaces the grammar's focal object classes (bars, tables,
    shelves, altars, ...).
  - `faceFocal` forces focal-facing (true) or open-area facing (false).
  - `clusterMax` sets the maximum cluster size (clamped to >= 1).
  - `standZones` bias sampling density only; they never bypass navmesh/clearance
    validation. `center` is cell-local `[x, y, z]`, `radius` is in units,
    `weight` defaults to 1.0.
  - `avoidTags` adds exclusion classes (`door`, `stairs`, ...).
  - `scheduleCapacity` (integer >= 0) is the most generated schedules the
    random generator may book into this cell per day and time block. Default
    is 6 for taverns and religious hubs and unlimited for every other cell.
    It only limits generation; it never denies or delays an NPC that travels
    there, and authored schedules are never counted against it.
- Unknown `venue.*` keys are ignored at runtime.
- `standZones`/`avoidTags` are consumed by the bake sampler; `venueType` alone
  is enough to change layout/facing.

## Shared Pools And Presets

```json
{
  "pools": {
    "evening_snack": {
      "type": "activities",
      "entries": { "eating_snack": { "id": "eating_snack", "sequenceRef": "eating_snack", "frequency": 5.0 } }
    }
  },
  "presets": {
    "service_hours": { "days": ["Monday"], "hours": ["8-18"] }
  },
  "tags": {
    "bar": { "profiles": ["sdp_barstool"], "recordIds": ["furn_de_p_stool_01"] }
  }
}
```

Activity operations apply to the global library in precedence order: location
profiles, NPC base entries, NPC `cellEntries`, then NPC quest gates. Location
profiles matching one cell apply by their optional `order` (number, default 0,
lower first), then file order, then key. Generated interior profiles for a
hand-authored cell carry `order: -1`, so the generated base applies first and
the authored entries (mode `add`) land on top and win on id clashes; without
`order`, which of two profiles applies last would follow their file names.
`replace` swaps in the whole table; every generated interior opens with a
`replace` of `interior_generic`; an NPC's own activity changes apply after every
location, so a base `replace` swaps out the location pools wherever the NPC goes
and a `cellEntries` change does so in one cell. A `patch` names library
entries: one an earlier `replace` or `remove` dropped starts again from its
library definition, then the patch applies; ids the library lacks are ignored.
An `add` entry whose id the table lacks is taken as a complete definition.
`{ "mode": "scale", "groups": { "quiet": 0.25, "craft": 0 } }` turns up or down every entry the table has by then
whose `group` is named: 0 is never, 1 as authored. The factor is set, not multiplied, so the nearest profile decides
(kind of room, one room, one person). `scale` with `ids` or with neither multiplies the weights of those entries or of all. The loader's
unknown-id warning skips such complete definitions (entries with `sequenceRef`)
and accepts ids defined in any named pool. Every entry that is offered starts a
sequence: an enabled entry with no `sequenceRef` in a `replace` pool or a named
pool is a load warning, and such an entry is never offered (`Chooser/Gates`).

## `systems.activity.allowGuard` — ambient activities for guards

```json
"activity": { "enabled": true, "allowGuard": true }
```

The ambient activity scan skips guard-class actors (class `Guard`, or a name containing
"guard") outright. `allowGuard: true` on the resolved `activity` system lifts that skip, so an
authored guard profile can draw from its activity pool on the hours its entries enable
`activity`. Absent or `false` keeps the skip. It does not enable the subsystem: `enabled`
still gates the hours, and the blacklist, state and cooldown checks still apply.

## `systems.sit.allowGuard` — sitting for guards

```json
{ "when": { "hours": ["18-23"] }, "systems": { "sit": { "allowGuard": true } } }
```

Guards (class `Guard`, or a class containing "guard" or "ordinat") are sit-banned at tier 1 of the
blacklist. `allowGuard: true` on the resolved `sit` system lifts that one ban (`SittingEligibility`:
the global sit scan and the NPC's own seat check alike), so a profile can let guards sit in their
off-duty hours. Every other ban still applies. Generated barracks set it for the off-duty evening.

## `systems.sleep.floor` — sleeping on the floor

`"sleep": { "enabled": true, "floor": true }`: the NPC takes no bed and no seat and sleeps sat on the floor where it
stands. Prisoners have it; travel services and slaves do so without a profile (`Sleep/Eligibility.keepsPost`).

## A quest gate over several quests

```json
"questConditions": [ { "any": [ { "quest": "a", "stageMin": 10, "stageMax": 20 },
    { "all": [ { "quest": "b", "stageMin": 10 }, { "quest": "c", "stageMin": 0, "stageMax": 49 } ] } ], "entries": [] } ]
```

In place of `quest` a gate may list gates: `any` holds when one of them does, `all` when every one does. The chooser
prepares a view for every combination of an NPC's gates, so windows with the same effect belong in one `any`, never in
gates of their own.

## `movesTo` — a home a quest gives

`"movesTo": [ { "quest": "a2_4_milogone", "stageMin": 20, "cell": "Holamayan Monastery" } ]`, or `"position": { "x", "y" }`
for a place outdoors. When the stage is reached, no gate holds the NPC, and the game has put it there, that is its home:
the native position changes, its bed, track and generated schedule are dropped (`Schedule/QuestLives.lua`). Without
`quest` being there is enough. It never moves anybody.

## `Quests/` — generated restrictions

`Quests/quest_<plugin>.generated.json` holds what quests need of NPCs: gates that
switch systems off for a window, and standing restrictions of prisoners, ghosts and the like. It is not `NPCs/`: a
profile there counts as authored and lifts the guard, publican and banned-id rules.

## `systems.sequence` — sequence admission

```json
"sequence": { "lead": false, "participate": { "allow": ["store_browse_buy"] } }
```

- `lead`: may this NPC be the starter of a randomly started sequence (activity scan).
- `participate`: may this NPC be cast into a role of a sequence someone else starts.
- Each is `true`, `false`, or `{ "allow": [defIds], "deny": [defIds] }`. `deny` wins; a
  non-empty `allow` denies every unnamed definition. Absent = no opinion, so class
  defaults apply (publicans, transit NPCs, exterior and mod merchants are not cast/lead).
- Scheduled sequences (`startRun` from a schedule block) are not gated by this.
