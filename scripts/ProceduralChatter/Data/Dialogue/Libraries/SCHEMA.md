# Lines and talks

`Data/Dialogue/Libraries/*.json`. Every file is read and merged. A line's `id` names its recording
(`sound/Vo/ProceduralChatter/<race>/<m or f>/<id>.mp3`) and its length ([VoiceData](../VoiceData/SCHEMA.md)). Without a recording it is a subtitle.

A file holds any of these:

| Key | Shape |
|---|---|
| `Greetings`, `Goodbyes` | `{ "<id>": { "id", "text", "type": "Initiator" } }`; `type` is `Initiator`, `Responder` or `Both`. |
| `SmallTalk`, `GenericRumors` | `{ "Snippets": { "<id>": talk } }`: drawn for whoever talks. |
| `UniqueSnippets` | `{ "<id>": talk }`: played only when a scene or `UniqueConversations` names it. |
| `UniqueConversations` | `{ "<record id>": { "<record id>": "<talk id>" } }`: these two always have this talk. |
| `Generics` | `{ "<pool>": [ { "id", "text" } ] }`: short answers, `Agreement` and the like. |
| `GenericBlacklist` | Record IDs who say no general line. |

## A talk

```json
{
  "SmallTalk": { "Snippets": {
    "MyMod_Rain": {
      "priority": 10,
      "conditions": { "weather": "Rain", "region": "morrowind", "target": { "race": "!argonian" } },
      "chunks": {
        "Intro": { "speaker": 1, "lines": [ { "id": "MyMod_Rain_1", "text": "Rain again. The whole street smells of wet guar." } ], "next": "Reply" },
        "Reply": { "speaker": 2, "lines": [
          { "id": "MyMod_Rain_2", "text": "I stopped noticing years ago." },
          { "id": "MyMod_Rain_3", "text": "Better than another ash storm.", "race": "dark elf" } ] }
      }
    }
  } }
}
```

It starts at `Intro` (else `Opener`, else `Line_1`). `speaker` 1 opened the talk, 2 is the other. Of several `lines` one is drawn that fits its speaker. `next`, on a chunk or on
a line, names the chunk that follows; without it, or with `"End"`, the talk is over. A line `{ "type": "Generic", "pool": "Agreement" }` draws from that pool. `priority` is the weight
of the talk in the draw (default 1).

## Conditions

In a talk's `conditions`, and directly on a line. All that are given must hold.

| Key | Value |
|---|---|
| `race`, `faction`, `region` | A name or a list of which one will do. `"!name"` forbids. `region` takes a region (`"West Gash Region"`) or a province (`"morrowind"`). A rumour about what only one province has needs it. Which province a place of another land mod lies in, that mod says in `Data/Provinces/<its name>.json`: `{ "skyrim": { "regions": [cell region ids], "places": [names of its insides, up to the first comma] } }`; without it everything outside two small boxes counts as Morrowind. |
| `class` | A class or a list. `"commoner"` lets everybody through; `"thief"` is a member of the Thieves Guild. |
| `gender` | `"m"` or `"f"` |
| `raceSexPairs` | `[ { "race": "dark elf" }, { "race": "imperial", "gender": "m" } ]`: one of them. |
| `beast` | `true` or `false` |
| `offersAny` | Services, one of which the speaker offers: `["Barter", "Training"]` |
| `location` | Part of the cell name, or a list. |
| `weather` | `"Rain"`, `"Ashstorm"` ... Outdoors only. |
| `time` | `{ "min": 20, "max": 5 }`, hours; the last one no longer counts. |
| `quest` | `{ "id": "MV_DeadTaxman", "min": 10, "max": 48 }` or a list, all of which must hold. |
| `blacklist` | Record IDs who never say it. |
| `target` | The same keys for the other person. |

Guards have no talk that does not ask for them: `"class": ["guard"]` in its conditions, or `"guardOnly": true` on it.

## Gestures

A line may carry `"animation": { "template": "greet" }` ([AnimationTemplates](../AnimationTemplates/SCHEMA.md)) or `{ "anim": "<animation group>" }`. Otherwise talk gets the `talk`
gestures and a goodbye none.
