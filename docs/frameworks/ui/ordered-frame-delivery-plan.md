# Ordered NucleusUI frame delivery

Status: active. Run Phase 1 during [performance redesign Phase 0](aufbau-performance-redesign-plan.md#phase-0--attribute-competitive-gaps)
and Phases 2–6 during [performance redesign Phase 1](aufbau-performance-redesign-plan.md#phase-1--redesign-ordered-frame-delivery).
Work on Linux x86_64. Keep the public View API unchanged.

## Decision

Make delivery one ordered operation per connected root. Let placement
describe who changed, let each view decide which frame to accept and
share the work of propagating those writes. Pay for a callback wherever
the application can observe one. Make the common case of an override
calling `super.arrange` cheap.

The [retained engine baseline](native-layout-qualification.md#execution-cost-checks)
shows 4/36 repeated live common wins and 18/36 on the same views.
In both baseline runs, [work after placement](native-layout-qualification.md#frame-delivery-attribution)
alone exceeded the fastest reference's entire median on 24 of 32
mount and update rows. That interval includes scheduling. A solver
speedup alone cannot account for these gaps. The same-view controls
also benefit from cheaper View writes, so measure both comparisons.

## What to take from Apple

[AppKit](https://developer.apple.com/documentation/appkit/nsview/layoutsubtreeifneeded%28%29)
coalesces layout before display and offers a synchronous way to settle a
subtree. [Core Animation transactions](https://developer.apple.com/documentation/quartzcore/catransaction)
group layer changes into atomic updates to the render tree.
[Model and presentation layers](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/CoreAnimation_guide/CoreAnimationBasics/CoreAnimationBasics.html)
separate target values from animation in flight. Adopt these observable
boundaries. Apple's documentation makes no promise about its internal
storage or the cost of a frame setter.

NucleusUI has an additional boundary inside layout. The
[arrangement contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
allows the application to see a partially delivered tree. Preserve
three distinct owners.

| Owner | When the value changes | What a reader sees |
| --- | --- | --- |
| Aufbau root | Complete logical placement before the first callback | Every new `layoutResult`, including later siblings |
| View | Each accepted write, including writes inside an override | Exact live `frame` through that write, retained across detachment |
| Layer publisher | Acceptance of a transaction | Last accepted layer state, with later damage still pending |

For siblings A, B and C, B can read A's accepted frame, C's old frame
and C's new result. B can call super twice, assign another frame or
decline the proposal. An observer between writes must see the first
write and its effects. Swapping all frames at once, recording only B's
last write or reconstructing frames on first read breaks this contract.

## Phase 1 — Locate the work after placement

Extend the [attribution procedure](native-layout-qualification.md#frame-delivery-attribution)
through the [Collider opportunity report](../../collider/layout-opportunity-report-plan.md).
Separate resolving recipients,
entering overrides, committing frames, propagating damage, draining edits
and running manual layout. Use diagnostic counters and sampled profiles
for inner loops. Keep clocks outside individual setters in ranked runs.

Start with first and last of 256, wrap resize, 341-view resize, limits,
feed, reorder, inbox and cold first edit. Pair plain views with the
[benchmark subclass](../../../integration-tests/layout/Benchmarks/ViewBenchmarkSupport/ViewRun.swift)
that always overrides `arrange`. Add overrides with reads and writes.
Compare the same ordered inputs through the reference adapter. Identify
costs shared by both providers and costs of resolving Aufbau attachments.

**Gate.** Reconcile recipients, actual writes, hooks and visits with each
trace. Name the dominant removable work per row and the whole-operation
gain needed to change its classification. If scheduling dominates, fix
that dependency before expanding delivery optimizations. Leave unrelated
solver and construction losses in the opportunity report for later phases.

## Phase 2 — Give the pass one delivery cursor

Consume the [existing ordered entries](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
directly. Keep the single-entry case allocation-free. A pass holds the
root alive, owns the change buffer and scopes the current parent, window,
attachment, membership revision, native index and recipient to delivery.
Resolve invariant parent information once per valid run. Preserve isolated
identities, gaps and interleaved descendants in placement order. Never
sort, flatten to a second list or retain a second view hierarchy.

Replace scattered delivery fields in [UIContext](../../../frameworks/ui/Sources/NucleusUI/UIContext.swift)
with scoped state. Keep permission to assign a frame distinct from being
the delivery recipient. Animated removal temporarily changes permission.
Release all page, child-buffer and modifying accesses before user code.
Restore enclosing state on every exit and validate identity and revision
before resuming a range. Drop stale work without addressing a recycled
slot. Recycle bounded scratch only after the final observer returns.

**Gate.** Match the existing event trace including root exclusion,
exits, transfers, detach, slot reuse, root retirement and deep trees.
Require fewer repeated lookups or context writes without extra per-view
storage, a per-callback allocation or a broad scan on one edit.

## Phase 3 — Make observable writes cheap

Use one [View commit operation](../../../frameworks/ui/Sources/NucleusUI/View.swift)
for the setter, base arrangement and direct delivery. Pass the resolved
recipient to the base implementation. Avoid looking up its parent, window
and index again. Give [same-view substitution](../../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
the same semantics using the identities it actually knows. Charge its
adapter separately. Keep assignment outside arrangement and its explicit
size invalidation distinct.

Call each eligible override once even for a baseline-only change. End
the rectangle mutation before any call out. Classify the actual write.

| Outcome | Immediate work |
| --- | --- |
| Declined or unchanged | Preserve callback effects. Add no geometry damage. |
| Translation | Store the absolute origin, record generation and action policy, mark child damage and honor frame request and text input observation. |
| Resize | Also preserve open layout and display invalidation, clipping and manual hook scheduling in order. |

Share ancestor propagation until an observer needs it. Make the committed
prefix visible to generation reads, publication, host notifications and
reentrant callbacks, including those inside super. Recheck policy, active
text input and pending requests after calls out. Preserve cancellation
and every distinct generation even for repeated writes to one recipient.

**Gate.** Improve callback-bearing rows twice with unchanged delivery
order. Exercise reads before and after super, skipped and repeated super,
manual assignment, nested animation and synchronous text input. Verify
deferred sibling, style and hierarchy edits run at the existing boundary.

## Phase 4 — Batch damage across different frame changes

Separate the proof that child damage is contiguous from the proof that
siblings moved by one delta. Accumulate adjacent actual writes under one
parent revision even when absolute origins differ. Keep the existing
interval and sparse IDs. Preserve each child's generation and the latest
ancestor generation. Split on gaps, observation and structural changes.
Never turn a damage interval into a claim that all frames translated.

For exact View instances, extend [direct translation](native-layout-qualification.md#sibling-translations-on-linux)
to different deltas when all effects are known. Test resizes separately
only where layout and display effects can be reproduced in order. Restrict
bulk generation allocation to known writes with no intervening observer
or allocation of another generation. Preserve exhaustion checks. Route
arbitrary subclasses through Phase 3. Never infer safety from an override
having called super on a previous pass.

**Gate.** Require a repeated gain beyond Phase 3 on mixed changes.
Test fractional reversals, gaps, unchanged rectangles, cancellations,
foreign slots, one observing sibling and an active input client. Reject
added machinery that benefits only a synthetic callback-free workload.

## Phase 5 — Settle layout and verify publication

Finish pending propagation, release the cursor and drain deferred edits
before the scheduler settles remaining manual work. If Phase 1 identifies
a second traversal, have invalidation record outstanding manual work
directly on the scheduler's existing dirty paths. Merge work already
pending before delivery with invalidations raised by resize callbacks
and deferred edits. Consume it in native order, preserving invalidations
raised during a hook for the next eligible visit. A frame that held can
still need a hook. Never use the changed-frame list as the work queue.
Verify a second clean flush does no delivery work and a queued edit is
processed exactly once.

Hand [layer publication](incremental-ui-layer-publication-plan.md) live
frames and damage. A rejected sink leaves those frames intact. Retry
after a second edit and acknowledge only generations actually accepted.
Keep layer snapshots, animation presentation and transaction construction
outside the cursor. No delivery scratch may be needed to read a frame.

**Gate.** Run [construction and delivery checks](native-layout-qualification.md#construction-and-delivery-checks)
and [arranged geometry](../../graphics/render-benchmarking.md#arranged-geometry)
with zero, sparse and complete reads, publication, rejection, retry,
next edit and clean pass. Compare hit testing, accessibility, scroll
coordinates, damage, accepted layers and object release. Charge all reads
and downstream work to detect displaced cost.

## Phase 6 — Decide from whole operations

Repeat the [integrated checks](native-layout-qualification.md#integrated-redesign-checks)
and both Linux comparisons on the surviving design. Report live, same-view
and solver scorecards, paired p50 and p99, budget misses, cold tails,
allocations and retained capacity. Keep benchmark callbacks enabled.
Compare to Phase 1 and the preceding accepted step. Remove experiments
that fail their gates and record the limiting observable work.

**Gate.** Require repeatable improvement on the selected live rows
without a material regression on sparse edits, clean calls, mount,
teardown or publication. Use the surviving cursor and commit operation as
the baseline for [View storage and layout integration](view-storage-and-layout-plan.md).
Carry remaining losses into the [competitive review](native-layout-qualification.md#competitive-gap-review).
Keep the 30/36 same-view checkpoint and original live budgets independent.
