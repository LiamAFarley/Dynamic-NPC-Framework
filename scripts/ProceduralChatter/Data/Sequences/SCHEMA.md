# Sequences Schema (v1)

## Location

`scripts/ProceduralChatter/Data/Sequences/*.json`

## Purpose

Sequences are reusable, data-authored action graphs. An activity entry or a
schedule block references a sequence by ID; a global coordinator owns the run and
dispatches one correlated action at a time to each participating actor. Sequences
do not replace behavior profiles, furniture profiles, or the legacy activity
`sequence` array.

## Merge behavior and versioning

- Files are scanned from the VFS and merged additively as a flat map of
  `definitionId -> definition`, first sorted by path, last writer wins on the
  same definition ID across files. Report duplicate IDs.
- Each definition carries `"schemaVersion": 1`. A compiler rejects definitions
  with a major version it does not implement and excludes only those
  definitions.
- Within `schemaVersion` 1, unknown keys are ignored with a load warning
  (forward compatibility). Unknown **action types**, unknown role/target/step
  references, duplicate step IDs, and statically unbounded cycles are errors:
  the definition is rejected and excluded from the runtime library, and the
  loader logs the definition and offending action/target ID. Other definitions
  in the same file and other files still load.
- Reserved definition ID prefixes: `test_` and `diagnostic_`. They are for development.

## Top-level shape

```json
{
  "fishing_at_dock": {
    "schemaVersion": 1,
    "description": "Approach a fishing spot, sit, fish, and take a catch.",
    "roles": { "fisher": { "required": true } },
    "targets": { "dock": { "selector": { "type": ["Activator", "Static"] }, "reserve": true } },
    "inventoryPolicy": "disabled",
    "allowConversation": false,
    "recovery": { "onReload": "resume", "onParticipantMissing": "suspend" },
    "steps": []
  }
}
```

## Definition fields

