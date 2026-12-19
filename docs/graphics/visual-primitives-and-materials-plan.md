# Visual primitives and materials

Status: active. [Rendering and presentation](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation) established paint production and fills owned by controls.
Use the [incremental compiler](incremental-scene-rendering-plan.md#phase-1--compile-immutable-revisions-incrementally)
for Phase 1. Complete Phase 2 after [native execution](native-render-execution-plan.md)
Phase 2. Complete Phase 3 after incremental Phase 4 and before native
execution Phase 4. Finish Phase 4 with view pixel alignment Phase 9.

## Invariant

A view owns behavior and can contribute zero or many visual elements. A
layer establishes composition semantics. The renderer chooses which elements
need raster storage. Swift and NitroUI use the same NucleusUI implementation.
Keep [imperative updates](../frameworks/ui/ui-authoring-model.md), whole-view
custom drawing and the [graphics contract](../frameworks/ui/nucleus-ui-graphics-contract.md).

Use the [Web workload](../platforms/web/web-platform-qualification.md#rendering-decision)
to check clipping, masks, blending and destination reads at the boundary
of an application-owned target. A browser material may sample only content
available to that application. Make an unavailable backdrop explicit.
Preserve richer desktop composition and verify that material selection
does not change layout, hit testing or semantic identity.

## Phase 1 — Retain independently changing visuals

The [first controls](../frameworks/ui/nucleus-ui-api-contract.md#coordinates-scale-and-drawing)
share a view backing and retain local path geometry. Slider and toggle
still emit complete recordings after invalidation. Preserve their drawing
comparisons while reducing the commands that change.

Give built-in controls stable local identities for fills, borders, rounded
shapes, paths, icons, images, glyph runs, decorations, focus rings, shadows
and masks. Keep geometry, material, placement and resource generations
independent. A switch moves its thumb without recording its track. A label
changes foreground without reshaping. A caret or focus ring changes without
replacing its owner’s drawing. Keep one layout for drawing, selection,
input methods and accessibility and one glyph resource authority.

Lower these values through the existing layer transactions. Retain complete
custom recordings from GraphicsContext. Index large recordings by local
coverage with the transform, clip and state needed to replay a range.
Preserve balanced state and destination reads. Keep complete replay for
unbounded operations. Never call a user drawing override on a render worker.

**Gate.** Compare a bar, switch, multilingual label, selection and custom
control with independent complete drawings. Count shaping, callbacks,
changed records and replayed commands. Change one icon in a dense panel
and one small region in a long recording. Verify localized work, identical
clipping, transparent edges and correct removal after reuse.

## Phase 2 — Select drawing and storage by cost

Batch compatible rectangles, glyphs, icons and images across view boundaries
when order, clip, blend and sampling permit. Preserve overlapping group
opacity by isolating the group where required. Compare direct drawing,
reused geometry, cached raster and tiled large content. Account for changes
in scale, pixel phase, effective range and image dependencies in cache keys.
Reuse an integral translation. Modify an allocation in place only with
exclusive ownership and proof that previous uses ended.

Measure the cost of recording, rasterization, preserving old pixels, sampling
and memory traffic. Bound cache creation and eviction under the device
budget. Keep small controls cheap and avoid strategy churn during motion.
Catalog Graphite pipeline shapes in its warm-up path. Describe batches
by semantic inputs so a native encoder can consume the same order and
coverage. Preserve the optimized Graphite results for the [encoder
comparison](native-render-qualification.md#controlled-comparison).
Separate first use from steady state in the measurements.

**Gate.** Compare a dense launcher, scrolling list, moving illustration and
large clipped drawing on Metal and Vulkan. Verify draw order, tile seams,
glyph coverage, group opacity and fractional transforms against the reference.
Record batches, allocations, backing copies, cold compilations, GPU duration
and peak memory. Require no per-view backing for the simple batch fixture.

## Phase 3 — Compose materials across the correct boundary

Describe tint, saturation, contrast, mask, opacity, highlight, shadow and
background filtering with explicit sample scope, precision and footprint.
Resolve appearance, emphasis, increased contrast and reduced transparency
before selecting passes. Keep product styling in the shell. Share geometric
rules for corners, focus, elevation and shadows with native controls.

Within a surface, sample the ordered local prefix. Behind a Wayland surface,
use the supported background-effect contract. The compositor validates
regions and owns cross-client sampling. Keep other clients' pixels inside
the compositor. Define an opaque, legible appearance when the capability is
absent or transparency is disabled. Preserve protection and capture policy
through intermediate images, caches and their invalidation.

Compare region-limited and multiresolution filters. Share captures only
for identical eligible source prefixes, scale, color, coverage and lifetime.
A changing foreground clock can reuse a stable background. Scrolling behind
the panel updates the sampled region without requiring a shell commit.
Discard cached results when authorization or source identity changes.

**Gate.** Exercise a translucent panel over moving content, nested materials,
stationary content outside the sampling halo, opaque mode, SDR and HDR,
capture exclusion, lock and output replacement. Verify sampled pixels
against a complete ordered composition. Require no background regeneration
for foreground-only changes and no stale protected pixels after revocation.

## Phase 4 — Qualify shared controls and expose supported capabilities

Run [pixel alignment](../frameworks/ui/view-pixel-alignment-plan.md) on
icons, numerical labels, focus rings, panel borders, masks and transitions.
Check optical weight, baseline stability and final resting edges at fractional
scales. Preserve the separate [glyph qualification](../frameworks/ui/text-glyph-weight-plan.md)
for raster tuning. Exercise motion, appearance and accessibility changes
during an interrupted transition.

Prove reusable drawing, material and presentation capabilities in a Swift
application outside the shell. Review public exposure before the frameworks
ABI baseline. Document accepted APIs and update the SDK skill and fixtures.
Keep batching, cache policy and GPU representation private. Record durable
semantics in the graphics contract and measured choices in render benchmarking.

**Gate.** Require matching behavior in a staged consumer and the native
control fixtures. Repeat with the published SDK, then through NitroUI at
its own integration milestone. Neither later check delays compositor work.
