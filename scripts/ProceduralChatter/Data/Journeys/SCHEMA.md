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

Every point of the path is a background placement point: a traveller out of sight stands on the last one its clock
has passed. `pins` in files baked before 2026-12-29 is ignored.

The pace moves only those out of sight; somebody in view walks at its own speed. For the two to agree, bake the road at
the walkers' pace: a person walks `100 + Speed` units a second without a load, a creature `5 + 2.95 x Speed`, and at the
game's normal clock that is twice as many units a game minute (Speed 50: 150 a second, `unitsPerGameMinute` 300).

```json
{"schemaVersion": 3, "revision": "a1", "mode": "timed", "unitsPerGameMinute": 300,
 "path": [[8000, 100, 10], [8460, 100, 10], [9380, -360, 10]]}
```

A crossing by ship: `ship` is the shipmaster at the end of `path` (`record`, `position`), and `onward` the path from the
landing on the other side. The crossing takes no time. `ship.aboard` is the walk from the quay to the ship's door, for a
ship that has one. The loader makes a version 2 route of it, with a service leg for the crossing.

```json
{"schemaVersion": 3, "revision": "b2", "mode": "timed", "unitsPerGameMinute": 300, "path": [[0, 0, 10], [900, 0, 10]],
 "ship": {"record": "nevosi hlan", "position": [1000, 0, 10], "aboard": [[900, 300, 40]]},
 "onward": [[90000, 0, 10], [90500, 0, 10]]}
```

## Groups: `Parties/<id>.json`

People who travel together, with their pack animals. The people have profiles like anybody else, with one schedule
variant for each stop; the group's file holds the trips, so leave `schedule.journeys` out of their profiles. A quest
journey of a member's own (`journeyTransitions`) still takes that member out of the group's weekly trip.

```json
{"schemaVersion": 1, "id": "supply", "revision": "1", "initialVariant": "seyda_neen",
 "members": ["trader_a", "trader_b", "guard_c"], "minimumMembers": 2, "waitMinutes": 30,
 "animals": [{"record": "supply_guar", "spots": {
    "seyda_neen": {"cell": "Exterior: -2, -9", "position": [-11050, -71300, 230], "yaw": 0},
    "pelagiad": {"cell": "Exterior: 0, -7", "position": [2816, -56704, 1537]}}}],
 "departures": [
    {"id": "out", "day": "Monday", "hour": 8, "fromVariant": "seyda_neen", "variant": "pelagiad", "route": "trade-seyda-neen-pelagiad"},
    {"id": "back", "day": "Thursday", "hour": 8, "fromVariant": "pelagiad", "variant": "seyda_neen", "route": "trade-pelagiad-seyda-neen"}]}
```

- `members`: record ids of people, each with one actor in the world. `minimumMembers` (all of them when absent): fewer
  than that at the start, and the trip is cancelled as `too_few_people`. `waitMinutes` (30): how long those there wait
  for the others, who are then left behind.
- `animals`: record ids of creatures of their own, placed once in the world at their spot of `initialVariant`. Each needs
  an exterior spot at every stop, within 2,048 units of the road's end there. Walking creatures only: the navmesh outdoors
  is the same for all bodies, so give a group with animals a road made with `trips.py --animals`, which leaves out the
  bridges a guar does not fit on.
- A departure has either `day`, `hour` and `fromVariant` (every week) or the quest conditions of a journey transition (once).
  A quest departure may use `departure.delayGameHours`, `hours` and `nextDayAtHour`; not `attachment`, `exitRoutes` or
  `stayPolicy: "hold"`.
- Where a person's profile has an `exteriorAnchors` entry with the name of the stop, that person walks on to it from the
  end of the road, as an animal does to its spot.
- `leader`: the member the others travel for (a merchant with guards). Nobody sets out without that one. In a fight the leader
  stands and the others see to the attacker, on the road and in town. In a group without one everybody does.
- A road may have a `ship` when the group has no animals. While somebody can see it, the group gathers at the quay, the leader walks up
  to the shipmaster and talks, and then they go aboard; out of sight they just cross. Without the shipmaster nobody crosses.
