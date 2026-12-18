# Aufbau inside NucleusUI

Status: active. Phases 1 through 7 passed on Linux.
Phases 8 through 10 have Linux results. Phase 11 established the
[Linux baseline](native-layout-qualification.md#integrated-qualification-on-linux).
Phase 13 has [Linux results](native-layout-qualification.md#compiled-lines-on-linux).
Phase 12 [attributed the remaining costs](native-layout-qualification.md#execution-costs-on-linux).
Phase 14 [reused flex constraints](native-layout-qualification.md#constraint-reuse-on-linux).
Phase 15 [repaired independent lines](native-layout-qualification.md#hierarchy-repair-on-linux).
Phase 16 [retained line breaks and grid contributions](native-layout-qualification.md#wrap-and-grid-repair-on-linux).
Phase 17 [batched geometry damage](native-layout-qualification.md#geometry-transactions-on-linux).
Phase 18 [removed short-path allocations](native-layout-qualification.md#first-use-and-small-layouts-on-linux).
Phase 19 [batched dense record access](native-layout-qualification.md#dense-record-traversal-on-linux).
Phase 20 [committed frames in place](native-layout-qualification.md#in-place-frame-commits-on-linux).
Phase 21 [reduced view lifetime costs](native-layout-qualification.md#view-construction-and-retirement-on-linux).
Phase 22 [retained container programs](native-layout-qualification.md#container-programs-on-linux).
Phase 23 [executed small leaf lines directly](native-layout-qualification.md#direct-leaf-lines-on-linux).
Phase 24 [batched sibling translations](native-layout-qualification.md#sibling-translations-on-linux).
Phase 25 [tracked dependencies across edits](native-layout-qualification.md#dependencies-across-edits-on-linux).
Phase 26 is next. Follow the [execution order after Phase 25](#execution-order-after-phase-25).
Phase 33 reviews the remaining gaps before conditional kernel work in
Phase 34 and final qualification in Phase 35.
Phases 9A–9D preceded 8A–8C to isolate sustained edits and
resize before changing construction and teardown.
This plan completes the cost work in
[native layout Phase 4](native-layout-plan.md#phase-4--move-nucleusui-and-its-consumers-together).
Run optimization trials on Linux x86_64. Resume macOS qualification after
the live Linux comparisons clear the [performance gate](native-layout-qualification.md#integrated-redesign-checks).

## Decision

Aufbau is the internal layout engine of NucleusUI. A connected layout
root owns the work needed to measure and place its views. The
[view hierarchy](../../../frameworks/ui/Sources/NucleusUI/ViewHierarchy.swift)
alone owns membership, order and lifetime. Swift and future NitroUI
clients mutate those same views. Only NucleusUI can schedule, solve and
publish a root.

[View layout](../../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
uses the view as its only identity. Carry the identity of a changed view
from mutation to frame delivery. Call view code only for work that needs
the view. Keep flex, grid and box calculations
as independently testable functions over plain values inside NucleusUI.

Optimize the full operation from the first edit through display readiness.
In [both Phase 6B runs](native-layout-qualification.md#costs-outside-the-solver),
19 of 36 common operations skipped the solver or already exceeded the
fastest reference time before layout began. Establish comparable timings
first. Reduce the cost of publishing a change and maintaining the hierarchy
before extending the algorithms that decide which views change.

Run the [integrated checks](native-layout-qualification.md#integrated-redesign-checks)
at each phase. From Phase 6C onward report both solver and live results
for each change. Keep one production path and preserve the
[view contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity).
Where an optimization fails its gate, simplify it or drop it before continuing.

## Phase 1 — Preserve the evidence

**Gate passed on Linux.** The [frozen comparison](native-layout-qualification.md#linux-baseline-before-integration)
preserves all four drivers, their reference trials and two live scorecards.
Both live reports reproduced from native samples alone. Views rebuilt
from the fixture inputs matched the independent frame oracle and
the 153-line change record. The 904 steps retained their original work
counts and the shaped replay matched byte for byte.

The [UI replay](../../../frameworks/ui/Tests/UITests/LayoutReplayTests.swift)
covers 480 seeded edits, 8,193 views in a chain, sibling and branch
batches and a move between two dirty roots. It rejected stale measurement,
missed delivery and callbacks from a previous attachment. Repeat these
checks at every phase. Keep both live runs visible when judging the
word-resize tail and the warm leaf comparison.

## Phase 2 — Make the view the only client

[NucleusUI](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutSolver.swift)
now owns the solver and numerical tests. Traversal accesses participating
children, measurements and state through main-actor views. Flex, grid
and box computations remain independent of callbacks. This step preserved
per-view storage, scheduling and frame delivery.

The [SDK migration](../../../sdk/package/README.md) retires `AufbauCore`,
`Aufbau`, the standalone package, host protocol and owned tree. It moves
20 public values to NucleusUI and makes proposals, cache state and solver
operations internal. Staged applications exercise fractional placement
and edits through `import Nucleus`. The browser fixture, shaping replay,
diagnostic builds and timed drivers now use views. Preserve the earlier
standalone results as historical controls.

**Gate passed on Linux.** The [boundary checks](native-layout-qualification.md#integration-on-linux)
preserved the geometry, callback order, shaped measurements and work counts.
Both Linux SDK checks passed. The [paired comparisons](native-layout-qualification.md#live-comparison-after-integration)
recorded two and one common wins, zero combined grid wins and 14 and 12
of 38 live budgets met. The performance gate remains open. Review the
macOS descriptors and run the staged client and DocC during macOS qualification.

## Phase 3 — Give each root dense retained storage

The [root store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
packs records into 64-entry pages. The first page grows on demand.
A participating view carries the store identity, slot and generation.
Removal moves the final record into the hole and updates one slot.
Reordering keeps the slot. Pages empty from the end. Allocate intrinsic
contributions and alternate offers only on demand.

Validated hierarchy edits maintain each container's child range.
Use the native prefix directly when it already lists all participants.
Mixed ranges store native indices and stable tokens. A revision
mismatch rebuilds just that range.
Manual children and scroll documents keep their own layout roots.
Visibility, exit and prepared-cell behavior stay with the existing
view owners. A fresh parent can adopt an unqueried store while building
a tree from the leaves. Transfers between roots retire the old slots,
preserve published geometry for comparison and rebuild the derived
state. A detached subtree can answer a size query without a window.

The store has a weak root and owns no child views. Keep the connected
root alive across callbacks, end buffer accesses before calling view
code and defer structural edits through delivery. Check the generation
before reading the result for each changed view.

**Gate passed on Linux.** The [lifetime checks](native-layout-qualification.md#root-storage-on-linux)
preserved identity and rejected stale deliveries through failed moves,
compaction, slot reuse and reentrant edits. The 4,097-view store
released all but 2,320 bytes of buffer capacity after shrinking to two.
Both [live comparisons](native-layout-qualification.md#live-comparison-with-root-storage)
led on two common and one grid operation. Mount and first edit improved.
Removal, wrapping and the word-resize tail regressed. The cost gate
remains open.

## Phase 4 — Compile styles and reuse scratch space

The root compiles [rules](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutRules.swift)
at first attachment and authored style changes. Dense compaction
and transfers preserve them. Resolve percentages, intrinsic modes,
direction and visibility against the current inputs. Keep the author's
style on the view and uncommon box and grid fields in immutable storage.

The solver takes independent [scratch buffers](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutScratch.swift)
from the store. Flat frames use indices into contiguous ranges.
Popping a frame releases its contents and restores its parent's ranges.
Nested queries use separate storage. Trim capacity on return and as
the tree shrinks. Keep per-record retirement for surviving branches.

**Gate passed on Linux.** The [two measurements](native-layout-qualification.md#compiled-rules-and-scratch-on-linux)
isolated compilation from scratch reuse. Items shrank from 720 to 344
bytes and the live record grew by 112 bytes. The 4,097-view store
shrank to 2,768 bytes of buffer capacity with two survivors. The
[default inbox](native-layout-qualification.md#default-views-and-preparation-cost)
fell from 95.70 to 87.05 ms with rules and 80.12 and 79.69 ms with
scratch. All three drag workloads repaid preparation at mount.
The [live runs](native-layout-qualification.md#live-comparison-with-compiled-rules-and-scratch)
met 16 and 17 of 38 budgets. Small-root teardown and memory for
limit-heavy trees regressed. The performance gate remains open.

## Phase 5 — Separate contributions from committed placement

**Gate passed on Linux.** [Queries and provisional offers](native-layout-qualification.md#separate-measurement-and-placement-on-linux)
retain metrics independently of the committed child slot. Assignment
buffers last one pass. Proposals use 80 bytes and the measurement
cache holds at most nine entries. Clean roots read no rules or children.
All 904 steps preserved observable results. Alternating queries, edits
and placements matched fresh views for both baselines, grids and a width
sweep. Shaping counts and the [nested stretch bounds](native-layout-qualification.md#scoped-state-access)
held. Ignoring redundant bounds on definite leaf axes saved a focused
measurement but changed no call count in the replay. The [final runs](native-layout-qualification.md#live-comparison-after-separating-measurement)
met 12 and 15 of 38 live budgets. Cold mount p99 and nested wrapping
regressed. The performance gate remains open.

## Phase 6 — Resolve batches and measure the remaining work

Keep three decisions separate. A change can require a new measurement,
a different assignment for descendants, or delivery of a changed result.
Stopping one of these does not cancel the others. Compare each step
with the preceding implementation using the
[incremental checks](native-layout-qualification.md#incremental-layout-checks).
When independence is uncertain, resolve the entire affected container
with the ordinary algorithm.

### 6A — Coalesce edits at the root

**Gate passed on Linux.** The [root store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
merges edit reasons by attachment, keeps the first edit inline and reuses
a bounded buffer for batches. A query drains invalidations and leaves
affected branches pending for assignment. Reorder discards old ordinals.
Detach retires queued work before slot reuse. Tests covered moves between
dirty roots, intervening queries, visibility changes and deferred edits.

The [289-view replay](native-layout-qualification.md#root-edit-queue-on-linux)
recorded one queue entry and one measurement for three edits to a leaf.
Sibling placement fell from 41 visits to nine. Edits in separate branches
still took 49 visits because the shared path ended at the root.
In [two comparisons](native-layout-qualification.md#live-comparison-with-the-root-queue)
the warm leaf and last of 256 led all controls. Each run met 16 of
38 budgets. The performance gate remains open.

### 6B — Stop at unchanged parent inputs

**Gate passed on Linux.** [Placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
compares size and both baselines from the leaves up, assigns from the
highest affected containers and settles visible overflow afterward.
Edited item rules or multiple offers require ordinary distribution at
that boundary. The [row replay](native-layout-qualification.md#changed-contributions-on-linux)
cut placement visits from 39 to nine for three independent edits.
Growing the middle row redistributed the feed once and delivered all
22 changed results. Baselines, clipping, changing offers and interleaved
queries matched fresh layouts.
The [ranked runs](native-layout-qualification.md#live-comparison-after-merging-contributions)
kept two common wins each and met 16 and 12 of 38 budgets.

### 6C — Attribute costs on the live path

**Gate passed on Linux.** The [solver comparison](native-layout-qualification.md#solver-comparison-inside-nucleusui)
times the internal root through placement in a separate release build.
Both saved 6B reports reproduced exactly and the 921-step replay matched.
In [two runs](native-layout-qualification.md#solver-and-delivery-costs-on-linux)
Aufbau led all controls on two and three of 33 common solves. Both
unmodified live runs led on two of 36 operations. Shaped resize lost
its lead during publication. The last sibling kept its lead despite
257 scheduler visits for two hooks. The [first sibling tail](native-layout-qualification.md#first-sibling-tail)
clustered by launch and its cause remains open. Use the
[operation checks](native-layout-qualification.md#where-each-operation-spends-time)
for the remaining losses and unresolved comparisons.

## Phase 7 — Deliver changes in view order

### 7A — Publish committed geometry

**Gate passed on Linux.** [Placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
groups consecutive changes in a reusable root buffer. [Delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
validates attachments and membership before reading committed rectangles.
The [replay](native-layout-qualification.md#committed-geometry-on-linux)
preserved all 921 steps. A separate semantic frame preserves the previous
value until arrangement and the value chosen by an override. Pixel
alignment stays in the
[publication layer](view-pixel-alignment-plan.md#phase-9--views-on-the-backing-stores-pixels).

In the [comparisons](native-layout-qualification.md#live-comparison-with-grouped-delivery),
first-of-256 allocation requests fell from eleven to two. Frame assignment
fell from about 110 to 77 µs. Preparing the changes added about 4 µs
through placement. The full operation fell from 153 to 125 µs. Shaped
resize kept its solver lead and still lost through delivery.

### 7B — Batch geometry invalidation

**Gate passed on Linux.** [Both runs](native-layout-qualification.md#batched-geometry-invalidation-on-linux)
reduced delivery cost on the four target cases. The replay preserved
dirty identities and reduced ancestor updates from 150,355 to 97,658.
Live wins stayed at two of 36.

Accumulate geometry changes during synchronous root delivery. Combine
repeated [ancestor updates](../../../frameworks/ui/Sources/NucleusUI/View.swift)
where they share a path. Preserve dirty child identities, generation order,
per-view animation policy, damage and active text input geometry. Flush
pending work before an observer needs it. Keep callback edits queued
for the next pass.

**Gate.** Reduce repeated ancestor visits and time through delivery on
first-of-256, wrapping, 341-view resize and text reflow. Recheck the
6B [tail](native-layout-qualification.md#first-sibling-tail) against
the original budget. Keep launch and step identity when inspecting
slow edits. Compare ancestor updates with new dirty child insertions.
Use an attached frame handler to check notification coalescing.
Measure root frame mutation on
limits and percentage resizes. Verify damage, animation, focus,
accessibility, hit testing and scroll anchors with shaped text in the
application and shell.

### 7C — Schedule only affected layout hooks

**Gate passed on Linux.** The [scheduler replay](native-layout-qualification.md#scheduling-pending-layout-hooks-on-linux)
preserved both hooks in 256-sibling edits and reduced visits from 257
to two. Last-sibling time fell from 14.6 to 3.9 µs. Track dense
scheduling overhead on the 341-view resize and the mixed feed.

Use pending layout requests to reach dirty branches directly in
[`layoutIfNeeded()`](../../../frameworks/ui/Sources/NucleusUI/ViewLayoutAndDisplay.swift).
Preserve parent-before-child order, manual and foreign children, scroll
documents and hooks scheduled without a geometry change. Revalidate
membership after callbacks. Settle reentrant work before display.

**Gate.** Trace scheduler visits separately from solver visits. Show
that editing the last sibling skips clean siblings at increasing fanout.
Preserve both hooks while reducing the 257 visits at fanout 256.
Keep clean calls free of solver work. Compare first and last edits,
bar reorder, recycling and full resize through the final callback.

## Phase 9 — Extend incremental solving

Use the [incremental checks](native-layout-qualification.md#incremental-layout-checks)
after each algorithm change. Recompute the affected container when
independence cannot be proved. Compare both solving and delivery.

### 9A — Reuse default flex lines

**Gate passed on Linux.** [Flex reuse](native-layout-qualification.md#flex-line-reuse-on-linux)
preserved assignments around shrink and stretch. Skipping a frozen
prefix reduced the 256-item cascade from 699 to 646 µs. The worst
case remains quadratic. Both runs retained two common live wins.

Extend [flex reuse](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Flex.swift)
to the default shrink factor of one and stretch alignment. Use resolved
free space, limits, cross extents and baseline groups to determine which
siblings depend on an edit. Recheck that decision when a line crosses
from spare space into shrink, a maximum changes owner or a stretched
child receives a new cross size.

For coupled lines, measure an active set of unfrozen items with resolved
limits and factors. Preserve source order, violation selection and
fractional factors. Count all scans, including work to maintain the set.

**Gate.** Compare independent edits, redistribution, reversed lines and
successive freezes at 16, 64 and 256 items. Preserve the single stretched
measurement in default columns. Recheck the first-of-256 p99 regression
from 6B through frame delivery. Keep the active set only if the full
operation improves without changing logical results.

### 9B — Reflow from the first affected line

**Gate passed on Linux.** [Wrap convergence](native-layout-qualification.md#wrap-convergence-on-linux)
uses committed origins to restart and stop reflow. Both axes matched
fresh layout. The full-width cascade still moves every sibling and
costs slightly more. Resize retained its earlier gains.

Retain line boundaries and the contributions needed to restart wrapping.
Account for a child moving onto the preceding line. Stop when membership,
remaining inputs and offsets converge. If only a common translation remains,
reuse downstream local geometry and deliver the moved results. Recompute
coupled lines when cross-axis distribution changes.

**Gate.** Compare edits, reorder, narrowing and widening with fresh views.
Preserve the Phase 5 wrap narrowing gains. Check sizing visits as well as
the two leaf measurements at wrapped depth 16. A surviving provisional
offer can still cause repeated distribution.

### 9C — Update dependent grid tracks

**Linux results.** [Grid resize](native-layout-qualification.md#grid-resize-on-linux)
skips 32 sizing visits in each ranked grid and avoids materializing
uniform integer tracks. The 1,024-track resize fell to 2.72 µs.
Intrinsic edits add three allocation requests. Timing includes 9D.

Keep cell placement while membership and placement rules remain valid.
Follow changed contributions through spanned columns, new width offers,
width-sensitive row heights, baseline groups and downstream offsets.
Recompute coupled tracks together. Rebuild placement when auto-placement,
order or spans invalidate it.

**Gate.** Measure grid separately from flex. Compare fixed, intrinsic,
fractional and spanning tracks through edits and continuous resize.
Isolate the [1,024-track resize regression](native-layout-qualification.md#live-comparison-with-the-root-queue)
with an empty edit queue.
Keep extra track storage only where it beats rebuilding with the
[existing bitmap](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Grid.swift),
including preparation and removal.

### 9D — Reuse results across independent proposal changes

**Linux results.** [Resolved bounds](native-layout-qualification.md#resolved-bounds-on-linux)
preserve exact measurement offers and skip independent root assignments.
All 833 UI tests passed. One common live lead repeated.

Track which proposal inputs a result consumed, including dependencies
inherited from descendants. Reuse only when every relevant input still
matches. Treat opaque leaf measurements conservatively. Keep query and
assignment validity separate.

**Gate.** Vary one input at a time, then combine edits with continuous
resize. A change to an unused axis must skip independent work. Verify
percentage bases, intrinsic modes, limits, wrapping, shaped text, direction,
environment and baselines against fresh trees. Include the cost of recording
dependencies and the memory retained after a width sweep.

## Phase 8 — Reduce view and hierarchy costs

### 8A — Reduce ordinary view storage

**Linux results.** [View storage on Linux](native-layout-qualification.md#view-storage-on-linux)
moves accessibility storage to first mutation. Weak slots improved removal.

Measure [view construction](native-layout-qualification.md#construction-and-delivery-checks)
separately from layout attachment. Profile eager allocations and move
infrequent capabilities out of the common view record where the full
operation improves. Compare contiguous fields with paged records under
actual access patterns. Preserve stable slots and bounded capacity.

**Gate.** Compare small roots, the feed and the 5,461-view mount. Report
allocation requests, retained and peak bytes, first use of deferred state,
first delivery and the number of resizes needed to repay preparation.

### 8B — Batch hierarchy changes

**Linux results.** [Hierarchy changes on Linux](native-layout-qualification.md#hierarchy-changes-on-linux)
use one native child index. Large mount fell to 28.87 ms across 8A and 8B.

Reserve known child counts, compile rules once per attachment and avoid
repeated invalidation of unmeasured ancestors. Apply bulk changes in
native order. A query during construction must see the current hierarchy.
Preserve identity across reorder, recycling and transfer between roots.

**Gate.** Reduce construction and mutation time through first delivery
and subsequent edits. Exercise intermediate queries, bar edits, both
recycle directions and repeated mount cycles. Charge deferred work to
the first operation that uses it.

### 8C — Release root storage together

**Linux results.** [Root retirement on Linux](native-layout-qualification.md#root-retirement-on-linux)
releases orphaned pages without moving survivors. Removal improved on all three trees.

Release the store as a unit when its last consumer goes away. Retire
individual attachments when a detached subtree, moved view or pending
callback survives. The store must never own the view hierarchy.

**Gate.** Improve removal on all three ranked trees. Verify independent
measurement of survivors, rejection of stale deliveries, contraction
after partial removal and release of every root across repeated cycles.

## Phase 10 — Optimize measured hot paths

**Linux results.** [Display damage](native-layout-qualification.md#display-damage-on-linux)
reduced 341-view resize from 170 to 119–121 µs. Both trials preserved
the geometry and change replays. Variability at p99 remains open.

Profile remaining losses by operation. Inspect optimized Swift for
copying, reference traffic, dispatch and exclusivity checks. Test compact
records, contiguous columns, borrowing and uniquely owned buffers where
the profile justifies them. Measure scalar algorithms before testing SIMD on
independent contiguous bounds, factors or translations. Include packing,
partial vectors, small groups and delivery. Preserve logical precision
and reduction order. Follow the [CPU and GPU experiment criteria](native-layout-plan.md#cpu-and-gpu-experiments)
and keep synchronous layout on the CPU.

**Gate.** Keep a change only with a repeatable gain through delivery.
Check small trees, deep traversal, memory, tails and code size. Isolate
compiler changes from data representation and algorithm experiments.

## Phase 11 — Qualify the integrated engine

**Linux checks.** The 372-task selection including the validation-only
adapters matched its warm plan. Geometry, direct delivery, Chromium
and shaping replays matched Phase 7A byte for byte. The local Linux
driver checks ordered delivery before starting timed trials.
[Both Linux runs](native-layout-qualification.md#integrated-qualification-on-linux)
led on two common operations and one grid operation against retained
frames. They met 28 budgets twice. The solver led on three common
operations and the same-view comparison on ten. Keep the gate open.
Address first-edit latency, full-row updates and hierarchy insertions
before repeating qualification. Preserve the measured controls, including
the faster single-pass substitution adapter, for the next round.

## Phase 12 — Attribute execution costs

**Linux result.** The [Phase 11 baseline](native-layout-qualification.md#integrated-qualification-on-linux)
and [Phase 13 comparisons](native-layout-qualification.md#compiled-lines-on-linux)
established the fixed and equal-share strategies first. The
[diagnostic replay](native-layout-qualification.md#execution-costs-on-linux)
separates first use, refits, sizing, placement, delivery and scheduling.
The first and warm leaf edits visit the same path. First use grows
seven buffers. A bar insertion still places every child. An edit at
the start of a wide line spends more time delivering frames than placing
them. Clean calls skip the solver. Keep the unresolved first-use costs
with Phase 18 and the probes outside ranked samples.

## Phase 13 — Compile container strategies over dense storage

**Linux result.** Compiled child roles select direct prefix placement
for fixed lines and a single retained cross extent for equal shares.
Both write into the existing assignment buffer. The
[line comparison](native-layout-qualification.md#compiled-lines-on-linux)
records the remaining allocations and the costs through frame delivery.

Extend the root store and compiled rules from Phases 3 and 4. A
container program consists of a strategy, its input dependencies and
the numerical data it needs. Select it when rules or membership change.
Recheck proposal-dependent conditions at execution. Dispatch once per
container. Keep identity, lifetime and callbacks on the existing views.

Start with fixed extents and prefix positions, then equal flexible
shares where constraints permit direct distribution. Retain the general
algorithm for interacting constraints. Share arithmetic and publication
across strategies. Choose by semantics, independent of fixture identity.

Measure compact records against contiguous columns for extents, origins,
factors, limits and dirty ranges. Compare Swift 6.4 owned buffers and
borrowed spans with existing scratch. Keep data that is always consumed
together adjacent. Bound retained capacity after shrink and reparenting.

**Gate.** Show repeatable savings through delivery on the chosen lines.
Target zero solver allocations on warmed unchanged-capacity passes.
Report cold mount, retained bytes, small-tree cost and teardown. Test
strategy changes after style edits, direction changes and mixed manual
and arranged children. Remove redundant representations.

## Phase 14 — Reuse constraint solutions across resizes

**Linux result.** [Constraint reuse](native-layout-qualification.md#constraint-reuse-on-linux)
keeps the existing rule storage. Percentage lines check free space
before skipping shrink. Equal positive bases with unit factors and
one bounded leading item test the unconstrained share against the
retained interval. Ordered upper caps advance the first active item.
The 256-item cascade fell from 32,896 share checks to 511 plus 6,790
weight reads. Unproven cases keep general distribution.

**Gate.** Row and column sweeps matched fresh frames and offers on
both sides of the bounds, including adjacent representable values,
reversals, text invalidation and a query before assignment. All 921
replay steps preserved measurements, placement and delivery counts.

## Phase 15 — Repair container state after hierarchy edits

**Complete on Linux.** Each attachment intersects the unchanged ends of
successive edits. Definite independent lines resume at the first affected
ordinal and stop once a preserved suffix has its committed position and
ordinal. Pending descendant edits force inspection of the current order.
Dependent lines recompile against all current rules, including constraints
on a child that moved away from the first position.

**Gate.** [Hierarchy repair](native-layout-qualification.md#hierarchy-repair-on-linux)
reduced bar insertion from 48 plans to one, leaving 47 siblings untouched.
The replay checks cover reorder, detach and both recycling directions.
UI tests exercise repeated moves, pending edits, detached survivors,
reentrant callbacks and stale deliveries.

## Phase 16 — Repair wrapping lines and grid tracks

**Complete on Linux.** Independent wrapping retains ranges, occupied
extents and cross origins. A surviving break can move a line as a unit.
Placement still emits individual child translations for Phase 17.
Intrinsic grids retain column contributions and row metrics at the
resolved area width. Rebuild placement after order or placement edits
and redistribute coupled tracks in span order.

**Gate.** [Wrap and grid repair](native-layout-qualification.md#wrap-and-grid-repair-on-linux)
recomputed one of 16 lines on a local edit and nine on a spill. A local
paragraph edit requested one row probe. Fresh-tree tests covered
implicit and explicit placement, spans, baseline groups and transfers.
Shaping and occupancy checks passed. Both Taffy modes remain ahead on
all four dirty grid operations.

## Phase 17 — Publish geometry in transactions

Phase 7's ordered delivery groups now carry native indices through
arrangement. The layer publisher consumes contiguous damage together
with sparse edits. Custom arrangement and per-view policy still run
in order. Structural mutations invalidate the indices.

**Linux result.** The [delivery checks](native-layout-qualification.md#geometry-transactions-on-linux)
covered callback visibility, active input, first accessibility publication,
retry and a clean next pass. Delivery fell on all five targets.
Keep first-access timing and teardown tails in final qualification.

## Phase 18 — Reduce first-use and small-layout costs

Isolated refits keep up to eight ancestor references and one assignment
local. A single delivery can proceed without allocating a buffer.
Clean scheduling roots return before resolving the connected root.
Forks and deeper paths still use the iterative traversal.

**Linux result.** The [first-use checks](native-layout-qualification.md#first-use-and-small-layouts-on-linux)
cover paired mount and first edit, repeated edits, clean calls, four
children, depth, pre-placement measurement and first accessibility
mutation. The first leaf edit dropped from seven allocation requests
to zero. Keep its latency open through final qualification.

## Impact order after Phase 18

Prioritize expected savings through display readiness across operations.
Use the [Phase 18 cost breakdown](native-layout-qualification.md#remaining-costs-after-phase-18)
to distinguish large costs from work we can plausibly remove. The figures
below describe measured work or gaps. They overlap and cannot be added
as predicted savings. Revise later priorities after each accepted change.

| Phase | Estimated impact | Reason for this position |
| --- | --- | --- |
| 19. Dense solver access | Very high, broad | Both placement and sizing repeatedly resolve the same views. Establish safe access for geometry and retained container data first. |
| 20. Shared geometry | Very high, broad | Applying the result costs 45 µs on first of 256 and 58 µs on 341-view resize. Preserve callbacks while removing duplicate writes. |
| 21. View storage and lifetime | Very high on mount and removal | Construction alone costs 17.2 ms on cold mount. Establish geometry ownership before shrinking views. |
| 22. Persistent container programs | High on repeated distribution | Layout costs 113 µs on all feed rows and 57 µs on track resize. Retain only work that survives input changes. |
| 23. Direct small layouts | High for six same-view losses | Four-child, limits and percentage operations need roughly 17–32% lower medians to match. Reuse the programs from Phase 22. |
| 24. Retained translations | High on long runs, conditional | Shifting siblings touches 256 views. Savings depend on how many positions must be observed individually. |
| 25. Dependency tracking | Potentially high, lower confidence | Known single-edit paths already win. Target residual work on batches and resize once range costs are visible. |

Use [execution cost checks](native-layout-qualification.md#execution-cost-checks)
for each phase. Start with the smallest representative workload named
in its gate. Record the proposed mechanism, expected counter change and
comparison before implementation. Compare against the last accepted
implementation and Phase 18. Require the predicted reduction in work
and a repeatable end-to-end gain on the target. Investigate any lost
lead, budget, tail regression or increase in retained memory. Reject
changes that only move work to another stage, client or later frame.
Record rejected experiments and their reopening conditions. A later
phase uses the surviving design, even if its planned prerequisite failed.

The first competitive milestone is leadership on the same NucleusUI
views across 36 common and six supported grid operations. Repeat that
comparison before claiming a lead. Report the solver and original live
comparisons independently throughout. Reaching this milestone leaves the
[final gate](#phase-35--final-qualification) in force.

## Phase 19 — Traverse dense layout records

Completed on Linux. The existing attachment slot doubles as the dense
index inside a proven prefix. Keep view references on the stacks and
resolve the current attachment outside that prefix. Compaction shortens
the proof without scanning. Fixed line probes read rules and cached
metrics together. Root translations borrow one uniquely owned page at
a time while native ordinals and record tokens agree. Mixed children
use ordinary placement. End each borrow before invoking view code.

The [Linux runs](native-layout-qualification.md#dense-record-traversal-on-linux)
cut page resolutions from 267 to 17 for first of 256 and from 970 to
842 for all feed rows. Both solve and live medians fell twice. Ten
common solve leads repeated. Delivery still cost over six times the
first-sibling solve. Carry mount heap growth into Phase 21.

## Phase 20 — Share committed geometry

Completed on Linux. The view owns one committed rectangle. Arrangement
validates and updates it in place, preserving independent logical results,
overrides and exiting frames. Publication takes a canonical Rect snapshot
and retains the previous accepted layer state until the transaction succeeds.
Keep the Phase 17 damage intervals and per-view callbacks.

The [Linux comparison](native-layout-qualification.md#in-place-frame-commits-on-linux)
preserved all 28,374 deliveries and avoided rewriting dimensions for
7,057 translations. First of 256, wrapping and 341-view resize improved
in both live runs. The headless publication workload charges first reads,
all layer frames and the following clean pass. Keep the measured cost
of publishing changed layers visible alongside future layout savings.

## Phase 21 — Reduce view construction and retirement

Complete. Views share default rules, compile authored layout on write
and allocate optional capabilities on demand. Fresh lists reserve
membership together when intermediate changes are unobservable.
Detached leaves keep their published geometry without a store.
Retire unowned records synchronously and preserve surviving branches.

The [Linux measurements and structural element review](native-layout-qualification.md#view-construction-and-retirement-on-linux)
show lower combined mount, first edit and removal medians on all three
trees. Cold fell to 21.30 ms from 27.41–28.03 ms and mounted heap
fell 36%. All 855 UI tests passed. Keep native view identity and the
NitroUI binding prerequisite.

## Phase 22 — Retain container programs

Completed on Linux. Retain the existing fixed and equal strategies,
patch compatible flexible operands and skip clean ends. Share ordered
grid inputs and column bases. Reuse stretched rows inside a proven
interval between breaks. Rebuild outside the proof.

The [Linux checks](native-layout-qualification.md#container-programs-on-linux)
cut full feed plans from 192 to 128 and skipped 153 of 192 stretch
redistributions. Span resize led Taffy in both solve runs. Grid setup
and the cold first edit cost more. Both remain visible in qualification.

## Phase 23 — Execute small leaf containers directly

**Complete.** Retained distribution writes final assignments into native
leaf slots for up to 64 children. Fixed refits can publish up to 64
affected slots directly. Longer or unproven work uses iterative traversal.
Both paths share distribution and preserve measurement before publication.

**Gate.** The [Linux sweep and repeats](native-layout-qualification.md#direct-leaf-lines-on-linux)
reduced all six target medians without increasing median allocations.
Cold first edit improved but still missed budget. Both four-child tails
missed once. Fresh controls cover intrinsic sizing, overflow, fractional
geometry, baselines, queries, visibility and hierarchy transitions.

## Phase 24 — Retain sibling translations

Completed on Linux. Retain one exact range shift during delivery. Commit
changed axes immediately and finish the range before observers. Keep
individual arrangement for subclasses and incompatible policies. No
offset survives a pass or requires repair after hierarchy changes.

**Gate.** The [plain-view controls](native-layout-qualification.md#sibling-translations-on-linux)
improved first of 256 and wrap with all frames read. Full layer consumption
showed smaller gains and little change on bar and recycling. The ranked
fixtures override every arrangement. Keep their eager delivery and
charge any longer retention to [UI layer publication Phase 4](incremental-ui-layer-publication-plan.md#phase-4--consume-retained-sibling-translations).

## Phase 25 — Track dependencies across edits

Completed on Linux. Grid cells retain whether tight dimensions alone
determine their final contribution. A local mask orders intrinsic leaf
edits and stops propagation when their contributions hold. Measured
lines and widening wraps skip proven stationary children. No persistent
cross-item graph is needed.

**Gate.** The [Linux replay](native-layout-qualification.md#dependencies-across-edits-on-linux)
removed 64 measurements per shared-track resize, 32 placements per
full feed update and all 18 placements on the stable two-branch edit.
All 931 steps preserved frame writes and retained scratch bytes.
Keep the full walk when a proof fails.

## Execution order after Phase 25

Remove repeated work before tuning individual instructions. In the
[Phase 25 Linux runs](native-layout-qualification.md#dependencies-across-edits-on-linux)
Aufbau led 18 of 36 common operations on identical views, 11 of 33 in
the solver and three of 36 against retained frames. It met 33 of 38
live budgets twice. The same-view comparison left 11 losses and seven
unresolved common rows. The two span edits led and four grid rows
remained unresolved. Keep improving grid alongside the common cases.

The table maps all 18 common rows without a repeated lead to their
first investigation. Some share causes. The estimates describe the
reach of each change. Measure the remaining opportunity again after
each phase using the [comparison procedure](native-layout-qualification.md#competitive-gap-review).

| Phase | Potential impact | Primary evidence |
| --- | --- | --- |
| 26. Cache policy and keys | High if offers recur | Attribute misses on restore, shaping, grid probes and inbox before changing what the solver requests. |
| 27. Fused execution | Very high | First and last of four, limits grow, shrink and restore. Remove repeated passes over final assignments. |
| 28. Replaceable operands | Very high | Percentage resize, all feed rows and shared tracks. Preserve the work common to successive offers. |
| 29. Record layout | High | Use the fields read by the surviving algorithms to reduce traffic on broad solves and mount. |
| 30. Incremental mutation | High | Update those records in place. Protect bar, wrap, single edits and span leads while reducing feed work. |
| 31. Attachment lifetime | High | Mount and removal on cold, 341 views and feed. Account for first use and surviving views. |
| 32. Entry cost | Medium to high | Clean bar, tree, wrap, words, shaped text and both grids. Revisit small dirty layouts and cold first edit. |
| 33. Gap review | Decision | Locate each remaining loss and unresolved row before selecting kernels. |
| 34. Numerical kernels and parallel batches | Conditional | Optimize measured residual work on stable storage. |
| 35. Qualification | Verification | Repeat all comparisons and resolve platform and consumer evidence. |

Profile throughout. Start Phase 26 by reproducing the cold first-edit
regression and attributing slow launches on 341 views. Carry these
controls through every step. Compare each isolated change with the
last accepted design and keep Phase 25 as the cumulative baseline.
Use the [phase acceptance rules](#impact-order-after-phase-18) throughout.
When a hypothesis fails, record the limit and the evidence needed to
reopen it. Remove the experiment and update downstream prerequisites.

## Phase 26 — Adapt measurement caching and compact keys

1. Trace [cache](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutState.swift)
   requests per attachment and intent. Separate assignment reuse,
   provisional sizing and explicit queries. Classify first use,
   invalidation, incompatible offers and displacement. Replay the
   request stream offline with unlimited capacity between invalidations
   to bound recoverable misses. Weight misses by measured work saved.
   A cheap leaf and a shaped paragraph have different costs.
2. Hold replacement fixed. Measure key comparison and payload stride.
   Pack presence and mode tags and remove duplicated fields only where
   the original equality can be reconstructed. Preserve full precision,
   indefinite axes, percentage bases, bounds, direction and environment.
   Verify any compact discriminator against the complete inputs.
3. Hold representation fixed. Compare the current intrinsic entry and
   eight bounded slots with a bounded policy that admits returning
   offers at the expense of one-use entries. Try second chance within
   an intent only where the trace predicts reuse. Preserve the committed
   assignment and protect explicit queries from provisional churn.
   Allocate on demand. Start within the existing per-attachment byte
   budget and count spare capacity and replacement metadata.
4. Revisit the [returning-width trial](native-layout-qualification.md#separate-measurement-and-placement-on-linux)
   against the shaping contract. Classify each removed call using a
   fresh measurement at the same inputs. Keep the existing replay gate
   until a separately reviewed oracle can distinguish legal reuse from
   a skipped required callback. Preserve invalidation and delivery order.

**Gate.** Exercise alternating and continuously changing widths, nested
stretch, grid probes, inbox query then restore, one representable step
of width change, font changes and detach then reattach. Require exact
metrics, baselines and overflow, bounded growth and unchanged query
isolation. Accept a policy only for fewer costly misses and a repeated
live gain. Judge smaller keys independently on bytes and execution time.
If reuse is already exhausted, carry the measured lookup cost to Phase 29.

## Phase 27 — Fuse final sizing, placement and delivery

Start with the [small leaf lines](native-layout-qualification.md#direct-leaf-lines-on-linux)
that already write final assignments directly. Count how often sizing,
placement and [delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
read the same slot or reconstruct a rectangle. Establish a single
internal operation that consumes a final assignment, computes geometry
once and records the change in view order.

1. Prove eligibility before writing. Require stable membership, known
   origins, resolved constraints and no outstanding measurement or
   baseline dependency. Leave query and provisional sizing read-only.
2. Start with fixed siblings, then apply the same operation after
   flexible distribution settles. Extend to larger groups only if the
   complete pass benefits. Reuse the general distribution arithmetic.
3. Preserve the point at which observers see geometry. Stage ordered
   changes until all required measurements finish. Commit directly
   only where unobservable. Keep subclass arrangement, reentrant edits
   and attachment validation in the normal delivery contract. Fall back
   before the first write if the proof fails.

**Gate.** Reduce visits, intermediate writes and live time on four
siblings and limits. Check unchanged frames, translated ranges, hidden
children, mixed policies, dirty callbacks and a move between roots.
Compare just below and above the existing direct path limit. Require
identical observer traces and no extra flush on the next clean pass.

## Phase 28 — Replace operands in retained container programs

Extend [Phase 22](#phase-22--retain-container-programs) to separate
stable membership, rule dependencies and evaluation order from changing
inputs and outputs. Use ordinary typed records for each existing
strategy. Keep one solver and one authoritative child order.

1. Trace rebuild reasons. Begin with percentage resize. Retain the
   rule and its basis dependency. Replace the resolved value when the
   basis changes, then evaluate only dependent bounds and assignments.
2. For limits and feed rows retain participating indices, factors and
   resolved constraints. Reuse a distribution only while the active
   constraints still hold. Recompute from original inputs on a change
   of free-space sign, clamp set or stretch eligibility. Avoid drift
   across repeated shrink and restore cycles.
3. Apply the same dependency rules to wrap breaks, grid contributions,
   spans and baselines. Reuse only within proven intervals. Rebuild the
   affected program on incompatible style, direction or membership.
   Keep simple containers free of unused dependency tables.

**Gate.** Record rebuilt programs, operands replaced, constraints
visited and measurements per edit. Require fewer evaluations and lower
live cost on the targeted family. Sweep breakpoints in both directions,
including fractional values immediately on either side. Compare mounted
bytes and the number of resizes needed to repay preparation against
observed drag, feed and inbox traces.

## Phase 29 — Reduce hot record traffic

Trace field reads and writes by stage in the
[root store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift).
Measure actual strides and capacities, including optionals and array
storage. Separate frequently accessed identity, dirty state and geometry
from occasional query, overflow, baseline and strategy data only where
access patterns justify it.

1. Inventory every retained copy of the proposal, child extent and
   rectangle. Document which value survives invalidation, a query,
   delivery and detach. Preserve distinct pending and observable values
   while they can differ. Remove equal copies or reconstruct derived
   fields from a stable owner.
2. Compare a compact record with separate contiguous columns for fields
   visited together. Charge extra indexing, sparse storage, growth and
   compaction. Keep attachment checks on every access across callbacks.
3. Reuse temporary storage across containers with explicit lifetime
   bounds. Verify deep iterative traversal and release oversized storage
   after shrinking. Keep layout precision and public values unchanged.

**Gate.** Show lower bytes touched and measured live gains on broad
mount, 341-view resize or feed. Report retained and peak memory on
small, wide and deep trees, including repeated grow and shrink. Check
frame reads during callbacks, detached geometry, slot reuse and moves.
Reject savings paid back through extra allocations or indirect reads.

## Phase 30 — Mutate retained programs incrementally

Use the existing dirty links and membership ranges to identify changed
operands. Coalesce edits until a query or layout needs the new values.
Keep mutations synchronous wherever the view contract observes them.

1. Patch a compatible intrinsic or style edit at its current ordinal.
   Propagate changed size, baseline, overflow and placement dependencies
   independently. Stop only when every input consumed by the parent
   holds. Preserve delivery work below the stopping point.
2. Repair inserted, removed and moved ranges using stable attachment
   identity. Invalidate stale ordinals before following dirty links.
   Repair both owners on reparenting. Process dependent lines and
   tracks in order until the remaining state matches the retained tail.
3. Measure sparse repair against full evaluation across edit densities.
   Choose the crossover from affected work. Use full evaluation for
   ambiguous membership, unsupported dependencies or dense changes
   where repair costs more.

**Gate.** Count repaired operands, copied elements, ancestors reached
and suffix visits. Demonstrate smaller work and lower live latency on
partial feed updates, bar mutations or wrapping edits. Check adjacent,
disjoint, repeated and cancelling edits, query between edits, two dirty
roots, all rows changing and an unchanged contribution with new content.
Protect the existing sparse and dense wins.

## Phase 31 — Reduce attachment and retirement work

Separate view construction, authored rules, hierarchy linking, slot
installation, first solve, first edit, unlink and destruction. Compare
the same views across engines to isolate shared costs. Repeat with
stock views and observable subclasses.

1. Extend [Phase 21](#phase-21--reduce-view-construction-and-retirement)
   by reserving the final record storage for a known subtree and
   initializing each participating slot once. Avoid intermediate
   defaults immediately replaced by authored values.
2. Retire contiguous ranges together where lifetime and order permit.
   Release measurements, programs and links synchronously. Keep
   externally retained descendants usable with their last geometry.
   Verify old callbacks cannot reach a reused attachment.
3. Measure repeated mount, recycling and partial moves with survivors.
   Charge deferred initialization to first use and any outstanding
   cleanup to removal. Preserve native identity and the single hierarchy.

**Gate.** Reduce allocations or initialized bytes and improve the
targeted lifetime operation on cold, 341 views and feed. Inspect the
per-launch mount plus first-edit sum, teardown tails, peak heap and
post-removal retention. Exercise observation, focus, accessibility and
layer ownership during detach. Reject work shifted to the next frame.

## Phase 32 — Minimize clean and small layout setup

Attribute entry cost to scheduling, root validation, proposal resolution,
scratch acquisition, strategy selection and delivery. Measure the timing
floor separately. Keep the ranked clock boundaries unchanged.

1. Check the minimum sufficient proof of a clean pass before resolving
   styles or acquiring scratch. Include proposal and environment
   changes, pending delivery, visibility and reentrant work. Prove every
   relevant mutation invalidates the shortcut.
2. Delay general traversal setup until the selected strategy requires
   it. Reuse the Phase 27 operation for short dirty lines. Distinguish
   first-use initialization from repeated entry cost in a fresh process.

**Gate.** Count eliminated accesses and allocations. Require a repeated
gain beyond the paired noise threshold. Cover all clean rows, four
siblings, limits, percentage resize and the cold first edit. Exercise
clean after query, resize, move and callback invalidation. Retain an
unresolved classification when the timer obscures the difference.

## Phase 33 — Review remaining competitive gaps

Repeat the [competitive gap review](native-layout-qualification.md#competitive-gap-review)
on the complete surviving implementation. For each remaining row,
identify the fastest supported provider, remaining work and the largest
measured cost that can actually be removed. Separate shared view costs,
solver work, adapter overhead and downstream layer publication.

**Gate.** Aim for at least 30 of 36 repeated same-view common wins
before dedicated kernel tuning. Report the other intermediate targets
alongside it. Below 30, identify the missing wins and revise this plan
before proceeding. At any score, schedule further structural work first
when a measured opportunity can close a gap. If only unavoidable work
or measurement noise remains, document the evidence and leave the
affected rows open. Send independent layer costs to the
[publication plan](incremental-ui-layer-publication-plan.md).

## Phase 34 — Specialize measured numerical kernels

Select candidates from the Phase 33 profiles. Estimate the best possible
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

## Phase 35 — Final qualification

Compare the complete engine with the Phase 11 baseline and report the
[intermediate and final targets](native-layout-qualification.md#execution-cost-checks).
Repeat the [module and consumer checks](native-layout-qualification.md#module-and-consumer-checks)
and all 19 live workloads, including total inbox cost and teardown.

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