| Field | Type | Required | Description |
|---|---|---|---|
| `schemaVersion` | integer | Yes | Schema major version. Currently `1`. |
| `description` | string | No | Authoring note; unused at runtime. |
| `roles` | object | Yes | `roleId -> role spec`, at least one. |
| `targets` | object | No | `targetId -> target spec`. Steps may also reference only roles. |
| `props` | object | No | `propRef -> prop spec` used by `prop.attach`/`prop.clear`; resolved before the shared `ActivityPropLibrary` pools. |
| `itemPools` | object | No | `poolId -> { "records": [...], "weights": [...] }` for inventory actions; resolved before any shared pool registry. |
| `steps` | array | Yes | Non-empty action graph; see Control flow. A `{ "template": "<name>" }` entry is replaced at compile time by the named step template's chain, once per row. |
| `stepTemplates` | object | No | `{ "<name>": { "branch"?, "rows": [ { "key", "weight"?, ... } ], "steps": [...] } }`. Each row repeats `steps` with `{key}` (the row key) and `{row.<field>}` replaced in every string; a string that is only `{row.<field>}` takes the field's value as it is (a number list). Other tokens (`{ratio}`, `{fit}`, `{edge}`) are left for their own fields. A row with `weight` adds `{ weight, next: <its first step id> }` to the weighted `branch` step, so one row adds one variant (the tavern order's vessels); a template `consumes` (a kinds array) rides on each of those branches. A row's `omit` (step id suffixes, `["counter_drink"]` for `{key}_counter_drink`) leaves those steps out of its copy, for a variant with no clips for them. Each template is placed exactly once. A template may carry `"stepsFrom": "<definition>.<template>"` instead of `steps`: it takes that definition's template chain and keeps its own `rows`, so one authored chain serves several definitions (the shop payment and ware choice, owned by `store_browse_buy`, are used by `store_request_handoff` with payer and payee swapped by row). `SequenceLibrary` fills the steps from the raw source before compiling; a chain that is itself a `stepsFrom` is not followed. Roles, anchors and whole cue arrays may come from row fields. |
| `inventoryPolicy` | string | No | `"disabled"` (default), `"simulation"` or `"strict"`. When disabled, inventory actions complete as no-ops with no ledger token, so scenes stay aesthetic-only. Real item movement is opt-in per definition. |
| `posture` | string | No | `"stand"` (default) or `"both"`. A `"stand"` definition refuses an actor that holds a seat (`actor_seated`) unless the start spec carries `standUp` or a seated track layer. A `"both"` definition runs whichever posture the actor is in: a seated actor's ambient seat is adopted (no seat claim) and its steps dispatch on the seated lane, a standing actor runs the same steps standing, or is given the seated form by its start: the chooser claims a reachable free seat (Chooser/Reach) and the seat lane walks the actor there and sits it before the first step. The definition itself never sits an actor or claims a seat; seating stays with the sitting system, and cleanup leaves the seat to it. A `"both"` definition may hold only in-place actions: `moveTo`, `pose`, `wander` and `stance` steps, and `parallel`/`group` steps without `seatedSafe: true`, are compile errors. The old `seated` flag is a compile error. Never author a `_seated`/`_standing` pair; author one `"both"` form. A definition id must not equal an activity id, because `perform` resolves both namespaces. |
| `allowConversation` | boolean | No | When true, chatter admission treats participants as conversable (`NPCState.canConverse`, `ConversationManager.canStartConversation`), and an active conversation pauses both the manager step deadline and the local action timeout so the step finishes after the session ends. The sequence intent stays queued; the conversation branch simply outranks it locally. |
| `recovery` | object | No | `{ "onReload": "resume"｜"cancel", "onParticipantMissing": "suspend"｜"cancel"｜"dropParticipant" }`. Defaults `resume` / `suspend`. `dropParticipant` removes an unloaded participant on resume, skips their remaining steps (counted as satisfied for barriers), and cancels the run if no participants remain. |
| `priority` | number | No | Admission priority (default 0). Starting a run on an NPC who is already in a run is refused unless the new definition's priority is **strictly higher**, in which case the existing run is canceled with `preempted_by_priority`. Priority never lets a resolved role cast a busy actor (see `interruptsSolo`). The effective priority is the definition value raised by the highest step-level `priority`. |
| `protectSolo` | boolean | No | Exclude this solo activity from recruitment by `interruptsSolo`. Priority and mandatory preemption still apply. |
| `interruptsSolo` | boolean | No | `true` lets this definition take an actor out of solo ambient chores: a resolved role may cast an actor whose every run is a one-participant `source=activity` run, and starting the run cancels those runs with `interrupted_solo`, whatever their priority. A run with two or more participants or from another source is never interrupted. Only shop sales (`store_browse_buy`) and the publican drink order (`tavern_round_have_drink`) carry it; toasts, rounds and bard tips cast free actors only. |
| `unaware` | boolean | No | `true` holds every participant blind to those around them for the run (a Blind magnitude of 300, released at finish or cancel and re-held after a reload). The engine then gives the actor no head-tracking target, so head and torso keep to the clip. For scenes that put props down on a surface: with the player setting "smooth movement" on, half the head-tracking turn is added to the torso and swings the hands away from the placed props. Cost: the actor witnesses no crime while the run lasts. |
| `tableForm` | string | No | The id of this definition's table version. When the activity lane offers this definition to a sitter whose seat claim carries `tableTop` (a table ahead of the seat) and the named form has a `fitVariants` variant for that table, the entry plays the named form instead; otherwise, and for every sitter without a table, this definition plays unchanged. The target must be another `posture: "both"` definition with `fitVariants` and no `tableForm` of its own. Several generic definitions may name one form. The form stays a distinct activity (it is also pooled on its own); the field only decides which of the two a sitter at a table is given. |
| `avoidSurface` | boolean | No | `true` refuses the definition to a sitter whose seat claim carries `tableTop` (a table ahead of the seat): the inverse of a `fitVariants` surface requirement, for clips that toss or flip something forward and clip into a table. The refusal is made in the activity draw after the `tableForm` swap, so a sitter at a table whose form fits plays the form and one whose form does not fit is offered nothing. Standing actors and sitters with no table ahead are unaffected. A table farther than the table animations reach does not refuse: the claim's `tableEdge` (skeleton units) past the farthest edge any seated `probe: "top"` variant is authored for, plus `edgeTolerance`, counts as no table (`SequenceEntryFit.farthestTableEdge`, derived from the loaded definitions; 34 today). A table with no baked edge refuses. |
| `needsTable` | boolean | No | `true` plays the seated form only at a seat whose table takes everything the definition sets down later (every seated `probe: "top"` step, its `placement` included): a served plate has nowhere to go without one. The first steps of an order ask nothing of the seat, so this is said here. Without the field such a definition takes any seat, those with a fitting table first (`SequenceEntryFit.laterTableChains`). |
| `tags` | string[] | No | The task families the definition belongs to (`desk`, `gear`, `training`, `food`, `drink`, `alchemy`, `kitchen`, `coins`, `wares`, `cleaning`, `smithing`, `worship`, `sewing`, `mine`, `shopping`, `knife`, `enchanting`). The `urges` activity policy scores an option higher when it shares a tag with the task the NPC started last (`ChooserConfig.TAG_BONUS`). A non-empty list of names; a pool entry's own `tags` replace the definition's. Idle gestures carry none. |
| `filler` | boolean | No | `true` marks an idle gesture (`idle_solo.json`). The `urges` activity policy gives it no pose bonus, and starting it leaves the NPC's last task tags in place. |
| `pose` | string | No | `"lean"` declares a lean form: the definition can be played leaning on a counter, through its lean steps (`lean` on `animate`) behind a `form` branch's `lean` case. A standing NPC is offered it at a free lean spot in reach (Managers/LeanGlobal); a run that finishes with its NPC still leaning hands the lean back as the NPC's own, and it rests in the hold. |
| `consumes` | object | No | `{ "role": "<role>", "kinds"?: ["meal"｜"snack"｜"drink", ...], "servedBy"?: "<role>", "exterior"?: bool, "shares"?: { "<kind>": 0..1 } }`: the role that eats or drinks in a run. Per meal window (breakfast 5-11, lunch 11-16, dinner 16-22, late 22-5, `Data/Config/ConsumptionConfig.lua`) an actor has one full `meal` where the window allows meals (lunch, dinner) and one `snack` where it allows snacks (breakfast, lunch, dinner); a snack never uses up the meal. Under the chooser's urges policy a snack meets only `UrgeConfig.consumeShare.snack` of hunger, so it ranks below a full meal and is the fallback. `shares` says the same for one definition: the publican's drinks meet 0.4 of thirst, and such a scene is not held back for having just been done (`Chooser/Recent`), only by what is left of the urge. An actor drinks only in windows flagged `drinks` in the same config (not breakfast), with no cooldown or repeat limit. `exterior: true` allows the definition in an exterior cell; without it admission and the activity draw refuse it there (`consumption_exterior`). `kinds` gate and stamp the whole definition; a weighted branch may instead carry `"consumes": [kinds]` for the same role, open only while those kinds are open and stamped when rolled (the publican order: food, drink, or a meal with a tankard). Activity runs are gated (the draw refuses a paced definition and admission refuses one whose consuming branches are all closed, `consumption_paced`); every run stamps. The record is the save-bound `PC_NPCCooldowns` row `<npc>:roleCooldown:consume:<kind>` (`Sequences/SequenceConsumption.lua`). `servedBy` marks consumption a server role brings: an activity pool holding such an entry makes the venue served, and there self-served definitions (no `servedBy`) are not drawn, so all eating and drinking at a tavern with a publican order goes through the publican. A helmet that covers the face comes off before the role's first step (`Local/BareHead.lua`). |
| `visit` | object | No | `{ "definition", "host", "visitor", "target", "slot", "step" }`, all required. Marks an intermission definition (a schedule `routinePolicy.intermission`) whose `visitor` role is cast and walked to the `host` role's `target.slot` during the cycle before it, so the visitor is already there when the intermission starts. `definition` is the single-role walk definition that declares only the visitor role and the same target; `step` is the first step of both definitions, a `moveTo` for the visitor to `target.slot`, which the handed-over run skips. `target` must be bound to the host role. An intermission without `visit` is cast in the ordinary way at its turn. `routinePolicy.role` names the performer and must be the same role id as `host`. (`Managers/SequenceManager.lua` `prepareAudienceWalk`; checked by `Sequences/SequenceCompiler.lua`.) |
| `excludeBeast` | boolean | No | `true` keeps beast-race NPCs (race record `isBeast`) out of every role: the activity draw refuses them (`beast_excluded`) and takes another entry, and role casting passes them over. For clips with no beast-skeleton version (Daily Chores blocks beasts from the jewel check, parchment and the anvil). |
| `returnPolicy` | string | No | Post-run teardown for participants that **have a native position in the current cell**: `"native"` (default) walks them back to that position before the package restore, `"origin"` walks them back to where they were before the run. Origin capture uses the seat `entryAnchor` when the actor was stood up for the scene — never the seat pose. |
| `teardown` | string \| object | No | How a schedule `perform` of this sequence ends at its segment/block end. `"quick"` cancels the run at the boundary; `"delayed"` lets it finish its current act inside the block. `{ "from": "<top-level step id>" }` declares the **teardown phase**: the steps from `from` to the end close the scene (lerp out of a bath or seat, walk to the dresser and dress, sheathe a sword, stand and unequip a rod) and are the only steps that run once the block is over. It implies `"delayed"`. At the block end, or when a Wait lands within the incoming block's smooth window (`graceDuration`, else the schedule default) after it, the run drops its current act and plays the phase live while the track holds the next block; when the run finishes, the next segment starts at once (no return walk, no wander). Past the window the phase is wrapped: each role is placed on the last `pose`/`moveTo` point of the phase and the run finishes normally, so its cleanup (outfit, hands, props) happens there; the next segment is then placed. Without a phase a Wait-ended run cancels in place. The object may also (or only) hold `sections`: `[ { "from": <step>, "through": <step>, "to": <step> } ]`, top-level ids with `from` ≤ `through` < `to`. A run whose current step lies in a section winds down to it (`SequenceManager.windDown`: a seat eviction, a live schedule departure): it jumps to `to` and plays on to the end, seat kept, then the caller stands the NPC and sends it on. A meal's eating steps through to its put-away, one section per dish branch. Sections alone set no track mode. |
| `visitorPolicy` | string | No | Post-run teardown for participants **without** a native position in the cell: `"wander"` (default) restores a fresh wander in place (no walk), `"origin"` walks them back to where they were before the run. |
| `cleanupEquipment` | string[] | No | Record IDs to unequip when the run finishes or is canceled, including at a schedule block boundary. Everything a `prop.equip` step puts on is taken off without being listed, unless an earlier step of the definition took that record off (then it is the actor's own). |

An `animate` step may use `"animation": "$routine"` to read the animation group
from the schedule block's `routinePolicy.animation`. A missing group fails that
step; the same reusable definition can therefore serve different authored poses.

### Roles

| Field | Type | Required | Description |
|---|---|---|---|
| `required` | boolean | No | Default `true`. When false the role may be unfilled or dropped. Resolved roles are cast required first, then optional, each group by role name, so an optional role never takes the only actor a required role could use. |
| `min` | integer | No | Minimum participants for a variable-cardinality role (group scenes). |
| `max` | integer | No | Maximum participants (hard cap). |
| `exclude` | string[] | No | Policy exclusions; defaults already exclude companions, hostile, service actors; this adds authored exclusions. |
| `resolve` | object | No | How a role not named at start is cast: `recordId`, `service`, `offersAny` (actors offering one of these services, e.g. `Barter`), `class` (a class id or a list: only those classes), `maxDistance`, `sameCell`, `requireStanding`, `excludeService` (`true`: no service NPC; a service role or a list: not those roles), `chance`, `cooldownGameHours`. The nearest castable actor wins; `pick: "random"` draws among them all, and the activity preflight's draw is kept for the run. An actor whose profile `participate` rule refuses the definition is never cast. |

### Targets

| Field | Type | Required | Description |
|---|---|---|---|
| `selector` | object or string | Yes* | Inline selector object, or a named interaction slot set from the containing location profile (`interactionSlots`). *Not required when `binding` is present; a `binding` target's `selector`/`recordId`/`model` constraints live inside the binding block. |
| `source` | string | No | `"nativeOrigin"` uses the actor's stored native mark; `"currentPosition"` captures the actor's position and facing when the target first resolves; `"routinePose"` reads the precise pose from the schedule block's `routinePolicy.pose`, leaving its exterior anchor as a walkable approach point. |
| `profile` | string | No | Name of a keyed browse block declared by the venue profile (`browseTargets`). Enables the keyed browse queue; `keys`/`area`/`visits` on the target are fallbacks when the venue block is absent. A target with a `keys` list and no `profile`, `selector` or `binding` is a definition-only keyed browse. |
| `keys` | array | No | Keyed browse key list (definition fallback). Entries are substrings over recordId/model (leading/trailing `*` tolerated) or objects limiting `model`/`modelPrefix`/`modelContains`/`recordId`/`formId`/`type`/`scriptContains` (substring of the record's mwscript; activators, containers and doors carry one) with optional `excludeScripts` (exact script ids that never match), or bare authored points `{ "position": {x,y,z}, "yaw": n, "reservationId": "point:venue:mark" }`. Authored points without an ID use a cell-and-coordinate identity. Use the same explicit ID when separate schedule and ambient definitions share one physical mark. An object key with a `recordId` may carry `placedAt: {x,y,z}`, the authored position of one placed reference: it then matches only a reference of that record whose position is within `placedTolerance` (default 48) of it, the way a chair is keyed at a location. Every other placement of the record, and that reference once moved beyond the tolerance or missing, matches nothing (a load-order change needs a data patch). A `placedAt` key may carry `stands`: `[ { "offset": {x,y,z}, "yawOffset": radians } ]`, points in that reference's own frame (offset scaled by the reference and rotated by it; heading = its heading plus `yawOffset`); `stands` without `placedAt` are refused. Each stand is its own queue entry and claim (`<objectId>#<n>`). Any object key may carry its own `stand` (the fields of the target's, below), taken in place of the target's for the objects it matches: one definition then works at pieces of different shape (the forges of `smithing.json`). `shore_fishing` keeps the fishing catalog this way: one key per placement whose edge passed the offline water check, each stand the ledge entry start on that dock, pier, canal or bridge piece. |
| `keysFrom` | string | No | `"<definition>.<target>"`: this target uses that definition's `keys` list (filled when the library loads), so one catalog serves several definitions. Exclusive with `keys`; `area`, `visits`, `reserve` and `required` stay this target's own. |
| `kinds` | array | No | `[ { "kind": name, "keysFrom": "<definition>.<target>" } ]` (or `"keys"` of its own): one queue over several catalogs, filled when the library loads. Each pick carries the kind of the first key it matched, in catalog order, for a `target` choose. Replaces `keys` and `keysFrom`. |
| `forSale` | object | No | Keys targets only. `{ "by": role, "minOwned": n }` limits the queue to what that merchant's barter window lists: placed items the merchant owns and trades (the item's type, or an enchanted weapon, armour, clothing or book for a `MagicItems` dealer). Without `by`, every bartering NPC in the cell counts. With fewer than `minOwned` (default 1) such items, any placed item of a traded type; with no bartering NPC at all, no filter. `widen: false` (a market stall) keeps to the sellers' own items, however few, and matches nothing without a seller. A `whenTarget` gate applies the same filter. |
| `ownedBy` | string | No | Keys targets only. A role: only objects placed as that actor's property (a stall holder's own containers). |
| `order` | string | No | Keys targets only. `"stroll"`: instead of a shuffle, each queued visit is drawn from the three nearest remaining to the one before it (the first, to the walker), passing over objects within 96 units of one already picked while others remain. |
| `area` | object | No | Browse search area. `{ "radius": n, "zBand": n }` is horizontal distance from the **merchant** participant (fallback: the acting anchor) with a vertical band so an upstairs floor never matches; `{ "min": {x,y,z}, "max": {x,y,z} }` is an absolute box; `position` overrides the radius center. |
| `visits` | object | No | Browse queue size: `{ "min": n, "max": n }` distinct objects, shuffled and truncated. The scene loops `repeat { count: max }` and the loop ends when the queue is exhausted (the next `moveTo` fails and `onFailure: skip` ends the step). |
| `stand` | object | No | Keys targets only. Stand point in each matched object's own frame instead of next to its centre: `{ "offset": {x,y,z}, "yawOffset": radians, "lerpSeconds": n }` (offset scaled and rotated by the object; heading = the object's heading plus `yawOffset`). `reach` steps back from that point against the heading by so many units, whatever the object's scale: `offset` then names the edge of the work on the mesh (a forge's mouth) and the clip's arm's length stays the same at a small one. The `moveTo` walks to the nearest reachable point to it and faces the object; a following `pose` on `<target>.pose` squares up to that exact point and heading at the floor height the walk ended on. Two checks refuse the walk before it starts (the `moveTo` fails, so `onFailure` decides): `rise: { min, max }`, the object's height above the reachable standing point (`stand_height`: an object on a shelf or table), and `maxShift`, the furthest the reachable standing point may lie from the stand point (`stand_blocked`: that side is cluttered, and squaring up would teleport into it). Used where a clip expects a set side, such as a chest's latch side (`pick_chest_lock`). |
| `required` | boolean | No | Keys targets only. `true` makes the target a preflight requirement (the activity is not drawn, and the census only pools the chore, where a matching object exists) even when every step that reaches it may be skipped, as with walks inside a `repeat` group. Without it, only targets of steps that abort the run count. A `required` definition-keyed target also gates the activity draw: an actor whose cell has no matching object is never offered the activity (`Chooser/Gates` target gate, `TargetResolver.keyedTargetPresent`, cached per cell). |
| `reserve` | boolean | No | Fixed authored points and object targets reserve by default; set `false` only for shared decor. Keyed browse targets remain shared unless `reserve: true`; then each selected point or object is claimed until the run ends. A `routinePose` target uses `routinePolicy.reservationId` or the authored cell-and-coordinate identity. A `currentPosition` target with `reserve: true` requires the schedule block's `routinePolicy.reservationId`. Claims are rechecked after reload. |
| `reservationId` | string | No | Shared physical mark identity for a fixed point or `routinePose` target. Use the same ID across definitions that reach the same seat or standing position. |
| `binding` | string or object | No | Semantic binding reference. A string names a binding declared by the containing location profile's `bindings` block; an object is an inline binding spec (`owner`, `purpose`, `mode`, `fallback`, `selector`/`recordId`/`model`, optional `area`/`yaw`/`yawTolerance`/`slot`). A binding selects one exact physical placement: the first resolution records the exact baked row and every later resolution (including after reload) re-selects that same slot. A binding reference is a compile error when unknown or malformed; a `hard` binding whose placement is unavailable follows its explicit `fallback` (`live`, `ordinary_assignment`, `fail_step`, `door`) with a loud log. **Sequence targets must use `purpose: "seat"` or `"bed"`** — those are the only placements the sequence lane can establish today (P10-1 adds the rest); any other purpose is a compile error. |
| `slots` | object | No | Definition-local slot overrides; takes precedence over profile slots. |

