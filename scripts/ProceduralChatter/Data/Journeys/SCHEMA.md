# Authored journey runtime routes

Routes live here as `<route-id>.json`; IDs contain letters, digits, `_` or `-`.
There is no fallback direct teleport when a route is absent or invalid.

This runtime envelope combines full visible-walk geometry with sparse supported
background pins. It is **not** the road baker's compact checkpoint file alone.
The road bake must supply/author the matching full geometry, interior approach
legs and door transitions before a journey is admitted. Do not generate walking
legs by connecting the 15-minute pins with straight lines.

Required fields:

- `schemaVersion: 1`, string `revision`, `mode: "timed" | "waypoint"`.
- `legs`: ordered geometry vertices/door transitions. Every entry has `kind`,
  normalized `cellKey`, numeric XYZ `position`, and cumulative
  `elapsedGameMinutes`. The first is a walk attachment vertex at time zero.
- `points`: supported background placement vertices, each with `legIndex`
  (**one-based**), matching cell/position/time. Times strictly increase; the last
  pin references the final leg. Irregular intervals, including suppressed bridge
  pins, are valid. A pin is never selected before its explicit due time.

Walking may continue between exterior grids, but an interior cell change must be
an explicit `door` leg. A door has `sourceCellKey` and `sourcePosition` exactly
matching the previous walk target, plus its destination cell/position/time.
Walking distances across unrelated interior/exterior coordinate spaces are invalid.
Exterior coordinates must belong to the declared grid; preserve bridge Z.

The runtime approaches the first vertex from the actor's actual position. It
does not teleport to attach to the route. Observed actors execute every leg;
unobserved actors use due pins. A requested teleport is confirmed before the
cursor advances or the destination schedule is activated.

`timed` Wait progresses by elapsed game time. `waypoint` Wait resolves to the
destination, after route attachment. Timed durations are fixed game minutes;
the baker's reference pace/time scale is provenance, not a live runtime clock.

Version 1 routes support walk and door legs. Version 2 adds instant service
transport and authored local background targets, as described below. No transport
step edits inventories, fares, or player travel menus.

## Version 2: authored service journeys

Version 2 retains the same route/transition ownership and field names. Use
`schemaVersion: 2`, a string `revision`, and `mode: "timed" | "waypoint"`.
The new service/local steps do not derive delays from distance. Existing timed
road geometry can still be included with its original supported sparse pins.
Version 2 points may have equal elapsed times when their leg indices increase;
instant local/service itineraries can have every time set to zero.

A local walk uses `kind: "walk"`, `navigation: "local"`, an authored normalized
`cellKey`/XYZ target, and `background: "immediate"`. Observed actors physically
walk there through the existing HTN operator. When neither the actor's source
nor its destination area is observed, the next journey update requests placement
at that authored supported point without waiting for the 15-minute tick or a
distance timer. Real Wait can also resolve these local steps. Entering the
destination area before that placement keeps the walk physical. A location in a
different interior still requires an explicit door step.

The first local walk may be the boarding point itself; it need not repeat the
traveller's original position. An unobserved first local walk can resolve to its
authored boarding anchor. Version 1 road-start attachment retains its existing
physical attachment behavior.

A service leg has:

- `kind: "service"`, `mode: "boat" | "silt_strider"`.
- `providerRecordId`, supported `providerPosition` in `sourceCellKey`, and
  optional positive `providerRadius` (default 512, maximum 2048).
- `sourceCellKey` and `sourcePosition` exactly matching the preceding walk.
- Authored destination `cellKey`, `position`, and optional numeric `yaw`.
- `elapsedGameMinutes` equal to the preceding walk. `durationGameMinutes` must
  be absent or zero; there is no simulated transport-time delay.

Boarding requires confirmed arrival at the source and a unique living, enabled
provider with that record ID physically in the source cell near the provider
anchor. A stale cell reference list is not proof of physical presence. Missing,
disabled, dead, moved, or ambiguous providers defer with a diagnostic reason.
No player travel destination/menu lookup is performed. The authored destination
can be any supported arrival anchor, including loaded expansion content, without
requiring a destination provider or a return service.

