# Aufbau retained computation plan

Status: active. Phase 0 is next.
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
   attachment. Leave layer consumption to the
   [publication plan](incremental-ui-layer-publication-plan.md).

## Execution order

Use the [integrated engine baseline](native-layout-qualification.md#aufbau-redesign-results-on-linux)
to judge cumulative progress. Target 30/36 repeated same-view wins
before kernel tuning. Five common clean calls bypass both engines.
Reaching the checkpoint without relying on those calls requires 12
more wins among the 13 remaining operations that exercise an engine
or its integration.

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
| 9 | All comparisons | Reassess competitive gaps before tuning kernels. |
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

Verify the [reference runs](native-layout-qualification.md#dependencies-across-edits-on-linux)
against the current fixtures, toolchain and timing boundaries. Repeat
any affected controls before attributing differences to the new design.

1. Reproduce the [cold first-edit regression](native-layout-qualification.md#container-programs-on-linux)
   in fresh launches. Compare with the second edit on the same path.
   Separate first-use allocation, code and metadata initialization,
   queue processing, computation and delivery. Inspect slow 341-view
   leaf and retirement samples by launch. Identical visit counts do
   not establish identical cost.
2. Trace eligibility scans, repeated slot accesses, assignments,
   reconstructed frames and reads during delivery. Compare four
   siblings, limits, nested percentages and feed. For each lifetime
   workload isolate shared view work from layout attachment and release.
3. Trace [cache](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutState.swift)
   requests by attachment and intent. Separate compulsory, invalidated,
   incompatible and displaced results. Replay with unlimited capacity
   between invalidations to bound recoverable misses in that trace.
   Weight by actual measurement cost. Distinguish returning widths
   from continuous sweeps and novel inputs.

**Gate.** Publish a cost breakdown and a removable-work bound for each
target family. Record unexplained costs and the next diagnostic. Verify
diagnostic and release results agree. Carry cache evidence to Phase 7
and remeasure after regions change the request stream.

## Phase 1 — Evaluate directly into geometry

Start with [direct leaf lines](native-layout-qualification.md#direct-leaf-lines-on-linux).
Today [assignment](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Flex.swift)
checks eligibility and writes sizing before
[placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
visits the leaves again. Retain eligibility with its invalidators.
Resolve fixed siblings first, then constrained lines after distribution
settles. Supply final origins and destinations to one operation that
computes, compares and records geometry in order.

Prove stable membership, final offers and resolved baseline dependencies
before writing. Stage observable changes until required measurements
finish. Preserve [delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
for overrides and reentrant observers. Never expose a partial layout to
a measurement callback. Keep query and provisional evaluation read-only.

**Gate.** Reduce state visits, intermediate writes and live latency.
Check both sides of the direct assignment limit, hidden and translated
children, overrides, moves during callbacks and unchanged geometry.
Verify observer order and the next clean pass.

## Phase 2 — Compile regions across containers

1. Compile a nested percentage row into an ordered evaluation over
   the root width and intermediate parent widths. Resolve each child
   against its actual containing block. Preserve exact Double arithmetic,
   clamping and parent-local origins. Multiplying percentages together
   can change rounding. Test unseen widths as well as returning widths.
2. Extend to fixed subtrees, equal shares and stable constrained lines.
   Retain factors and active bounds. Recheck free-space sign, clamp
   membership, stretch and baseline dependencies. Recompute from the
   original rules on a transition. Keep sibling regions reusable.
3. Admit wrap or grid groups only where break intervals, spans and
   track dependencies are known. End a region at uncertain inputs.
   Use ordinary evaluation for intrinsic cycles and width-sensitive
   measurements. Bound compilation and traversal on deep trees.

**Gate.** Show fewer container entries and intermediate assignments on
novel proposals. Sweep fractional values immediately around boundaries
in both directions. Exercise repeated shrink and restore, direction
changes, mixed strategies and a deep chain. Measure compilation bytes,
mount plus first edit and the resize count needed to repay compilation
against real drag and inbox traces.

## Phase 3 — Give simple leaves compact storage

For a definite, unmeasured leaf without independent baseline, inset,
overflow or descendant work, let its region own the assignment. Retain
the view, stable identity and observable geometry. Allocate additional
state when a query, style, measurement provider or child requires it.
Preserve published geometry and pending work during promotion. Reclaim
unused storage after simplification without repeated allocation churn.

Measure actual field use and strides. Compare compact records with
contiguous columns for identity, execution and geometry. Keep optional
measurements, extended results and program data out of ordinary leaf
scans. Charge indexing and compaction. Remove redundant proposals or
rectangles only after documenting who needs each value during a query,
commit, callback or detach.

**Gate.** Reduce bytes per plain leaf and working set on broad solves.
Verify promotion and demotion, baseline providers, detached frame reads,
slot reuse and mixed subtrees. Report allocations, peak and retained
bytes on tiny, wide and deep roots before and after repeated shrinking.

## Phase 4 — Manage attachment storage by subtree

Extend existing page retirement and list reservation to groups with
compatible lifetimes. Reserve destinations and initialize final records
once during construction. Keep each intermediate hierarchy observable
when required. Avoid moving unrelated records to maintain contiguity.

Transfer intact ranges where membership and ownership permit. Change
attachment generations before old deliveries can run. Rebuild derived
relationships across root boundaries. Retire layout state together
when the last owner leaves. Preserve externally held descendants,
detached geometry and synchronous cleanup. Keep weak root ownership.

**Gate.** Measure all six ranked mount and removal operations. Separate
view initialization, linking, slot installation, solving, unlinking and
destruction. Check first edit and combined lifetime totals. Exercise
partial moves, repeated recycling, surviving branches, intervening
queries, focus, accessibility, observation and layer ownership.

## Phase 5 — Track value dependencies

Distinguish changed width, height, intrinsic contributions, baselines,
positions, overflow and visibility. Record which inputs each operation
reads. Propagate a changed value until all parent inputs hold. Preserve
outstanding descendant delivery. Invalidate conservatively on unknown
style, membership, environment or measurement dependencies.

**Gate.** With width fixed, change height and verify independent widths
stay untouched. Change only a baseline or overflow and verify dependent
work still runs. Trace full feed edits, shared tracks, spans and wraps.
Charge dependency maintenance and protect single edits and grid leads.

## Phase 6 — Repair regions in place

Merge compatible edits until a query or layout needs them. Patch
operands by current attachment. Repair inserted, removed and reordered
ranges, then follow dependent assignments until the retained tail agrees.
Invalidate stale ordinals before following dirty links. Repair both
roots after a move. Choose sparse repair or full evaluation from the
measured affected work, including bookkeeping.

**Gate.** Reduce copied elements, evaluated operands and ancestors
visited. Sweep edit density through all rows changing. Check adjacent,
disjoint, repeated and cancelling edits, queries between edits and
unchanged contributions with changed content. Compare every result
and delivered change with fresh evaluation.

## Phase 7 — Adapt measurement caching where justified

Repeat Phase 0 attribution. Skip replacement changes if recoverable
misses cannot repay lookup and storage. Test compact keys separately
from admission and eviction. Preserve exact input equality, full
precision, axis modes, percentage bases, direction and environment.
Keep assignments isolated from provisional sizing and explicit queries.
Compare bounded second chance with the existing intrinsic and eight
bounded slots within the same byte budget, including spare capacity.

**Gate.** Require fewer expensive misses for a policy change. Verify
alternating and continuously changing widths, a single representable
step, font changes, nested stretch, grid probes and inbox restore.
Preserve the [shaping replay](native-layout-qualification.md#separate-measurement-and-placement-on-linux).
Review any proposed change to expected calls independently against
fresh measurement semantics before accepting it.

## Phase 8 — Reduce setup for small edits and clean passes

Profile scheduling, proposal resolution, scratch acquisition and
strategy selection before further specialization. Delay general setup
until needed. Keep fresh first use distinct from warmed work. On clean
calls measure shared view and driver work separately from solver entry.

**Gate.** Protect all clean budgets and require zero unnecessary solver
entries. Verify dirty state after a query, environment change, pending
delivery, move and reentrant edit. Seek repeated gains on four siblings,
limits and cold first edit. Keep ranked timing boundaries unchanged.

## Phase 9 — Review remaining competitive gaps

Repeat the [competitive gap review](native-layout-qualification.md#competitive-gap-review)
on the complete surviving implementation. For each remaining row,
identify the fastest supported provider, remaining work and the largest
measured cost that can actually be removed. Separate shared view costs,
solver work, adapter overhead and downstream layer publication.

**Gate.** Aim for at least 30 of 36 repeated same-view common wins
before dedicated kernel tuning. Also report the 31 common and four
grid operations that exercise an engine or its integration. Aim to lead
all of them. Keep the five common and two grid clean calls in the full
scorecards and check for regressions separately. Report all other
intermediate targets alongside these counts. Below 30, identify the
missing wins and revise this plan before proceeding. At any score, schedule further structural work first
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
