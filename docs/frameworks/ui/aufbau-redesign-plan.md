# Aufbau inside NucleusUI

Status: active. Phases 1 through 7 passed on Linux.
Phases 8 through 10 have Linux results. Phase 11 established the
[Linux baseline](native-layout-qualification.md#integrated-qualification-on-linux).
Phase 13 has [Linux results](native-layout-qualification.md#compiled-lines-on-linux).
Finish Phase 12 attribution before Phase 14. Phase 20 owns final qualification.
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

The fixed and equal-share comparison ran first with Phase 13. The
first-edit, clean-call and wider attribution work remains open.

Start with the [Phase 11 scorecards](native-layout-qualification.md#integrated-qualification-on-linux)
and follow the [comparison procedure](native-layout-qualification.md#execution-cost-checks).
Explain why the first cold edit costs about 16 µs against 6 µs warm
and why bar insertion spends about 17 µs in layout for one delivery.
Separate first-use allocation, buffer copying, rule selection, arithmetic,
publication and scheduling. Compare one feed row with all rows and a
four-child line with 256 children. Measure the clock and unchanged
viewport assignment separately for clean calls.

Classify containers by actual style and dependency patterns in the
diagnostic replay. Prototype a fixed line and a flexible line over the
same recorded inputs. Include preparing their records, invalidating
them and publishing results. Keep prototypes in validation code.

**Gate.** Account for time and work by stage on each affected trace.
Record unexplained costs explicitly. Select the first production
strategy using measured coverage, avoided work and preparation cost.
Keep instrumentation outside ranked samples.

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

For independent flexible shares and percentages, retain the terms that
depend on available space and the interval where the same constraints
remain active. Evaluate those terms directly while the proof holds.
Recompute affected bounds when a limit activates or releases. Track
unfrozen items for cascading clamps. Measure worst-case work as item
count grows.

Preserve evaluation order and precision. Reject algebraic rewrites that
change rounding, saturation, measurement offers or line breaks. Fall
back to general distribution for indefinite inputs, uncertain boundaries
or changed intrinsic dependencies. A size query cannot alter committed
geometry or consume a pending edit.

**Gate.** Sweep both directions through each bound, including adjacent
representable values, alternating widths and text changes. Match fresh
layout exactly. Report limits, percentages, freeze cascades and the
number of resizes needed to recover compilation cost.

## Phase 15 — Repair container state after hierarchy edits

Carry append, insert, detach, move and replacement through membership
invalidation with their affected indices and attachment identities.
Update the container program in native order. Preserve independent
measurements and repair prefix positions from the first changed slot.
Stop when the remaining order, inputs and offsets match. Redistribute
all dependent shares when free space changes. Merge edits before a
flush without losing removals or cross-root transfers.

**Gate.** An independent append leaves prior placements untouched.
Compare insert, detach, reorder and both recycling directions including
mutation and delivery. Test repeated moves, pending edits, detached
survivors and reentrant callbacks. Reject stale attachment identities.

## Phase 16 — Repair wrapping lines and grid tracks

Apply the edit ranges to the line breaks and grid contributions retained
in Phase 9. Keep the inputs that determine each break, occupied range,
span and baseline. Restart at the earliest affected dependency. Reuse a
suffix only when its incoming state and remaining membership agree.
Record a common translation when only positions change. Rebuild the
affected axis when an intrinsic contribution or auto-placement change
can propagate across tracks.

**Gate.** Measure local edits and full cascades separately. Cover wrap
narrowing and widening, shaped reflow, explicit and implicit placement,
spanning items and shared tracks. Count recomputed lines, probes and
changed frames. Preserve shaping and bound occupancy storage. Compare
all six grid operations against both Taffy modes.

## Phase 17 — Publish geometry in transactions

Extend Phase 7's ordered delivery groups to describe a translated range
or a contiguous set of new rectangles. Use one transaction to apply
eligible updates to views and layers and propagate shared damage.
Split ranges wherever custom arrangement, animation policy, clipping,
manual children or changed metadata require individual handling.
Preserve sibling reads at each callback, deferred edits, accessibility
and text input geometry. Keep the observable commit order unchanged.

**Gate.** Run the [delivery checks](native-layout-qualification.md#construction-and-delivery-checks).
Measure first and last of 256, all feed rows, wrapping and 341-view
resize through display readiness. Include encoding and consuming
ranges. Show lower delivery cost without shifting work into the next
pass, first accessibility access or teardown.

## Phase 18 — Reduce first-use and small-layout costs

Revisit Phase 12 attribution after the representation changes. Trace
the first allocation, copy or initialization on a cold edit. Eliminate
avoidable setup. Charge any preparation moved into construction to
mount. Let eligible small containers execute directly using bounded
local storage. Preserve iterative traversal for arbitrary depth.
Check whether an already clean root can return earlier while respecting
pending manual hooks and deferred edits.

**Gate.** Report mount plus first edit from paired samples, first edit
alone, sustained edits, clean calls and four-child lines. Compare p50
and p99 with frozen budgets. Include depth safety, a query before first
placement and the first accessibility mutation.

## Phase 19 — Specialize measured numerical kernels

Use optimized Swift output and profiles to locate remaining dispatch,
copies, reference traffic and bounds checks. Test borrowing and
specialization independently. Coordinate any change to cross-module
optimization or library evolution with the
[native Swift deployment plan](../../collider/native-swift-deployment-plan.md).
Rebaseline each build policy separately.

Compare scalar code, compiler vectorization and explicit SIMD on
independent contiguous calculations. Include packing, short runs,
partial vectors and publication. Keep GPU and parallel execution
deferred under the [CPU and GPU criteria](native-layout-plan.md#cpu-and-gpu-experiments).

**Gate.** Require a repeatable gain through delivery with unchanged
precision and callback order. Record code size, memory, small cases
and tail latency. Drop unsuccessful variants and record the evidence.

## Phase 20 — Final qualification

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
