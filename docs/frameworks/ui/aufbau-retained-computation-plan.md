# Aufbau retained computation plan

Status: active. Phases 7 and 8 passed together on Linux. Phase 9 is next.
The cost gate for [native layout Phase 4](native-layout-plan.md#phase-4--move-nucleusui-and-its-consumers-together)
remains open. Optimize on Linux x86_64. Resume macOS confirmation
after Linux leads the original live comparisons.

## Decision

Retain the computation that turns layout inputs into geometry. A resize
or edit updates the relationships it affects, even across container
boundaries. Evaluate a new width directly when the relationship holds.
Reserve measurement caches for work that still needs a measurement.

The [view hierarchy](../../../frameworks/ui/Sources/NucleusUI/ViewHierarchy.swift)
alone owns identity, lifetime and order. Each connected layout root
owns its derived computation in the [store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift).
Swift and future NitroUI clients edit the same views. Keep evaluation
internal to NucleusUI and numerical rules testable on plain values.

### Retained regions

A region groups assignments that can be evaluated together. Compile
typed Swift records during ordinary layout, starting with one line.
Join adjacent containers when the first evaluation proves that their
outputs depend only on known inputs. Keep the general iterative solver
for dependencies that need fresh resolution. Both use the same box,
distribution, rounding and publication rules.

| Retain | Update rule |
| --- | --- |
| Ordered members and destinations | Address a slot by store, token and generation. Revalidate after structural changes or callbacks. |
| Rules and evaluation order | Keep percentage bases, flexible factors, limits and dependencies in source order. Recompile affected relationships when their meaning changes. |
| Variable inputs | Replace available sizes, measured contributions and other changed values independently. |
| Validity conditions | Check constraints, wrap breaks, track dependencies, direction and visibility before using a shortcut. |
| Outputs | Write parent-local geometry, baselines and overflow once. Preserve separate pending values only while observable state can differ. |

Use compact masks and ordered ranges for dependencies common to a
strategy. Bound region storage by participating members and rules.
Avoid a heap object per expression or a second hierarchy. Keep manual
layout roots and scroll documents independent. Stop at an opaque
measurement, cyclic dependency or observer boundary until its inputs
and observation order are proven.

### Edit and observation rules

1. Merge edits at the root. Validate membership before using ordinals.
   A query sees all prior edits and leaves assignments and delivery
   intact. End storage borrows before invoking view code.
2. Update dependent values in order. At a failed proof, recompute the
   smallest affected container with the general algorithm before
   committing dependent writes. Preserve unrelated regions. Never
   invoke a measurement twice merely to recover from a failed proof.
3. Compare the final result with committed geometry. Preserve the
   [view contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity),
   including sibling order, subclass arrangement and reentrant edits.
   Hold the root alive through callbacks. Deliver only to the current
   attachment. Follow the [ordered delivery plan](ordered-frame-delivery-plan.md)
   for committing live frames. Leave layer consumption to the
   [publication plan](incremental-ui-layer-publication-plan.md).

## Execution order

Use the [integrated engine baseline](native-layout-qualification.md#aufbau-redesign-results-on-linux)
to judge cumulative progress. Target 30/36 repeated same-view wins
before kernel tuning. Five common clean calls bypass both engines.
Without those calls, the checkpoint requires 30 wins among the 31
operations that exercise an engine or its integration.

| Phase | First workload | Decision |
| --- | --- | --- |
| 0 | Cold first edit, 341-view tails, returning widths | Separate first use, repeated computation and recoverable misses. |
| 1 | Four siblings and three limits edits | Fuse final evaluation with geometry commitment. |
| 2 | Nested percentages, continuous resize | Evaluate a retained region across container boundaries. |
| 3 | Broad solves and mount | Shrink plain leaves and the records visited together. |
| 4 | Cold, 341-view and feed mount and removal | Initialize, transfer and retire groups of attachments. |
| 5 | Full feed changes, shared tracks and wraps | Track dependencies on individual values. |
| 6 | Partial feed changes and hierarchy edits | Repair affected regions in place. |
| 7 | Shaping and inbox restore | Address expensive measurement misses where justified. |
| 8 | Short dirty layouts and clean calls | Eliminate residual entry work. |
| 9 | All comparisons | Attribute losses, improve delivery, lifetime, handoff and clean entry, then reassess. |
| 10 | Measured numerical bottlenecks | Specialize only where the whole operation benefits. |
| 11 | All comparisons and consumers | Qualify the complete engine. |

At each step follow the [competitive gap review](native-layout-qualification.md#competitive-gap-review)
and [incremental checks](native-layout-qualification.md#incremental-layout-checks).
Name the predicted work reduction and regression risk before implementation.
Compare against the last accepted design and the integrated engine baseline.
Require the predicted counter change and a repeated end-to-end gain on the target for production
changes. Investigate lost leads, budgets, tails and memory growth. Reject
work shifted to preparation, another client or a later frame. Record
negative results and reopening conditions, remove failed experiments
and revise downstream assumptions before continuing.

## Phase 0 — Establish the baseline and attribute execution costs

**Complete on Linux.** [Eight plans matched the baseline](native-layout-qualification.md#retained-computation-phase-0-on-linux).
All 931 replay steps preserved results. The cold refit instantiated
tuple metadata. A named result removed four allocation requests in
one trial. The measurement replay found no returning leaf offers on
continuous percentage resize. Prioritize direct evaluation and revisit
cache policy after the request stream changes.

## Phase 1 — Evaluate directly into geometry

**Complete on Linux.** [Direct evaluation](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
retains eligibility after a complete native leaf publication. Edits,
eviction and new assignment revoke it. On a compatible root resize,
finish measuring before committing geometry in order. Keep nested
lines in ordinary placement until their origins are known. Fixed
refits keep parent metrics and update only affected rules.

Cold first edit dropped from five allocation requests to one with a
named result. Repeated limits resizes used 11 state accesses instead
of 17 and improved live latency by 4%. The 931-step replay matched.
Small edits still need work.

## Phase 2 — Compile regions across containers

**Complete on Linux.** [Joined lines](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Flex.swift)
reuse the ordered rules in the root store. Each containing block
computes its own exact offers. Recheck limits and factors on each
resize. Finish measurements before committing geometry. Horizontal
lines ending in independent subtrees with stable baselines can commit
during distribution. Wrap and grid groups move together only under a
constant offer. Fall back to iterative layout outside four line levels,
64 children per line or 256 checked members.

The 931-step replay matched. Repeated percentage resizes dropped
from 22 to 15 state accesses and the 341-view resize built zero
temporary child plans instead of 86. Live p50 improved 8% and 17%
respectively. Solver-only wins rose from 10 to 12 of 33. Keep changing wrap breaks and
grid tracks in [Phase 5](#phase-5--track-value-dependencies).

## Phase 3 — Give simple leaves compact storage

**Complete on Linux.** [Published geometry](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutState.swift)
keeps the frame and visibility inline. Extended boxes share an immutable
snapshot across translations. Preserve the old assignment during sizing
and discard extended storage when the next plain box commits.

Records fell from 632 to 504 bytes. The 931-step replay and work counts
held. Four contraction cycles preserved the surviving assignment.
[Live comparisons](native-layout-qualification.md#latest-accepted-results)
gained shaped resize and clean tracks. Phase 4 rechecked tiny-root
heap overhead and extended-box allocations.

## Phase 4 — Manage attachment storage by subtree

**Complete on Linux.** Reserve sibling storage and its index together.
During whole-root adoption, install fresh generations and release the
[source store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
as a unit. Keep partial moves and orphan recovery independent.

The 931-step replay held. Large-tree mount allocations fell from
20,374 to 17,645. All six ranked lifetime medians improved twice,
with no new lifetime wins. [Qualification](native-layout-qualification.md#latest-accepted-results)
records the extra heap on smaller trees and unresolved tail costs.
Recheck first edits in Phase 8 and revisit lifetime gaps in Phase 9.

## Phase 5 — Track value dependencies

Grid retains intrinsic column bases across edits outside contributing
cells. A definite height change at fixed width can reuse the cell
program while rows still resolve stretch and baselines. Style, order
and environment changes require fresh proof. Independent lines stop
translation at an unchanged trailing edge and still fold overflow and
deliver later edits. Wrap keeps its existing break checks.

**Gate.** Height, baseline, span and overflow cases agree with fresh
layout. Queued parent style changes subsume descendant invalidation,
halving full-feed visits from 256 to 128.

## Phase 6 — Repair regions in place

Repair independent root lines in native order. Follow dirty links only
under stable membership. After structural edits inspect the current
suffix and restore ordinals even at coincident positions. Finish leaf
callbacks before publishing. Use ordinary evaluation beyond 64 slots,
above half dirty, or when baseline or overflow dependencies escape.

**Gate.** Rows and columns match fresh geometry and ordered delivery
at every density from 1 to 32 edits, including cancellation across
queries. Reorder, detach and window recycling build zero child plans,
down from 48, 47 and 24 respectively. Live medians fell 20–22%
twice. [Qualification](native-layout-qualification.md#latest-accepted-results)
records the current grid and one-item insert results.

## Phase 7 — Adapt measurement caching where justified

**Complete on Linux.** Keep one intrinsic entry and separate query and
provisional slots for each definite-axis combination. The
[measurement replay](native-layout-qualification.md#measurement-opportunity)
found no recoverable calls using spare capacity on the target traces.
Compact keys reduced stride from 128 to 104 bytes without a repeatable
latency gain. Reopen when expensive measurements repeat and can fit
without evicting protected inputs or changing shaping semantics.

## Phase 8 — Reduce setup for small edits and clean passes

**Complete on Linux.** Check clean roots before tracing. Resume an
unchanged root offer after flushing edits and acquire plan storage
only when needed. Follow single scheduled branches directly and keep
four pending hooks inline. All seven ranked clean calls bypass both
scheduling and solving. All clean budgets passed twice. Four-sibling
and limits edits improved twice. Cold first edit remains over budget.
The [Linux results](native-layout-qualification.md#latest-accepted-results)
include the disabled-zone control and regressions.

## Phase 9 — Review remaining competitive gaps

Repeat the [competitive gap review](native-layout-qualification.md#competitive-gap-review)
on the complete surviving implementation. For each remaining row,
identify the fastest supported provider, remaining work and the largest
measured cost that can actually be removed. Separate shared view costs,
solver work, adapter overhead and downstream layer publication.
Start from 18/31 same-view common wins and 3/4 grid wins on operations
that exercise an engine or its integration. Recheck cold first-use
tails, one-item insertion, inbox and the 341-view resize.

Use this order within Phase 9. Rebaseline after each accepted change.

1. Build the [Collider opportunity report](../../collider/layout-opportunity-report-plan.md)
   alongside [delivery attribution](ordered-frame-delivery-plan.md#phase-1--locate-the-work-after-placement).
   Separate callback and frame costs from scheduling and cleanup.
2. Complete [ordered frame delivery](ordered-frame-delivery-plan.md)
   through whole-operation qualification. Give same-view controls the
   same improved commit operation.
3. Complete [View storage and lifecycle](view-storage-and-layout-plan.md)
   Phases 1–3. Account for initialization, optional state, attachment
   groups and retirement before changing how destinations are bound.
4. Evaluate [direct layout handoff](view-storage-and-layout-plan.md#phase-4--connect-retained-layout-directly-to-delivery)
   against the surviving storage and callback contract.
5. Address [clean entry and scheduling](view-storage-and-layout-plan.md#phase-5--minimize-clean-entry-and-scheduling-costs)
   with the settled dirty paths and full ranked calls.
6. [Repeat the structural review](view-storage-and-layout-plan.md#phase-6--reassess-structural-gaps).
   Count shared savings in live time and check separately whether
   Aufbau closed any same-view gaps. Revisit solver losses that remain
   independent of the View changes.

**Gate.** Aim for at least 30 of 36 repeated same-view common wins
before dedicated kernel tuning. Also report the 31 common and four
grid operations that exercise an engine or its integration. Aim to lead
all of them. Keep the five common and two grid clean calls in the full
scorecards and check for regressions separately. Report all other
intermediate targets alongside these counts. Below 30, identify the
missing wins and revise this plan before proceeding. At any score,
schedule further structural work first
when a measured opportunity can close a gap. If only unavoidable work
or measurement noise remains, document the evidence and leave the
affected rows open. Send independent layer costs to the
[publication plan](incremental-ui-layer-publication-plan.md).

## Phase 10 — Specialize measured numerical kernels

Select candidates from the Phase 9 profiles. Estimate the best possible
whole-operation gain by removing the measured kernel time. Skip a trial
when even that bound cannot move the targeted result beyond noise.

Use optimized Swift output and profiles to locate remaining dispatch,
copies, reference traffic and bounds checks. Test borrowing and
specialization independently. Coordinate any change to cross-module
optimization or library evolution with the
[native Swift deployment plan](../../collider/native-swift-deployment-plan.md).
Rebaseline each build policy separately.

Compare scalar code, compiler vectorization and explicit SIMD on
independent contiguous calculations. Include packing, short runs,
partial vectors and publication. If sufficiently large independent
batches remain, compare serial and bounded parallel execution of pure
value calculations. Charge partitioning, synchronization and merging.
Keep view access, measurement callbacks and publication on the main
actor. Retain the [Highway and GPU criteria](native-layout-plan.md#cpu-and-gpu-experiments).

**Gate.** Require a repeatable gain through delivery with unchanged
precision and callback order. Record code size, memory, small cases
and tail latency. Drop unsuccessful variants and record the evidence.

## Phase 11 — Final qualification

Compare the complete engine with the [original integrated baseline](native-layout-qualification.md#integrated-qualification-on-linux) and report the
[intermediate and final targets](native-layout-qualification.md#execution-cost-checks).
Repeat the [module and consumer checks](native-layout-qualification.md#module-and-consumer-checks)
including the staged client, macOS descriptors and DocC. Repeat all
19 live workloads, including total inbox cost and teardown.

Repeat the [solver comparison](native-layout-qualification.md#solver-comparison-inside-nucleusui)
and the [live scorecard](native-layout-qualification.md#linux-scorecard).
Run the [same-view comparison](native-layout-qualification.md#reference-engines-on-the-same-views)
to measure the cost of substituting each supported reference engine.
Keep these results separate.

**Gate.** Preserve geometry, callbacks, shaping and bounded memory.
Require Linux leads on all 36 common operations and six grid operations
on the live scorecard before macOS confirmation. Resolve deferred
platform, SDK and build evidence and meet all 38 original live budgets
on each host. Keep
[native layout Phase 5](native-layout-plan.md#phase-5--bind-nitroui-to-the-same-views)
blocked while the cost gate is open. Move lasting ownership rules to
the UI contract and repeatable checks to qualification when closing.
