# Door routing recommendations

Authored exit recommendations for interiors that have more than one door to an
exterior. `Schedule/DestinationResolver.findExitDoor` prefers a listed exit when
an NPC leaves a building; with none listed (or none surviving) it falls back to
the nearest passable exit door. Loaded by `Schedule/DoorRouter/Recommendations.lua`
in the global VM.

## Format

```json
{
  "buildings": {
    "Balmora, South Wall Cornerclub": {"exits": [
      {"position": [-128, 0, 128]}
    ]},
    "Some Town, Old Mill": false
  }
}
```

- `buildings` maps an interior cell name (case-insensitive) to a record.
- `exits` is a non-empty list of `{"position": [x, y, z]}`: the **interior-local
  position of the exit door** (the door inside the building that leads
  outside). A recommended exit matches a real door within 1 unit.
- Only exits that lead somewhere an NPC can walk to from the street belong in a
  record. Omit balconies, locked or disconnected doors.
- `"Name": false` removes a building recorded by an earlier file.
- `entrances` is a non-empty list of `{"position": [x, y, z]}`: the interior-local
  position of the exit door visitors should **enter** by. `DestinationResolver`
  then sends an actor entering the building from the street to that exit's street
  door (before the learned entrance choice and the scan fallback). A building
  needs `exits`, `entrances` or both.

A record that fails validation is skipped with a warning; the rest of the file
still applies.

## Override order

Every `Data/routing/**/*.json` file loads, in sorted path order. A later file
replaces each list it carries (`exits`, `entrances`) for a building; lists are
not merged entry by entry, and `false` removes the whole building. A mod can
correct one building by shipping a file that sorts after the base data:

| Path | Purpose |
|---|---|
| `00_base/morrowind/*.json` | Generated base data (this mod) |
| `mods/<ModName>/*.json` | Per-mod settlements and overrides, sorts after `00_base` |

Name override files so they sort after what they replace. Adding a file needs a
game relaunch (the VFS index is built at start).

The base files are generated for one large load order. A building without a record uses the nearest door that can be passed.
