# Schedule blocks

A block of a schedule in a [profile](../../Data/Profiles/SCHEMA.md) is a cell name, or an object with `segments` for what is done when. Blocks accept `H-H` or `H:MM-H:MM`, on quarter-hour boundaries. End times
are exclusive; 24:00 is an end only. A wrapping block continues from its
authored weekday into the following weekday. The latest-starting block wins
an overlap. Adjacent blocks may share a cell without forcing a departure.

```json
{
  "7:00-10:00": {
    "cell": "Balmora, Fighters Guild",
    "resolveSubCell": "background",
    "segments": [
      {"at": "7:00", "do": {"free": true}},
      {"at": "7:30", "do": {"perform": "store_browse_buy", "role": "buyer"}},
      {"at": "9:00", "do": {"free": true}}
    ]
  }
}
```

`do` has exactly one primitive: `perform` (definition id), `free: true`, or
`sleep: true`. `perform` optionally supplies `role`, `slot` and `pool`.
Audience `slot` uses the owner's `group:index` identity. Definitions resolve
through the sequence and activity libraries; duplicate ids across the two
libraries are ambiguous and rejected. Unknown references are diagnosed.

Segments must be ordered, unique, inside the block, and quarter-hour aligned.
A gap before the first segment is implicit free time. A completed segment
releases its actor until the next authored start; completion never advances
that start. A block that is only a cell name is free time there.
A block's `routine` with a `routinePolicy` is the older way to write a `perform` segment.

Optional segment modifiers:

- `where.position: {x,y,z}` and `where.yaw`: plain numeric world coordinates.
- `where.native: true` (no `position`): the actor's own native position, used only when it is in the actor's current cell; profile post windows (an hours-only window that bans sitting) compile to a free segment with it.
- `posture.seatPool`: authored furniture pool for the sitting owner.
- `posture.bedPool` (sleep segments): an `interactionSlots` set naming the
  bed(s) the ordinary sleep scan may offer this actor. It outranks a learned
  sticky bed; claim, walk, lerp and wake stay on the normal sleep path.
- `warmup: {minutes: 15}` or `{percent: 25, min: 15, max: 60}`.
  Warmup is clamped to the segment duration and baked by the compiler.
- `teardown: "quick" | "delayed"`: quick cancels through the existing owner;
  delayed lets an active sequence finish into the next segment, bounded by
  that segment's end and the current cell block. Long waits and departures
  interrupt delayed work. The default before free time is delayed.
- `layers.startAfter: "seated" | "standing"` and
  `layers.while: "seated" | "standing" | "moving"`. Sequence pose/prop/move
  steps remain the execution vocabulary. Held props survive walking and
  seating through the sequence ledger. A seated start waits for seat ownership;
  parallel act conflicts use the first authored child on each channel.

Definitions may carry `warmup`, `teardown`, `layers`, and `audience` defaults.
Sequence steps may also carry `startAfter` and `while` modifiers. Audience
definitions declare `roles`, `attendeeRole`, `layout`, `capacity`, and `open`;
the gathering owner allocates bound visitors before optional open backfill.

`resolveSubCell` defaults to `background`. `on_entry` defers fine placement
until entry. In-window entry walks; late entry requests the existing
background lane's sliced placement. Missing geometry falls back to the owning
live resolver rather than inventing a pose. `allowInstant: false` still vetoes
schedule snaps.