Selector object (Phase 2 scope: explicit IDs, exact model, tags, distance,
availability):

| Field | Type | Description |
|---|---|---|
| `type` | string[] | Object type allowlist (`"Static"`, `"Activator"`, `"Container"`, `"Door"`, `"Miscellaneous"`). |
| `recordId` | string or string[] | Exact record IDs (lowercase ESM3 IDs). |
| `model` | string or string[] | Exact model path. |
| `modelPrefix` | string or string[] | Case-insensitive model path prefix match (e.g. `"meshes/f/furn_com_rm_bookshelf"` selects every bookshelf variant regardless of record id). |
| `modelContains` | string or string[] | Case-insensitive model path substring match. |
| `keys` | array | Keyed browse key list (see target table). Broad by design: a substring key intentionally matches many objects; exact selectors stay available above. |
| `formId` / `formIds` | string or string[] | Specific placed objects, each as `<plugin>:0x<its number in that plugin>`, e.g. `Morrowind.esm:0x50f61`. Never the engine's own id: that carries the load order. |
| `tag` / `tags` | string or string[] | Authored tags from the location profile slot set. |
| `maxDistance` | number | Search radius around the run anchor, in game units. |
| `formId` | string ｜ string[] | Exact placed object, `<plugin>:0x<number>` (e.g. `"Morrowind.esm:0x50f61"`); use when several objects share one record id. |
| `evict` | boolean | Seat targets only: claim the seat even if a general (ambient) sitter holds it — the sitter stands and the reservation is reassigned. Never evicts another sequence-owned seat. |

