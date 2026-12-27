# Blacklists

`Data/Blacklists/*.json`. Every file is read and merged: put your own beside these. Lists are joined, maps are merged key by key, and
of two values for one key the file later in the alphabet wins. Set a key to `false` to lift it. All names are compared in lower case.

```json
{
  "bannedIds": { "my_quest_npc": true },
  "actorBlacklists": { "sit": { "mods": { "mymod.esp": true } } },
  "cellBlacklists": { "sleep": { "names": { "balmora, some house": true } } }
}
```

## People

| Key | What it does |
|---|---|
| `bannedIds` | Record IDs this mod leaves alone completely. |
| `sitBannedIds`, `sleepBannedIds`, `scheduleBannedIds` | The same for sitting, sleeping, or schedules only. |
| `conversationTravelBanIds` | They stay where they are to talk; others walk to them. |
| `idPrefixBans` | `{ "sit": { "gvrm_": true } }`: every record ID that starts so. For `sit`, `sleep`, `conversationWalk`. |
| `actorBlacklists` | By context, see below. |
| `actorWhitelists` | Exceptions to `actorBlacklists`, same shape. |
| `exclusiveWhitelists` | Same shape. Once it names somebody, only those named are allowed in that context. |
| `exemptClasses`, `exemptMods`, `exemptPatterns` | Classes, plugins and parts of a record ID that get no schedule. |
| `travelClasses` | Caravaners, shipmasters and the like: they keep their post. |
| `questExceptions` | `{ "fargoth": [ { "quest": "MS_Lookout", "before": 20, "after": 40 } ] }`: a schedule only below `before` and from `after` on. |
| `scriptWhitelist` | MWScript names that do not matter. People of mods with any other script get no schedule. |

`actorBlacklists`, `actorWhitelists` and `exclusiveWhitelists` go by context (`sit`, `sleep`, `activity`, `conversation`, `conversationWalk`, `schedule`),
and in each by `ids`, `classes`, `mods` (plugin file names), `factions` and `races`:

```json
{ "actorBlacklists": { "conversationWalk": { "classes": { "publican": true } } } }
```

Nothing lifts these: `bannedIds`, enemies (fight 80 or more), companions, the three `...BannedIds` lists and `idPrefixBans`. A whitelist only lifts what a `...Blacklists` key forbids.

## Places

| Key | What it does |
|---|---|
| `blacklistedInteriors` | Interiors nobody is sent to by a generated schedule. |
| `cellBlacklists` | By context like people, with `names` (interiors), `namePrefixes` and `gridCells` (`"-3,-2": true`). |
| `cellWhitelists` | Exceptions to `cellBlacklists`, same shape. |
| `streetCells` | Interiors people live around like a street, with their quarter: `"vivec, hlaalu plaza": "hlaalu"`. |
| `namedCellWhitelist`, `cityCells` | The settlements, by name: their people get generated schedules. |
| `gridCellWhitelist` | The same for any outdoor cell, by its coordinates: `[ { "x": -1, "y": -7 } ]`. It needs no name. Its people also use the taverns, shops and temples in the cells around it. |
| `safeShelterKeywords`, `religiousKeywords`, `militaryKeywords`, `shopKeywords` | Parts of a cell name that make it a tavern, temple, barracks or shop. |
| `safeShelterExactCells`, `religiousExactCells`, `templeExactCells`, `imperialShrineExactCells`, `militaryExactCells`, `shopExactCells` | The same by full cell name. |
| `verifiedCellNames`, `verifiedGridCells` | Checked towns: chairs without measurements are used there (setting "Unmeasured Chairs Only In Checked Towns"). |

## Furniture

| Key | What it does |
|---|---|
| `objectBlacklistIds` | Record IDs nobody sits or sleeps on. |
| `furnitureWhitelists` | Record IDs or model paths a furniture profile flagged `whitelistOnly` may be used for. |

What a player types into the settings (people, furniture, cells) is added to these.
