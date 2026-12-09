# Nucleus engine content authoring plan

Status: active.

## Invariant

Agents and people build a project's models, materials, and environments
with the same tools, and judge the results with measurements as well as
images. Every authoring operation in this plan is a `nucleus` subcommand with
JSON output or a TypeScript library the project imports, so an agent reaches
it through the tool and the project's source as a person does, and the
editor of the
[projects and editor plan](nucleus-engine-projects-and-editor-plan.md) shows
its results.

- **Content is source.** Procedural models, placement rules, and art direction
  are text in the project, cooked deterministically and reloaded live. Assets
  produced by generative models are committed or pinned with their provenance;
  cooking never calls a model.
- **Every judgment has a number.** Captures come with metrics, checks report
  findings against entities and the source elements that created them, and
  comparisons are scored, so an agent converges on measurements rather than
  guesses.
- **Generation happens in the forge.** The engine's
  [asset forge](nucleus-engine-asset-forge-plan.md) generates, validates,
  reviews, and publishes assets; projects consume only its published, pinned
  assets.

The engine's asset-import contract (engine core Phase 3) is the single
definition of what an imported asset may contain, and every producer validates
against it through `nucleus asset validate`.

## Phase 1 — Model procedurally in TypeScript

The engine's TypeScript package gains a geometry library evaluated at cook
time: profiles and curves; extrude, lathe, sweep, and loft; bevel, inset, and
subdivide; booleans; arrays and scatter over surfaces; signed-distance shapes
meshed to a tolerance; and UV projection and unwrapping. A geometry source
file is an asset whose output is a mesh with materials. Evaluation is
deterministic and cached per operation, so an edit re-evaluates only the
changed operations and their dependents, and the result reloads into running
builds and the editor viewport.

Gate: one Cutaway fixture rebuilt as a TypeScript geometry source matches its
Swift generator's parity captures; an edit to one operation re-evaluates only
its dependents and reaches the viewport without a restart.

## Phase 2 — Look development captures and metrics

`nucleus capture asset <id>` renders an asset in isolation under the project's
look-development rig: a turntable, a neutral and a game lighting setup,
wireframe, UV checker, each material channel, and a 1.8 m scale reference. Every
capture carries metrics: triangle and draw counts, texel density, overdraw,
per-pass GPU time, an exposure histogram, and, given a reference image, a
perceptual similarity score. Scene captures carry the same metrics per view.

Gate: captures and metrics of a fixed asset are reproducible across runs on
Metal and on the Linux `gpu-headless` lane, and a deliberately over-budget
asset is reported with the offending metric.

## Phase 3 — Query space and place by rule

`@nucleus-engine/placement` answers spatial questions against an engine's
physics world (raycasts, what occupies a point or volume, free space, the
supporting surface below a point) and computes placements by rule: scatter by
density over a surface, avoid collisions, snap to grids and walls, and align
to surface normals, all seeded so a placement reproduces exactly. A component
renders a placement as instances.

Gate: a scatter rule fills a room's floor at the requested density with no
overlaps, reproduces identically for its seed, and every placed entity rests
on its support surface.

## Phase 4 — Check scenes

`nucleus check` runs the project headless and reports findings against
entities and the source elements that created them: objects floating above or
sunk into their supports, interpenetration, implausible real-world scale,
missing collision, lights that saturate exposure, emissive surfaces without
their lights, and assets over the project's budgets. Projects and addons add
checks as TypeScript functions that the run calls with each engine.

Gate: each check fires on a seeded defect in a fixture project and stays
silent on the clean project.

## Phase 5 — Compare variants

A variant set is a TypeScript module that exports named alternatives of one
material, model, or component, the name of the selected one, and the views to
capture them from. `nucleus variants render` runs the project headless once
per alternative, with that alternative selected for the run, and composes a
contact sheet of the captures with their metrics; choosing one rewrites the
module's selected name, a source change reviewed like any other.

Gate: a variant set of three materials renders a contact sheet with
per-variant metrics, and choosing one changes only the module's selected
name.

## Phase 6 — Tag meaning and art direction

Engine objects and assets carry labels and tags, and every length is in
metres. An
optional `art-direction.json` declares palettes, lighting and exposure targets,
texel densities, and density budgets per region. Checks and metrics read it, so
"too saturated for this district" is a finding with a number.

Gate: a capture that violates a declared palette or exposure target is reported
against the art direction entry it breaks.