Slots available on a resolved target:

| Slot | Use |
|---|---|
| `approach` | Navmesh-reachable point used by `moveTo`. |
| `pose` | Precise staged transform used by `pose` after arrival. |
| `anchor` | Non-object point (counter, stage mark) when no interaction object exists. |
| `next` | Keyed browse queue: the queue entry consumed by the current dispatch. A repeated step references `targetId.next`; each dispatch advances one distinct object. Author at most one `next` consumer per loop iteration. Only `next` advances: a later `targetId.approach` or `targetId.pose` returns to the entry `next` last consumed (walk back to the same shelf). |

Keyed browse entries resolved to an object carry `standNear = true` and the
object centre as the facing target: `moveTo` samples a navmeshed standing point
next to the object (closest to the actor) and turns to face it on arrival; the
object centre is never a walk destination. Bare authored points ask for a
navmesh snap + path validation instead.

Slot fields: `offset` (`{x,y,z}` or `[x,y,z]`), `yaw` (number) or
`yawFromObject` (boolean), `posture` (`"stand"`｜`"sit"` for a real furniture
seat; legacy `"seated"` is a free seated pose), `lerpSeconds`,
`animation` (optional pose animation), `capacity`.

Live-selector targets may add `sides`: an array of slot sets (same slot names as
`slots`, which stays authored as the first side). The resolver picks the nearest
matching object, then uses the side whose `approach` (else `pose`) point lies
nearest the anchor actor, so a counter is worked from its more accessible face.

Persist only selectors, authored slot IDs, and plain numeric positions. Never
persist object handles or `vector3` userdata.

### Props

Definition-local prop specs mirror the existing `ActivityPropLibrary` pool
shape:

```json
"props": {
  "fishing_rod": { "backend": "vfx", "kind": "meshList",
    "mesh": "meshes/w/w_iron_longsword.nif", "bone": "Weapon Bone", "loop": true },
  "coin_purse": { "backend": "vfx", "kind": "meshList",
    "mesh": "meshes/m/gold_001.nif", "bone": "Weapon Bone", "loop": true }
}
```

Fields: `backend` (`"vfx"` in v1; `"inventory"` reserved), `kind`
(`"meshList"`｜`"ingredientModel"`), `mesh` or `meshes`, `bone`, `loop`,
`vfxId`. `prop.attach`/`prop.clear` resolve `ref` from these specs first, then
from the shared `ActivityPropLibrary` pools.

