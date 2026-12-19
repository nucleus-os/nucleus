# View storage and layout integration

Status: active. Phases 1–4 passed on Linux. Phase 5 is next.
Use [handoff results](native-layout-qualification.md#latest-accepted-results)
for Phase 5. Run Phases 5–6 during [performance redesign](aufbau-performance-redesign-plan.md#execution-order)
Phases 4–5 respectively on Linux x86_64.

## Invariant

Keep one native hierarchy, one independently owned View per identity
and one connected layout store per root. A view owns its live frame
through detachment. The store owns logical results. A destination in a
layout program identifies where to commit a logical result. Only ordered
delivery can offer that result to the view. Preserve the
[View contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
and existing public API throughout.

The [retained engine same-view pair](native-layout-qualification.md#retained-engine-baseline)
left 13 common operations without a repeated win among 31 that exercise
the engine or integration. Six are mount or removal of the cold tree,
feed and 341-view tree. The others cover feed updates, limits, percentages
and four siblings. These rows identify workloads to investigate. They
do not establish whether storage, solving or integration caused a loss.

Use the [opportunity report](native-layout-qualification.md#collider-opportunity-report)
at each phase. Name the counter expected to fall, the affected operations
and a regression control. Compare one change at a time against the last
accepted design. Skip an unsupported experiment and record what evidence
would reopen it. Remove failed variants and superseded implementations.

## Phase 1 — Account for the lifetime of a View

**Complete on Linux.** [Lifetime attribution](native-layout-qualification.md#view-construction-and-retirement-on-linux)
identified initialization and repeated native insertion as the first
targets. Measure complete cycles, peak and retained bytes and final weak
release separately. Use first paint and interaction as regression controls.

## Phase 2 — Compact frequently accessed View state

**Complete on Linux.** Keep membership, frames, dirty generations and
recordings directly accessible. Only partial damage needs rectangle
storage. Accessibility children, providers and actions share the existing
optional properties record. Default reads and full invalidations remain
allocation-free. Mounted heap fell by 525 KB on the cold tree. Both
intermediate runs improved all three cycle medians. Cold first-edit
tails increased at this step and recovered in Phase 3.

## Phase 3 — Construct and retire attachment groups

**Complete on Linux.** [Native membership](../../../frameworks/ui/Sources/NucleusUI/ViewHierarchy.swift)
reuses validated positions for fresh groups. Short consecutive groups
need no dictionary during incremental construction. Preserve callback
order and recheck ownership after adoption. Keep existing page retirement
and independent attachment generations for surviving descendants.
[All six lifetime medians](native-layout-qualification.md#view-lifetime-baseline)
improved twice. Warm edits, group adoption, transfer, partial detachment,
stale deliveries, paint and weak release passed the UI suite.

## Phase 4 — Connect retained layout directly to delivery

**Complete on Linux.** [Placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
commits final leaf assignments from proven regions and fixed grid cells
directly in the destination slot. Keep the complete logical comparison,
including baselines, insets, visibility and overflow. Other offers keep
the existing placement and descent checks.

[Delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
borrows the current recipient and reads the committed frame through its
live attachment. Validate owner generation, membership revision and
store identity. A mixed slot keeps its exact owner. End the page read
before the callback. Keep delayed edits, interleaved descendants,
custom frames, transfers, compaction and expired roots in the replay.

[Handoff attribution](native-layout-qualification.md#solver-handoff-on-linux)
found 1,100 fewer sizing lookups and 700 fewer root frame reads with
unchanged scratch capacity. Carrying separate frames lost on mount
and wide edits.

## Phase 5 — Minimize clean entry and scheduling costs

The [retained engine controls](native-layout-qualification.md#retained-engine-baseline)
already show zero scheduler visits and solver entries on seven clean
calls. Inspect the path before traversal. Separate fixture mutation,
rectangle construction, unchanged setter, observer checks, root lookup,
dirty flags, flush entry and clock overhead. Compare a clean root, a
participating descendant and a manual subtree. Preserve the full ranked
operation and report the timing floor separately.

Test removing repeated context loads and redundant checks on the common
unchanged path. Preserve validation and deferral before eliding a write.
An assignment equal to the current value can follow a queued change.
A clean member can have a dirty sibling. Use the connected root's existing
authoritative state for [layoutIfNeeded](../../../frameworks/ui/Sources/NucleusUI/ViewLayoutAndDisplay.swift).
Only introduce additional cached state if every invalidation, transfer
and reentrant hook maintains it and dirty calls repay the bookkeeping.
Reopen traversal only if [scheduler visits](native-layout-qualification.md#frame-delivery-attribution) exceed required hooks.

Use [cold first edit and the 341-view leaf edit](native-layout-qualification.md#latest-accepted-results)
as dirty controls. Match slow samples to their mutation and flush times.
Separate scheduling and solver work from delivery and CPU interruptions
before attributing a tail change to the entry path.

**Gate.** Check all five common and two grid clean rows, a dirty sibling
flushed through a clean member, manual hooks, nested flushes, queued
assignments, detached roots, pending display and the next real mutation.
Keep clean calls free of allocations, visits and solver entries. Require
repeatable live gains beyond noise without penalizing dirty layouts.
Report indistinguishable timings as unresolved.

## Phase 6 — Reassess structural gaps

Repeat the [competitive review](native-layout-qualification.md#competitive-gap-review)
with the surviving storage, handoff and entry paths. Compare the original
and current live, same-view and solver results independently. Include
all workload totals, first-use tails, memory and teardown. Explain
remaining losses by measured cost or state which evidence is missing.

**Gate.** Return the generated report and decisions to [performance
redesign Phase 5](aufbau-performance-redesign-plan.md#phase-5--reassess-competitive-gaps).
For each remaining structural opportunity record the proposed experiment
or reopening condition. Keep conditional kernel tuning and final
qualification under the performance redesign gates.
