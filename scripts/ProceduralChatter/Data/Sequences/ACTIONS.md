# Sequence Actions (v1)

Action reference for `Data/Sequences/*.json`. Every action is executed either by
the actor's local HTN through `ExecuteSequenceActionOperator` or by the global
`SequenceManager`. Unknown action types reject the containing definition.

## Classification

| Action | Owner | Payload kind |
|---|---|---|
| `moveTo` | actor-local | position + arrival tuning |
| `orient` | actor-local | yaw or target |
| `pose` | actor-local (+ global pose bridge) | staged transform |
| `animate` | actor-local | animation group + loop count |
| `parallel` | actor-local (composite) | children run together |
| `group` | actor-local (composite) | children run in order |
| `wait` | actor-local | duration or release token |
| `wander` | actor-local | duration + roam radius |
| `stance` | actor-local | weapon drawn or sheathed |
| `prop.attach` / `prop.clear` | actor-local | VFX mesh + run-scoped ID |
| `prop.equip` / `prop.unequip` | global inventory bridge + local equip | record ID |
| `speak` | actor-local -> player voice route | line ID + run/action correlation |
| `target.resolve` | global | target ID |
| `object.disable` | global | target ID + `hold` scope |
| `object.enable` | global | target ID (an object the run holds) |
| `object.restock` | global | target ID + `hours` |
| `barrier` | global | step IDs + quorum |
| `inventory.grant` | global | record ID/pool + count + commit |
| `inventory.remove` | global | record ID + count + policy |
| `inventory.transfer` | global | source/destination + record ID + policy |
| `branch` | global | persisted choice |
| `release` | global | target/role scope |

## Common envelope

The global coordinator dispatches one durable `sequenceAction` intent per actor:

```lua
{
  runId = "...", definitionId = "...", roleId = "...", actionId = "...",
  dispatchGeneration = 4,
  action = "animate",
  payload = { animation = "fish", loops = 8, mask = 15 },
  issuedAt = 123.4, expiry = 153.4,
}
```

Local sends only `PC_SequenceActionCompleted` / `PC_SequenceActionFailed` with
the same correlation fields; the manager advances only on an exact live-dispatch
match. Stale results are logged and ignored.

## Actor-local actions

### `moveTo`
- Fields: `target` with an optional approach/pose, **or** `anchor` (a role id)
  with `distance` (default 140) to walk to a live actor instead of a static
  point, **or** `return: true` to walk back to the position the actor had when
  the run started (captured per role at `startRun`, persisted with the run).
  `arriveDistance` (default 64) and `zTolerance` (default 64) gate
  arrival. A Travel package the engine has already ended within 48 units of
  the destination also counts as arrived (the engine ends one at its own
  26-32 unit tolerance, so a smaller `arriveDistance` cannot be met from
  there; a following `pose` step supplies the exact position).
  `timeout` is required in practice via the default move budget.
- `return` is only valid on `moveTo` and cannot be combined with `target` or
  `anchor`; anchors are per-role, so each role returns to its own start.
- `moveTo` accepts an optional masked overlay while walking: `animation`,
  `mask`, `loops` (default 999), `forceLoop`, `speed`, `blendDuration`
  (cross-fade from whatever pose is playing, e.g. a just-cut loot grab).
  With a `mask` the overlay plays at Scripted priority (the legs keep
  walking); it is cancelled on arrival and on stop, unless `keepOverlay: true`
  is authored — then the pose is left running so the next step can continue the
  same hold (a drink carried through the walk into the drinking loop) instead of
  snapping to default idle first. The overlay is not replayed when the same
  group is already playing, so a hold established before the walk is kept.
  A kept overlay belongs to the actor, not the step: it runs through the
  following steps (orient, barrier, wait) until a step plays a different group,
  or the actor's sequence work ends (run cleanup, cancel, hostility).
  `startKey` starts the overlay at a text key (`"loop start"` skips a carry's
  intro when the previous step already ended in the carry pose).
- `return` targets come from **ownership**, not the live position at run start:
  home-cell actors use their captured native position/rotation
  (`PC_NativeOrigins`), visitors with a declared arrival anchor use that, and an
  actor with neither **wanders briefly** instead of returning (`wanderSeconds`,
  default 5; `wanderDistance`, default 300) with the same overlay, then the
  scene continues. `orient restore` prefers the facing captured immediately
  before the current orient, then the seat base when the actor is seated, then
  the admission anchor; without any yaw it fails `restore_yaw_missing` and is
  skipped by policy.
- `return` walk targets are navmesh-snapped locally and handed directly to the
  Travel package; the movement watchdog reports a genuine stall if Travel does
  not make progress.
- Keyed browse destinations (`target: "browse.next"`) arrive as the interaction
  object plus a `standNear` flag: the handler walks to a navmeshed standing
  point next to the object (the reachable candidate closest to the actor, or,
  with `closeUp: true` on the step, the one closest to the object, the shorter
  walk between near-equal ones; pair it with a small `arriveDistance`, since the
  default 64 already counts a neighbouring ware as reached; or, with
  `around: { "min", "max" }` on the step, a place that far from the object's middle
  on any side from which that middle can be seen from chest height and nobody stands,
  the nearest ring first and the walker's own side of it: a fire, wherever it burns.
  With no such place the step fails) and
  turns to face the object centre on arrival, so a repeated
  `group { moveTo browse.next, ... }` visits the queued objects in turn. A
  browse entry with no reachable standing point fails as
  `destination_unreachable`; a composite child failure fails the repeated
  group, so that **ends the browse loop** (remaining queued objects are not
  visited) and the run continues with the next step after the loop.
- `orient toward` uses the participant's position at dispatch time; it does not
  track the anchor afterwards.
- Anchor form: the handler travels to a stand-off point on the walker's navmesh
  route to the anchor participant: the last route point that is still
  `distance` (default the `CONVERSATION_WALKING_ARRIVAL_DIST` setting, 200)
  from the anchor, scaled by the mean of the two actors' scales. The walker
  arrives within `arriveDistance` of it on the side it approaches from, so it
  ends at about `distance`. When the anchor moves more than 64 units the point
  is placed again. With no full route, or a walker already inside `distance`,
  the handler pursues the anchor's live position and completes within
  `distance`. A missing anchor fails as `anchor_missing`.
- `meet` (anchor form only): `{ "spacing": 24, "blocked": "walk"|"stay" }`. The
  stand-off is exactly `spacing` x (walker reach + partner reach)
  (`ScalePolicy.bodyReachScale`), computed at dispatch, and after the walk the
  actor is walked (WalkLerp; a step under 16 units or one back away from the
  partner slides) onto the point on the line to the partner at that
  distance, facing it, through `PC_SequencePoseApply`; the step completes on
  the acknowledgement. The line is clear when `nearby.castNavigationRay`
  reaches the point and a world ray at waist height between the pair hits
  nothing. A clear walker within 96 units skips the Travel walk. A blocked
  walker walks round to the stand-off (`walk`, default) or completes where it
  stands (`stay`), so a following `meet` on the partner can close the gap.
  The aligned exchanges in `tavern_round_have_drink` use 24.