On OpenMW 0.52, a VFX prop can set `transform` for its default mesh fit or
`meshTransforms` for fits keyed by VFS mesh path. The selected mesh's
entry takes precedence over `transform`. Each fit accepts `translation`
`[x, y, z]` in game units, `rotation` `[x, y, z]` in degrees around the
positive axes applied X, then Y, then Z, and a positive uniform `scale`.
Omitted components use zero translation, zero rotation, or unit scale.

An authored fit defaults to `autoTransform: false` so the engine uses the fit
directly in the attachment frame. Set `autoTransform: true` inside a fit to
apply it on top of the engine's automatic placement. Props without a fit use
the engine's normal attachment options. Persisted attachments from an aligned
pool store the selected mesh and effective fit for restore.

A bone prop inherits its actor's rendered scale: the object scale, and for an
NPC the race weight along the actor's X and Y and the race height along Z. A
mesh-selecting prop (`pickMeshOnce` or `meshFromTarget`) can set
`fixedScale: true` to divide its fit by the object scale only, or
`worldScale: { "basis": [x, y, z] }` to show the mesh at its own world size:
the whole actor scale, race included, is undone along actor axes, and a mesh
taken from a placed target is shown at that object's own scale. `basis` is the
attachment bone's rotation in actor space (same angle convention as `rotation`)
while the prop is held; the compensation is exact at that hand orientation.
`keep` (optional, e.g. `["x"]`) lists actor axes left at the actor's scale:
the axis a two-hand hold spans, so a wider actor's hands stay on the thing's
sides.

## Steps

Every step is one action. The default flow is linear: completion advances to the
next element of `steps`.

```json
{ "id": "sit", "role": "fisher", "action": "pose", "target": "chair.pose",
  "posture": "sit", "lerpSeconds": 1.2, "timeout": 8 }
```

Common step fields:

