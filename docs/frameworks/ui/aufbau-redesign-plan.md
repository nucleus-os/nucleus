# Aufbau inside NucleusUI

Status: active. Phases 1 through 5 passed on Linux. Phase 6A is next.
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

The [Linux measurements](native-layout-qualification.md#retained-flex-rules-on-linux)
show why both kinds of work matter. Reusing rules cut the 341-node resize
to 89 placement visits and zero new plans. The compact solve took
35.46 µs and the live native operation took 193.12 µs. Their timing
boundaries differ. On a 5,461-node mount the solver still read 6,825
styles and built 5,460 plans. Narrowing a wrapped line built 128 plans
without measuring a leaf. [Specializing the host](native-layout-qualification.md#host-specialization-experiment)
alone improved only 5 of 42 live Linux operations.

Run the [integrated checks](native-layout-qualification.md#integrated-redesign-checks)
at each phase. Separate the effects of module placement, representation,
work avoided and delivery. Keep one production path. Where an optimization
fails its gate, simplify it or drop it before continuing.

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

## Phase 6 — Resolve batches from their changed contributions

Keep three decisions separate. A change can require a new measurement,
a different assignment for descendants, or delivery of a changed result.
Stopping one of these does not cancel the others. Work through 6A to 6E
in order. Compare each step with the preceding implementation using the
[incremental checks](native-layout-qualification.md#incremental-layout-checks).
When independence is uncertain, resolve the entire affected container
with the ordinary algorithm.

### 6A — Coalesce edits at the root

First measure the current solver on repeated edits to one attachment,
edits to siblings and edits in separate branches. Replace the single
`pendingChild` in [layout state](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutState.swift)
with a sparse queue in the [root store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift).
Keep the first pending edit inline. Use reusable `UniqueArray` buffers
for additional work. Queue stable attachment tokens. Resolve dense
indices only while accessing the store and reject stale generations.
Drain the queue inside the existing [layout pass](../../../frameworks/ui/Sources/NucleusUI/ViewLayoutAndDisplay.swift).
Keep the native hierarchy authoritative for parentage and order.

Record intrinsic, style, membership, environment and assignment changes
at their sources. Merge reasons per attachment and collect the affected
child indices at each shared ancestor. A reorder invalidates indices from
the old membership revision. A move invalidates both parent paths.
Invalidate dependent measurements before a query can read them, including
after a second edit in the same batch. Queries leave placement pending.
Keep edits deferred by measurement or delivery out of the active batch.

**Gate.** Enqueue each affected branch once per pass. Drain and clear
only touched entries. Preserve the clean root check and the single-edit
path without a queue allocation. Show that slot reuse, queries between
edits and moves between dirty roots preserve the right work.

### 6B — Stop at unchanged parent inputs

Process dirty contributions deepest first with an explicit stack. Merge
changed children before evaluating their shared parent. Compare the inputs
the parent consumed under the relevant offer. These include intrinsic
extents, flex basis and factors, margins, limits, baselines, grid spans
and propagated overflow. A fixed frame can still pass a changed baseline
or overflow to its parent. Settle placement-dependent overflow before
deciding whether to stop propagation.

Start downward assignment at the highest affected containers. Merge
overlapping walks and revisit a child when its incoming constraints
change. A new viewport or environment can change the offers used on
the way up. Revalidate them before using cached work. Retain compact
contributions only where they save work across passes.

**Gate.** Change labels in three independent rows. If each row absorbs
the edit, update the labels without redistributing the feed. Then grow
the middle row and reposition the affected suffix. Match a fresh solve
when only a baseline or overflow escapes a fixed ancestor. Show fewer
visits on independent batches without losing descendant placement.

### 6C — Reuse default flex lines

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
measurement in default columns. Keep the active set only if the full
operation improves without changing logical results.

### 6D — Reflow from the first affected line

Retain line boundaries and the contributions needed to restart wrapping.
Account for a child moving onto the preceding line. Stop when membership,
remaining inputs and offsets converge. If only a common translation remains,
reuse downstream local geometry and deliver the moved results. Recompute
coupled lines when cross-axis distribution changes.

**Gate.** Compare edits, reorder, narrowing and widening with fresh views.
Preserve the Phase 5 wrap narrowing gains. Check sizing visits as well as
the two leaf measurements at wrapped depth 16. A surviving provisional
offer can still cause repeated distribution.

### 6E — Update dependent grid tracks

Keep cell placement while membership and placement rules remain valid.
Follow changed contributions through spanned columns, new width offers,
width-sensitive row heights, baseline groups and downstream offsets.
Recompute coupled tracks together. Rebuild placement when auto-placement,
order or spans invalidate it.

**Gate.** Measure grid separately from flex. Compare fixed, intrinsic,
fractional and spanning tracks through edits and continuous resize.
Keep extra track storage only where it beats rebuilding with the
[existing bitmap](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Grid.swift),
including preparation and removal.

## Phase 7 — Deliver changes in view order

### 7A — Collect changed slots and sibling ranges

Build a root-owned change buffer during [placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift).
Keep the [delivery checks](native-layout-qualification.md#construction-and-delivery-checks)
separate from solver timings through both steps.
Record isolated tokens and contiguous sibling ranges in existing delivery
order. Combine a range only when its membership revision and traversal
order allow it. Validate attachments on consumption. Avoid materializing
a second list of views. Preserve changes to insets, visibility, overflow
and baselines even when the frame stays fixed.

**Gate.** Compare first and last sibling edits, bar reorder, recycling
and full-root resize. Verify exact identities and order, including
inset-only updates, moved parents with unchanged local descendants and
retired attachments. Measure buffer capacity and delivery separately.

### 7B — Coalesce view invalidation

Consume the buffer synchronously on the main actor. Combine redundant
ancestor marking and frame requests while preserving each observable
[view callback](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity).
End store borrows before callbacks. Preserve `arrange` overrides, manual
layout hooks and animated exits. Queue callback edits for the next pass.
Settle layout before display and leave pixel alignment to the
[publication layer](view-pixel-alignment-plan.md#phase-9--views-on-the-backing-stores-pixels).

**Gate.** Show lower cost through frame delivery. Check callback order,
reentrant edits, scroll anchors, focus, hit testing, accessibility and
animation. Recheck the application and shell with actual shaped text.

## Phase 8 — Reduce cold construction and teardown costs

Measure [construction, layout and removal](native-layout-qualification.md#construction-and-delivery-checks)
independently. Reserve storage for known child counts and batch initial
attachment and rule compilation. Skip repeated invalidation of unmeasured
ancestors. A query during construction must see the current hierarchy.
Charge deferred work to the first operation that needs it.

Measure ordinary view initialization and storage per attachment separately. Test
keeping frequently accessed geometry apart from infrequently used fields.
Compare contiguous columns with the current paged records using actual
access patterns. Keep stable slots and bounded storage after contraction.

Release a whole store together when its last consumer goes away. Retire
individual attachments when a detached subtree, moved view or pending
callback survives. Preserve independent measurement and reject stale
deliveries. The store must never own the view hierarchy.

**Gate.** Improve cold costs through first delivery and removal on real
views. Check small roots, the 5,461-view mount, first and sustained edits,
partial removal and repeated mount cycles. Report memory, tails and the
cost of repaying preparation on resize.

## Phase 9 — Optimize remaining arithmetic and qualify the engine

Profile remaining losses by operation after sparse updates and delivery
are in place. Inspect optimized scalar Swift before testing SIMD on
independent contiguous bounds, factors or translations. Include packing,
partial vectors, small groups and delivery. Preserve logical precision
and reduction order. Follow the [CPU and GPU experiment criteria](native-layout-plan.md#cpu-and-gpu-experiments)
and keep synchronous layout on the CPU.

**Gate.** Repeat the [live scorecard](native-layout-qualification.md#linux-scorecard).
Require Linux leads on all 36 common operations and six grid operations
before macOS confirmation. Resolve deferred platform, SDK and build
evidence and meet all 38 original live budgets on each host. Keep
[native layout Phase 5](native-layout-plan.md#phase-5--bind-nitroui-to-the-same-views)
blocked while the cost gate is open. Move lasting ownership rules to
the UI contract and repeatable checks to qualification when closing.
