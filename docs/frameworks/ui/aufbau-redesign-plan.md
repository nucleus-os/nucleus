# Aufbau inside NucleusUI

Status: active. Phase 1 is next. This plan completes the cost work in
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

The current [retained host](../../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
already bypasses the owned tree. Removing that product simplifies the
SDK. The performance opportunity is to carry the identity of a changed
view all the way from mutation to frame delivery, crossing into view code
only for work that needs the view. Keep flex, grid and box calculations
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

Capture a fresh matched Linux baseline while all drivers still exist.
Save the fixture inputs, expected results, changes, release samples,
build records and counters for compact, owned, separate-tree and live
paths. Keep the original budgets and reference executables. Prove the
live report can be reproduced from its own samples and the reference
samples without either standalone product.

Make the live replay self-sufficient. Keep the independent frame oracle
for shared fixtures. Compare every step with a fresh reconstruction
from the edited inputs. Derive expected changes from consecutive full
results, including baselines, insets and overflow. Record actual frames,
measurement proposals and callback order. Preserve the shaped replay
and the seeded edit sequences.
Add a default-style batch with two edits under one parent, two branches
and a move across roots while both have pending work.

**Gate.** Reproduce the existing geometry and delivery records. Demonstrate
that stale measurements, a missed change and a stale attachment fail the
replay. Report the existing wrap regression and word-resize tail alongside
the first complete live scorecard. Freeze these inputs before moving code.

## Phase 2 — Make the view the only client

Move the solver and its numerical tests into the UI owner. Place the
implementation in `frameworks/ui/Sources/NucleusUI/Aufbau/`. Replace
`LayoutHost` and `ViewLayoutHost` with concrete main-actor access to
participating children, measurement, state and results. Keep existing
per-view storage, scheduling, algorithms and frame delivery for this
comparison. Keep pure computations independent of actor-bound callbacks.

This is a deliberate source and ABI break. Retire `AufbauCore`, `Aufbau`,
`LayoutTree`, the generic host and public solver entry points together.
Expose through NucleusUI only the values required to author styles and
flows, configure tracks and constraints, measure controls and observe
layout. Trace every public signature and its transitive types. Preserve
the [styled view contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
through `import Nucleus`. Make state, plans, cache keys and solver
operations internal. Publish migration notes for qualified type names
and removed standalone uses. Provide no substitute tree or type aliases.

Migrate all dependents in the same change.

- Move useful solver, hierarchy, deep-tree and randomized tests to UI.
  Retire owned-handle tests with their API. Run shaping, Wasm, application
  replay and diagnostics against the same implementation. Keep release
  timing on real views and numerical probes in validation targets.
- Retire `layout.package`, `test.layout-consumer`, the three standalone
  SDK fixtures (`LayoutHostConsumer`, `LayoutTreeConsumer` and
  `LayoutCombinedConsumer`), owned and compact executables and the
  separate-tree control. Replace dependent reports, replay recipes and
  fixture imports. Exercise fractional placement and edits in `RetainedLayoutConsumer`
  with `import Nucleus` alone.
- Update Collider declarations, dependency tests, SDK exports, manifests,
  documentation sources, DocC, SDK skill, agent guide and editor references.
  Update the framework and distribution contracts and migrate executable
  qualification instructions. Preserve old measurements with their scope.

**Gate.** Pass the [boundary checks](native-layout-qualification.md#module-and-consumer-checks)
and [baseline review](../../architecture/system-architecture-qualification.md#baseline-review)
for Linux. Record the independent effect on runtime, executable size and
incremental builds. Keep outstanding platform evidence explicit.

## Phase 3 — Give each root dense retained storage

Move per-view solver state to a main-actor store owned by the layout
root. A participating view carries a root identity, slot and generation.
Keep the slot stable across reorder. Map it to a movable dense index so
removal can fill a hole without invalidating other attachments. Keep
hot flags, revisions and geometry contiguous. Allocate variable-size
line, track and measurement data only for views that use them.

Update derived child ranges during the existing validated hierarchy
mutation. Store stable slot identifiers in those ranges. Resolve dense
indices for a pass without copying the hierarchy each frame. On a
revision mismatch, rebuild the affected range from native child order.
Use the same participation rules for mixed slots, collapsed and exiting
children, manual layout, scroll documents and prepared cells. A detached
subtree can answer a size query without a window. Joining another root
retires old slots, invalidates both paths and rebuilds root-dependent
state. A queued entry can never address a recycled slot.

Keep ownership acyclic. Hold views through active callbacks, release
exclusive access to buffers before calling view code and defer structural
edits until the pass ends. Revalidate attachment before delivery. Reclaim
vacant storage after churn and release root resources at teardown.

**Gate.** Stress detach, reattach, failed moves, slot reuse, compaction,
destruction during measurement and reentrant edits. Verify stable view
identity and zero stale writes. Charge range maintenance to mutations.
Measure bytes per live view, high-water usage and recovery after shrinking
a large root as well as first mount and teardown.

## Phase 4 — Compile styles and reuse scratch space

Compile layout-relevant inputs at attachment and style change. Store
only the required axis rules, factors, resolved constants and dependency
flags in hot records. Keep unresolved percentages and intrinsic modes
distinct. Put grid definitions and uncommon fields in cold storage.
Update environment-dependent values when their inputs change. Retain
the authored style for reads. A clean child needs no style fetch.

Measure that change before replacing per-container objects and temporary
arrays with reusable flat traversal frames and contiguous scratch ranges.
Nest ranges by depth and release them on pop. Use Swift 6.4 uniquely
owned buffers and scoped borrows where they reduce allocations. Carry
indices across buffer growth and end borrows before callbacks. Bound
retained spare capacity. Preserve the iterative traversal for deep trees.

**Gate.** Compare type strides, allocation requests, style reads, peak
scratch, mount and time to repay preparation on repeated resizes.
Maintain exact logical precision, deep-tree safety and the existing
flex freeze and grid bitmap gains. Reject a faster resize that raises
the total cost of the mixed inbox trace beyond noise.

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
inputs before touching styles or children. In a separate comparison,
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
and shrinking and widening against full results. Resolve the live wrap
regression. Measure flex and grid changes independently.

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