- `made`: the id of a design in `Made/`. The mod makes these people itself, see below. `requires`: content files without which
  the group does not exist.
- Roads are timed and outdoors all the way. Everybody sets out from the road's first point: give the people a stay spot
  close to it. Those already within 5,000 units walk to it.
- Author one walking speed for the whole group. Speeds more than 5% apart are reported in the log at departure; the
  slowest then sets the pace, since the front waits.

## People the mod makes: `Made/<file>.json`

A group with `made` has nobody in a plugin. `members` and the animals' `record` name places in the group, not records; each
place has a profile under that name, marked `"made": true`. At the start of a playthrough the mod makes somebody for every
place, with a record of their own, and that person goes by the place's profile, whoever they are. The design is found by its
id in the files of `Made/`:

```json
{"schemaVersion": 1, "id": "travellers",
 "roles": {
   "merchant": {"class": "trader service", "services": ["Barter", "MagicItems"], "gold": 400, "level": 8, "health": 70,
                "attributes": {"strength": 45}, "skills": {"mercantile": 60}, "replaceAfterDays": 28, "replacements": 2},
   "animal": {"speed": 50, "replaceAfterDays": 7, "replacements": 2}},
 "peoples": {"Dark Elf|f": {"first": ["Aryne"], "second": ["Sadri"], "between": " ", "faces": [["b_n_dark elf_f_head_01", "b_n_dark elf_f_hair_01"]]}},
 "designs": {"red": {"people": [{"role": "merchant", "people": "Dark Elf|f", "template": "pc_trader_red", "wear": ["common_robe_01"]}],
                     "animals": [{"template": "guar_pack", "name": "Pack Guar"}]}}}
```

- `people` and `animals` follow the order of the group's `members` and `animals`. A design may give its people a `faction` and
  a `rank` in it.
- A role may have a `name` that everybody in it goes by (Ordinator); the others get one from `peoples`.
- A role may have `spells` (record ids), `alarm` and `fight`. With the class `Guard` and `alarm` 100 the engine treats the person
  as a guard: they arrest for a bounty. The rest of the roles are left at what a made person has.
- `wear` is a list of items, or `[item, count]` for arrows and bolts. It is put on, and the Speed set so that everybody walks 150 units a second in it, when the person is first loaded.
- `goods` (item, most of it): about three in four of them are in the bag, once.
- `template`: the NPC record the person is made after, by default one without belongings. A merchant's is a trader of
  `ProceduralChatter_Travellers.esp` with goods that restock, since a script cannot mark goods so; the group then `requires` that file.
- After a death the place is empty for `replaceAfterDays` days, then somebody new holds it, made out of sight where the group
  is; `replacements` times in a playthrough.
- All these files are written by `tools/pathgrid_travel/caravans/build.py`; change its inputs, not the files.

## Groups near the player: `Roaming/<id>.json`

Patrols, travellers and bandits that exist only near the player. They are copies made on a road out of sight, 3,500 to
6,500 units away, and are removed once unloaded or 9,000 units behind. Nothing about them is saved.

```json
{"schemaVersion": 1, "id": "patrol", "revision": "1", "records": ["my_patrolman", "my_patrolwoman"], "count": [2, 3],
 "routes": ["trade-seyda-neen-pelagiad"], "animals": ["guar_pack"], "chance": 0.45, "opponent": "raiders"}
```

- `records`: people to draw from, `count` of them (least, most). No essential or scripted records: a copy would share the
  state meant for one person. The game's own animals may be used here.
- `routes`: the roads they are met on, in either direction.
- `chance` (0.45): of a group being made when a draw falls on a road of theirs. One draw every 15 game minutes, at most
  4 groups and 7 people at a time.
- `opponent`: the id of another roaming file. One of those is made farther along the same road, coming the other way,
  and any two such groups that come within 1,200 units of each other fight.

Check both kinds offline, with the people's profile files:

```
lua tools/pathgrid_travel/validate_parties.lua <this folder> <profiles.json> <Parties/x.json> <Roaming/y.json>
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
are derived at admission from full walking distance at the road's `unitsPerGameMinute`
(300 for a route that states none).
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
