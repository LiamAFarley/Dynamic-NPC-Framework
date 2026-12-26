# Companion Dialogue JSON Schema

Each companion gets their own JSON file in `scripts/ProceduralChatter/Data/CompanionDialogue/`.
Every `.json` in that folder is read, from any mod, when the first companion joins the player (`scripts/Data/CompanionDialogue/` works too).

Everybody a file names as `companion` or participant never gets a schedule from this mod, also with companion dialogue switched off.
They can still sit, sleep, talk and do activities while they are not following the player.

## File format

```json
{
  "companion": "record_id",
  "entries": [ ... ]
}
```

- **`companion`** (required): NPC record ID this file belongs to (case-insensitive). Of several, comma-separated, the first owns the entries that name nobody.
- **`entries`** (required): Array of dialogue entries.

## Entry fields

| Field | Required | Description |
|-------|----------|-------------|
| `id` | yes | Unique entry identifier (used for repeatability tracking). |
| `type` | yes | `"comment"` (solo line) or `"conversation"` (multi-NPC exchange). |
| `repeatable` | no | Default `true`. When `false`, plays once per save. |
| `requirements` | no | Same keys as ProceduralChatter conversation snippets (race, gender, class, faction, **location**, region, weather, time, quest). |
| `trigger` | no | When present, entry is **forced** (not random). Omit for random ambient comments. |
| `participants` | conversation only | Record IDs of all NPCs in the exchange. Everybody who speaks a line must follow the player and be nearby, or the entry is not picked. |
| `companion` | no | Record ID this entry belongs to, when it is not the file's. |
| `lines` | yes | Ordered array of spoken lines. |

## Trigger object

```json
"trigger": {
  "quest": { "id": "QuestId", "stage": 50 },
  "cell": "Balmora"
}
```

- **`quest`**: Fires when the player hits the given quest stage. Use `stage` for exact match, or `min`/`max` for a range (`max` itself is outside it).
- **`cell`**: Fires when the player enters a cell whose name contains this string (case-insensitive).

Both keys can appear together; all specified trigger conditions must match.

## Line object

```json
{
  "speaker": "record_id",
  "text": "Subtitle text shown to the player.",
  "sound": "Sound/Vo/MyMod/line_01.mp3",
  "duration": 2.5
}
```

- **`speaker`**: NPC record ID of the speaker (must match a declared companion or participant).
- **`text`**: Subtitle text (floating + built-in engine subtitles).
- **`sound`**: Hardcoded VFS path to the audio file (`.mp3` or `.wav`).
- **`duration`**: Optional seconds; estimated from text length when omitted.

## Random vs forced

- **Random**: Entry has no `trigger`. Eligible for periodic ambient selection when requirements pass.
- **Forced**: Entry has a `trigger`. Plays when the trigger fires (quest stage update or cell entry), subject to requirements and repeatability.

## Modding

Place JSON files at:

```
scripts/ProceduralChatter/Data/CompanionDialogue/your_companion.json
```

Audio files can live anywhere on the VFS; reference them with full paths in `sound`.
