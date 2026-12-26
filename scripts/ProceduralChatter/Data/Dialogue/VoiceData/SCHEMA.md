# Lengths of recordings

`Data/Dialogue/VoiceData/*.json`: seconds by race, sex and line id. Every file is read and merged.

```json
{ "darkelf": { "f": { "MyMod_Rain_1": 3.553 }, "m": { "MyMod_Rain_1": 3.2 } } }
```

Races without spaces: `argonian`, `breton`, `darkelf`, `highelf`, `imperial`, `khajiit`, `nord`, `orc`, `redguard`, `woodelf`. The recording lies at
`sound/Vo/ProceduralChatter/<race>/<m or f>/<line id>.mp3` (or `.wav`). Without an entry here the length is guessed from the text, and the next line may come too early or late.
