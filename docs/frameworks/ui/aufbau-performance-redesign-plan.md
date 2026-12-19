# Aufbau and NucleusUI performance redesign

Status: active. Phases 0–5 are complete on Linux. Phase 6 is next.
The [native layout Phase 4 cost gate](native-layout-plan.md#phase-4--move-nucleusui-and-its-consumers-together)
remains open. Work on Linux x86_64 until the original live comparison
leads on every ranked row. Then confirm on macOS.

## Architectural baseline

NucleusUI owns one hierarchy. Each connected root retains layout rules,
dirty paths, measurements and logical geometry. The [retained engine](native-layout-qualification.md#retained-engine-baseline)
evaluates proven dependencies directly and falls back to iterative
layout when inputs invalidate them. Views accept frames in placement
order after logical results commit. Keep the [View contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
and independent [layer publication](incremental-ui-layer-publication-plan.md)
boundary. Swift and NitroUI use the same views.

## Execution order

Run Phases 0–12 in order. Supporting plans number their own steps.
Use the [Linux scorecard](native-layout-qualification.md#linux-scorecard)
and [execution cost checks](native-layout-qualification.md#execution-cost-checks)
for baselines and targets. At each change predict the work reduction,
select a regression control and run the [incremental checks](native-layout-qualification.md#incremental-layout-checks).
Require the expected counter change and a repeated whole-operation gain.
Check cold tails, allocations, retained capacity, lost leads and work
shifted to another pass or consumer. Remove failed experiments, record
reopening conditions and update the baseline after each accepted change.

## Phase 0 — Attribute competitive gaps

**Complete on Linux.** The [Collider opportunity report](native-layout-qualification.md#collider-opportunity-report)
reproduced 4/36 live, 18/36 same-view and 12/33 solver common wins
and 37/38 budgets. [Attribution](native-layout-qualification.md#frame-delivery-attribution)
put work after placement above the fastest whole reference on 24/32
updates and mounts twice. That result prioritized delivery with overrides
and left cold first use and lifetime costs for separate measurement.

## Phase 1 — Redesign ordered frame delivery

**Complete on Linux.** One pass owns the delivery cursor. Both live and
same-view drivers retain ordered callbacks, immediate writes and individual
generations. Adjacent plain views share damage across different shifts.
[First of 256 and wrap resize](native-layout-qualification.md#ordered-delivery-baseline)
improved by about 32% with overrides. Common live wins held at 4/36.
Keep cold first edit open for Phase 2 and track publication separately.

## Phase 2 — Redesign View storage and lifecycle

**Complete on Linux.** [View storage and layout integration](native-layout-qualification.md#view-construction-and-retirement-on-linux)
reduced inline state, reused native positions and avoided
redundant checks during adoption and teardown. All six [lifetime
medians](native-layout-qualification.md#view-lifetime-baseline) improved
twice. Cold mount allocations fell from 17,639 to 14,902. With all engines
driving the same Views, leads rose from 18 to 19 of 36 common operations
and from 3 to 4 of 6 grid operations. Keep first edit and post-removal
memory under review.

## Phase 3 — Connect layout directly to delivery

**Complete on Linux.** [Direct handoff](native-layout-qualification.md#solver-handoff-on-linux)
reuses current slots and commits proven leaf assignments once. Combined
solve and delivery improved twice on track resize and intrinsic updates.
Track resize gained a third solver grid win. All replay traces matched.
Keep cold first-edit tails and sparse edits as controls in Phase 4.

## Phase 4 — Reduce clean entry and scheduling costs

**Complete on Linux.** [Grouped scheduling](native-layout-qualification.md#clean-entry)
removed indirect checks and reduced the ranked clean flush from
49–53 ns to 34–35 ns. All seven whole calls improved twice without
allocations, solver work or scheduling visits. Dirty siblings, deferred
assignments, nested flushes and display requests passed the UI suite.

## Phase 5 — Reassess competitive gaps

**Complete on Linux.** The [structural review](native-layout-qualification.md#structural-review)
found 5/36 repeated common live leads, 2/6 grid and 12/33 common solver
leads. The [same-view breakdown](native-layout-qualification.md#same-view-breakdown)
shows 18/36 common and 4/6 grid. The 30/36 checkpoint remains open.
Phases 6–10 address the structural gaps before dedicated kernel tuning.

## Phase 6 — Shorten the first dirty path

Start with cold first edit, the 341-view leaf and sustained tree edits.
Separate first-use and warm state access, invalidation, refit, placement
and scheduler descent. Match slow samples to CPU time and count visited
pages, state accesses and branches between required hooks. Check whether
the solver and scheduler independently rediscover the same path.

Test carrying a validated destination and ancestor positions from
invalidation through the next pass. Try skipping intermediate scheduler
nodes only when the pending chain has one recipient and no intervening
hook. Invalidate that proof on another edit, reparenting, slot reuse or
a callback that queues more work. Compare each change separately.
Keep the authoritative pending list and synchronous callback order.

**Gate.** Reduce measured path work and repeat the whole-edit gain.
Check the cold p50 and p99 budgets separately. Charge path preparation
to mount and measure the full cycle, retained bytes, deep chains,
two dirty siblings and a second edit after a deferred assignment.

## Phase 7 — Reduce fixed costs on short lines

Compare limit changes, percentage resize and both four-sibling edits.
Measure rule refresh, proposal setup, refit and change recording on
the same samples. For definite lines test retaining the input positions
and constraints needed to evaluate a changed axis directly. For a
single fixed edit reuse the validated path from Phase 6 where available.
Keep full distribution for changed eligibility or uncertain dependencies.

**Gate.** Require fewer state accesses or rebuilt operands and repeated
end-to-end gains. Check clamp crossings, reversed edits, baselines, text,
default shrink and stretch, and both ends of 256 siblings. Count bytes
and warm edits needed to repay any additional preparation.

## Phase 8 — Coalesce dense edits and membership changes

Measure repeated work between the first write and flush on full feed
updates. Test collecting changed operands once per affected line while
publishing each style immediately. Force pending dependencies current
before measurement, a synchronous query or a membership change.
For bar and window edits measure index repair and invalidation separately.
Test limiting repair to the affected range when stable identities prove
the other bindings remain valid. Treat grid intrinsic contribution
changes separately if track dependency checks show avoidable work.

**Gate.** Reduce repeated invalidations, repaired positions or track
evaluations. Check full feed against a single row, reorder against
insert and detach, both recycling directions, spans and text reflow.
Include the next pass, stale deliveries and live callback order.

## Phase 9 — Reduce attachment and retirement costs

Separate ordinary View destruction, membership repair, page release and
external engine teardown on cold, feed and 341-view cycles. Compare
fresh native insertion with ordinary insertion on identical views.
Test amortizing slot setup for consecutive fresh children and removing
redundant per-member bookkeeping as pages retire. Keep every View,
immediate queries, independent generations and last results for surviving
branches. Release each page when its last member leaves.

**Gate.** Reduce operations per attachment or retirement and improve
the complete cycle twice. Check partial detach, cross-root transfer,
weak release and memory after teardown. Never shift release to the
next operation or assume a descendant has no external owner.

## Phase 10 — Recheck delivery and structural gaps

Recompute the [delivery comparison](native-layout-qualification.md#frame-delivery-attribution).
Separate per-recipient frame writes, geometry propagation and remaining
hooks. For wide changes test sharing validated parent and damage work
across overrides only up to the next observable read or callback.
Preserve declined and repeated writes, host notifications, animation
and hit testing. Measure layer publication independently. Reopen clean
entry only for measured work above the clock and driver floor.

**Gate.** Repeat the [competitive review](native-layout-qualification.md#competitive-gap-review).
Aim for 31/31 active common and 4/4 active grid same-view leads. Require
30/36 repeated common same-view leads before dedicated kernel tuning.
Below that checkpoint revise the structural plan again. Keep every
unresolved result open and distinguish shared costs from engine gaps.

## Phase 11 — Specialize measured numerical kernels

Select candidates from the Phase 10 profiles. Estimate the best possible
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

## Phase 12 — Final qualification

Compare the complete engine with the [original integrated baseline](native-layout-qualification.md#integrated-qualification-on-linux) and report the
[competitive targets](native-layout-qualification.md#execution-cost-checks).
Repeat the [module and consumer checks](native-layout-qualification.md#module-and-consumer-checks)
on each eligible host, including the staged client, macOS descriptors
and DocC. Repeat all 20 supplemental workloads, including total inbox cost
and teardown.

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
