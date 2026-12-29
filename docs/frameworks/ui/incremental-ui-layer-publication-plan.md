# Incremental UI layer publication

Status: active. Phases 1–5 are complete on Linux. Phase 6 compares
accepted batches against a fresh model. Keep single-edit timing variation
open through qualification.

## Invariant

Publish the smallest change that preserves every observable effect of
the committed views. A rejected transaction leaves the last accepted
visual state intact. Retry pending model changes and retire failed
animation requests.
Keep [ViewLayerPublisher](../../../frameworks/ui/Sources/NucleusUI/ViewLayerPublisher.swift)
as the sole authority for the accepted UI cache. Keep stable layer
identities, exact fractional frames, native order, per-view policies,
resource lifetimes and completion semantics. Follow the
[structural performance contract](nucleus-ui-api-contract.md#structural-performance-contract).

## Scope and order

Start on Linux. Run the six phases below in order. Phases 1–3 use
existing committed frames. Phase 4 builds on the
[Aufbau translation measurements](native-layout-qualification.md#sibling-translations-on-linux).
[Ordered frame delivery](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity) owns observable
writes and pending geometry damage. Snapshot the live frame the view
accepted, including any override, independently of the logical proposal.
This plan owns validation and consumption through acceptance. Publication
can proceed independently of the delivery redesign.

End at transaction acceptance, local layer updates, cache application
and acknowledgement of the published generations. Check the resulting
transaction against the real render model. Share that boundary with
the [compiled scene](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
The [shared renderer](../../graphics/rendering-architecture.md) owns downstream work. Keep UI
publication independent of render executor migration and GPU timing.

## Phase 1 — Attribute publication cost

**Complete on Linux.** [Paired results](../../graphics/render-benchmarking.md#arranged-publication-baseline)
put property comparison and journal construction first. Avoid the
unconditional removal walk and display scan on sparse edits as well.

Run the [arranged publication workload](../../graphics/render-benchmarking.md#arranged-geometry)
through `collider build benchmark.core.linux-x86_64`. Widening the
first of 256 children produced one resize and 255 translations. Phase 20
measured 55 µs for layout and 918 µs for changed publication in a
three-iteration headless run. The latter includes the scheduler inside
`publish` and the [in-memory sink](../../../frameworks/composition/Sources/Layers/LayerTransaction.swift).
It excludes the separate first reads, layer readback, render-model
application and presentation. Use those medians to choose the first
probe. Establish repeatability before setting numeric budgets.

Measure disjoint intervals for scheduling and display, dirty traversal,
snapshot construction, topology, property comparison, paint and external
resources, animation and completion binding, transaction construction,
validation, sink calls, accepted mutations, cache application and cleanup.
Count identities visited, full snapshots, property updates, cache lookups
and writes, allocations, copied bytes and retained capacity. Keep probes
outside ranked samples. Reconcile intervals with the uninstrumented total.
Repeat with a sink that lowers and applies transactions as in the
[publication tests](../../../frameworks/ui/Tests/UITests/ViewPublicationAuthorityTests.swift).

**Gate.** Record fresh paired Linux baselines, run keys, sample counts,
p50 and p99 by stage and total. Vary changed count at fixed tree size
and unrelated siblings at fixed changed count. Separate fixed cost,
per-change work and any whole-tree cost. Set regression limits from
repeat runs and identify the largest removable cost before Phase 2.

## Phase 2 — Publish geometry-only changes directly

**Complete on Linux.** [Paired results](../../graphics/render-benchmarking.md#direct-translation-results)
show one full snapshot, 255 direct translations and a 54% reduction
in median in-memory publication time. Resizes still check the backing
and paint. Both representations share the ordered traversal and commit.

Use dirty generations and accepted identity to recognize an existing
layer with stable parent, sibling order, content and presentation.
Read the frame accepted by the view after arrangement. Capture only
the geometry, generation and policy needed to produce the same update.
Preserve clip changes on resize. Use complete snapshots when topology,
drawing, external content, custom properties or animations require them.
Keep one implementation of property semantics for both cases.

**Gate.** The eligible translated siblings require no full snapshots,
paint registrations or topology changes. Replace the benchmark's
historical full-snapshot expectation with separate counts for each
representation in the same change. Still verify all 256 frames and
identities, the resized child's display work and the clean pass.
Exercise held frames, clipping, scrolling, hidden views, custom content,
mixed dirty domains and publication during an arrangement callback.

## Phase 3 — Batch adjacent property updates

**Implemented on Linux.** Reserve the traversal from the damage interval
and sparse entries. Use the count of dirty frames on existing layers
to reserve the journal and materialized properties. Emit a single update
directly and sort only mixed updates. The existing transaction format
preserves each layer's policy and order. [Paired runs](../../graphics/render-benchmarking.md#property-batches)
reduced time and allocation counts in all five new workloads.

Consume the [Phase 17 damage intervals](native-layout-qualification.md#geometry-transactions-on-linux)
in native order. Merge sparse overlaps once. Reserve mutation and cache
storage once per batch and write compatible changes directly into it.
Split at changes in parent, attachment, ordering, policy or required
side effects. Preserve generation order across property domains and
transaction boundaries. Start with the existing layer transaction format.

**Gate.** Compare contiguous, alternating and disjoint edits with the
same changed count. Include one leaf, first and last of 256, full feed,
341-view resize, wrap and reorder. Require less temporary work and lower
total publication cost for dense changes without scanning clean siblings
on isolated edits. Verify completion order and action cancellation.

## Phase 4 — Consume retained sibling translations

**Complete on Linux.** Keep the absolute frames. The interval cannot
replace individual property writes at the consumer. Even with known
eligible indices, proving and expanding runs costs more than copying
the frames. See [sibling acceptance](../../graphics/render-benchmarking.md#sibling-acceptance)
for the trial and the condition for reopening it.

Aufbau commits absolute origins during delivery. The remaining damage
interval can span different shifts and resizes. Never infer a shared
offset from that interval. If measurements justify proving a common
offset separately, compare extending the range through acceptance
with expanding it directly into the Phase 3
batch. Account for retaining the proof and invalidating it on a second
edit, including a manual frame change or a rejected publication. Preserve
individual view and layer identity, coordinates, clips and animation
targets. Split at independently observable changes. Invalidate a pending
range on reorder, transfer or removal. Keep the batch if a shared offset
would require a synthetic hierarchy or merely defer equivalent work.

**Gate.** Compare first of 256, wrap, bar reorder and window recycling
with zero, sparse and complete reads. Include reversal, nested scrolling,
hit testing, accessibility, exits and interrupted animation. Charge
expansion, transaction lowering, all layer reads, the next edit and the
next clean pass. Record a negative result if no range survives observation.

## Phase 5 — Reduce validation and acceptance work

**Complete.** [Validation and acceptance](../../graphics/render-benchmarking.md#validation-and-acceptance)
now share final ancestor checks within a transaction. The producer waits
for acceptance before advancing a paced window's cache. Linux and macOS
tests cover rejection, a newer request from a callback, a held tree,
a branch transferred out of a removed parent and reclaiming capacity.
The Linux apply workload for 256 changes went from 630 to 577 µs at p50.

Use Phase 1 measurements to remove repeated validation, lookup and
copying of the same affected identities. Stage only the pending changes
until the sink accepts. Validate topology and resource references before
exposing mutations. Apply accepted changes once. Acknowledge only
generations included in the transaction. Preserve newer edits queued
during publication and bound scratch storage after large removals.

**Gate.** Inject failures during resource preparation, validation and
sink commit. Compare the previous accepted tree and registrations after
each failure, then retry with a newer edit. Check that provisional
layers are released, completions settle exactly once with the correct
outcome, and no stale animation or damage is replayed. Hold an older
render revision throughout. Require a measured reduction in acceptance
work with the same validation coverage.

## Phase 6 — Qualify the complete path

The [sibling checks](../../graphics/render-benchmarking.md#sibling-acceptance)
and [batch checks](../../graphics/render-benchmarking.md#batch-acceptance)
include the complete interval through render-model application. Check
[paced rejection](../../../frameworks/ui/Tests/UITests/ViewPublicationAuthorityTests.swift)
separately from the immediate sink. Validate rendered pixels, animation
effects and resource bindings against a fresh scene independently of
the model checks.

Repeat Phase 1 with matched builds and fresh samples. For each change
measure the complete interval from mutation through layout, display,
publication and acceptance. Report end-to-end percentiles from individual
samples separately from stage medians. Include first publication, first
reads, full layer consumption, clean publication, retry and teardown.
Compare the accepted topology, frames, resource bindings, animation
effects and rendered output against an independently rebuilt scene.
Keep these results separate from the [layout scorecard](native-layout-qualification.md#linux-scorecard).

**Gate.** Require repeatable improvement on contiguous translations,
resize and wrapping within the Phase 1 regression limits for sparse
edits, mount, tails and memory. Require zero clean transactions, stable
unrelated work as the tree grows and return to the resource baseline
after teardown. Record results and rejected experiments in
[render benchmarking](../../graphics/render-benchmarking.md#arranged-geometry).
Use the same accepted transactions and counters in the
[mutation to presentation check](native-layout-qualification.md#mutation-to-presentation).
Carry the durable rules into the UI contract and retire this plan.
