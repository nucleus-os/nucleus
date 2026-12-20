# Incremental scene rendering

Status: active. Phase 1 runs on the existing executor. Phase 2 follows
the executor move. Preserve the [render contracts](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation). Implement the four phases in order within
[render concurrency](render-concurrency-and-presentation-pipeline-plan.md)
Phases 2, 4, 4 and 6 respectively. Freeze the Phase 1 measurements of
that plan before changing the execution path.

## Invariant

Preserve the locality of a mutation through GPU execution. The scene owner
publishes facts once. The renderer retains the derived information needed
to draw them. Every presentation target accounts for its own progress.
Charge work to changed inputs, affected dependencies, newly visible content
and destination repair. Record the reason whenever work spreads further.

The shell compiles its own NucleusUI content. The compositor sees the
committed surface, its metadata and its synchronization obligations. Share
algorithms across these processes. Each owns its scene, resources, scheduling
and caches. Keep shell roles, authorization and display policy outside the
compiler. [Display composition](../desktop/compositor/display-composition-plan.md)
selects which results can reach the display without drawing.

Apply the [single-threaded Web checks](../platforms/web/web-platform-qualification.md#shared-rendering-changes)
when changing the shared compiler or frame plan.
In [portable preparation](../platforms/web/nucleus-web-platform-plan.md#phase-2--prove-portable-frame-preparation)
exercise an output with fresh destination storage at every opportunity.
Keep logical damage separate from destination reconstruction. Compare
full repaint and retained intermediate costs. Drop an opportunity, resize
and lose a device between revisions. Check that no plan samples discarded
contents or advances the output ledger on failed submission.

## Phase 1 — Compile immutable revisions incrementally

Keep four distinct responsibilities within the existing owners.

| Representation | Owner and update |
| --- | --- |
| Views and application state | UI actor mutates retained objects and publishes one transaction |
| Visual revision | Scene owner publishes stable identities, local drawing, property relationships, ordering and changed roots |
| Compiled scene | Renderer updates persistent indices, dependency edges, ordered drawing ranges and reusable preparation |
| Frame execution graph | Scheduler selects work for one target, sample and destination. Device owner binds physical resources |

The [UI layer publication plan](../frameworks/ui/incremental-ui-layer-publication-plan.md)
measures the cost of producing and accepting the transaction. Share
the render-model checks and report compilation costs separately.

Build the compiled scene first on the existing executor. Move it with
render ownership in render concurrency Phase 3. Keep native handles out
of pure compilation. Use the existing transaction lowering and semantic
values. The compiled scene is derived state that can be rebuilt from a
revision. It has no independent authority to mutate a view or layer.

Keep the revision independent of its transport. For the
[shared-memory handoff](../platforms/web/web-render-concurrency-plan.md#phase-2--transfer-immutable-revisions),
verify a reader can retain the same immutable pages without serializing
the scene. Keep the compiler's mutable indices local to the renderer.
Swift Sendable checking alone cannot establish safe cross-thread access
in a Wasm runtime or transfer ownership between independent memories.

Store transforms and scroll spaces, clips, and effect groups independently.
Refer to shared properties from local geometry. Retain child order in
chunked drawing ranges. Index bounds in the owning coordinate space so
moving a container leaves its descendants' local records intact. Use small
ordered ranges directly where an index costs more. Track reverse references
from images, text, materials and output-dependent properties to consumers.
Keep device-specific residency separate from reusable geometry.

Carry insertions, removals, moves, resource changes and property edits
through supersession. A delta names its base. If the renderer skipped
revisions, merge changes since its base or rebuild the affected roots from
the complete revision. Preserve old coverage until each target has advanced.
Bound storage for old indices and reclaim it under the snapshot credits.

**Phase 1 complete.** The [replay and scaling checks](render-benchmarking.md#incremental-scene-compilation)
compare the [persistent compiler](../../frameworks/rendering/Sources/FramePlanning/CompiledScene.swift)
with fresh plans. Each leaf edit or group translation
updates one record at both scene sizes. The native and browser paths
share compilation. Full emission and damage comparison still visit the
scene. Phase 2 uses the retained local bounds and order to select work.
The compiler holds the [publication lease](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
for its baseline. Return the lease when replacing or discarding the index.
Prepared readers share that credit. Submitted GPU uses retire separately.

### Example — Moving a toggle thumb

Consider one step of a switch animation in a long settings list. Only
the thumb moves. Its shape, the track color and the surrounding labels
stay fixed. This example follows the target design across phases.

1. **Publish.** With [independent visuals](visual-primitives-and-materials-plan.md#phase-1--retain-independently-changing-visuals),
   the control keeps stable identities for the track and thumb. Publish
   the new thumb position with the revision it changed from. An older
   reader still sees the previous position and shares the same geometry.
2. **Compile.** In Phase 1, update the thumb's transform and affected
   bounds in the spatial index. Reuse the track's drawing commands and
   shaped labels. If the compiler missed a revision, recover the intervening
   changes before using its cached bounds.
3. **Find damage.** In [Phase 2](#phase-2--derive-visible-work-and-sparse-damage),
   include the old and new thumb footprints, antialiased edges and shadow.
   The old position exposes part of the track. Replay the retained track
   there even though the control issued no new track commands. A later
   backdrop that samples those pixels can expand the affected area.
4. **Draw and present.** Repair the acquired buffer from its own history.
   A fresh buffer may need a full draw even for this small edit. A second
   output that missed the previous frame still needs its accumulated damage.
   Follow the [frame through presentation and retirement](render-concurrency-and-presentation-pipeline-plan.md#overlapping-frames).

Compare the result with a full redraw at the same animation time. Check
the exposed track for a stale thumb or shadow and verify that adding
unrelated rows causes no extra label shaping or track recording.

## Phase 2 — Derive visible work and sparse damage

Start from the [mixed-refresh and rejected composition cases](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases).
Today [frame planning](../../frameworks/rendering/Sources/FramePlanning/FramePlan.swift)
projects the compiled records into a complete operation stream before
culling occluded operations. The [frame driver](../../backends/skia/Sources/Renderer/render/FrameDriver.swift)
still resolves resources before computing damage and clips composition
to one bounding rectangle. The [color pass](../../backends/skia/Sources/Renderer/render/FinalPass.swift)
draws the entire target. Use the per-buffer history in wlroots
`types/wlr_damage_ring.c` and the clipped draws in `render/vulkan/pass.c`
as references for preserving sparse changes through the last write.

Replace the per-frame union of layer snapshot keys with a per-target record
of changed coverage. Project both old and new footprints, including clips,
antialiasing and filter outsets. For reorderings revisit overlapping ranges
whose relative order changed. Query newly exposed content after motion.
Keep visibility conservative under partial opacity, rounded edges, masks,
destination reads and unknown coverage.

Propagate changes forward through effect dependencies in drawing order.
Walk required samples backward from the destination to find contributors,
including covered content read by a backdrop. A backdrop reads precisely
the prefix before its position. Include the sampling halo even outside the
damaged destination. Continue through dependent backdrops. An unknown
sampling footprint expands to the complete affected group.

Select required producers before resolving their physical resources.
Distinguish visibility, actual sampling, acquire waits and outstanding
client obligations. Skipping an occluded draw cannot discard a release,
capture use, animation completion or required feedback outcome.

Track three histories independently.

- Scene damage accumulates from each target's acknowledged revision.
- Cached images and tiles record the content they actually contain.
- Each acquired destination needs repair from its own last valid contents.
  Unknown contents, incompatible format or missing history require full
  initialization. A rejected offer cannot advance displayed state.

When a plane covers part of a composed image, record what the underlying
target actually contains. Moving or removing the plane can expose pixels
that have changed since the target was last drawn. Repair them even if the
latest scene delta is empty. Invalidate history on renderer replacement.

Carry bounded, disjoint regions across each boundary.

1. The [Linux presenter](../../platforms/linux/window-client/Sources/WindowClientRender/WaylandBufferPresenter.swift)
   currently damages the whole buffer. Report changes since the previous
   surface commit in buffer coordinates. Repair the acquired client image
   from its own history. Repainting an older pool slot can touch unchanged
   pixels that need no compositor work.
2. Combine surface and buffer damage for SHM and DMA-BUF content. Map
   through scale, transform, viewport and output coordinates with outward
   rounding. Preserve sparse snapshot reads, uploads, producer replay and
   working-space composition. Visit only contributors needed for repair
   or a separate copy.
3. Carry destination repair through output conversion, the copy into a
   display without a GPU and capture where contents survive. The [DRM render target](../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutRenderer.swift)
   currently starts in `VK_IMAGE_LAYOUT_UNDEFINED`. Prove preservation,
   load and ownership transitions before clipping a pass. Otherwise draw
   the full target. Reconvert all affected pixels when the output profile,
   encoding, night light or other conversion inputs change.
4. Where supported, test `FB_DAMAGE_CLIPS` as a display hint, following
   wlroots `backend/drm/atomic.c`. Supply changes since the previous
   plane update in framebuffer coordinates. Omit the hint when uncertain.
   It cannot establish valid contents or replace a synchronization wait.

Compare exact scissors, tiles and broader redraw with the hybrid in
Smithay `src/backend/renderer/damage/shaper.rs`. Split separated clusters
along spatial gaps, merge nearby tile damage within overlapping clusters
and use bounds when coverage is dense. Bound CPU work and region count.
Record extra pixels, preparation time, draw count and GPU time on corner
edits, scattered glyphs, crossing strips and near-full updates. Keep
the simplest policy within measurement noise.

**Gate.** Compare with complete redraw for two opposite-corner edits, an
opaque cover revealing a changing client, overlapping translucent siblings,
nested blurs, target rotation through three buffers, lost contents, rejected
presentation and independent outputs. Verify the actual repaired pixels,
sampled resources and releases. On the sparse fixture, require unrelated
middle content to escape replay. [Measure](render-benchmarking.md#compare-display-paths)
each pass through the final write with three warm destinations. Verify
identical output with display hints disabled or ignored.

## Phase 3 — Compile the target execution graph

Build the graph inside pure frame preparation. Each operation names its
input versions, read footprints, destination writes, ordering, precision,
estimated cost and last cancellable stage. Determine content range before
acquisition. Bind the acquired target with its generation and repair
requirements before recording. Reject stale plans at the ownership boundary.

Start from required presentation and authorized copy results. Eliminate
unreachable producers, merge compatible passes and preserve blend order,
group isolation and prefix reads. Compare direct destination drawing,
regional intermediates and a persistent accumulator on the same workloads.
Use an accumulator where preservation, effects or capture require it.
Keep output conversion and capture at their contracted positions.

The GPU owner resolves leases, barriers and recording order. Alias transient
storage only across proven disjoint uses, including in-flight submissions.
Keep external producer waits, copy completion, presentation and consumer
release distinct. Preserve the single completion authority on cancellation,
allocation failure, device loss and revocation. Never wait for an application
callback during recording. Keep Graphite and native encoders behind
this boundary. Hand the same graph to [native execution Phase 2](native-render-execution-plan.md#phase-2--give-nucleus-control-of-execution)
for device binding. Keep physical barriers, shader bindings and transient
allocation out of the pure graph. Require every backend to preserve a
trace from an encoded pass to its source operations and outstanding uses.

Represent each appearance of a surface once. Preserve the
[per-output contribution record](../architecture/nucleus-runtime-architecture.md#presentation-clocks)
through culling, cache reuse and pass fusion. Share immutable content
between appearances with independent clips. Carry each source use,
visible region, transform, opacity, color, sampling constraints and
dependencies to the display owner. A direct display read can eliminate
its GPU draw. A backdrop or a copy can still require those pixels.
Derive any remaining GPU work by walking backwards from all required
results after assignment. Retain the dependencies for a rejected offer
without recording a speculative second frame. Keep KMS properties and
the plane search outside this compiler.

**Gate.** Exercise direct scanout, overlay appearing and disappearing,
composed and direct capture, HDR conversion, mixed refresh, teardown and
memory pressure. Require zero composition passes on eligible direct frames,
equivalent pixels and capture, and exactly one terminal outcome per use.
Inject candidate assignments and rejection into a fixture. Compare a
moving overlay over a changing background, a removed cover on a reused
target and a copy that omits the cover against independent full redraws.
Compare pass count, intermediate bytes, copies and GPU time with the baseline.

## Phase 4 — Bound residency and schedule useful work

Account per process and device for scene storage, glyphs, images, geometry,
tiles, target pools, snapshots, intermediates, uploads and pending retirement.
Distinguish imported references from unique allocations in session totals.
Include idle DMA-BUF imports, held restoration sources, plane framebuffers
and overlap between retiring and replacement device generations. Reuse
the limits established in display composition Phase 2. Protect mandatory
recovery and secure coverage before admitting optional plane resources.
Reserve required uses first. Prioritize visible work, then predicted exposure
from motion. Cancel obsolete prefetch after reversal. Evict reconstructible
content by cost and expected reuse before admitting speculative work.

Feed measured preparation, allocation, queue and GPU costs to the deadline
scheduler. Compare the shell, compositor and demanding independent client
under shared GPU load. Preserve independent progress without assuming one
process controls another's device queue.

**Gate.** Repeat overview, panel, output and snapshot churn under pressure.
Require bounded peaks, return to a stable idle footprint, no stale reads and
no added misses beyond the frozen allowances. Record budgets, invalidation
rules and the accepted execution strategies in the runtime architecture
and [benchmarking contract](render-benchmarking.md). Recheck later recording
experiments against the remaining work.
