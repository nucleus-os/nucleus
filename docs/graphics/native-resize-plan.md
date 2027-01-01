# Native resize plan

Status: active. Phases 1–4 and 6–8 landed. Phase 5 is under review
after [display checks with text reflow](../frameworks/ui/native-layout-qualification.md#display-checks-after-text-reflow).
Keep NitroUI platform Phase 2 pending.

## Invariant

Changing a window's size must produce the same text, pixels and
interaction regions as opening it at that size. Pay for changed placements,
line breaks and visible pixels. Keep a drawing when its inputs still hold.
The latest requested size and edit must survive coalescing, rejection and
interruption.

The [table measurements](../frameworks/ui/native-layout-qualification.md#resizing-the-label-table)
put property updates and layout below 0.4 ms at the median on both Macs.
Start with text creation and publication. Preserve the Swift layout
solver, [AppKit handoff](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
and one cross-platform rendering path. Keep the actual cell rectangle,
including the part beyond the ink, for layout, hit testing and accessibility.

## Phase 1 — Reuse text across compatible widths

**First establish the comparison.** Extend the [table pixel fixture](../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
with a fixed trace of logical sizes. Keep the [ordinary table](../../integration-tests/rendering/Sources/MutationScenes/LabelTable.swift)
and its initial values. Expand from 800 × 600 to 2560 × 1440, shrink,
reverse midway and repeat. Include a height-only change, fractional
widths, a repeated size and steps just below, at and above measured
fit thresholds. Replay once with a fixed target and again with a target
that follows the window. Account for every step in replay, including a
clean repeat that requires no draw. Keep live host coalescing in Phase 5.

Compare each step with a fresh scene at the exact size, with independent
registries, text layouts and output history. Check both against the
ordinary uncached text result. Compare bytes within each backend at 1×,
1.5× and 2× on Metal and Vulkan. Run timing separately from readback,
validation and profiling. Capture the unmodified baseline before the
first optimization and repeat the same trace after each phase. Report
narrow, crossing and fully fitting widths separately in both directions.
Join UI work, accepted revision and submission by identity. Record the
width and step as well, since a reversal visits the same width twice.

**Then change text reuse.** Start with unstyled single-line labels.
Separate the shaped text and its glyph positions from the proposed
width in [label layout](../../frameworks/ui/Sources/NucleusUI/Label.swift).
Have the text backend supply the evidence for the widths over which
the same glyphs, positions and line endings remain valid. Keep natural
and constrained metrics distinct. A previous line count cannot prove fit.
Try reusing the existing immutable paragraph before adding any storage.
Keep the [bounded history](../frameworks/ui/bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
and invalidate on changes to text bytes, font, fallback, environment or
backend generation. Keep proposed width in public measurement results.
Check actual glyph advances, ink overhang and the origin implied by
alignment and writing direction. A wider frame can still move the ink.

Profile the narrow part of the trace as well. If repeated shaping there
is material, reuse immutable runs across compatible line breaks and
recompute width-dependent placement. Compare with the existing backend
when a break changes contextual shaping. Preserve cluster boundaries.
Never round widths to cache buckets or cap the width of a real cell.

**Gate.** Once warm, unchanged labels inside their proven range create
zero paragraphs on expansion and contraction. Cross the boundary in
both directions. Verify baselines, line ranges, clipping and truncation.
Include overhang, whitespace, ligatures, mixed directions, combining
marks, fallback, emoji, alignment, text scale and wrapping. Use normal
layout whenever the proof fails. Measure cold cost and eviction too.
Report reuse over the full trace so restricting eligibility to a few
widths cannot pass on a zero-miss count alone.

**Result.** The [26-step replay](../frameworks/ui/native-layout-qualification.md#resize-replay)
found zero paragraph creations between fully fitting widths on all
three machines. Narrow widths still paid for paragraph creation, which
[Phase 6](#phase-6--keep-a-single-line-independent-of-its-width) removes
along with the backend's proof. Keep the replay as a control through
Phase 4 and measure live delivery in Phase 5.

## Phase 2 — Separate the drawing from its placement

Trace [display invalidation](../../frameworks/ui/Sources/NucleusUI/View.swift)
through [paint registration](../../frameworks/ui/Sources/NucleusUI/ViewPaintCache.swift).
For eligible labels, give an immutable drawing a local extent sufficient
for its complete ink. Keep the view's current bounds, clip and placement
separate. Map glyphs at their original scale. Preserve the
[drawing contract](../frameworks/ui/bitmeadow-ui-api-contract.md#coordinates-scale-and-drawing)
for custom views, backgrounds, borders, focus rings and effects.

**Gate.** For unchanged eligible text in the fitting interval require
zero new label recordings and registrations after warmup. Count the
background and marker separately.
Show the same painting simultaneously in differently sized cells.
Compare the [glyph atlas](rendering-architecture.md#glyph-composition)
and isolated painting at fractional positions and under ancestor clips.
Check old and new coverage, changed foreground, shrunk cells, a partial
edit followed by growth and newly exposed ink. Bound retained bytes and
return live registrations to baseline after release. Update the drawing
and paint identity rules with the implementation.

**Result.** The [resize replay](../frameworks/ui/native-layout-qualification.md#resize-replay)
now requests no label redraws and registers no paint between fitting
sizes. The [ink mapping](rendering-architecture.md#glyph-composition)
applies to atlas and isolated output. Continue to publish the actual
cell geometry. Full snapshots remain the next target.

## Phase 3 — Publish geometry without rebuilding view snapshots

Extend the [isolated translation](../../frameworks/ui/Sources/NucleusUI/ViewLayerTraversal.swift)
case to a change of frame with proven stable content. Carry compact
geometry through validation, lowering and application. Include layer
identity, frame, clip and action semantics. Measure the entire path,
including the [commit sink](../../frameworks/rendering/Sources/RenderHost/RenderCommitSink.swift)
and reclamation. Replace redundant general property writes. Keep one
ordered transaction and one accepted cache.

**Gate.** Eligible cells author no full snapshots or paint replacements.
Report bytes staged per changed layer and the retained cost with
[old readers](render-benchmarking.md#held-revision-publication).
Compare with full updates on repeated writes, a simultaneous text edit,
reparenting, animation, removal, refusal, retry and skipped revisions.
Capture values before acceptance. A later view edit cannot change them.
Preserve atomic rejection, completion order and independent readers.
Keep general mutations for mixed changes until equivalence is proven.
Require a reduction in staged bytes and in publication time including
acceptance. Compare with the existing translation case at equal impact.
Update the [publication contract](../frameworks/ui/bitmeadow-ui-api-contract.md#transactions-and-presentation-completion).

**Result.** Isolated moves and resizes of anchored text without actions
now stage about 208 bytes per cell. The [held reader comparison](../frameworks/ui/native-layout-qualification.md#publishing-label-placements)
found zero full snapshots or paint replacements for these changes.
Retained reader storage stayed the same. Keep the full property path
for mixed edits and the existing animation handling.

## Phase 4 — Preserve reusable work through submission

The [Studio entry trace](application-render-qualification.md#fullscreen-with-a-large-layout)
spent 14.83 ms at the median from render entry to admission alone.
Reprofile both target cases after Phase 3. Separate
[output attachment](../../backends/skia/Sources/Renderer/render/RenderCoreOutputs.swift),
scene compilation, planning, damage, paint resolution, encoding and GPU
time. Locate the first place where a size change discards still-valid
work. Compare the cost of patching a dense set of placements with a
fresh ordered walk. Retain only the cheaper work with proven validity.

Keep [output history](rendering-architecture.md#per-output-frame-plans)
independent of immutable content. Recompute placement, snapping, clips,
occlusion and filter reads where affected. A fresh destination still
needs full initialization. Reusing a plan never authorizes sampling old
pixels. Preserve recovery on target loss, output changes and refusal.

**Gate.** Show the savings through submission with real destination
repair. Report rebuild reasons, glyph and painting misses, repaired
pixels, resource peaks and retirement. Check moving ancestors, clipped
reentry, shared paints, glass and a quiet second output. Repeat the
fresh comparisons and [partial scene checks](render-benchmarking.md#partial-scene-selection).
Drop a prototype that only improves a local counter. If changing the
target leaves little work safe to reuse, record that result and keep
the ordinary walk.

**Result.** [Rendering the resized table](../frameworks/ui/native-layout-qualification.md#rendering-the-resized-table)
got cheaper by reading bindings, clips and parent links independently.
Keep incremental planning on a fixed target. A fresh walk saved planning
time but lost it in damage. Changed targets still need a full walk and
full repair. At this stage Studio render time alone exceeded one 120 Hz interval.

## Phase 5 — Qualify motion and review the baseline

Compare alternating release builds under matched display modes, power
settings and ordinary load. Repeat the unchanged control to establish
variation. Use independent launches and enough replay steps for tails.
Record hardware, run IDs and sample counts in [native qualification](../frameworks/ui/native-layout-qualification.md#resizing-the-label-table).

- **Throughput.** Aim for sustained updates each refresh, 8.33 ms at
  120 Hz and 16.67 ms at 60 Hz. Report median and p99 for the UI turn,
  render work, GPU and submission intervals. Measure stalls and queue
  depth where the stages overlap. Report the fraction of each refresh
  available for application work and the distribution of display gaps.
  Measure request to visible change separately. Never infer presentation
  from submission.
- **Motion.** On Studio and Air repeat [fullscreen and live resize](application-render-qualification.md#mac-window-transitions).
  On Linux exercise the equivalent Wayland size changes. Track requested,
  laid out, submitted and observed sizes, the longest stale interval,
  drops, untimed frames, marker scale and time to the sharp final image.
  Check edge and corner drags, pause, reversal, interrupted transitions
  and an edit during motion. Verify coverage, input and accessibility
  through settling. Record capture gaps and attended results separately.
- **Controls.** Keep [all 250 ordinary edits](../frameworks/ui/native-layout-qualification.md#large-table-updates)
  with zero warmed plan rebuilds. Compare the 31 largest edits separately
  and report p99 over all 250. Check the offscreen case separately.
  Repeat small edits, wrapping, scrolling and idle resume. Check memory,
  CPU work, energy where available and return to idle. Run affected
  mobile layout and rendering controls when shared code changes.

**Decision.** Require exact results and repeatable gains beyond control
variation with no unexplained regressions in tails, memory or controls.
Report any remaining refresh misses and unavailable hardware explicitly.
Review the evidence before deciding whether to continue native work or
start NitroUI. Record supported behavior in the owning contracts and
keep the repeatable checks in qualification.

**Decision after the first review.** [Continue native work](../frameworks/ui/native-layout-qualification.md#resize-qualification-and-baseline-decision).
The Studio admitted twice as many intermediate table sizes but every
sampled intermediate render still exceeded one period. Repeated AppKit
size changes outside live tracking stretched the previous image on both
Macs. Keep the plan open.

**Follow-up.** The [dense corner check](application-render-qualification.md#programmatic-resize-with-a-dense-table)
now observes intermediate images on both Macs. [Repeated controls](../frameworks/ui/native-layout-qualification.md#resize-delivery-follow-up)
separate the Studio scroll wait from CPU work and locate a Linux tail
before application mutation. Neither result proves refresh compliance.

1. Isolate the remaining Studio cost on an identical size trace, including
   acquisition, GPU scheduling and submission. Measure visible delivery
   separately from admitted sizes. The [cost profile](../frameworks/ui/native-layout-qualification.md#resize-render-cost-profile)
   counted the shared stages on one replay. Stage logic takes a third of
   render instructions. Copying, reference counting, hashing and
   run-time metadata lookups of per-layer values take the rest. Scene
   compilation already ignores the target. Moving placement out of the
   `Layer` value and sharing one record between the stages are justified.
   Follow the [scene representation plan](scene-representation-plan.md).
   The [residency measurements](../frameworks/ui/native-layout-qualification.md#placement-and-metal-residency)
   isolated a size-dependent cost in the deployed Mac display path.
   [Reusing Metal memory](../frameworks/ui/native-layout-qualification.md#reusing-metal-memory-during-resize)
   reduced median submission time. [Reading published geometry](../frameworks/ui/native-layout-qualification.md#reading-the-published-geometry)
   brought median render time through submission during Studio entry
   to 4.07 ms. [Direct glyph batches and paint indices](../frameworks/ui/native-layout-qualification.md#paint-indices-and-direct-glyph-batches)
   brought it to 3.43 ms on entry and 3.46 ms on exit, meeting the
   median goal. Linux measured 38.44 million render instructions per
   changing size, within the 35–40 million target. The Studio shipping
   build on the identical five-width replay remains unmeasured.
   Sparse presentation evidence during fullscreen still limits the
   motion decision.
2. The [Linux wake trace](../frameworks/ui/native-layout-qualification.md#linux-frame-wake-and-main-turn)
   clears the scheduler. Four wakeups onto idle processors carry a
   callback to the edit in 0.3 ms. The main thread's turn runs 6.1 ms of
   each period. Accessibility publication accounts for 69% of main-thread
   samples in that baseline. [Incremental publication](../frameworks/ui/native-layout-qualification.md#incremental-accessibility-on-the-linux-display)
   reduced main CPU per step from 6.09 to 3.40 ms. The direct wake gave
   no clear gain. Retain the existing path and check the remaining
   two-period gaps under load. The original missed frame coincided
   with a browser burst that
   moved the render thread to an efficiency core. The Studio's off-CPU
   wait did not recur in [2,474 resize submissions](../frameworks/ui/native-layout-qualification.md#mac-display-deadline-and-resize-delivery).
   Capture its thread states if it does. The same record puts the
   Mac's two periods from callback to display in the display link
   itself: the deadline is the next refresh, the target the one after,
   and no latency setting moves either. Keep its callback. One scroll
   launch in eight stayed a third period behind for 134 frames after a
   rest. Decide whether the host detects that state and leaves one
   turn unused.
3. The first repeat after Phase 8 covered the ordinary table, small
   edits, scrolling, glass, Wayland resize and an attended Air drag.
   Follow up the synchronized cuts below. Repeat matched launches,
   including attended Studio and live accessibility checks. Display
   swaps in a Metal System Trace now supply the presentation evidence
   that drawable times withhold during a resize. The dense table
   showed a new size on 74–92% of the refreshes of a fullscreen
   transition on the Studio. The [serial path](../frameworks/ui/native-layout-qualification.md#serial-path-of-a-fullscreen-transition)
   from layout to presentation fits a refresh with room: the UI turn
   takes 2.9 ms and rendering 3.5 ms on separate threads. The missing
   refreshes wait on AppKit or the window server, most of them in the
   first 225 ms of entry and at each end. A size reaches the display
   four to five refreshes after AppKit delivers it, three of them
   after the present request. Presented separately, 95 of 235 entry
   captures show the image scaled to its window, by up to 27%.
   [Presented with the window's transaction](../frameworks/ui/native-layout-qualification.md#transition-frames-presented-with-the-windows-transaction)
   as the Mac host now does for every moving size, its width stays
   within a pixel, every size gets a frame, and images one refresh
   apart fall from 90% to 74% on entry and from 98% to 83% on exit,
   because layout and rendering then share one refresh in series. A
   fullscreen animation stepped by the host, laying out one size ahead
   of the one it shows, presented fewer images and was removed. The
   remaining cost follows the sum of the UI turn and rendering. Watch
   a transition on the Studio at 120 Hz. Judge
   render time on the fullscreen series:
   the Studio's clock falls from 3.2 to 1.75 GHz when sizes arrive
   50 ms apart.

## Phase 6 — Keep a single line independent of its width

A single line depends on a width only where that width truncates or wraps
it. Keep its natural layout at every other width. Place the line in the
label by alignment and resolved direction, and let the label's bounds cut
it. Remove the backend's width proof: the backend reports ink and
direction, and the label decides what a width can change. Anchor the
drawing whenever the line starts at the view's origin, with the narrowest
width it holds for.

**Result.** [Landed](../frameworks/ui/native-layout-qualification.md#a-single-line-at-every-width).
On the Studio a step among cells narrower than their text fell from 28.3
to 6.58 ms of main thread CPU, and costs what a step among fitting cells
costs. Every step finds all glyph runs. The render thread stayed at 7.7
ms: planning, damage and composition took back what paint resolution
saved, which the [scene representation plan](scene-representation-plan.md)
owns. A clipped line narrower than its text now shows cut ink.

## Phase 7 — Place a line by its anchor

A line's drawing holds for every alignment and direction, and a resize
only places it. Register the ink with its anchor: the share of the
cell's width before the line and an offset of that share of the line's
advance. Resolve the origin where the planner resolves the anchored
extent, from the width the layer was given, snapped to whole output
pixels. A line that its label draws itself starts on a whole pixel too.

**Result.** [Landed](../frameworks/ui/native-layout-qualification.md#a-line-placed-by-its-anchor).
Centered, trailing and right-to-left lines request no display, create no
paragraph and stage no paint bytes at any step of the resize replay, and
each step matches a fresh scene on Vulkan and Metal. Anchored ink matches
isolated text byte for byte at eleven scales, in cells narrower and wider
than the line. The anchor travels with the registered drawing, so
placements stay as they were. Timing with aligned labels is unmeasured.

## Phase 8 — Keep truncated and wrapped text across a range of widths

A truncated or wrapped layout holds at every width that gives its lines
and its ellipsis. Lay such text out for the whole points of its longest
line, so every such width gets an equal layout. Have the layout answer
for a width when a label reaches it, by breaking the retained shaped text
again. Reuse the layout where it holds and shift its lines as one block
for alignment. Measure a wrapping resize and a truncating one before and
after.

**Result.** [Landed](../frameworks/ui/native-layout-qualification.md#truncated-and-wrapped-text-across-widths).
A step of 1,920 truncated lines fell from 67 to 2.9 ms of main thread
time on Linux and from 71 to 3.2 ms on the Studio at the median, and a
step of 192 wrapped paragraphs from 6.9 and 8.1 ms to 0.65 ms. The first
publication costs what it did. A step that moves every cut at once still
lays every label out. The widths that give one set of lines are not
always contiguous, so a layout answers for each whole width and reports
no general range. The ends of what a layout holds match a fresh table
on Vulkan and Metal. Eligible wrapped and truncated labels can now use
the atlas. Measure their render time separately from the clipping table.

**When every cut changes.** [Reusing shaped text](../frameworks/ui/native-layout-qualification.md#rebreaking-shaped-text)
reduced the worst step of a synchronized tail-ellipsis sweep on Linux
from 73 to 38 ms. [Positioned ink and combined publication](../frameworks/ui/native-layout-qualification.md#positioned-text-through-publication)
reduced it to 17.90 ms on Linux and 18.37 ms on the Studio. All 1,920
layouts still change on those steps. Moving different digits to the
front reduced the worst Studio step to 12.35 ms but spread the changes
over 40 steps. Of those, 22 missed the period before rendering. On
Linux all 1,920 registrations changed together in five steps, with
22.82 ms at worst. Keep both distributions.
The [reflow comparison](../frameworks/ui/native-layout-qualification.md#synchronized-reflow-and-reversal)
separates probes, layout selection, recording and publication.
Keeping cuts with the natural line eliminates most return layouts.
First visits still exceed 8.33 ms. Preserve line ranges, hit tests
and pixels on reversals. Measure new cuts separately from the work
needed to publish existing cuts before changing the history again.

The [immutable appearance comparison](../frameworks/ui/native-layout-qualification.md#immutable-appearances-through-publication)
puts the Linux digits-first return step with no new layouts or
registrations under 8.33 ms. Four steps with new registrations still
miss. Both Studio return sweeps fit in one run.

The [native cut profile](../frameworks/ui/native-layout-qualification.md#native-cost-of-a-new-cut)
found no second break on the common-prefix updates. Returning the
line and ink together saves a fraction of a millisecond. Eviction
costs up to 1.43 ms on Linux but cannot explain the whole overrun.
These UI times come from the test build. The [deployed build](../frameworks/ui/native-layout-qualification.md#publishing-existing-drawings-in-the-deployed-build)
takes 0.55 to 0.75 of them and publishes existing drawings for all
1,920 labels in 4.4 to 6.4 ms. Only steps that create every cut at
once still exceed 8.33 ms there, at 10.9 to 17.7 ms. Its profile
shows no single publication cost worth removing. Judge deadlines on
the deployed or physical lanes.
Next measure the cost of preparing many independent lines together,
from width checks through paint binding. Separate active lines from
discarded history and count teardown in the same run. Keep the
single-edit control, reversals, source ranges, hit tests and pixel
checks. Measure peak live bytes before adding retained state.
