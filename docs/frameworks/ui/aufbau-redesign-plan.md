# Aufbau inside NucleusUI

Status: active. Phases 1 through 4 passed on Linux. Phase 5 is next.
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

Answer size queries and preliminary flex or grid offers with metrics
and the baselines they require. Skip final origins and delivery work.
Keep independent, bounded entries for intrinsic contributions and the
preliminary and final bounded proposals. Store one committed placement
per attachment. Replace the parent's full child plans with just the
contributions and line or track boundaries needed for incremental work.
Keep the assigned proposal and parent-local result in the child's slot.
A query cannot replace visible geometry or consume pending layout.
Reuse a valid measurement when placement follows.

Encode exact proposal modes and logical values once. Check clean root
inputs before reading compiled rules or children. In a separate comparison,
ignore an input only when the computation proves it went unread.
Include direction, percentage bases, constraints, content, environment
and membership revisions. Fall back to exact matching on uncertainty.

**Gate.** Alternate query and placement, change one input at a time and
compare with a fresh solve. Verify width-sensitive text, both baselines,
nested stretch, definite and intrinsic grids, and continuous new widths.
Require bounded memory. A scheduled clean root visits no children.
Preserve the [nested stretch bounds](native-layout-qualification.md#scoped-state-access)
of one leaf measurement for default columns and two for wrapped rows.

## Phase 6 — Resolve batches from their changed contributions

Record style, intrinsic, topology, environment and assignment changes
at their source. Coalesce edits by attachment and dependency in the
root scheduler. Enqueue each affected branch once per pass. Avoid full
store scans to find dirty nodes or clear flags. Process contributions
deepest first, merging shared ancestors. Stop at unchanged parent inputs
including baselines and overflow. Start assignment at each highest affected
container. Preserve the single-edit fast case. A dirty descendant still
receives its own required placement when its parent stops propagation.

Extend retained flex rules to default shrink and stretch, then wrapping.
Recompute coupled siblings when factors, margins, constraints or line
breaks require it. Stop at a stable line boundary only when membership,
remaining inputs and downstream offsets agree. Measure repeated freezes
on 16, 64 and 256 items. Preserve violation order and fractional factors.

Handle grid next. Reuse placement and track dependencies across edits,
including spanning cells and width-dependent row heights. Keep extra
track state only when it beats rebuilding with the existing bitmap.
When independence is unproven, run the ordinary algorithm for the entire
affected container.

**Gate.** Show reduced visits on independent batches and unchanged
contributions, including a fixed ancestor absorbing an edit. Compare
coupled edits, redistribution, reorder, reverse direction, span changes,
and shrinking and widening against full results. Preserve the live wrap gains
while avoiding unnecessary line rebuilds. Measure flex and grid changes independently.

## Phase 7 — Deliver changes in view order

Collect changed slots and contiguous sibling ranges during placement.
Deliver in existing traversal order without building a second list of
views. Preserve inset, overflow and baseline changes even when the frame
is unchanged. Reuse parent-local geometry under translation. Preserve
`arrange` overrides, manual hooks, animation, invalidation, focus, hit
testing, scroll anchors and accessibility. Queue callback edits for the
next pass. Publish a coherent root before display. Keep pixel alignment
in the [publication layer](view-pixel-alignment-plan.md#phase-9--views-on-the-backing-stores-pixels).

**Gate.** Compare first and last sibling edits, bar reorder, recycling,
inset-only changes and full-root resize through final frame delivery.
Verify changed identities, hook order and work after reentrant callbacks.
Recheck the application and shell with actual shaped text.

## Phase 8 — Qualify the integrated engine

Repeat the full [scorecard](native-layout-qualification.md#integrated-redesign-checks).
Profile remaining losses by operation. Revisit [vectorization](native-layout-plan.md#cpu-and-gpu-experiments)
only for measured independent arithmetic that survives sparse updates.
Include packing, tails and delivery. Keep the synchronous solve on CPU.

**Gate.** Establish Linux leadership before running macOS confirmation.
Resolve deferred platform, SDK and build evidence and meet the original
live budgets on each host. Keep [native layout Phase 5](native-layout-plan.md#phase-5--bind-nitroui-to-the-same-views)
blocked while the cost gate is open. Move lasting ownership rules to
the UI contract and repeatable checks to qualification when closing.
