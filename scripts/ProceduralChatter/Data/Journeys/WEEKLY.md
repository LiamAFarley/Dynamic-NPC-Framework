# Weekly journeys in authored NPC schedules

An NPC can combine weekly town visits with normal schedules for trading,
conversation, activities, meals, and sleeping at each stop. Put `journeys` in
the NPC's base `schedule` object. Keep town schedules in `scheduleVariants`.
Routes use the existing [journey format](SCHEMA.md), including authored roads,
door approaches, local walks, boats, and striders.

```json
{
  "schedule": {
    "mode": "replace",
    "default": {"cell": "Balmora, South Wall Cornerclub"},
    "journeys": {
      "initialVariant": "balmora",
      "departures": [
        {"id": "to_aldruhn", "revision": "1", "day": "Monday", "hour": 8,
         "fromVariant": "balmora", "variant": "aldruhn", "route": "courier-balmora-aldruhn"},
        {"id": "to_gnisis", "revision": "1", "day": "Thursday", "hour": 8,
         "fromVariant": "aldruhn", "variant": "gnisis", "route": "courier-aldruhn-gnisis"},
        {"id": "to_balmora", "revision": "1", "day": "Saturday", "hour": 8,
         "fromVariant": "gnisis", "variant": "balmora", "route": "courier-gnisis-balmora"}
      ]
    }
  },
  "scheduleVariants": {
    "balmora": {"schedule": {"mode": "replace", "default": {"cell": "Balmora, South Wall Cornerclub"}}},
    "aldruhn": {"schedule": {"mode": "replace", "default": {"cell": "Ald-ruhn, The Rat In The Pot"}}},
    "gnisis": {"schedule": {"mode": "replace", "default": {"cell": "Gnisis, Madach Tradehouse"}}}
  }
}
```

This is a structural example: the three `courier-*` routes must be authored
before assigning it to an NPC. Include the profile's real homes, supported
native positions, exterior anchors, policies, and weekday blocks in each
variant as appropriate. An arrival route should end at the intended stop, so
normal local scheduling can take over. No route is automatically generated.

## Departure contract

- `initialVariant`: required existing variant; used before the first arrival.
- `departures`: nonempty array; IDs must be unique and distinct from quest
  transition IDs. Times must be unique within the weekly plan.
- `id`, string `revision`, `route`, and destination `variant`: same meaning as
  quest journeys. Route revision changes suspend in-flight trips; definition
  revision changes also suspend, rather than silently replacing travel.
- `day`: `Sunday` through `Saturday`, matching existing schedule JSON names.
  Weekday identity comes from `TimeService`, including month boundaries.
- `hour`: number in `[0,24)`, including fractional hours.
- `fromVariant`: required existing origin variant. The previous stop's active
  variant must match for an on-time physical departure.
- `departureWindowGameHours`: optional, default `1`, greater than zero and at
  most `24`. After this window an unstarted trip requires off-screen bootstrap
  (or Wait), rather than pretending to depart visibly several days late.
- `attachment: "current_position"` and `departure.exitRoutes` can connect an
  NPC's actual local position/interior to the authored road start. Otherwise,
  the NPC approaches the route's first vertex. Interior exits must be explicit.
- Optional `quest` plus the usual `stage`, `stageMin`, `stageMax`, `stages`, or
  `excludeStages` predicate enables a particular departure only while eligible.
  Eligible `journeyTransitions` have priority over the entire weekly plan.

Relative quest delays (`delayGameHours`, `nextDayAtHour`, departure `hours`)
are invalid here. Weekly day/hour supplies the departure time. Movement is
reserved while a weekly trip is pending/executing; normal settings, death,
hostility, quest locks, furniture departure, and follower takeover still apply.
Put the plan on the base NPC schedule, not a location or variant schedule.

## Repetition, skipped days, and arrival

Each trip stores its actual departure timestamp as an occurrence ID. Completing
Monday's trip cannot start it again on Tuesday or after reloading. The following
Monday is a new occurrence with a fresh local-intent generation, so last week's
completion events cannot advance this week's trip. The same save-bound journey
row stores the cursor, pending placement, and current destination variant.

The most recent eligible weekly departure selects the current trip. Background
departures use the scheduled departure timestamp and cumulative route minutes.
For example, encountering a 60-minute trip 35 minutes after departure selects
its supported 30-minute road checkpoint, never its 60-minute destination. The
NPC remains interceptable there; entering its area resumes physical traversal
of the remaining full geometry. Weekly roads follow their timings even when
the route's `mode` is `waypoint`. Background road updates retain the existing
15-game-minute cadence; initial catch-up also runs after start confirmation.

Background departures bootstrap at the current route's first supported
checkpoint (`points[1].legIndex == 1`), confirm placement, then advance only to
due checkpoints. This also handles a late departure or an origin variant
mismatch after skipped stops. Missing start support defers a late trip with
`departure_start_checkpoint_missing`; it does not invent a landing. Bootstrap
waits while the actor or route start is observed (including adjacent exterior
grids), unless resolving Wait. The elapsed route clock survives confirmation
and reload. Current-trip doors/services are still executed and checked in order;
catch-up cannot bypass boarding. First installation midway through a week uses
this same clock rather than replaying the whole week or going straight to the
destination. Only a due final checkpoint can complete a timed road trip.

An already-started trip keeps ownership when a later departure becomes due.
After it finishes, the latest due occurrence is selected with its elapsed route
time; intervening missed trips are not queued. Ordinary reconciliation,
background placement, and tracks
skip journey-owned actors. On confirmed arrival, movement ownership ends, the
destination variant activates, schedule/profile caches invalidate, and ordinary
local scheduling resumes. Authored timed roads retain their times; transport
and immediate local steps introduce no distance delays.
An unstarted departure blocked by missing geometry or observation can be
superseded by a newer occurrence; it does not accumulate a queue of old trips.

An eligible quest relocation cancels a weekly trip and takes priority. When
that quest transition ceases to match, the weekly plan resumes at the latest
eligible occurrence. A cancelled occurrence does not repeatedly re-admit a
dead/follower actor; a future weekly occurrence is a new admission. Removing
an active definition or revoking its quest predicate cancels that trip.