| Field | Type | Required | Description |
|---|---|---|---|
| `id` | string | Yes | Unique within the definition. Referenced by barriers and `next`. |
| `action` | string | Yes | Action type from `ACTIONS.md`. Unknown types reject the definition. |
| `role` | string | Conditionally | Required for actor-local actions and role-scoped global actions. Absent for coordinator-only actions (`barrier`, `release`, `inventory.grant` to a pool). |
| `target` | string | No | `targetId` or `targetId.slot`. Defaults to `targetId.approach` for `moveTo` and `targetId.pose` for `pose`. |
| `timeout` | number | No | Seconds before the failure policy applies. Action defaults in `ACTIONS.md`. |
| `onFailure` | string | No | `"abort"` (default), `"skip"`, `"retry"`, or a step ID to branch to. |
| `maxRetries` | integer | No | Default `0`. Only honored with `onFailure: "retry"`. |
| `backoff` | number | No | Seconds before a retry dispatch. Default `0` (immediate). |
| `next` | string | No | Explicit next step ID; overrides array order. |
| `replayable` | boolean | No | On save reload, `false` cancels a run interrupted during this local action; otherwise the current local action is re-dispatched. Cell suspension retains a matching existing dispatch instead of replaying it. |
| `priority` | number | No | Raises the run's admission priority while this step exists in the definition (see definition `priority`). |
| `commit` | boolean | No | Marks an irreversible global side effect (inventory). Compiler warns when `commit` appears under `retry`. |
| `repeat` | object | No | `{ "count": n }`, `{ "duration": seconds }`, or `{ "until": "scheduleBlockEnd" }`. `{ "count": n, "countMax": m }` draws the number of passes from n to m once, when the loop starts, and keeps it with the run. All bounds are compile-time validated. |
| `choose` | object | No | Branch selection, see below. |
| `meet` | object | No | `moveTo` with `anchor` only: `{ "spacing": n, "blocked": "walk"｜"stay" }` ends the walk at the exact aligned-exchange spacing, `spacing` (default 24) times the sum of the two actors' body reach scales (`ScalePolicy.bodyReachScale`), on the line to the partner and facing it; the last stretch is walked (WalkLerp) through the pose bridge. A walker in a clear line within 96 units steps straight there; otherwise it walks to the stand-off first. `blocked: "stay"` leaves a walker whose line is blocked (a counter between the pair) where it is and completes, so the partner's own `meet` step can come round instead. |
| `across` | `true` | No | `moveTo` with `anchor` only, without `meet` or `distance`: ends exactly on the place across the bar from the anchor's seat (the seat's baked `serveAt`), facing them; nearer or further by what the two bodies reach against size 1 (`ScalePolicy.bodyReachScale`), as far as the floor goes. Fails with `no_place_across` when the seat has no such place and with `destination_unreachable` when no way leads there. |
| `heightRatio` | object | No | `animate`, `moveTo` and non-sit `pose`: `{ "partner": "<role>", "values"?: [80, 90, 100, 110, 125] }` fills `{ratio}` in the step's animation names with the value nearest 100 x partner effective height / own effective height (race height for the sex times object scale; the lower value on a tie). Each actor of a pair takes its own (`Sequences/SequenceHeightRatio.lua`, resolved at dispatch). `{ratio}` without `heightRatio` is a compile error. |
| `seatOverlay` | object | No | Sit `pose` only, with `animation` and `mask` (the seated hold). `{ "bands": { "fitStep", "groups": { "<fit>": "<hold>" } } }`: `fitStep` names a top-level step with a seated `fitVariants` (probe `top`); at a table the hold is the group mapped to the fit that step picks under the entry the sitter takes, on from the start of the entry walk. Without a table or a fit the step's own hold stays. The overlay never limits which entry clip the seat plays. |
| `propBones` | object | No | `animate` only: `{ "<prop ref>": "<bone>" }` mounts those props on other bones for this step's `prop.attach` cues (the same mesh on another slot, for an actor whose hands already hold something, or an eating clip re-slotted under a meal). A persisted cue keeps the override through a reload. Each ref must be a definition prop. |
| `baseLayer` | string | No | `animate` only. `"keep"`: the step's unmasked loop becomes the actor's base layer; the step completes once it plays, later masked steps play over it and never claim it, and the next dispatch replays it after a reload (`run.baseLayers`). `"clear"`: the step plays its own clip, then ends the base layer. The base layer also ends with the actor's sequence work (run end, cancel, hostility). |
| `rootTrackScale` | string | No | `animate` with a `rootTrack` only: `"body"` scales the track's `x`/`y` by the actor's race weight times scale, for a track authored in skeleton units (the fishing ledge entry and exit). |
| `standAt` | string | No | `animate` only, not with `fitVariants`: `"<target>.<slot>"`. Before the clip the actor walks to 24 short of that point, then walk-lerps onto it facing the point's yaw, and the clip (and its `rootTrack`) starts there. Nothing is measured; a missing slot fails the payload (`stand_at:`). The fishing chain stands at its spot's ledge entry this way. |
| `seatLean` | string | No | `animate` only (seated, with `fitVariants`): `"in"` leans the sitter into the fixed seat lean before the clip, `"with"` with it from the same frame (a clip that opens with the lean coming in under what it carries: the served set-downs), `"out"` back upright after it, `"around"` both. Plays only when the picked variant is leaned (`variantGrid.leanSpots` or a variant's `lean: true`); see `ACTIONS.md` `animate`. |
| `lean` | boolean or object | Conditionally | `seatLean` action (required): `true` leans the seated actor into the fixed seat lean, `false` back upright; a sitter already in that posture, or at a seat height without the lean, finishes at once. `animate` step: `true`, `{ "upright": true }`, `{ "work": "<suffix>" }` or `{ "pieces": [...] }` (with or without `upright`; suffixes and `{ "loop": <suffix>, "loops": n, "loopsMax": m }`, a plain piece first and last) makes it a lean task played from the role's counter lean (see ACTIONS.md `animate`); it needs its own `fitVariants.variants` with an even `fit` 52-82 each and no `standAt` or `seatLean`. A definition whose role has lean steps declares `pose: "lean"`. |
| `animationChoices` | array | No | `animate` only: `[ { "animation": "<group>", "propMeshes"?: { "<prop ref>": "<mesh>" } } ]`. One entry is drawn per dispatch and replaces `animation`; its `propMeshes` set the mesh of that step's attach cues for those refs (either fish of a catch). Keep `animation` authored as the first choice. |
| `anchor` | string | No | `moveTo` only: role to approach live instead of a `target`; the handler travels toward that participant's current position and stops within `distance` (default: the conversation walking-arrival distance, 200). `moveTo` needs `target`, `anchor` or `return`, never two of them. |
| `onMeet` | boolean | No | `orient` with `toward` only: hold until that participant's anchored `moveTo` `meet` begins its last stretch onto the meeting point (or ends without one), then turn onto that point over the stretch's seconds so the pair land face to face together. Give it a `timeout` covering the partner's walk. |
| `return` | boolean | No | `moveTo` only: walk back to the actor's own return anchor. Anchors come from ownership, not the live position at run start: authored profile / native home first, then the declared arrival slot, then a read-only idle-bake assignment, then the captured pre-activity position. With none of those the step is skipped (`return_anchor_missing`) and run teardown restores the actor's normal wander package in place. The stored point is navmesh-snapped and path-validated locally; unreachable returns recover to the nearest reachable point before failing. Cannot be combined with `target`/`anchor`. |
| `restore` | boolean | No | `orient` only: turn back to the facing the actor had when the run started (`{"action": "orient", "restore": true}`). Yaws are captured with the return anchors. |
| `animation` | string | No | `moveTo` and `pose`: animation group played as a masked overlay while the action runs (`moveTo` cancels it on arrival). Combined with `mask`, the overlay plays at Scripted priority so the lower body keeps walking. |
| `distance` | number | No | `moveTo` anchor ring radius in units (default 140); `wander` roam radius around the step's start in units (default 200, must be > 0). |
| `seconds` | number | Conditionally | `wait` and `wander`: duration in simulation seconds. `wander` requires `seconds > 0`. |
| `secondsMax` | number | No | `wait` only: the wait lasts a random time from `seconds` to `secondsMax`, rolled at dispatch (a browse dwell). |
| `chance` | number | No | `speak` only (step or composite child), percent above 0 and below 100: the line is played on that share of dispatches; otherwise the step completes at once in silence. A `speak` cue takes the same field. For "sometimes" remarks and per-pass remarks in a `repeat` loop, where a `branch` would not re-roll. |
| `hours` | number | No | `object.restock` only: game hours until the sold object is re-enabled (default 24). |
| `cues` | object[] | No | `animate` only: timed presentation cues `{ "at": seconds, "action": "prop.attach"|"prop.clear"|"sound"|"speak"|"orient"|"vfx", ... }`, sorted by `at`. Optional `atKey` takes the time from that text key of the played group instead (see ACTIONS.md). `speak` takes the same `snippet`/`chunk`/`line` fields as a speak step and plays the resolved line over the animation; `orient` takes `toward` (role) or `yaw` and turns the actor in place; `vfx` takes `static` (record id) or `model`, optional `bone`, `particle`, and a `file` sound played with it, and plays a one-shot effect. `sound` and `vfx` accept `every` (seconds) to repeat until the action ends; `sound`, `vfx` and `speak` accept `chance` (percent) to fire only on some occasions. Cue props/sounds are cleared when the action ends and never gate completion or inventory. Any cue takes `lastPass: true` to fire only on the final pass of the step's counted `repeat` (always on a step without one; never under a timed or `until` repeat): a bite repeated 1-3 times moves the food on a stage once, at its last bite. On a lean step with `pieces`, `piece` names the piece whose clip the cue's `atKey` is read from. |
| `hold` | string | No | `prop.attach`: `"routine"` keeps the prop across a cycling routine's runs. `object.disable`: `"run"` (default) or `"routine"`, the scope that restores the disabled object. `pose` with `posture: "sit"` and a `target`: `"routine"` keeps the seat after the run ends and is released with the routine. |
| `skipWhenSeatHeld` | boolean | No | `true` skips the step for a role whose actor already sits, by its own choice, in the seat the definition's first sit `pose` step targets (a profile slot-set `selector`). Such an actor is admitted seated, is not stood up, and that `pose` step takes the seat over in place (no walk, no re-entry), keeping its `hold`. Mark the steps that only bring the actor to the seat (`moveTo`, a standing grab). They are also skipped when the routine starts late (past its smooth window): the role is put in the seat at once. |
| `clearStep` | string | No | `prop.clear` only: id of the `prop.attach` step whose held prop this step removes. Held props persist across steps and are restored after a reload. |
| `steps` | object[] | No | `parallel`/`group` only: non-empty child steps. Children inherit the composite role, may only use actor-local actions, and nest up to depth 3. `parallel` runs them together (talk while animating, walk while speaking); `group` runs them in order (several animations under one line). |
| `waitFor` | string[] | No | Step IDs this step's internal barrier waits for. Only `barrier` currently reads it; other actions ignore it. |

### Control flow

- `next` selects an explicit successor. Without `next`, the next array element
  runs; the last step ends the run.
- `onFailure` as a step ID branches on failure; `abort` ends the run and cleans
  up; `skip` continues as if completed.
- `choose` resolves one branch once and persists the choice:

```json
{ "id": "pick_seat", "action": "branch",
  "choose": { "type": "weighted",
    "branches": [ { "weight": 3, "next": "sit_bench" }, { "weight": 1, "next": "sit_ledge" } ] } }
```

A weighted branch may carry `"whenTarget": "<target id>"` naming a keyed browse target. The branch is open only
while that target would give the step's role (or, for a step without a role, any participant) a placement: a queue
the run already built must have entries left; otherwise the target's keys, area (centred on the merchant role when
the run has one), `enabled` state and claims apply, exactly as the walk would resolve it. The roll is over the open
branches; none open takes the step's `onFailure` (`weighted_choose_no_open_branch`). Use it to pick among the wares
actually on the shelves instead of walking to a kind that is absent.

