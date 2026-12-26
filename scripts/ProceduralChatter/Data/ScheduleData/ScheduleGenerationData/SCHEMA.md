# Places generated schedules may use

`Data/ScheduleData/ScheduleGenerationData/*.json`, everything under `scheduleData`. Files are merged; of two lists with one name the later file's counts, so copy the list you extend.

| Key | Matches | What it is |
|---|---|---|
| `blacklistedCells` | full name | Never a destination. |
| `shopKeywords`, `shopCells` | part, full name | Shops. `shopCells` for one whose name does not say so. |
| `marketCells` | full name | Markets: visitors stroll from stall to stall. Nothing else makes a cell a market. |
| `tavernKeywords` | part; full name with a comma in it | Taverns. |
| `tavernShopKeywords` | part | Taverns that trade as well (tradehouses). |
| `militaryKeywords` | part; full name with a comma in it | Barracks and forts. |
| `tribunalTempleCells`, `imperialShrineCells` | full name | Places of worship, for the Sunday service. |

```json
{ "scheduleData": { "tribunalTempleCells": [ "ald-ruhn, temple" ] } }
```

`Data/Blacklists` can still forbid any of them.
