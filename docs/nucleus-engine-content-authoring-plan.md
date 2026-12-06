# Nucleus engine content authoring plan

Status: active.

## Invariant

Agents and people build a project's models, materials, and environments
through the same command surface they use to edit it, and judge the results
with measurements as well as images. Every authoring operation in this plan is
a declared command of the
[projects and editor plan](nucleus-engine-projects-and-editor-plan.md), so the
editor, the `nucleus` CLI, the MCP server, and the agent skill all expose it.

- **Content is source.** Procedural models, placement rules, and art direction
  are text in the project, cooked deterministically and reloaded live. Assets
  produced by generative models are committed or pinned with their provenance;
  cooking never calls a model.
- **Every judgment has a number.** Captures come with metrics, checks report
  findings against entities, and comparisons are scored, so an agent converges
  on measurements rather than guesses.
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

Commands answer spatial questions (raycasts, what occupies a point or volume,
free space, the supporting surface below a point) and place entities by rule:
scatter by density over a surface, avoid collisions, snap to grids and walls,
and align to surface normals, all seeded so a placement reproduces exactly.

Gate: a scatter rule fills a room's floor at the requested density with no
overlaps, reproduces identically for its seed, and every placed entity rests
on its support surface.

## Phase 4 — Check scenes

`nucleus check` reports findings against entities: objects floating above or
sunk into their supports, interpenetration, implausible real-world scale,
missing collision, lights that saturate exposure, emissive surfaces without
their lights, and assets over the project's budgets. Projects add checks as
addon contributions.

Gate: each check fires on a seeded defect in a fixture scene and stays silent
on the clean scene.

## Phase 5 — Compare variants

A variant set declares alternatives for a prefab, a material, or a scene region
as overrides. `nucleus variants render` captures every variant from the same
views and composes a contact sheet with their metrics; choosing a variant
applies its overrides as a command group, which the editor's agent changes
panel reviews like any other.

Gate: a variant set of three materials renders a contact sheet with per-variant
metrics, and choosing one applies exactly its overrides.

## Phase 6 — Tag meaning and art direction

Entities and assets carry labels and tags, and every length is in metres. An
optional `art-direction.json` declares palettes, lighting and exposure targets,
texel densities, and density budgets per region. Checks and metrics read it, so
"too saturated for this district" is a finding with a number.

Gate: a capture that violates a declared palette or exposure target is reported
against the art direction entry it breaks.