- Failure: `move_stuck` when the targeted-travel watchdog
  (`Local/TargetedTravelUnstuck`, label `sequence_move`) reports the walk
  exhausted. The watchdog owns stuck recovery: after about 5 s without gaining
  ground it nudges the walker (hopping past a stationary actor on the navmesh
  path), and once the nudges are spent it moves the destination once to the
  nearest reachable point (ring at 64..512, navmesh-snapped and path-validated)
  and the handler adopts it. A valid detour (around a counter, up stairs) is
  not stuck. `stuckSeconds` is no longer read.
- Fields: `target` (`targetId.approach` or `targetId.anchor`), `arriveDistance`
  (default 64), `timeout` (default 90).
- Execution: local AI `Travel` through the existing `WalkToFurniture`/Travel
  patterns; never cross-cell (schedule relocation owns that).
- Completion: distance threshold reached. Failure: stuck detection
  (`onFailure`, default `abort`), timeout.

### `orient`
- Fields: `target` (position source), `yaw`, `toward` (role id: face that
  participant's live position, evaluated at dispatch), `restore: true` (turn
  back to the facing captured before the current orient; use the seat base when
  seated, then the admission anchor as fallback), `thresholdDegrees` (honored;
  default 15), `timeout` (default 5), `onMeet: true` (with `toward`: wait for
  that participant's `moveTo` `meet` to signal its last stretch, then turn onto
  the meeting point over the stretch's seconds, eased, landing with it; a
  partner that ends its walk without a stretch signals zero seconds and the
  plain bounded turn faces it).
- Rotation is driven per frame with a bounded turn (`clamp(delta, +-5*dt)`,
  the engine's own move360 pattern); the action completes within the angular
  threshold. `restore` is how scenes give actors their original facing back.
- Executable while seated (seated lane): the seat pose yaw lerps to the target.
- Completion: angular threshold within tolerance. Failure: timeout.

### `pose`
- Fields: `target` (`targetId.pose`), `posture` (`"stand"`｜`"sit"`; legacy
  `"seated"` is a free pose, not a seat claim, and the legacy `pose` key is
  accepted as an alias), `lerpSeconds`, and `animation`
  (+ `loops`/`duration`/`blendDuration`/`forceLoop`) played once the pose
  is applied; step-level fields win over slot-level fields.
- Standing poses use the narrow correlated `PC_SequencePoseApply` bridge
  (global-only teleport/rotation), including `runId`/`actionId` so stale
  requests are rejected.
- `lockPose: true` keeps sending the exact resolved position and yaw every
  frame while that pose action runs. Combine it with `animation`, `duration`,
  and `forceLoop` for a held performance pose; the action stops both the pose
  pump and animation when it ends or is preempted. `posture: "seated"` remains a
  free pose, suitable for dock edges without a furniture slot.
- `posture: "sit"` claims a real furniture seat through the existing sitting
  pipeline: the manager sends a sequence-tagged `PC_ConsiderStools` offer
  (`PC_SequenceSeatRequest`), the local evaluator runs the normal seat math,
  `SittingGlobal` claims a `FurnitureRegistry` slot and writes `assignedSeat`
  with `sequenceRunId`/`sequenceRoleId`/`sequenceStageId` correlation, then the
  Sit branch walks/lerps the actor onto the seat. Claim failures
  (`sit_blacklisted`, geometry, race) map through the step's `onFailure`.
- **Claim is not occupancy**: the slot claim only reserves the seat. The step
  completes after the actor has actually reached the seat — the run current
  moves from `seatClaim` to `seatOccupy` on the claim and completes only when
  the correlated `SeatIdle` pose is applied (`PC_SequenceSeatOccupied`, emitted
  once per dispatch after `WalkToFurniture` and `SeatLerp` have succeeded). A
  claim that never gets occupied fails through the step's `onFailure` and
  releases the reservation.
- `seatOverlay` on a sit step (with `animation` + `mask` as the seated hold):
  the seat request carries `entryOverlay = { group, mask, bands }` to
  `SeatEntryOperator`, which puts the hold back on from the start of the walk to
  the entry point and keeps it over the entry clip. `bands` (`fitStep` + fit →
  hold `groups`) swaps in the hold for the fit the named placement step will
  pick (`SurfaceProbe.chooseVariant` under the planned entry); the kf yaml
  blends the walking carry into it over 0.5 s. Without a table or a fit the
  step's own hold stays. A held overlay never limits which entry clip the seat
  plays. A sit step without `seatOverlay` still puts its hold back on.
- `moveTo { "return": true }` remains the standing-participant return: home-cell
  actors walk to their native position/rotation, declared arrivals to their
  anchor, and actors with neither wander briefly. A participant stood up from a
  seat keeps that seat reserved only when the definition sits them back down
  (a `pose { "seat": "held" }` step); otherwise the stand-up releases the seat
  and the run ends at the teardown anchor. With a held seat, their authored
  `return` walks them to the reserved seat's own approach point (step overlay kept, so a carried prop idle
  plays for the walk) and the `pose seat="held"` step finishes the placement.
  Never a walk to native home.
- While the run is seated, remaining seated-safe steps (`animate`, `wait`,
  `speak`, `prop.*`) dispatch through the seated lane (`seatedSequence` intent
  and `SeatedSequenceActionOperator`), which maintains the seat pose itself.
  Motion actions while seated fail with `seated_action_unsupported`.
- `posture: "stand"` while seated releases the seat through
  `SittingGlobal.releaseSequenceSeat` (the normal stand-up path). With
  `keepSeat: true` the same stand-up keeps the seat held for the actor (the
  seat hold a run's opening stand-up uses), so a later `moveTo { "return": true }`
  walks back to it and `pose { "posture": "sit", "seat": "held" }` re-claims it;
  the run end releases a hold that was never re-claimed. Cancel and
  interruptions (hostility, follower takeover, external AI, feature teardown)
  release it the same way.
- **`seat: "held"` is the actor's own seat**: the re-claim consumes their
  reservation and the run leaves them seated when it ends (natural finish or
  cancel) instead of standing them up. A run-claimed `target` seat is the
  run's loan and is released at teardown.
- `hold: "routine"` on a `posture: "sit"` step with a `target` keeps the claimed
  seat past the run's end (the actor's seat intent stays, like a held seat) for
  a cycling routine whose later runs are `posture: "both"`. The routine end
  stands the actor up through `PC_SequenceSeatRelease` naming the claiming run.
- Completion: correlated claim / release / teleport acknowledged. Failure:
  claim rejection or timeout.