A weighted branch may carry `"seatFit": "<step id>"` naming a fitted step with its own seated `fitVariants`
(`probe: "top"`, no `sameAs`). The branch is open only when that step has a variant for the table ahead of the seat
its role held at admission (`run.seatSurfaces`, read from the `assignedSeat` claim's `tableTop` / `tableEdge` and
seated root, in the actor's skeleton units, before any step stands the actor up); the roll is over the open
branches, and a step with none open fails (`weighted_choose_no_open_branch`). The return entry is chosen in the
actor's own VM after the roll, so a step with `spineOffsets` is open only when it has a variant under the seat lerp
(offset 0) and under every entry offset that overlay set lists for the actor's body, each subtracted from the table
height as the seated settle does (`SurfaceFit.fitsEveryEntry`). Heights and edges past the grid have no variant.

Weighted choices accept `"noRepeat": true`: in a cycling schedule routine the
branch taken last cycle is excluded from the next roll (remembered per step ID in
`run.branchMemory`, carried between cycles like `speakBags`). It is ignored when
there is only one branch.

Target branches use `"type": "target"` with `"target"` naming a `kinds` target: the first branch whose `kind`
is that of the object the queue is on wins (a branch without a `kind` is the default). The shop visits use one
after each walk to a ware, so the hold, clips and lines follow what was picked up:

```json
{ "id": "sort1", "action": "branch",
  "choose": { "type": "target", "target": "look",
    "branches": [ { "kind": "books", "next": "peek1_reach_books" }, { "next": "choose" } ] } }
```

Posture branches use `"type": "posture"` and need a `role`: each branch names
`"posture": "sit"`, `"stand"` or `"lean"` (a branch without one is the default), decided by
that role's seat (the seat a `"both"` run adopted, or a live seat claim); a role confirmed in its counter lean
takes a `"lean"` branch when there is one and the standing one otherwise. One
`"both"` definition can then play seated and standing clips:

```json
{ "id": "pick_posture", "role": "smoker", "action": "branch",
  "choose": { "type": "posture",
    "branches": [ { "posture": "sit", "next": "pipe" }, { "next": "pick_standing" } ] } }
```

Form branches use `"type": "form"` and need a `role`: each branch names `"form": "seated"`, `"lean"`,
`"standing"` or `"bar"`, at most once, and a branch without one (the last, optional) is the default. `"bar"` is taken
by a role that sits at a bar with room for somebody behind it (its seat has a `serveAt` place): it keeps its stool and
is served there, by a `moveTo` with `across`. A served order (`consumes`) without a `bar` case is refused for such a
sitter (`served_at_bar`). A case may carry
`excludeService` (`true`, a service role or a list of them): an actor with that role never takes that form (the
tankard on the counter is not a vendor chore). The case is fixed when
the run is admitted, from the form the start chose for that role (the chooser for the activity's own NPC, a
reserved seat for another role whose chain sits back down, the seat a seated role already has), and is never
read again; a role with no chosen form takes `"standing"`. Put the form branch before any step that moves a role
to its held seat or sits it back down, so that a standing chain never meets a sit-back step. A role whose chain
can reach a `seat: "held"` pose step must have a seat at admission (its own, kept by the stand-up, or one
reserved for it from the furniture bake), or the start is refused (`seat_required`). A `posture` branch still
reads the role's live posture at the step:

```json
{ "id": "tankard_pick_form", "role": "asker", "action": "branch",
  "choose": { "type": "form",
    "branches": [ { "form": "seated", "next": "tankard_walk_back" }, { "next": "tankard_handoff_done" } ] } }
```

Condition branches use `"type": "condition"` with a `condition` object in the
same vocabulary as dialogue requirements (`race`, `raceSexPairs`, `gender`,
`class`, `faction`, `region`, `location`, `weather`, `time`, `quest`,
`target.*`, `initiator.*`, `blacklist`, and `beast`: `true`/`false` against the actor's race record `isBeast`). Guard actors are matched with
`class: "guard"` (`guard` is not a `Requirements` key; guard gating lives at
snippet selection). Branches are evaluated in
order and the first match wins; a branch without a `condition` is the default.
Unknown condition keys warn at compile time; a run with no matching branch and
no default fails the step. The resolved branch is persisted in the run, so
loops and reloads never re-evaluate or re-roll it (weighted choices too).
- `repeat` with `until: "scheduleBlockEnd"` is valid only for schedule-routine
  runs; other contexts are rejected at start. The loop ends when the block
  does: a definition with a `teardown` phase then jumps to it. Optional
  `endBeforeMinutes` (game minutes) ends the loop that long before the block end
  instead; prefer a teardown phase, which keeps the block's full length.
- `barrier`:

```json
{ "id": "both_ready", "action": "barrier", "waitFor": ["buyer_pose", "merchant_pose"],
  "quorum": "all", "timeout": 30, "onTimeout": "abort" }
```

`quorum` is `"all"`, a count, `{ "count": n }`, or `{ "percent": n }`. Barriers
gate the scheduler until the quorum of `waitFor` steps is complete; `timeout`
applies `onTimeout` (`"abort"` default, `"skip"`, or a step id). A satisfied
barrier (or one skipped on timeout) continues at its `next` when it has one,
else at the following array element, so branch paths can end in a barrier
that joins them back.
- Random choices are resolved once by the coordinator and persisted so reload
  does not reroll.

## Recovery

- `onReload: "resume"` revalidates cached targets and reservations and
  re-dispatches the current step without replaying consumed commit effects;
  `"cancel"` ends the run at the next load/reload.
- `onParticipantMissing: "suspend"` keeps the run alive awaiting the
  participant; `"cancel"` ends the run. `"dropParticipant"` (group scenes)
  removes the unloaded participant, clears their intents/seat bookkeeping, and
  lets the remaining roles finish; their unexecuted steps count as satisfied for
  barriers. If no participants remain loaded the run cancels with
  `all_participants_dropped`.

## Inventory policy

Inventory actions execute in the global coordinator with an at-most-once ledger
(`PC_SequenceLedger`); mutations are applied and then verified on a later frame.
A `commit_unknown` token is never retried automatically.

- `"disabled"` (default): the step completes as a no-op (cursor advances,
  `run.completed` is set) with no mutation and no ledger token. Shipped scenes
  stay aesthetic-only; real item movement is opt-in.
- `"simulation"`: grants and transfer destinations create configured
  items at the commit point when the source lacks them.
- `"strict"`: removals/transfer sources require the count to exist and are
  removed (or split) first.
- Notes: the item pool pick is persisted per run/step once chosen, but a failed
  `apply` can re-roll after a reload; repeating an inventory step re-hits the
  committed token and does not grant again. `inventory.transfer` without a
  `to` role self-transfers and parks `commit_unknown`. The `commit` field is
  accepted for compatibility but the ledger always engages.
- Both policies use the at-most-once commit ledger. `commit_unknown` tokens are retained 3 in-game days and can
  be resolved manually in debug builds.

## Validation rules (compile time)

0. Execution model: one in-flight action per role. The scheduler walks the
   step list in order; a local step dispatches as soon as its role is free, so
   different roles overlap. A step for a busy role waits. Barriers gate the
   scheduler until their `waitFor` quorum is complete, and `release` waits for
   in-flight actions before finishing. Finished steps are never re-run on
   loops or `next` jumps.
1. `schemaVersion` is a supported major; `roles` non-empty; `steps` non-empty.
2. Step IDs unique; every `next` / `onFailure` branch / `waitFor` reference and
   every `choose` destination exists.
3. Every `role` and `target` reference resolves; a `targetId.slot` must exist in
   definition-local slots when the target defines them. Slots supplied by a
   named profile slot set (string selector) are verified at resolve time, not
   compile time. A target `binding` must be a declared profile binding name or
   a well-formed inline binding spec (purpose/mode/fallback enums plus an
   identity source); an unknown binding name rejects the definition.
   **Sequence targets only establish `seat` and `bed` placements today**
   (`SequenceTargetResolver` records the exact baked row for those kinds).
   `target`/`arrival`/`gathering`/`idle` purposes are valid for other lanes and
   consumers but have no sequence-run establishment producer yet (Phase 10
   P10-1), so a sequence target citing one is a compile error rather than a
   runtime `binding_unavailable`. `yawTolerance` defaults to `0.15` when the
   binding authors `yaw` without a tolerance; it only affects candidate
   ranking, never durability.
4. Only known action types; required action fields present.
5. `repeat` bounds are finite or `scheduleBlockEnd` in a routine context; the
   graph has no statically unbounded cycle; no step is unreachable.
6. `timeout`/`maxRetries`/`backoff` are non-negative numbers; `onFailure:
   "retry"` requires `maxRetries >= 1`.
7. `commit` actions under `retry` are rejected; irreversible actions inside
   loops warn.
8. Broad model-pattern selectors (prefix/suffix wildcards) warn; Phase 2
   selectors are exact only.
9. Unknown keys warn (ignored); malformed shapes are errors.

Errors reject the definition only. Warnings never reject.

## Examples

- `fishing_at_dock.json`
- `store_browse_buy.json`
- `dummy_drill.json`
- `sermon.json`
- `test_sequence_smoke.json` (reserved `test_` prefix)
- `test_sequence_seat.json`, `test_sequence_speak.json`, `test_sequence_condition.json`
- `test_sequence_inventory.json`, `test_sequence_duo.json`, `test_sequence_trade.json`

## Templates

Minimal single-actor program (pose then hold then release):

```json
{
  "my_scene": {
    "schemaVersion": 1,
    "roles": { "actor": { "required": true } },
    "targets": {
      "spot": {
        "selector": { "recordId": "ex_marker", "maxDistance": 2048 },
        "slots": { "pose": { "offset": { "x": 0, "y": 0, "z": 0 }, "yawFromObject": true } }
      }
    },
    "steps": [
      { "id": "travel", "role": "actor", "action": "moveTo", "target": "spot.pose", "timeout": 60 },
      { "id": "stand", "role": "actor", "action": "pose", "target": "spot.pose", "posture": "stand" },
      { "id": "wait", "role": "actor", "action": "wait", "seconds": 5, "timeout": 10 },
      { "id": "leave", "role": "actor", "action": "pose", "target": "spot.pose", "timeout": 5 },
      { "id": "done", "action": "release", "timeout": 5 }
    ]
  }
}
```

Two-actor exchange (concurrent approach, quorum barrier, strict transfer, pinned line):

```json
{
  "my_exchange": {
    "schemaVersion": 1,
    "inventoryPolicy": "strict",
    "roles": { "seller": { "required": true }, "buyer": { "required": true } },
    "steps": [
      { "id": "seller_greet", "role": "seller", "action": "speak", "snippet": "Greeting_Gen_01", "line": 1, "timeout": 20 },
      { "id": "buyer_wait", "role": "buyer", "action": "wait", "seconds": 3, "timeout": 8 },
      { "id": "meet", "action": "barrier", "waitFor": ["seller_greet", "buyer_wait"], "timeout": 20 },
      { "id": "pay", "role": "seller", "action": "inventory.transfer", "recordId": "gold_001", "count": 5, "from": "seller", "to": "buyer", "timeout": 5 },
      { "id": "done", "action": "release", "timeout": 5 }
    ]
  }
}
```

Seated scene (`posture: "sit"` claims real furniture; a `stand` step releases it):

```json
{
  "my_seated_scene": {
    "schemaVersion": 1,
    "roles": { "actor": { "required": true } },
    "targets": {
      "seat": {
        "selector": { "type": ["Activator", "Static"], "recordId": "furn_stool_01", "maxDistance": 2048 },
        "slots": { "pose": { "posture": "sit" } }
      }
    },
    "steps": [
      { "id": "sit", "role": "actor", "action": "pose", "target": "seat.pose", "posture": "sit", "timeout": 60 },
      { "id": "drink", "role": "actor", "action": "animate", "animation": "drnk1", "timeout": 15 },
      { "id": "stand", "role": "actor", "action": "pose", "target": "seat.pose", "posture": "stand", "timeout": 15 },
      { "id": "done", "action": "release", "timeout": 5 }
    ]
  }
}
```


## Keyed browse loop (venue-declared)

The venue profile declares the key list, area and visit range; the definition
stays generic and loops once per visit. Deeper explanation above under Targets.

```json
{
  "my_shop_scene": {
    "schemaVersion": 1,
    "roles": { "buyer": { "required": true } },
    "targets": {
      "browse": { "profile": "shopBrowse", "reserve": false }
    },
    "steps": [
      {
        "id": "browse", "role": "buyer", "action": "group",
        "repeat": { "count": 6 }, "timeout": 60, "onFailure": "skip",
        "steps": [
          { "id": "walk", "action": "moveTo", "target": "browse.next", "timeout": 45 },
          { "id": "look", "action": "parallel", "timeout": 12, "steps": [
            { "action": "speak", "snippet": "Browse_Mutter", "chunk": "Mutter", "pick": "cycle" },
            { "action": "animate", "animation": "ArmsAkimbo", "mask": 14, "duration": 1.8, "keepPlaying": true }
          ] }
        ]
      },
      { "id": "done", "action": "release", "timeout": 5 }
    ]
  }
}
```

Venue profile:

```json
{
  "locations": {
    "my_shop": {
      "match": { "cells": [ "My Shop" ] },
      "browseTargets": {
        "shopBrowse": {
          "keys": [ "bask", "shelf", "crate", "barrel" ],
          "area": { "radius": 1400, "zBand": 160 },
          "visits": { "min": 2, "max": 4 }
        }
      }
    }
  }
}
```