Service and version 2 door transitions are discrete boundaries: background pins
and Wait cannot skip their source checks. Each placement must be confirmed before
the next step or destination schedule can activate. Failed placements retry;
save/load retains the pending placement/cursor, preventing duplicate transport.
After service arrival, an observed traveller physically walks to the final
destination; an unobserved immediate local walk resolves on the next update.

## Version 3: compact exterior walking route

For a route that is only exterior walking, `schemaVersion: 3` stores the same thing in a
fraction of the size. The loader expands it to version 1 legs and points before validation,
so everything above still applies.

- `revision` and `mode` as in version 1.
- `unitsPerGameMinute`: positive walking pace. Elapsed time is 3D distance along the path
  divided by it.
- `path`: array of `[x, y, z]` points. Cell keys are derived from each position.
- `pins`: one-based indices into `path` for the background placement points. The first
  must be `1` for a weekly background departure, the last must be the final path point,
  and the times they produce must strictly increase.

```json
{"schemaVersion": 3, "revision": "a1", "mode": "timed", "unitsPerGameMinute": 460,
 "path": [[8000, 100, 10], [8460, 100, 10], [9380, -360, 10]], "pins": [1, 3]}
```

## Profile configuration

NPC profiles declare `scheduleVariants` as named behavior-policy blocks, and
`journeyTransitions` as an ordered array. If multiple conditions match, the last
matching transition is selected. An unfinished transition retains ownership;
there is no silent supersession. A new transition may follow a completed or
cancelled one. The same cancelled transition is not automatically re-admitted.

Each transition requires `id`, `revision`, `quest`, `variant`, and `route`.
Quest predicates are `stage`, `stageMin`, `stageMax`, `stages`, and `excludeStages`.
At least one positive predicate is required. `stayCell` optionally restricts the
actual quest-location admission; a mismatch is deferred without repositioning.

`attachment: "current_position"` is an exterior-only alternative to the default
`route_start`. It projects the departure position onto the nearest segment in the
first 15 baked minutes, within 2048 world units, then walks to that segment's
next vertex. Earlier geometry/time is skipped; there is no attachment teleport.
An unsuitable position defers with `attachment_unavailable`.

`departure.delayGameHours` is finite/nonnegative, defaults to zero, and supports
fractions. `departure.hours: [start, end]` optionally restricts departure after
the delay; bounds are in `[0,24)`, and wraparound windows are allowed. A stay timer
starts on first observed eligibility, survives save/load, and does not restart
when the route is missing. Its duration is independent of journey time. Changes
to an admitted definition/route revision suspend it rather than silently migrating.

As an alternative, `departure.nextDayAtHour: 8` persists tomorrow's 08:00 deadline,
including when eligibility is observed before 08:00 today. It replaces
`delayGameHours` and `hours`; an unavailable route/combat can defer actual departure
after the deadline, without advancing the journey retroactively.
`departure.stayPolicy: "schedule"` allows ordinary schedule relocation, sleep and
local flavor until departure claims movement. Default `"hold"` retains the quest
location behavior. Use scheduled stays without a fixed `stayCell`
when the NPC may spend the night in another cell.

`departure.exitRoutes` maps an interior source cell to an authored array of
`walk` / `door` legs with the same spatial fields as runtime route legs. Times
are derived at admission from full walking distance (460 units/game minute).
Always walk to a door's `sourcePosition` before crossing it. Chains may traverse
multiple interior cells; the last door must reach an exterior near the road's
initial corridor. Missing exits defer as `exit_route_unavailable`; there is no
interior-to-road direct teleport. The short prefix and road join offset are
save-bound data, and visible and background execution use the same composed route.

Named variants can override `homeCell` as well as schedule/policy/`nativePosition`. The home changes only after
confirmed final arrival; the original `originCell` and the saved native reference are not rewritten.

Use a base schedule default at the quest location and a destination variant.
Keep the pre-completion policy disabled through ordinary profile quest conditions.
An active stay permits approved local flavor but excludes ordinary schedule
relocation and tracks; travel runs at schedule-movement HTN priority.

A missing route defers the journey with `route_unavailable`.