### `animate`
- Fields: `animation` (group name), `mask` (engine `blendMask`, e.g. 14 upper
  body / 15 all), `priority` (animation priority; the step-level run priority is
  separate, see SCHEMA), `loops` (default 1; with `loopsMax`, a whole number of loops rolled uniformly between `loops` and `loopsMax` at dispatch), `forceLoop` (default unset, so the engine's `false`: `loops` only repeats a clip that already has loop keys unless `forceLoop: true`),
  `speed` (playback speed), `duration` (seconds; optional early cut. A clip normally ends on its own
  after `loops` (`loops: 0` plays a loop-keyed clip once) and the next animate in a
  group starts on that frame; set `duration` to end it early or between loops,
  or to cut a long clip short), `durationMax` (seconds; the cut is rolled
  uniformly between `duration` and `durationMax` at dispatch), `exits` (boolean;
  Daily Chores loops carry `exitN` text keys and `<group>xN` groups that go from
  that key's pose back to idle: a duration cut waits for the next `exitN` key,
  plays its exit and completes when the exit ends; no key within 4 s, or an
  exit group that never starts, ends the step as a plain cut), `finishLoop`
  (boolean, needs a `duration`, not with `exits`: at the cut looping is turned
  off and the clip plays on to its stop key, so a work loop ends on its loop
  boundary pose and the next clip starts from the pose it was authored for;
  still playing 10 s after the cut ends it as a plain cut),
  `keepPlaying` (a `duration` cut leaves the group running so the next
  animation blends from that pose instead of the default idle; used for
  grab -> carry and sip -> hold; a step stopped before its cut by a cancel,
  timeout or preemption cancels the group). Inside a `group`, a `keepPlaying`
  animate whose next sibling is also an `animate` keeps its last pose, even
  after a one-shot clip has finished, until that sibling starts its own clip
  (the sibling plays first, then the kept group is cancelled), so a lift ->
  hold -> work chain never drops to the default idle between clips.
  Top-level steps get the same hand-off automatically: when the role's next
  step (itself while a `repeat` has passes left, else the next step cast to that
  role) starts a clip (`animate`, a `pose` or `moveTo` with `animation`, a
  `group` whose first child does, a `parallel` with any such child), the dispatch
  marks the step `holdForNext` and its clip holds its last frame until that step
  claims it, so hold -> sip drops no frame. A marked `group` holds its last
  clip; a marked `parallel` holds its `animate` or `group` child, so a ware shown
  while a line plays stays up through the answer. The look-ahead passes the role's
  `object.disable` / `object.enable` / `object.restock` and `orient` steps,
  follows the `next` of a role-less step such as a `barrier`, and goes through a
  `branch` only when every target leads the role to a clip
  (`Sequences/SequenceClipHold.lua`). A step
  that ends with its clip also restarts a group a kept overlay left running,
  since `playBlended` does not restart a playing group;
  `rootTrack` (flat list of `t, x, y, yaw` keys, at least two, times from 0 rising: a clip keyed in place
  whose travel is this path. While the clip plays the actor's root is put on the path for the clip's own
  time, measured from where the actor stood and faced when the clip started: `x` to its right, `y` ahead,
  `yaw` in radians added to its facing. Sent through `PC_SequencePoseApply` every frame, so only the live
  dispatch moves the actor. A step stopped early leaves the actor where the path had it. `rootTrackScale: "body"`
  scales `x` and `y` by the body's race weight times scale, for a track in skeleton units);
  `baseLayer` (`"keep"`: an unmasked loop that stays on as the actor's base layer while later masked steps play
  over it, never claimed by their groups, replayed by the next dispatch after a reload; the step completes once
  it plays. `"clear"`: play this step's clip, then end the base layer. Run end, cancel and hostility end it too);
  `timeout` (default 30 from
  `ACTION_TIMEOUTS.animate`).
  Note: blend timing comes from the animation yaml (`blending_rules` in the
  `.yaml` sidecar, e.g. the shipped `xdrinking`/`xGive001`/`xInteract` files);
  `blendDuration` is not a 0.51 `playBlended` option.
  A masked animation with no explicit `priority` defaults to
  `PRIORITY.Scripted` so it PAUSES the underlying animation set instead of
  replacing it: a seated actor's sit loop must survive an upper-body overlay
  (replacing it drops the lower body to the standing idle).
- Execution: `I.AnimationController.playBlendedAnimation`.
- Completion: `anim.isPlaying(actor, group)` polling plus timeout. The
  animation-ended handler is a secondary diagnostic signal only and must be
  filtered by group: on this build it fires for every group end, including
  immediate controller cancellation with `completion = 0` (Phase 0 spike
  evidence).
  Note: completion comes from the engine animation-ended callback, so an
  animate without `duration` ends when the clip does.
- Failure: the actor was never observed playing (controller cancellation) or
  timeout. `onFailure` default `abort`; activities may use `skip`.
- `weaponVariants` (instead of, or as a fallback for, `animation`): a map from the
  actor's held melee weapon kind to a group, keys `oneHand` (short blade, one-handed
  long blade, blunt, axe), `twoClose` (two-handed long blade, blunt, axe), `twoWide`
  (staves and spears) and `none` (no melee weapon in hand: fists). The kind is read
  from the weapon hand when the step starts (`Local/WeaponKind.lua`); a kind the map
  lacks falls back to `animation`. Daily Chores' sparring clips follow the weapon this
  way (`spar1h_dc`, `spar2h_dc`, `spar2w_dc`, `sparfist_dc`).
- `equipmentPresentation` (instead of the step's `animation`): plays its `animation`
  and shows the item the actor wears in `slot` (only `Helmet`) on `bone`
  between the `takeKey` and `restoreKey` text keys while the worn item is
  unequipped, then re-equips it (also on cancel, cleanup and reload). `variants`
  maps a normalized worn mesh path (`meshes/a/...nif`) to `{ beast?, femaleMesh?,
  transform? }`: one clip serves every item, and `transform` moves a mesh that sits
  elsewhere in the hands; `beast: true` allows beast races, `femaleMesh`
  shows a female actor the named fitted mesh. `closedHelmets: true` also fits every
  helmet of `Data/Equipment/closed_helmets.generated.json` (the ones that cover the face, never worn by
  beasts), with the mesh and offset given there. The dispatch sends the actor's VM the one variant that is worn. Selection is
  `Shared/EquipmentFit.lua`, shared with the activity draw: a definition whose
  presenting step aborts the run when unfitted (`onFailure` absent or `abort`)
  is only drawn for an actor wearing a fitted item (`remove_own_helmet`).
- `fitVariants` (instead of `animation`): the local handler plays the variant
  authored for the height of the actor's work surface (heights are in the
  actor's race-and-scale skeleton units). A fixed seated fit carries the selected clip, seat identity,
  table dimensions and seat adjustment from dispatch. Entry-dependent fits and `sameAs` resolve in the actor VM
  using the published step. Composite children carry their own spec. With no `probe` the surface is
  measured straight ahead when the step starts (`Local/SurfaceProbe.lua`: a
  forward ray at knee height finds it, a drop ray just past the edge finds its
  top); `probe: "top"` and `probe: "edge"` read baked values and cast no ray.
  Fields: `variants` (`{ "fit": height, "step"?: units, "animation": group }`),
  `mode` (`"nearest"`: nearest height within `fitTolerance` 2.0 and the step the
  feet still need within `stepTolerance` 2.6, for counters; `"above"`: lowest
  height 1-5 units over the top, for a tool striking an anvil), `match` /
  `exclude` (record id substrings the surface must / must not contain), and
  probe distances `lookZ`, `lookLen`, `topIn`, `topMin`, `topMax`, `reach`.
  `probe: "top"` is a seated actor's table. Nothing is measured when the step
  starts: the seat solve reads the top once, the first surface between 15 and
  45 over the seated position found stepping out along the facing to 40 units
  (`FurnitureSolveKernel.tableTopAhead`). Its top and how far out its near edge
  is are kept on the seat's bake row and carried by the seat claim as
  `tableTop` (world z) and `tableEdge`; `fit` is that top over the actor's
  seated position and `edge` that distance, in skeleton units
  (`Shared/SurfaceFit.lua`). A variant with an `edge` is built for a table that
  far out (a bar stool at its counter); one without is for a chair drawn up to
  its table (`edge`, default 3.9), which an edge nearer than that also takes.
  Edges match within `edgeTolerance` (default 3.5). A seat with no table ahead,
  or an actor with no seat claim, fails the step `no_fit`.
  `mode: "atOrAbove"` takes the smallest authored `edge` at or beyond the
  measured edge, then the lowest authored height at or above the measurement,
  within `fitTolerance`. A claim without an edge has no gridded fit.
  `placement: { right, ahead, minAhead?, footprint? }` (probe `top`, mode `atOrAbove`) is
  where the clip sets its vessel down, skeleton units from the seated root:
  `right` to the sitter's right, `ahead` past the variant's edge (at least
  `minAhead`), plus the seat slide. A variant counts only when that point
  (with the vessel's widest radius `footprint`, default 2.5) lies inside the seat's baked run of the top on the
  set-down side (`tableReachNear`/`tableReachFar`, sampled with the seat by
  `FurnitureSolveKernel.tableReachAhead` on lines 9 and 15 to the right), so a
  top that narrows away from the hand (a rounded corner counter) takes another
  edge or no set-down. Nothing is cast when the clip is chosen.
  `reachBeyond` gives the farthest edge a limited extension for clips that can
  reach farther. The coarse seated grid sets it to zero so it declines tables
  beyond the farthest built edge plus the seat slide.
  With `probe: "top"` the sitter may also take a **seat offset** for the
  clip: slide forward along the seat facing up to `seatForward` (default 6)
  and rise onto the front of the seat up to `seatLift` (default 3), skeleton
  units, chairs and stools alike. Slide comes before lean: the least-leaned
  edge reachable with the slide wins, sliding only as far as that edge needs.
  The lift is subtracted from the top before the height is chosen, so the
  hands land on the row they meet instead of floating one row high; it is
  the smallest lift that brings the top onto a row (never below it). The
  limits are unchanged: the shifted edge is still at or inside the built edge
  and the shifted top at or under the built height. The clip plays unchanged
  on the shifted seat pose; the seated sequence lane eases the pose onto the
  offset and back onto the plain seat when the step ends (held across a short
  handoff to the next fitted step; a reload re-picks it when the step resumes).
  A spec may narrow either limit (0 turns it off), never widen it.
  `spineOffsets: "<overlay set>"` (with `probe: "top"`) subtracts the set's
  `seatedSpineOffsets` value for the seated idle the sitter plays from the
  measured height, for clips authored over that set's reference spine: on a
  low seat the upper body, and all it holds, sits lower than on the seat the
  clip was made on. The value follows the seat's height, with or without an
  entry clip, and is 0 on the base idle. Every upright table clip needs it.
  A leaned variant is measured without it (the seat lean holds the upper body
  at one height on every seat). `variantGrid: { "fits": [...],
  "edges"?: [...], "animation": "name{fit}e{edge}" }` is expanded by the
  compiler into `variants` (fits x edges), so a 27-cell table grid is one
  line; `sameAs` steps take the grid of their own phase.
  **Fixed seat lean.** A seated table clip plays (mask 14) over either the
  upright seat idle or the fixed seat lean: the seat idle with the hips tipped
  15 degrees, head level, hands on the thighs (`pcsitleanh<H>` loop,
  `pcsitlean_inh<H>` / `pcsitlean_outh<H>` transitions, one set per seat height
  in `xpc_seat_lean15[kna]`). Which one a spot is built over is the
  generator's: the grid's `leanSpots: ["<fit>e<edge>", ...]` (or `lean: true`
  on an explicit variant) marks the leaned spots, and the compiler copies it
  onto each expanded variant as `lean`. The step's `seatLean` then plays the
  lean as the seated base idle, only when the picked variant is leaned:
  `"in"` before the clip, `"with"` on the clip's first frame (the served
  set-downs open with sit_lean's own transition under the carried hold, the
  hands and dish kept in the world, so the lean and the clip must start
  together), `"out"` after it (the step ends once the sitter is upright again),
  `"around"` both for a one-clip chore. A run that ends any
  other way (cancel, a skipped step, a branch past the `"out"`) is brought back
  upright by its cleanup (`SeatPosture.release` from `PC_SequenceCleanup`).
  No lean plays at a seat height without the groups.
  `approach` (world units): when a height fits but the feet are too far from or
  too near the edge for any variant, the actor first steps along the edge
  normal to the variant's stand-off, squared to the edge, through the global
  pose bridge (up to `approach` units; the clip starts on the acknowledgement,
  `approach_failed` / `approach_timeout` otherwise). For clips authored at one
  stand-off (the knife game grid).
  `probe: "edge"` is for a standing actor at a bar, counter or table. Nothing is
  measured when the step starts: standing work spots are baked per cell when it
  is visited (`Shared/WorkSpotKernel.lua`, one `workSpots` row per cell in the
  spatial bake cache). Each spot is an edge point, the facing that squares an
  actor to it, the top's world z and the z an actor's position has at the
  stand-off; one probe line per side of the object, long sides first, at most
  four spots a table and two a bar or counter, stand points 56 apart across the
  cell's objects, and none where a chair back, a wall, the next counter, a
  missing floor or no navmesh closes the approach.
  The step takes the nearest spot on the actor's floor whose object passes
  `match` / `exclude`, whose height (top over stand-off floor) has a variant
  and which no other actor stands at (`Shared/WorkSpots.lua`). An actor already
  at a variant's stand-off (`reach`, within 14 to the side of the spot) plays
  in place, squared to the edge; otherwise, when the spot's stand-off is
  within `approach`, the actor walks to a point 24 short of it (clear of the
  surface's collision) and is lerped the rest of the way through the pose
  bridge. When the step ends the actor is put back where the lerp began:
  lerped back before the step reports done, or in one move when the step is
  cut off (cancel, Wait). `stay: true` leaves the actor at the stand-off for
  later steps of the run (`sameAs` steps of the knife game). `topMin`, `topMax`, `topIn`, `lookZ`
  and `lookLen` do not apply.
  No surface, no baked spot in reach or no fitting variant fails the step
  `no_fit`.
  The activity lane reads the same data before it offers the sequence: an
  actor with no fitting surface for the first fitted step of their posture's
  path is not offered it (`Sequences/SequenceEntryFit.lua`; a step whose
  `onFailure` leads to an unfitted animate needs nothing). Both postures are
  settled in the first pass with no message to the actor: a sitter from the
  seat claim's `tableTop`, a stander from the cell's baked spots (a spec with
  no `probe` is gated from the same spots with its `step` variants and no
  move; its clip start still measures with the forward ray).
- `heightRatio: { "partner": "<role>" }` fills `{ratio}` in `animation` (and in
  a composite child's and a `moveTo` overlay's)
  with this actor's variant of a paired clip: of 80/90/100/110/125 (or
  `values`), the one nearest 100 x partner effective height / own. The two
  actors of an aligned exchange resolve independently
  (`pc_x_tankard_give_{ratio}` / `pc_x_tankard_take_{ratio}`, likewise
  `pc_x_goblet_*`). The delivered `_return` groups reverse a pass from the
  `_carry` / `_held` poses; no definition plays them yet.
- Timed `cues`: optional array of `{ "at": seconds, "action": ... }` fired on
  this action's own timeline while the group plays. Allowed actions:
  `prop.attach` (`ref`, plus optional `mesh`/`meshList`/`bone`/`loop`
  overrides; a cue `mesh` replaces the prop's own), `prop.clear` (`ref`), `sound` (`file`, or `sound` naming a sound-registry id; optional `options` for
  `volume`/`pitch`/`loop`), `speak` (the same `snippet`/`chunk`/`line` fields as
  a speak step; the line is resolved at dispatch and played over the animation,
  so an actor can talk without a second step), `orient`
  (`toward` a role, or `yaw`, plus `thresholdDegrees`) which rotates the actor
  in place while the animation plays, and `vfx` (`static` record id or `model`
  path, optional `bone` and `particle` texture override, optional `file` and
  `options` for a sound played with it), a one-shot effect such as a spell-cast
  flare; pair sound and flare in one `vfx` cue so a `chance` roll keeps them together. `sound` and `vfx` cues accept `every` (seconds): the cue
  fires at `at`, then again every `every` seconds until the action ends, for
  work loops that repeat a beat (a broom swish, a hammer clang), and `chance`
(percent) to fire only on some occasions (a flare on 40 % of loops); a `speak`
cue takes `chance` too (a browse mutter on some lifts). Times are real
  seconds; divide clip-time cue points by the step's `speed`. Cue props use one deterministic
  run-scoped VFX id per ref, so an attach cue and a later clear cue of the same
  ref match. Cue-owned props and sounds are cleared in the action's `stop()`
  however the action ends, and cues are presentation only: they never gate
  completion and never mutate inventory. Cues must be sorted by `at` and inside
  the step's duration/timeout window; `cues` is only valid on `animate`.
- A cue may add `"atKey": "<name>"`: its time is then read from the text key
  `<group>: <name>` of the group actually played, measured from that group's
  start key (and divided by the step's `speed`). Each `fitVariants` animation
  can therefore key the same cue at its own moment and be as long as its motion
  needs. `at` stays required: it orders the cues and is the time used when the
  played group carries no such key.
- A `prop.attach` cue with `"persist": true` is the exception to action-scoped
  cleanup: the prop becomes a **held prop of the run** (registered through
  `PC_SequenceHoldProp`), so it survives the action's `stop()`, is restored after
  a reload like a `prop.attach` step, can be targeted by `prop.clear`/`clearStep`
  (a persisted cue attach counts as the clear source) and is cleared by
  `PC_SequenceCleanup` at run end. Use it when a hand-off must not blink out
  while the next step starts (the tavern tankard/coin take). The held entry
  keeps the cue's effective spec, so a `propBones` mount survives a reload.
- `propBones: { "<ref>": "<bone>" }` on an animate step mounts those refs on
  other bones for its attach cues: the served meal keeps the dish on `PC Prop 4`
  and the load on `PC Prop 5`/`6` from first contact, the giver keeps the
  standalone mounts, and the eating alias applies the sidecar's
  `propBoneOverrides`. A slot change mid-chain is a `prop.clear` and a
  persisted `prop.attach` of the same ref at the same `at`, with the new bone
  as the prop's own (solo meat rebinds `PC Prop 3` to `PC Prop 2` at 0 of its
  eating alias, the bridge end).
- `durationFrom: "line"` (animate only, inside a composite): the animation plays
  for exactly as long as a sibling `speak`'s resolved line. Use it for
  instrument loops under a song (`parallel { speak, animate durationFrom=line }`)
  where the line length is only known at dispatch. The step's own `duration`, if
  authored, is overwritten, and its timeout is raised to the line length + 5 s.

- `lean: { "upright": true }` keeps the claimed counter and height while the actor stands upright to work.
  The normal lean exit precedes the full work clip and the normal lean entry returns to the hold.
  Use work clips authored from and back to standing with cues between their ordinary start and stop keys.
- `lean: true` or `lean: { "work": "<suffix>" }` (a lean task): the step plays from the counter lean its role holds
  (`Managers/LeanGlobal`, set up before the steps begin), never measuring or walking. `fitVariants.variants` name
  one clip per even counter height 52-82 (`fit`); the lean's height picks it. The local handler plays
  `<animation>_fromlean`, then the work (`<animation>` between its `work start` / `work stop` keys, or
  `<animation><suffix>` for its authored `loops`), then `<animation>_tolean`, and the hold resumes. Every `atKey` cue
  fires on the phase whose key window holds that key, timed from that phase's start; a key in no phase refuses the
  step (author a clip's boundary attach and clear on `work start` / `work stop`). A lean chain holds no step that
  moves or turns the role.
- `lean: { "pieces": [...] }` (with `"upright": true` too): the work is played as pieces, `<animation>_<suffix>` each,
  between the bridges: a setup, work loops `{ "loop": "<suffix>", "loops": n, "loopsMax": m }` (whole cycles rolled
  at dispatch) and additions, and a put-away last. At the counter the bridge in joins the setup at `work start` and
  the put-away ends at `work stop` into the bridge back; upright pieces play whole. A cue may name its `piece`, and is
  then read only there (the same key in two pieces).
- A lean task stopped unfinished (its run ended) is not cut: it finishes the clip it is in (a loop with looping off),
  skips the remaining loops and additions, plays its put-away and bridge back with their cues, and ends in the hold,
  where the leave plays the lean-out. Stopped in the bridge in, it goes straight back; one take that is not split
  clears its work props at once and plays its bridge back. An instant leave, a dropped lean (hostility, placement,
  takeover) or the cap (the clips left plus 1 s) cuts it where it is. `Animate.beginOutros` from the run's
  `PC_SequenceCleanup` (which then leaves the props the put-away needs) or the step's stop starts it;
  `LeanPose` ticks it (stage `"outro"`).
- `standAt: "<target>.<slot>"`: the actor walks to 24 short of that authored point, walk-lerps onto it facing its
  yaw, and the clip starts there (its `rootTrack` from that origin). Nothing is measured. `animationChoices` draws
  one `{ animation, propMeshes }` per dispatch.
- Ledge fishing (`fishing_at_dock`, `shore_fishing`, `scheduled_shore_fishing`, ledge chain only): the target is a
  keyed queue over the checked fishing placements (`shore_fishing.spot.keys`: one `recordId` + `placedAt` key per
  placed reference that passed the offline water check, its `stands` in that mesh's own frame; the other two take
  it with `keysFrom`). Another placement of the same mesh is never a spot. The walk goes to the stand; `ledge_sit` stands at it (`standAt`)
  and plays `pcfishingledgesit` on its rebased, body-scaled root track; `ledge_idle` keeps `pcfishingledgeidle` as
  the base layer; `pcfishbasket` / `pcfishrod` attach the basket (`PC Prop 3`) and pole (`PC Prop 1`) as persisted
  cues at the sidecar's `basketPickup` / `rodPickup`. Each catch is a `group` of `pcfishcast`, `pcfishwait`
  (8-24 s) and a babelfish or slaughterfish catch (`animationChoices`), each child attaching its own 320 line model
  on `PC Prop 8` at 0 (cue `mesh`; the next child takes over in the same frame) and the fish on `PC Prop 2` until
  the basket fill at 13.75 s; the first catch also swaps the basket for the filled one. The line has no fitted
  length: it may pass under the water or into the seabed. `more_catches` repeats 1-3 times (until the block's last
  25 minutes on the schedule), then `pcfishrodaway`, `pcfishbasketaway` clear the pole and basket at `rodStow` /
  `basketStow` and `pcfishingledgeup` clears the base layer on its exit track. There is no fallback pose.

### `parallel` / `group` (composite steps)
- Fields: `role`, `steps` (non-empty array of child steps), `timeout`
  (default: `parallel` = longest child timeout + 5 s,
  `group` = sum of child timeouts + 5 s; an explicit `timeout` is used as-is),
  plus the usual envelope (`onFailure`, `repeat`, ...). Nesting is allowed up
  to depth 3.
- Child steps inherit the composite's role and may only use actor-local
  actions (`animate`, `speak`, `moveTo`, `orient`, `pose`, `wait`, `wander`,
  `prop.*`, or another composite). A child declaring a different role is a compile
  error.
- `parallel` starts every child together and completes when all are done.
  This is how one actor does overlapping things: talk while animating, walk
  while speaking, hold a prop while turning. `group` runs children one after
  another (several animations in a row under a single long line).
- Completion/failure: a failed or timed-out child fails the composite (the
  step's `onFailure` policy then applies); `stop`/`abort` tears every child
  down. Cross-actor synchronization stays with `barrier` at the top level.
- Child steps may not carry their own control flow (`onFailure`, `maxRetries`,
  `backoff`, `next`, `repeat`, `choose`, `waitFor`, `commit`, `replayable`):
  failure policy lives on the composite step. `clearStep` is top-level only.
  Child `animate` cues are validated like top-level cues. A composite cannot
  declare `target`/`anchor`/`return` (children declare their own).
- Validators warn when a `parallel` carries more
  than one `speak` or `moveTo` child (one voice and one motion channel per
  actor).
- Composite child `prop.attach` and `prop.clear` actions update the same
  run-held prop set as standalone steps, so a later dispatch restores their
  attachments after reload and a clear prevents restoration. A child clear
  removes run-scoped attachments with its `ref` on that actor. Child timeouts
  do not pause for an `allowConversation` grace (only the outer deadline extends); and a
  reload re-runs the composite from its **first** child (composite progress is
  not persisted per child).
- Example: ask for a drink while paying, then chain two swings under one line:

```json
{ "id": "pay", "role": "asker", "action": "parallel", "timeout": 12, "steps": [
    { "action": "speak", "snippet": "Tavern_Round_Order", "chunk": "Order", "line": 1 },
    { "action": "animate", "animation": "give01", "duration": 2.2, "mask": 14,
      "cues": [ { "at": 0.5, "action": "prop.attach", "ref": "coins" } ] }
] }
```

### `wait`
- Fields: `seconds`, or `until` with a release step ID (reserved; the runtime
  currently rejects `until` waits). `secondsMax` (> `seconds`) rolls the wait
  uniformly between the two at dispatch.
- Completion: simulation deadline or coordinator release token. Failure:
  timeout policy is the deadline itself; `onFailure` default `abort`.

### `wander`
- Fields: `seconds` (required, > 0), `distance` (optional roam radius in
  units, > 0, default 200). The radius is measured around where the step
  starts. The engine uses it to pick destinations rather than as a fence: a
  250-unit wander was observed to reach about 315 units from its start.
- Execution: starts an engine Wander package (non-repeating) through the PC AI
  wrapper and holds `hello` at 0. The handler owns the deadline in simulation
  time and removes the Wander package when it elapses; `stop`/`abort` removes
  it too. Masked overlays and props from earlier steps keep playing, so a
  carried prop stays held while the actor roams.
- Rejected on a seated actor (`wander_while_seated`): the seat is released by
  the sitting lane or a `moveTo`, never by a wander. Default `timeout` is 60
  and is raised to `seconds + 3`.
- A sequence may only wander inside an authored `wander` step. Run teardown
  never starts a Wander (see `SequenceReturnOperator`); it restores the actor's
  normal package once the run is over.
- Example: sweep, wander, sweep, then walk back:

```json
{ "id": "chores", "role": "worker", "action": "group", "repeat": { "count": 3 }, "steps": [
    { "action": "animate", "animation": "sweep2_dc", "mask": 15, "duration": 6, "forceLoop": true },
    { "action": "wander", "seconds": 5, "distance": 250 }
] }
```

### `prop.attach` / `prop.clear`
- Fields: `ref` (definition `props` entry or `ActivityPropLibrary` pool),
  optional `mesh`, `boneName`, `loop`, `vfxIdSuffix` overrides (forwarded to
  the prop resolver). `prop.clear` additionally takes `clearStep` naming the
  `prop.attach` step whose prop it removes (without it a clear resolves its own
  step id and removes nothing).
- Execution: local `Local/VfxPropManager` with a run-scoped unique `vfxId`
  (`PC_SEQ_<runId>_<stepId>_<ref>`; animated cues use
  `PC_SEQ_<runId>_<stepId>_cue_<ref>` and are included in the run's cleanup
  id set so `PC_SequenceCleanup` can clear them when the local handler cannot
  run `stop()`).
- Completion: attach acknowledgment is local and immediate; `prop.clear`
  completes when the VFX is removed. Visible handoff between actors is a
  synchronized remove/add in one coordinator transition, never one shared
  physical VFX instance.
- `clearStep` should name a `prop.attach` step, or a step whose persisted cue
  attaches that ref (compiler and validator enforce this). Multi-role scenes: held props are tracked per role, so two roles may
  hold the same ref safely; clear a held ref before re-acquiring it.
- Persistence: a prop attached by a `prop.attach` step is held across later
  steps (walking, idles, waits) until a `clearStep` clear, the run's release, or
  a cancel cleanup. The set is persisted on the run (`heldProps`) and re-attached
  by the actor-local operator on the next dispatch after a reload/teleport
  (`restoreProps`), so held props survive save/load; a `prop.clear` step
  excludes the ref it is about to remove from that restoration.

### `seatLean`

- Seated actors only (a step for an actor off its seat finishes at once). `lean: true` leans the sitter into the
  fixed seat lean (`pcsitlean_inh<H>`, then the `pcsitleanh<H>` loop as the seated base idle); `lean: false` leans
  back to the seat's upright idle. A sitter already in that posture, or at a seat height without the lean, finishes
  at once. Prefer an `animate` step's `seatLean` field, which leans only at the spots the clip was built leaned;
  this action leans unconditionally. Run cleanup brings a sitter the run left leaned back upright.

### `stance`
- Fields: `stance` (`"weapon"` draws, `"none"` sheathes), `equipBest` (boolean,
  with `weapon`: before drawing, keep a held melee weapon, else equip the most valuable
  melee weapon the actor carries, else empty the weapon hand so a bow goes back to the
  pack and the actor fights with fists; the swap stays after the run).
- Completion: the actor's stance reads the wanted value.

### `prop.equip` / `prop.unequip`
- Fields: `ref` / `recordId`, `count` (default 1).
- `recordId: "@outfit"` takes off (unequip) or puts back (equip) everything the
  actor wears; `"@hands"` does the same for weapon/shield/torch. The stash is
  actor-local and saved. Run cleanup puts it back, unless the unequip step set
  `keepAfterRun: true` (undressing for bed): then the outfit stays off after
  that run ends, until a later run's `prop.equip @outfit` dresses the actor.
  Any other run's cleanup, a schedule departure, combat, or waking with no
  active run puts a kept outfit back.
- Execution: global inventory bridge (`Managers/PropManager_Global.lua`) creates
  or moves the item, local equips it. Sequence equip requests and confirmations
  carry the live run/action generation; a late confirmation after cancel or Wait
  cannot re-equip the prop. Existing actor items are not removed by cleanup.
- Completion: correlated equip acknowledgment (`PropManager_EquipConfirm` lane).
- `equip` is replayable setup; `unequip` is cleanup.

### `speak`
- Fields: `snippet` (snippet ID across Greetings/SmallTalk/GenericRumors/
  Goodbyes/UniqueSnippets), optional `chunk`, optional `line` (exact line ID or
  1-based index within the chunk). `pool` speech is not supported in v1 and is
  rejected at compile time.
- `chance` (percent, above 0 and below 100) plays the line on that share of
  dispatches; a failed roll (made by the manager before the line is resolved)
  completes the step at once without a line. Valid on a top-level speak, a
  composite child speak and a `speak` cue. Inside a `repeat` loop it rolls per
  pass.
- `line` makes the step fully deterministic: it bypasses requirement and
  cooldown filtering. Without `line`, one condition-matching line is picked per
  dispatch (cooldown-aware, sharing the ambient line-cooldown pool; a dispatch
  preempted before playback still consumes that cooldown).
- Audience focus: unless `focus: false`, an active speak step publishes a focus
  record; seated NPCs within `focusRadius` (default 1500) turn toward the
  speaker using the conversation rotation caps (stools free, chairs/benches
  capped). Listeners do not need to be run participants; latecomers are
  affected as soon as they sit. The focus is cleared when the step ends.
- Reaction speech (`reaction.lines` or an outcome's `lines`) may opt into the
  session cooldown scope with `cooldown: "session"`. Such a pick ignores the
  ambient global line-repeat cooldown entirely (it is neither read nor
  stamped, and existing ambient entries are never cleared): the local
  per-listener session gate (`audience:<runId>:<speakerNpcId>`, one playback
  per listener per session) already bounds repetition, so a new
  performance/run can react again while ordinary dialogue keeps its normal
  cooldown behavior. Without the option, reaction picks share the ambient
  cooldown like any other speak.
- Execution: the manager resolves the line before dispatch (global
  `SequenceSpeakResolver` + `LibraryQuery` + `LineResolver`) and the actor-local
  handler plays it through `PC_PlayVoiceLine` tagged `source = "sequence"` with
  `runId`/`roleId`/`actionId`/`dispatchGeneration` provenance. It does **not**
  create or reuse a `ConversationManager` session or heartbeat.
- Completion: fire-and-forget playback with a duration deadline; the step
  deadline is clamped to at least `duration + 2 s` so a long line is never
  killed mid-playback. `PC_ConversationLineFinished` stays conversation-owned.

### Reactions and listener overrides

- A step with `reaction` publishes audience behaviour: listeners within
  `focusRadius` get an outcome (`kind`, `anim`, `mask`, `duration`) and
  optionally a line (`reaction.lines` / per-outcome `lines`). Reaction lines
  fire after the prompt (prompt length + per-listener stagger).
- `reaction.speakerResponse` - the speaker's own reply, played only when a
  listener was **actually assigned a line** (never on a proximity count) and
  timed one listener-line-length + `delay` after that reaction. Shape:
  `{ "snippet", "chunk", "line"?, "delay"?, "anim"?, "mask"? }`.
- `reaction.listenerMinListenSeconds` - amen gate: a listener only answers when
  its *stable* claim time (`attend.since` for a gathering attendee, else the
  seat-claim time) is at least this many seconds old. Default `0` keeps the old
  behaviour. Late arrivals and walkers-out are skipped, and a skipped listener
  consumes the focus session (no re-evaluation until it expires).
- Reaction lines may set `pick: "cycle"`: every listener of one focus session
  then shares a single rotation bag per (snippet, chunk), so a room speaks
  distinct lines instead of each listener rotating privately. The internal
  `cycleKey` override the coordinator injects is **not** authorable.
- Outcomes may be silent: set `"say": false` on an outcome (or on its `lines`
  spec) to gesture without a voice line. Use the `outcomes` array to mix spoken
  and silent variants with `weight`s.
- `reaction.listenerActivity` - the animation override slot. Authored shape:
  `{ "animation", "mask"?, "duration"?, "loops"?, "overrideKey"? }`. Runtime
  override rows set through `Managers/ListenerActivity.lua`
  (global section `PC_ListenerActivity`) win over it, resolved by listener
  npcId first, then by `overrideKey`. Rows carry an optional owner `runId`
  (cleared at run teardown) and always expire (default 300 s), so a stale
  override cannot outlive its writer. This is the hook other systems (dancing,
  instruments, games) use to retarget the crowd without touching scenes.
- Casting gates for resolved roles (`definitions.roles.<id>.resolve`):
  `chance` (0..1, **one roll per casting attempt**, not per candidate),
  `cooldownGameHours` + `cooldownKey` (game-time per-NPC cooldown, stamped when
  the cast is committed; `cooldownKey` is required so unrelated roles do not
  share a fallback key), and `sameCell` (only cast actors in the anchor's own
  cell - required for roles that must physically reach it, e.g. the visitor
  of an intermission `visit`).

## Global coordinator actions

### `target.resolve`
- Resolves and optionally reserves a target/slot before first use. Usually
  implicit; explicit steps allow early reservation or failure policy.
- Completion: synchronous resolve; failure is an unresolved selector.

### `object.disable`
- Fields: `role` (the actor taking the object), `target` (`targetId.pose` after
  the walk consumed a keyed target's `next`, so the same object is meant),
  `hold`: `"run"` (default, restored when the run ends) or `"routine"` (kept
  across a cycling routine's runs, restored when the routine ends).
- Execution: global only, because `object.enabled` is a global-script setter.
  `Sequences/SequenceHeldAssets.lua` writes a durable per-actor record into the
  saved `PC_SequenceLedger` section before disabling the object. Run end
  (finish or cancel) restores `"run"` objects; routine end (block change,
  cancel, chain death, non-cycling finish) restores `"routine"` objects. A
  record whose owner has no run and no routine hold (a load that outlived the
  set) is restored by the 5 s reconcile, which also retries an object whose
  cell was not loaded.
- Completion: synchronous. Failure is an unresolved target or object
  (`object_target_unresolved`, `object_unresolved`) through the step's
  `onFailure`.
- Pairs with `prop.attach` (`hold: "routine"`) to show the object in the
  actor's hands: the bard instrument intro `bard_set_intro_instrument`.

### `object.enable` / `object.restock`
- Fields: `role`, `target` (the same `targetId.pose` the `object.disable` used).
  `object.restock` also takes `hours` (default 24).
- Both read the run's cached target only (never a fresh resolve) and act only on
  an object this run holds through `object.disable`; anything else fails with
  `object_not_held` or `object_target_unresolved` through `onFailure`. The
  scheduler advances by array order, so a jump after one is a `barrier` with
  `next`.
- `object.enable` puts the object back now (a browsed ware set back on its
  shelf, a no-sale) and drops the hold.
- `object.restock` marks it sold: the hold becomes a `restock:<objectId>` entry
  in `PC_SequenceLedger` (object id, record id, normalized cell identity,
  `restockAt` game time) and the object stays disabled after the run.
  `SequenceManager.restockWares` re-enables due entries on load, on player cell
  entry and when the game hour turns, never in the player's current cell. A
  reference that left its cell, went into an inventory, changed record, or is
  missing while its cell is the player's (loaded) is dropped; one whose cell is
  not in memory waits. The ledger is save-bound, so a new game starts empty.
  Disabled objects never enter a keyed browse queue (the queue rechecks
  `enabled` on its cached cell snapshot).
- Shop use: `store_browse_buy` disables a placed ware while the buyer holds it
  (browse stops and the chosen ware), enables it at the put-back, and restocks
  a bought one; `store_request_handoff` does the same for a ware the merchant
  fetched from a shelf. Only the fitted `stock_<key>` model lists are targeted;
  container fallbacks never disable anything.

### `barrier`
- Blocks the scheduling cursor until `waitFor` step ids satisfy `quorum`
  (absent/`"all"` = every step, a number = count, or `{count=}` / `{percent=}`).
  `timeout` (default 30 s) applies `onTimeout`: `abort` (default), `skip`, or a
  step id to branch to. Once satisfied (or skipped) it continues at its `next`
  when set, else the following step.
- Coordinator step: it never occupies an actor slot, so it gates the global
  step order while role actions run concurrently. Participant failure inside a
  group scene drops that role's in-flight action through its own `onFailure`
  policy; the leader is not aborted while quorum holds.

### Inventory policy

**Design principle: sequence payments are cosmetic.** Coins, goods and other
"payments" are authored with prop animations (`prop.attach` of
`meshes/ProceduralChatter/pc_gold_prop.nif` etc.) - never with
`inventory.transfer`. Authoring real inventory transactions in a sequence is a
violation of the current design principles; keep `inventoryPolicy` at its
default (`disabled`) for shipped content.

All `inventory.*` steps obey the definition's `inventoryPolicy`:

- `disabled` (default) - the step completes as a no-op; no mutation, no ledger
  token. Use this for aesthetic-only scenes (the default for shipped content).
- `simulation` - execute for real; a transfer from a source that has none mints
  the item, and a source with a partial stack is refused before any mutation.
- `strict` - like simulation but a source with fewer items than requested fails
  with `inventory_insufficient` before any mutation.

Harness/test definitions that must exercise the ledger set the policy
explicitly (`"inventoryPolicy": "simulation"` or `"strict"`). Cancelling a run
while a verification is pending leaves that token `pending` (the manager only
verifies live runs); it is not re-applied - expect it in `sequence_ledger`
triage.

### `inventory.grant`
- Fields: `recordId` or `pool`, `count` (default 1), `to` (role; default the
  acting role), `commit` (default true for grants). `pool` picks from the
  definition's `itemPools` and persists the pick per run/step.
- Executes in the global VM with an at-most-once ledger token
  (`PC_SequenceLedger`): `pending` is written before the engine mutation and
  `committed` after a count verification on a later frame. Verification failure
  parks the token as `commit_unknown` (never retried automatically).
- Park cadence: verification runs on a 0.5 s deadline and parks after two
  mismatched attempts (`commit_unknown`), so a stuck commit fails the step in
  roughly a second.
- Known skew (no duplicate, possible spurious failure): a save landing between
  the ledger `pending` write and the run-store `pendingInventory` persist can
  make the reloaded run re-attempt the step; `apply` then fails
  `inventory_commit_pending` against the already-applied mutation. The effect
  never repeats; resolve the token or restart the step.
- Completion: mutation verified.

### `inventory.remove`
- Fields: `recordId` or `pool`, `count`, `from` (role; default the acting role).
- Source validation (`inventory_insufficient`); same ledger contract and
  two-phase verification as grants.

### `inventory.transfer`
- Fields: `recordId` or `pool`, `count`, `from`, `to`.
- `strict`: source must hold the count (split/move). `simulation`: when the
  source lacks the item, the destination receives a synthetically created item.
  Same at-most-once ledger contract and two-phase verification.

### `branch`
- `type: "weighted"`: branches carry `weight`; one is rolled per dispatch.
  A branch with `seatFit` is only in the roll when the named seated fitted
  step has a variant for the table its role sat at when the run was admitted
  (`run.seatSurfaces`), under the seat lerp and under every entry spine
  offset of the step's `spineOffsets` set for that body; none open fails the
  step.
- `type: "condition"`: branches carry an optional `condition` object in the
  `Conversation/Requirements` vocabulary (race, gender, class, faction, region,
  location, weather, time, quest, `target.*`, `initiator.*`, blacklist; use
  `class: "guard"` for guards);
  the first match wins and a branch without `condition` is the default. No
  match and no default fails the step (`condition_choose_no_match`).
- Completion: immediate; the chosen `next` is persisted in `run.choices` and
  reused on re-visit, so loops and reloads never re-roll or re-evaluate.

### `release`
- Releases slot/object reservations, held actor actions, and VFX claims for the
  named role/target scope. Run completion runs an implicit full release.
