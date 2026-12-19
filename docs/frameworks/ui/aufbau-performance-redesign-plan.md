# Aufbau and NucleusUI performance redesign

Status: active. Phases 0–10 are complete on Linux. Phase 11 is active.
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

Run Phases 0–16 in order. Supporting plans number their own steps.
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

**Complete on Linux.** A fresh single edit carries up to nine validated
child ordinals from invalidation to refit. A query, branch, different
root, ambiguous offer or deeper path uses ordinary traversal. The
scheduler consumes single-child links up to a hook or fork without
stacking intermediate work. It still clears every link.

The large tree edit dropped from 19 state accesses to 13 and from
seven scheduler entries to two. The path alone took 4.06 µs sustained.
With both changes (`rd61a` / `rd61b`) it took 3.89 / 3.90 µs, previously
4.14 / 4.15. Cold cycle medians reached 16.74 / 16.75 ms. Cold first
edit remained unresolved at 14.89 / 14.84 µs and missed both targets.
Keep cold pages and first-use state separate from warm traversal.

## Phase 7 — Reduce fixed costs on short lines

**Complete on Linux.** Reuse canonical axis bounds, measure even under
tight constraints and read baselines after constraining the result once.
Remember absence of a baseline provider on the View. Percentage lines
without shrink resolve each preferred extent once. The existing line
rules retain positions and constraints without a second operand table.

Three tight measurements per limits or percentage edit and one per fixed
sibling edit avoided duplicate clamping. Limits grow went from 3.11 to
3.04 / 3.05 µs, percentage resize from 4.49 to 4.42 / 4.44 and last of
four from 2.36 to 2.31 / 2.31 (`rd71a` / `rd71b`). No additional
mounted bytes or preparation pass. First of 256 was slightly slower
and remains a delivery control. These gains did not close the short-line gaps.

## Phase 8 — Coalesce dense edits and membership changes

**Complete on Linux.** Later siblings link into an invalidated line
unless a query repopulated it. Changed dimensions prove an authored
style changed without rebuilding the previous value. Reorders repair
only affected index positions. Moves and removals with no new or dirty
members skip the preliminary scan. Combined edits retain validation.

Full feed visited 97 invalidations instead of 128. That alone left
the median nearly flat. With the style change the full edit fell from
169.35 / 169.59 to 166.64 / 166.67 µs (`rd81a` / `rd81b`). Reorder
and detach used 51 and 50 state accesses instead of 99 and 97. Reorder
fell from 9.71 / 9.68 to 9.48 / 9.49 µs. Recycling both moves and
remeasures a row. It still scans and rose about 1%. Reopen with a
validated mapping for simultaneous moves and metric edits. Intrinsic
track changes moved all 96 recipients, leaving no stationary range.

## Phase 9 — Reduce attachment and retirement costs

**Complete on Linux.** Fresh insertion bypasses transfer and forwards
the known parent to appearance inheritance. Unqueried prefixes defer
revision bookkeeping until binding. Retirement reads live slots
directly, preserves survivors’ results and releases pages synchronously.

Cold mount skipped 5,460 prefix updates and removal retired 5,461 direct
slots. Comparing `rd81` with `rd90`, median mount plus first edit plus
removal fell from 16.48 / 16.51 to 15.43 / 15.46 ms. The 341-view cycle
fell from 853 / 852 to 803 / 801 µs and feed from 524 / 523 to 495 / 496 µs.
Mount drove the gain. Removal stayed nearly flat. Cold mount still
allocated 14,902 times and median residual heap stayed near 32 KB.
Transfer, partial detach, weak release and surviving branch checks passed.

## Phase 10 — Recheck delivery and structural gaps

