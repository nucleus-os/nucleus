# View storage and layout integration

Status: active. Begin Phase 1 after [ordered frame delivery](ordered-frame-delivery-plan.md#phase-6--decide-from-whole-operations)
reports its surviving design. Run Phases 1–3 during [performance redesign
Phase 2](aufbau-performance-redesign-plan.md#phase-2--redesign-view-storage-and-lifecycle)
and Phases 4–6 during redesign Phases 3–5 respectively on Linux x86_64.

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

Use the [opportunity report](../../collider/layout-opportunity-report-plan.md)
at each phase. Name the counter expected to fall, the affected operations
and a regression control. Compare one change at a time against the last
accepted design. Skip an unsupported experiment and record what evidence
would reopen it. Remove failed variants and superseded implementations.

## Phase 1 — Account for the lifetime of a View

Rebaseline after delivery changes. Separate allocation and initialization
of [View](../../../frameworks/ui/Sources/NucleusUI/View.swift), native
membership, attachment, first solve, first use of optional state,
detachment, teardown and final release. Measure live and same-view runs
to distinguish framework costs from engine-specific costs. Use type
layouts, allocation stacks and optimized code to locate retained bytes,
reference traffic, weak loads and repeated initialization. Count actual
objects and backing buffers in addition to inline sizes.

Compare plain, styled, interactive, accessible and animated views. Include
singletons, deep chains, mixed manual and arranged children, the six
lifetime rows, bar insert, window recycling and inbox. Measure mount
plus first edit plus removal within each cycle. Record first-edit tails,
peak heap, mounted bytes, retained capacity and survivors after contraction.

**Gate.** Identify the largest avoidable lifetime costs and their owners.
Use the existing [construction and retirement checks](native-layout-qualification.md#view-construction-and-retirement-on-linux).
Separate preparation paid once from recurring costs and report payback.

## Phase 2 — Compact frequently accessed View state

Keep identity, membership, live geometry and frequently read dirty state
directly available to layout and observation. Map actual field use across
layout, hit testing, display and publication before moving fields. Inspect
existing optional interaction and accessibility storage first. Group
rarely used overrides and animation data by shared lifetime only where
the saved bytes exceed the extra allocation and indirection.

Make default reads allocation-free. Initialize optional state on the first
meaningful write. Test reset to defaults, retained animation completion,
environment changes and repeated promotion. Preserve observation during
initialization and subclass access. Evaluate the common fully styled case
alongside empty views. Keep independent view lifetime and weak ownership.

**Gate.** Require a measured reduction in mounted memory or initialization
work and a repeated whole-operation gain. Reject a saving that moves the
cost to first interaction, first display or first edit. Check focus,
accessibility, damage and layer snapshots with and without optional state.

## Phase 3 — Construct and retire attachment groups

The [retained engine](native-layout-qualification.md#retained-engine-baseline)
already reserves sibling storage and adopts whole stores. Target remaining
per-member initialization, indexing and release in
[LayoutStore](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift).
Use known child counts from existing hierarchy operations to reserve and
initialize contiguous groups. Preserve independent token generations.
Keep ordinary incremental insertion efficient when the final count is
unknown. Never delay a visible insertion to discover a larger group.

Resolve a shared parent and root once within a validated operation.
End borrows before callbacks. Commit membership in observable order.
Retire queue entries and invalidate outstanding destinations before reuse.
Release whole exclusively owned groups together. Preserve surviving
members and their last logical result, including detached leaves and
branches held past root destruction. Keep partial transfers proportional
to affected membership. Bound spare capacity after repeated contraction.

**Gate.** Compare all six lifetime rows and per-cycle totals twice.
Check insert, reorder, replacement, partial transfer, animated exit,
construction-time reads, stale tokens, final weak release and teardown
with retained descendants. Reject growth in tiny-root overhead or cold
tails that outweighs the measured gain. Repeat the lifetime profile.

## Phase 4 — Connect retained layout directly to delivery

Measure the remaining handoff in [placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
and [delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift).
Count destination lookups, committed-frame reloads, equality checks,
temporary entries, bytes moved and callback boundaries. Distinguish
solver arithmetic and rule invalidation from resolving a changed member.
Start with full feed, limits, percentages, four siblings and grid resize.

Bind eligible retained instructions to stable logical slots with store,
attachment generation and membership revision checks. Reuse an existing
token or ordinal before adding retained fields. Resolve the destination
once at final evaluation. Compare the complete result, commit it and
extend the ordered change entry together. Invalidate bindings on transfer,
replacement or order change. Revalidate after compaction and callbacks.
Never retain a raw address into movable storage or create an ownership
cycle from a program back to its root.

Compare reloading the committed frame through a validated slot with
carrying a value in transient scratch only where it saves work. Charge
larger entries, binding repair and first use. Keep the existing isolated
and consecutive cases. Preserve descendant interleaving, changed insets,
visibility, baselines and overflow. A failed proof resumes ordinary
evaluation before dependent writes, without duplicate measurement or
delivery. The first callback must still see all logical results and
only the accepted prefix of live frames.

**Gate.** Match fresh evaluation and callback traces across reordering,
mixed slots, custom frames, expired roots and edits queued from callbacks.
Require lower combined solve and delivery time on affected operations.
Recheck mount, sparse edits, rollback of failed eligibility, program
bytes and publication. Route remaining purely numerical costs to review.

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
Keep traversal changes with [delivery Phase 5](ordered-frame-delivery-plan.md#phase-5--settle-layout-and-verify-publication).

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
