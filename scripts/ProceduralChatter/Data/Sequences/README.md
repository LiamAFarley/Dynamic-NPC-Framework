# Scenes

`Data/Sequences/*.json` holds the scenes people play: walk there, sit, eat, sweep, trade. [SCHEMA.md](SCHEMA.md) has the fields of a scene, [ACTIONS.md](ACTIONS.md) the steps it is made of.

- Files are read in the order of their paths. Of two scenes with one name the later file's counts, with a warning in the log. A new file is seen after the game is started again.
- A mistake keeps that scene out and is named in `openmw.log`; the others load.
- Accepted but without effect so far: `replayable`, `animation` on a `pose` step, `priority` on a step.
- A target that names a slot set (`"selector": "<name>"`) needs `interactionSlots` in a location profile of the cell; a `"tag"` needs its entry in `Data/Profiles/Shared/furniture_tags.json`.
- Names that begin with `test_` or `diagnostic_` are for development.
