# Activities Schema

## Location
`scripts/ProceduralChatter/Data/Activities/*.json` (`activities.json`, `posture.json`)

## What an entry is
An activity library entry is a way to start a sequence: its `sequenceRef` names a sequence definition
(`Data/Sequences/SCHEMA.md`), and the rest of the entry is the weight and the gates of that choice. "Activity" and
"sequence" name the same thing. The chooser starts the entry's sequence through `SequenceManager`
(`source = "activity"`); the run owns the animation, props, seats and intents.

An entry with no `sequenceRef` is never offered: `Chooser/Gates.materialize` leaves it out of the pool list. In a
behaviour profile, an enabled entry with no `sequenceRef` in a `replace` pool or a named pool is a load warning
(`Profiles/ProfileDataLoader.lua`), and a schedule `perform` row naming an id that starts no sequence fails to
compile (`Schedule/Track/PerformRegistry.lua`, `not_a_sequence`).

## Merge Behavior
Multiple JSON files are scanned and merged additively via `JsonMergeLoader.scan` (`Data/Libraries/ActivityLibrary.lua`).
Last-writer-wins on activity ID conflicts. The global VM publishes the merged entries as the `activity` dataset; the
other VMs hydrate from it.

## Top-Level Shape
The JSON file is a flat map of activity ID → activity entry.

```json
{
  "fishing": {
    "id": "fishing",
    "location": "exterior",
    "enabled": true,
    "class": ["commoner", "t_glb_commoner", "pauper", "t_glb_pauper", "t_glb_fisherman", "t_glb_dockworker", "t_glb_sailor"],
    "guard": false,
    "excludeService": true,
    "frequency": 0.2,
    "posture": "stand",
    "timeWindows": { "morning": true, "afternoon": true },
    "sequenceRef": "shore_fishing"
  }
}
```

## Activity Entry Fields

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `id` | string | Yes | Unique activity identifier. Must match the top-level key. |
| `sequenceRef` | string | Yes | Sequence definition id the entry starts. A seated NPC keeps its seat only when the definition declares `posture: "both"`, or for a seated-only definition; otherwise it is stood up first (`standUp`). |
| `frequency` | number | No | Selection weight. Default `1.0`. |
| `posture` | string | No | `"sit"`, `"stand"` or `"both"` (`"sitting"` and `"standing"` are aliases). Default `"both"`. |
| `fromStanding` | boolean | No | Only offer while neither seated nor leaning. |
| `standUp` | boolean | No | A `"stand"` entry that may be offered to a sitter: the run stands it up first. Also lets the entry through a sit ban. |
| `location` | string | No | `"interior"`, `"exterior"`, or `"both"`. Default `"both"`. |
| `enabled` | boolean | No | Only an explicit `false` turns the entry off; absent means on. |
| `timeWindows` | object | No | Map of time period → boolean. Keys: `dawn` (5–8), `morning` (8–12), `afternoon` (12–18), `evening` (18–23), `night` (23–5). With the map present, a period not set to `true` is off. Absent = unrestricted. |
| `class` | string or array of strings | No | Restrict to NPCs of these class ids (e.g. `["healer", "healer service", "t_glb_healer"]`). Matched case-insensitively against the record's class id. |
| `excludeClass` | string or array of strings | No | Never offered to these class ids. |
| `faction` | string or array of strings | No | Members of any of these factions are offered the entry whatever their class. With `class`, either will do; without it only the members are. |
| `group` | string | No | What kind of thing the entry is, for a profile's `scale` with `groups` (`Data/Profiles/SCHEMA.md`). The generated interior sets use `order`, `meal`, `quiet`, `craft`, `training`, `devotion`, `chore`, `place`, `shop`, `idle`, `house` (a publican's own work) and `duty` (guards). |
| `guard` | boolean | No | `true`: guards only ("guard" or "ordinator" in the class or the name, `Shared/GuardRule.lua`); `false`: never guards. Absent: anyone. Generated cells mark every entry `false` except their guard duty and off-duty pools, so guards keep to those. |
| `residentOnly` | boolean | No | When true, scheduled shop and temple visitors skip the entry. Use it for the house's own work chores, so a visiting commoner does not start cleaning the shop. Visitors get their own activities from the visited cell's `visitors` block through their generated profile (`Data/Profiles/SCHEMA.md`), never from a gate on the cell's entries. |
| `excludeService` | boolean, string or array of strings | No | `true`: never offered to an NPC with a service role (publican, trader, trainer); a role name or list bans only those roles. "publican" is a publican by class (`Shared/PublicanRule.lua`) or the venue's `keeper` (`Data/Profiles/SCHEMA.md`). |
| `excludeRecordIds` | string or array of strings | No | Never offered to the named NPC records. |
| `meets` | string or array of strings | No | Urge or urges the entry meets (`hunger`, `thirst`, `company`, `work`; `Data/Config/UrgeConfig.lua`). Under the chooser's `urges` policy the entry scores `frequency * (0.15 + 6 * level)` of its highest-level urge and skips the seated stand-up share; when the run ends (`completed`, `released`, `wait_wrap_up`) the starter has each urge marked met. The entry also meets the urges its definition's `consumes` kinds map to (`meal` to `hunger`, `drink` to `thirst`), in part when the definition says so (`consumes.shares`). An unknown name is logged once and ignored. |
| `meetsAll` | boolean | No | With `meets`: every participant of the scene is credited, not only the starter, and the scene's `nearby` roles are cast from the candidates whose urge level is highest. |
| `minRank` | number | No | Offered only to an NPC whose highest faction rank is at least this value. Ranks count from 1. |
| `tags` | array of strings | No | Overrides the definition's `tags` for the chooser's tag bonus. |
| `description` | string | No | Human-readable description (unused at runtime). |

Fields of the retired plain-activity path (`anim`, `mask`, `priority`, `loops`, `minLoops`, `maxLoops`, `props`,
`activityProps`, `compatibleWithWandering`, `condition`, `sequence`) are not read.