**Complete on Linux.** The [competitive review](native-layout-qualification.md#structural-review)
found 19/36 repeated common same-view leads and 4/6 grid. The live
comparison held 5/36 and 2/6. Only cold first edit missed budget.
Work after placement alone exceeded the fastest full live reference
on 14 then 13 of 32 active rows. Sharing parent and ordinal lookup
and testing existing damage first failed to improve wide changes
consistently. Removed the trial and kept callback coverage. Measure
[publication separately](native-layout-qualification.md#delivery-and-publication).

The 30/36 checkpoint remains open. Phases 11–13 explain and close the
12 remaining active common same-view gaps and the cost of delivering
to actual Views. Keep all seven clean comparisons in the totals.

## Phase 11 — Compare implementations before optimizing

**Active.** Explain each solver gap by running the fastest reference and
Aufbau on one trace, then removing one suspected cost at a time. The
[implementation comparison](native-layout-qualification.md#implementation-comparison-on-linux)
shows three results that replace the earlier direction of this phase
and the next two:

- A minimal Swift port of Taffy's flexbox passes beats Taffy on flex
  grow, full feed and cold mount with identical frames. Swift does not
  set the limit. The port omits features and measures no View contract.
- Dynamic exclusivity checks and reference-count side tables account for
  nearly all of the full feed gap to Taffy, 70% of flex grow, 61% of
  percentage resize and 62% of the cold mount solve.
- Aufbau already visits each feed container once, like Starlight, where
  Taffy visits twice. Skipping more work does not address these gaps.

The first demonstrated cause is closed. Views no longer carry side
tables: the environment registry, parent link and store root use
[`ViewLink`](native-layout-qualification.md#view-links-without-side-tables),
which keeps the nil-on-release behavior of `weak`.

Move the port and the replay ablations into Collider as diagnostic
drivers outside the ranked set, so each result can be repeated. Then
extend the port into a candidate solver core, riskiest requirement first:

1. Aufbau's sizing rules and measurement counts. The port follows CSS:
   it probes each child for a content-sized minimum, which Aufbau and
   AppKit do not have. Its extra measurements cost little in the traces
   and would dominate with shaped text.
2. Measurement callbacks that edit, query or lay out again. End every
   access to the tree before a callback.
3. Retained computation. An edit that cannot affect a subtree or sibling
   must not visit it. First of 256 is the control: Aufbau takes 5.0 µs,
   the port 14.6 and Taffy 17.7.
4. Compression and hugging priorities, and an internal container
   boundary that lets built-in containers keep direct code.
5. Baselines, overflow and change detection.
6. Wrap, right to left, aspect ratio and absolute children.

Compare the candidate with real views over generated trees. Geometry must
be identical and no leaf may be measured more often than Aufbau measures
it. Price each addition on every trace. Attribute
the flex grow and percentage time that remains in Aufbau, and compare
first of four.

**Gate.** Every solver row that loses by more than its threshold has a
cause demonstrated by removing it, not inferred from a profile. The
candidate either keeps a clear lead over Aufbau on flex grow, percentage
resize, full feed and cold mount without losing first of 256, or the
requirement that removed the lead is named. That result selects the
first or second form of Phase 12.

## Phase 12 — Replace or restructure the solver core

**If the candidate keeps its lead,** it becomes the solver core. One
noncopyable tree owns nodes addressed by index and passes down by
`inout`, so the compiler proves exclusivity. Add grid, intrinsic tracks
and the remaining rules, then delete the current solver, store and
scratch in the same change.

**If it does not,** keep the current algorithm. Resolve the View,
attachment and store once per container, pass the borrowed store down
and hold records behind one noncopyable owner.

Either form keeps the View contract, callback order and ordered delivery.
Use a per-property `@exclusivity(unchecked)` only where the compiler
cannot reach, with the invariant beside it. Disabling enforcement for the
module would remove a safety check from SDK clients' reentrant callbacks
and stays a measurement tool.

**Gate.** Improve flex grow, percentage resize, full feed and cold mount
through delivery without a compiler flag. Pass reentrant measurement,
transfer, partial detach, off-actor release and environment change
during teardown. Hold every existing solver lead.

## Phase 13 — Complete the layout model

Build the [layout model](nucleus-ui-api-contract.md#layout-model) on the
selected core in this order:

1. Compression and hugging priorities on each axis. They order the
   existing sharing: the lowest compression priority shrinks first and
   the lowest hugging priority grows first, and equal priorities share by
   `shrink` and `grow`. NitroUI drives the same views with flex styles,
   so a tree that sets no priority keeps its geometry.
2. Native defaults for stacks built in Swift, with filling as the
   default distribution. Compare each shared arrangement with
   `NSStackView` on macOS.
3. A public container protocol with the same caching and skipped work as
   the built-in containers. Only a custom container pays for a callback.
4. Anchored placement, then alignment guides resolved by a named
   ancestor. Prototype both on shell screens before making either
   public. Guides join otherwise independent rows, so bound an edit to
   the subtree of that ancestor.

**Gate.** Arrangements shared with AppKit match it. A tree without
priorities keeps its geometry, measurement counts and cost. A custom
container skips unaffected children.

## Phase 14 — Reduce View construction, styling and delivery costs

The solver does not own these costs. Attribute View construction, the
work after mount and removal by the same ablation method. Compile an
authored style once per change: style edits add 30 µs to full feed
against 4 for Taffy. Keep the state a dirty line reads contiguous, and
reserve a known subtree once so mount touches each page once. Keep one
hierarchy and synchronous teardown.

Carry these controls from the superseded first-use and retained-line
experiments: the first cold edit targets 7.409 µs p50 and 8.942 µs p99,
tight measurements and baseline order hold, and dense rows may not
penalize one-row edits. Repeat the [competitive review](native-layout-qualification.md#competitive-gap-review).

**Gate.** Target all 31 active common and four active grid same-view
leads. Require 30/36 repeated common same-view leads before dedicated
kernel work. Below that threshold return to Phase 11 for the rows that
still lose. Keep unresolved and clean rows in the original scorecard.

## Phase 15 — Specialize measured numerical kernels

Select candidates from the Phase 14 profiles. Estimate the best possible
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

## Phase 16 — Final qualification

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
