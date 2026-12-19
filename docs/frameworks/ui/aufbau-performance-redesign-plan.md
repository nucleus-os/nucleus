# Aufbau and NucleusUI performance redesign

Status: active. Phases 0–3 are complete on Linux. Phase 4 is next.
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

Run Phases 0–7 in order. Supporting plans number their own steps.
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

**Complete on Linux.** [View storage and layout integration](view-storage-and-layout-plan.md)
steps 1–3 reduced inline state, reused native positions and avoided
redundant checks during adoption and teardown. All six [lifetime
medians](native-layout-qualification.md#view-lifetime-baseline) improved
twice. Cold mount allocations fell from 17,639 to 14,902. With all engines
driving the same Views, leads rose from 18 to 19 of 36 common operations
and from 3 to 4 of 6 grid operations. Keep first edit and post-removal
memory under review.

## Phase 3 — Connect layout directly to delivery

**Complete on Linux.** [Direct handoff](view-storage-and-layout-plan.md#phase-4--connect-retained-layout-directly-to-delivery)
reuses current slots and commits proven leaf assignments once. Combined
solve and delivery improved twice on the [target operations](native-layout-qualification.md#latest-accepted-results).
Track resize gained a third solver grid win. All replay traces matched.
Keep cold first-edit tails and sparse edits as controls in Phase 4.

## Phase 4 — Reduce clean entry and scheduling costs

Follow [clean entry](view-storage-and-layout-plan.md#phase-5--minimize-clean-entry-and-scheduling-costs)
from mutation through the flush. Distinguish unchanged writes and root
checks from the traversal work covered in Phase 1.

**Gate.** Compare all seven clean calls against the timing floor. Preserve
zero solver entries and scheduler visits on clean traces. Verify dirty
siblings, queued assignments and subsequent real edits.

## Phase 5 — Reassess competitive gaps

[Repeat the structural review](view-storage-and-layout-plan.md#phase-6--reassess-structural-gaps)
with the surviving design. Compare predictions with matched measurements
and explain every remaining loss or unresolved result. Report the
[same-view breakdown](native-layout-qualification.md#same-view-breakdown)
alongside the full cards. Aim to lead all 31 common and four grid
operations that exercise the engine or integration.

**Gate.** Require 30/36 repeated same-view common wins before dedicated
kernel tuning. Below that checkpoint, identify missing wins and revise
this plan. Address measured structural opportunities first at any score.
Record unavoidable costs or noise and leave affected rows open.

## Phase 6 — Specialize measured numerical kernels

Select candidates from the Phase 5 profiles. Estimate the best possible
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

## Phase 7 — Final qualification

Compare the complete engine with the [original integrated baseline](native-layout-qualification.md#integrated-qualification-on-linux) and report the
[competitive targets](native-layout-qualification.md#execution-cost-checks).
Repeat the [module and consumer checks](native-layout-qualification.md#module-and-consumer-checks)
on each eligible host, including the staged client, macOS descriptors
and DocC. Repeat all 19 live workloads, including total inbox cost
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
