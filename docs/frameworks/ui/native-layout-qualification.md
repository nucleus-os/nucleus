# Native layout qualification

Compare engines only on traces that produce the same geometry. Keep the
cost of a logical solve separate from pixel alignment and from applying
frames to live views. Use each host's own results to budget Swift layout.

## Integrated redesign checks

Use the live NucleusUI path to judge the
[Aufbau retained computation plan](aufbau-retained-computation-plan.md).
The [pre-redesign trials](#linux-baseline-before-integration) establish
the comparison for moving the solver. The earlier
[retained rules run](#retained-flex-rules-on-linux) met 9 of 38 live
budgets. Compact won 6 of 36 and the owned tree won 4. Keep those solver
scores as historical diagnostics. The separate tree comparison (26 of
42 live wins) isolates a different question. Retiring that control
cannot count as an improvement.

### Linux scorecard

Run on Linux x86_64 with the [control conditions](#run-the-controls).
Keep the fixture revision, release flags, Swift toolchain, CPU affinity
and timing boundaries fixed across a change. Repeat a baseline after
any toolchain or [deployment policy](../../collider/native-swift-deployment-plan.md)
change. Record the original baseline too. Run only with the machine free
of other builds and measurements. Resume macOS runs once Linux clears
both cross-engine targets below.

| Measure | Decision |
| --- | --- |
| 36 common operations | Target 36 wins. For each operation compare live `native` with `native` for Taffy unrounded, Taffy 1×, Starlight and Yoga. Require a lead against all four. |
| Six grid operations | Target six wins against both Taffy modes. List unsupported providers separately. |
| 38 original live budgets | Report how many meet both [p50 and p99](#swift-solver-targets) and the gap for every miss. Require all 38 on each host to close the cost gate. |
| 19 [live workloads](#live-view-workloads) | Guard defaults, cold costs, queries, repeated edits, resizes and teardown. Compare the total native inbox time per launch and the number of resizes needed to repay mount. Keep these workloads outside the engine ranking. |

Use the [timing boundaries](#timing-boundaries). Charge allocation and
rule compilation to mount, eager updates to edits and cleanup to removal.
Live `native` includes real views. The reference drivers deliver to
retained frame storage. Report that difference with the score. Keep
the [solver comparison](#solver-comparison-inside-nucleusui) and the
[same-view comparison](#reference-engines-on-the-same-views) separate
from the live ranking and the frozen budgets. Keep the ten NitroUI
operations, cold launches, clean passes and first versus sustained
edits distinct. Judge each operation on each host independently.

Apply the [paired analysis](#standalone-swift-comparison) to the live
driver and its own controls. Use 20 matched trials, 5,000 bootstrap
resamples and the full 95% interval against the largest of 5%, both
same-build allowances and the frozen allowance where available.
Report unresolved comparisons and losses separately. Keep every row.
An invalid geometry result blocks qualification. Repeat close results
with fresh pairs. Compare versions in independently matched runs.
Historical runs and frozen budgets are unpaired observations.

For every phase record wins, losses, unresolved rows and budget misses,
plus absolute times for the affected workloads. Report the median of
the 36 live p50 ratios to the fastest reference on each row alongside
the individual gaps. Track the 5,461-view mount and first and warm
edits, 341-view resize, first and last of 256,
bar edits, wrap narrowing, word-resize p99 and shared tracks throughout.
Investigate repeated regressions in tails, peak or retained memory and
mixed traces before accepting a change.

The `rules11-cpu6` retained report (key `ea407e6f0a2e` for the live
measurements) gives the following baseline. Count a combined loss when
any reference wins. A combined result is unresolved when no reference
wins and at least one comparison remains unresolved. Exclude rows marked
diagnostic from these counts and show their timings separately.

| Operations | Reference | Live wins | Live losses | Unresolved |
| --- | --- | ---: | ---: | ---: |
| Common | Taffy unrounded | 4 | 31 | 1 |
| Common | Taffy 1× | 9 | 27 | 0 |
| Common | Starlight | 4 | 32 | 0 |
| Common | Yoga | 4 | 32 | 0 |
| Common | All four | 2 | 34 | 0 |
| Grid | Taffy unrounded | 0 | 5 | 1 |
| Grid | Taffy 1× | 2 | 4 | 0 |
| Grid | Both modes | 0 | 5 | 1 |

### Linux baseline before integration

The Phase 1 measurements use Swift 6.4.4 release builds and the original
reference pins on Linux x86_64, logical CPU 6 of the Core i9-13900KF.
Desktop applications stayed open. Discarded the first compact attempt
when another worktree started compiling. The process monitor saw no
competing build during the five accepted measurements. Each used 20
trials. All resolved keys matched the subsequent warm plans.

| Measurement | Run label | Key | Evidence |
| --- | --- | --- | --- |
| Compact and owned | `inside02-cpu6` | `5bc0ca4e730a` and `ae8b3eb83974` | [Paired solver results](../../../integration-tests/layout/Reference/aufbau-inside02-linux-x86_64.csv) |
| Live and separate | `inside02-cpu6` | `6973b2ad165d` | [All pairs](../../../integration-tests/layout/Reference/retained-inside02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inside02-linux-x86_64.csv) |
| Live and separate repeat | `inside03-cpu6` | `f1211121cb4f` | [All pairs](../../../integration-tests/layout/Reference/retained-inside03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inside03-linux-x86_64.csv) |
| Default view workloads | `inside02-cpu6` | `c76b417657a4` | 19 workloads, diagnostic key `a760d77b0bc6` |

The following counts use the `native` interval through frame delivery.
Each cell gives wins / losses / unresolved. The compact and owned solvers
won six and four of 36 common comparisons respectively, counting the
`native` removal interval alongside `solve` for the other operations.

| Live comparison | First | Repeat |
| --- | ---: | ---: |
| Common against unrounded Taffy | 2 / 32 / 2 | 4 / 32 / 0 |
| Common against Taffy 1× | 9 / 27 / 0 | 9 / 27 / 0 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 1 / 34 / 1 | 2 / 34 / 0 |
| Grid against unrounded Taffy | 0 / 5 / 1 | 0 / 5 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 0 / 5 / 1 | 0 / 5 / 1 |

Last of 256 led in both runs at 14.84 µs p50. The warm 5,461-view edit
took 7.69 and 7.68 µs against unrounded Taffy's 9.86 and 9.87 µs.
Its first interval remained inside the 9.61 µs noise allowance. The
repeat cleared the 1.61 µs allowance. Keep both outcomes. Direct storage
beat the separate tree on 26 and 27 of 42 operations.

Both p50 and p99 met 7 and 10 of the 38 frozen live budgets respectively.
Word resize p99 was 76.44 and 68.55 µs against 71.04 µs. The 341-view
resize stayed near 193 µs, while cold mount took 38.87 and 38.10 ms.
Narrowing the default wrapped row took 99.79 µs p50 against the
[earlier 92.97 µs](#retained-flex-rules-on-linux). Its 904 host calls
still built 128 plans without measuring a leaf. The mixed inbox median
was 99.92 ms per launch. Treat these as starting measurements for the
module change. The optimization and macOS confirmation gates remain open.

The live report reads the raw samples and summaries from the view lane.
As a separate check, reconstruct the native distributions with only
`Retained`, the two Taffy modes, Starlight and Yoga. Drop warmups, group
cold launches by 15, derive adjacent-trial noise and bootstrap the matched
trial differences with the [original seeds](#standalone-swift-comparison).
Apply the frozen noise allowance to the matching reference and metric.
For each run 576,440 native samples reproduced all 248 competitor rows
including percentiles, intervals, thresholds and classifications. The
storage comparison uses the other 67 rows.

The 776 UI tests, both solver suites, standalone consumer, shell product
tests, Linux SDK consumer and release checks passed. Chromium matched
native results for both layout clients and the application. All 148
consumer task keys agreed with the final plan. Changing the report
reused the measurements. Both report exports matched the saved CSVs
byte for byte.

### Replay and attribution

Run the [retained](#retained-integration) and [live](#live-view-workloads)
checks together. Preserve raw samples, results, compiler flags, seeds
and run keys. Check report changes against the same samples.

The [view-only replay](../../../collider/internal/layoutbench/diagnostics.go)
uses the ordinary, counter and phase-clock builds of the two live view
drivers. On the shared fixtures it also checks the split release driver
against ordinary delivery. The counter build includes the same split
when recording callbacks. In
`replay`, each fixture starts with the serialized input, followed by
checked results and a `step` marker for each group of callbacks. The
counter build records measurement offers, arrangement and layout hooks
in call order using stable fixture indices. A result row for the root
and each delivered child includes the
actual frame, visibility, insets, overflow and baselines. Keep these
diagnostics outside the release timing loop.

The phase build times the trace before replaying it with reconstruction
enabled. It retains scalar observations and formats the rows after the
last removal. Each step starts a fresh set of counters. On an idle step
with the same viewport, after the timed flush, sample 256 pairs of an
empty clock interval and an unchanged frame assignment. The latter
includes one clock interval. Both controls exclude rectangle construction.
After the history ends, measure a fresh four-child row before placement,
arrange it and time two label mutations on its first child. Read
`firstLabelNs` and `secondLabelNs` only on the first row per trace.
These intervals include a clock read and accessibility invalidation.
They exclude construction, layout and snapshot publication.
The counter build times individual fixed child rule reads and prefix
writes separately. Never add these fine-grained intervals to phase times.

Read `work` by fixture, step and operation. For each sample compute
`outsideSolverAndDeliveryNs` as flush less solver and delivery. This
includes the scheduler, hooks, setup and cleanup. Compute `otherSolverNs`
as solver less drain, first descent, sizing, refit and placement.
The first descent ends at the first container requiring redistribution.
Refit excludes nested sizing. Distribution measures the flex factor loop
inside sizing. Rule update includes compiling and storing an attached
style. Scheduling measures the root request following invalidation.
On mount, construction can also contribute to these inner clocks.

Count capacity growth on the affected branch stack, refit plan append
and delivery run append. `pathGrowthNs` times the triggering appends
inside the surrounding stages. `pathPrefixBytes` sums live element
strides at those growths. The allocator may grow in place. Keep that
logical volume separate from measured allocation counts, the number of
branches copied for sorting and the number of newly written plans.

All 904 steps matched the pre-redesign non-timing counters, including
16,780 measurements, 26,763 deliveries and 21,433 layout hooks. The
independent `record`, `layout.views` and `layout.verify` outputs all gave
the [original digest](#phase-4-measurements). The shaped call record
was unchanged. The [live tests](../../../frameworks/ui/Tests/UITests/LayoutReplayTests.swift)
exercise the same three seeds as the owned tests, a deep chain and
batched invalidations before reparenting between dirty roots. The
negative cases omit invalidation, drop a delivery and replay a previous
attachment's delivery at the same geometry.

- Require all 15 geometry traces and the 153-line change record. Keep
  Chromium and the [geometry oracle](#geometry) independent of Swift.
  Check the 921 live steps including the batch cases against fresh views.
  Repeat the 480 seeded edits and 8,193-node depth check through UI.
  Compare complete results and delivered identities. Size queries must
  preserve prior results, pending work and frames.
- Keep [shaped text and allocation replay](#memory-and-intrinsic-measurements)
  separate from release timings. Verify width-sensitive measurements
  and shaping counts. Trace measurement proposals to explain changed
  call counts. Require unchanged externally observable behavior.
- In diagnostic builds separate invalidation, scheduling, sizing,
  placement, callbacks and frame delivery. Count touched views, rules
  compiled, dirty paths merged, cache hits and evictions, leaf calls,
  copied or rebuilt plans and actual frame writes. Attribute work with
  optimized code and profiles. Record measured strides, allocations,
  retained store and scratch capacities, peak memory and teardown.
  Verify diagnostic and uninstrumented builds agree on results.

### Execution cost checks

Preserve the [redesign Phase 11 observations](#integrated-qualification-on-linux)
for the historical redesign trials and retained computation Phases 0–11.
Use the same fixture inputs, engine pins, timing boundaries, CPU affinity
and paired decision rule. Record any changed build policy or adapter
and repeat its baseline before attributing a difference to Aufbau.

| Linux measure | Redesign Phase 11 repeated passes | Intermediate target | Final target |
| --- | ---: | ---: | ---: |
| Same views, common | 10/36 | 30/36 | 36/36 |
| Solver only, common | 3/33 | 24/33 | 33/33 |
| Live against retained frames, common | 2/36 | 18/36 | 36/36 |
| Live against retained frames, grid | 1/6 | 4/6 | 6/6 |
| Original live budgets | 28/38 | 38/38 | 38/38 |

Count an operation in the repeated score only if it passes in both
independent runs. Report each run's wins, losses and unresolved rows.
For a budget, require both percentiles in each run. Intermediate targets
track progress. Solver and same-view targets diagnose where time goes.
Resume macOS confirmation once the [original live scorecard](#linux-scorecard)
leads on all 36 common and six grid operations on Linux. Keep unsupported
grid providers explicit. Closing the cost gate also requires all 38
original live budgets on each host.

1. Extend the [diagnostic replay](#replay-and-attribution) with strategy
   selection and rebuild counts, retained bytes, buffer growth, elements
   copied, active constraints, repaired ranges and frames committed.
   Compare an unchanged root, a single edit, a batch and a full rebuild.
   Capture the first edit in a fresh process before warming the path.
2. Compare optimized and fresh results after each edit, including
   measurement offers, overflow, baselines, callback order and the next
   pass after a reentrant edit. Exercise strategy changes in both
   directions and cases that force general distribution.
3. For each phase report the affected absolute times and work counts
   beside the live and solver scorecards. Repeat substitution when
   changing the shared driver, hierarchy or delivery and at final
   qualification. Keep adapter scans and synchronization visible.
4. Sum mount and first edit within each launch before computing
   percentiles. For sustained resize, divide extra mount time by
   positive per-resize savings and round up. Report no payback if
   savings are absent and no added preparation if mount is cheaper.
   Mark estimates unresolved when noise obscures either difference.
   Check the total against the recorded drag and inbox traces.

### Competitive gap review

For [retained computation Phases 0–11](aufbau-retained-computation-plan.md#execution-order)
use the [redesign Phase 25 runs](#dependencies-across-edits-on-linux) as the
cumulative control. Preserve the redesign Phase 11 comparison for qualification.
Compare each candidate with the last accepted design on Linux x86_64.
Keep controls and candidates on the same toolchain and machine under
the [control conditions](#run-the-controls).

1. Before implementation, name the affected operations, the counter
   expected to fall, the expected change in observable work and the
   most likely regression. Compare a diagnostic replay with fresh
   layout. Preserve geometry, measurement semantics, callback order,
   deep-tree safety and the next clean pass. Explain every changed
   count. Reject an unexplained mismatch before timing.
2. Screen one mechanism at a time on the smallest affected fixture
   and its regression control. For each accepted phase repeat the
   [solver](#solver-comparison-inside-nucleusui),
   [same-view](#reference-engines-on-the-same-views) and
   [original live](#linux-scorecard) comparisons independently.
   Run the full workload controls, including stock views, shaping,
   inbox and sustained resize. Archive both runs and their resolved
   keys. Keep diagnostics outside timed builds.
3. For each boundary and operation record the fastest supported
   reference by median, absolute p50 and p99 for both engines, paired
   difference, confidence interval, threshold and decision against
   every required provider. Use the existing scorecard classifications.
   Report the intersection of wins by operation, with grid separate.
   List new and lost leads, unresolved rows and both budget percentiles.
   Never infer a win from a smaller median or subtract measurements
   from independent lanes to derive a stage cost.
4. For each remaining gap use a matched diagnostic trace to split time
   among attachment, scheduling, cache access, measurement, computation,
   placement, delivery and retirement. Account for shared view work
   and reference adapters. Measure layer consumption separately through
   the [publication controls](incremental-ui-layer-publication-plan.md#phase-1--attribute-publication-cost).
   Estimate the upper bound from removable work without summing
   overlapping stages. Name the next experiment or the observation
   that would justify reopening a rejected one.
5. Inspect fresh-launch cold edits, 341-view leaf and removal tails,
   clean tracks and first and last of four. Check allocations, retained
   capacity, peak memory and the following frame. When a lead or budget
   changes inconsistently, interleave control and candidate launches
   with identical inputs. Preserve the original pair and report the
   follow-up separately.

For retained regions count compilations, invalidations by reason,
cross-container evaluations, changed operands, full container solves
and writes per destination. Compare returning widths with unseen ones.
Measure promotion of compact leaves, program bytes, compilation cost
and the number of updates needed to repay it. Include transfers with
survivors and failed eligibility checks. Verify fallback against fresh
evaluation before and after a strategy change.

### Same-view breakdown

Keep the full 36 common and six grid operations in every scorecard.
Additionally partition the [same-view trials](#reference-engines-on-the-same-views)
by whether they exercise the engine or its integration. Use the same
paired decisions, supported providers and intersection across runs.

| Group | Operations | Redesign Phase 25 repeated leads | Objective |
| --- | ---: | ---: | --- |
| Common edits, mount and removal | 31 | 18 | 31 leads |
| Grid edits | 4 | 2 | 4 leads |
| Common clean calls | 5 | 0 | Preserve clean budgets and skip solving |
| Grid clean calls | 2 | 0 | Preserve clean budgets and skip solving |

Clean bar, tree, wrap, words, shaped text, tracks and spans bypass
both engines. Verify zero solver entries in the diagnostic replay.
Report each clean result, including unresolved comparisons. Recheck
this partition if scheduling, adapter behavior or fixtures change.
Keep teardown in the integration group even though solver timing
excludes it. Never apply this partition to the original live gate.

At the [retained computation Phase 9 review](aufbau-retained-computation-plan.md#phase-9--review-remaining-competitive-gaps)
publish the row-level findings with all intermediate targets and
the remaining work needed to meet the original live gate. Keep the
30/36 same-view checkpoint separate from Linux leadership and macOS
confirmation.

### Solver comparison inside NucleusUI

Use the [live driver](../../../integration-tests/layout/Benchmarks/ViewBenchmarkSupport/ViewRun.swift)
and the real root store. Preserve the existing release `native` samples
and [timing boundaries](#timing-boundaries). Collect the new series in
a separate release run with its own measurement key and matched controls.
Keep clocks, counters and allocation probes out of the production solver.

Use a fresh label and the [control conditions](#run-the-controls).
Select these local tasks by exact name. The report consumes the
measurement's raw samples and summary. A change to analysis alone
must reuse that measurement.

```sh
host=linux-x86_64
lane=benchmark.layout-solve.$host
report=layout.solve.$host
export NUCLEUS_LAYOUT_RUN=$(date -u +%Y%m%dT%H%M%SZ)-cpu6
out=.nucleus/$lane-$NUCLEUS_LAYOUT_RUN
collider plan "$report" --results "$out-plan.json"
taskset --cpu-list 6 collider build "$report" --results "$out-run.json" \
  --output "$lane:summary=$out-summary.json" --output "$lane:samples=$out-samples.csv" \
  --output "$lane:memory=$out-memory.csv" --output "$report:comparisons=$out-pairs.csv" \
  --output "$report:scorecard=$out-scorecard.csv"
collider plan "$report" --results "$out-post.json"
```

The `layout-solve` configuration adds only `-DLAYOUT_SOLVE` to release
Swift flags. `RetainedSolve` records the end of logical placement before
enumerating changed views and the end of frame assignment before draining
deferred edits. Both stamps use the driver's monotonic clock. The
[reader](../../../collider/internal/layoutbench/benchmark.go) rejects
extra passes, missing placement on dirty operations and any delivery on
clean calls or removal. The ordinary release driver has neither stamp.

| Interval | Start | End |
| --- | --- | --- |
| Live `native` | Construction or first mutation | Final delivery and hooks, or completion of removal |
| Solver comparison | First input update after construction | Logical results and changed attachments ready, before view delivery |
| Diagnostic replay | Entry to each measured stage | Exit from that stage, accounting for nested calls |

Include mutation, eager invalidation, scheduling, queue drain, leaf
measurement and placement in the solver comparison. Time the boundary
directly. Complete delivery after the split so the next edit sees the
same state. On a clean call time through the scheduler's early return.
Report removals only under `native`. Retain all 42 ranked rows and label
the three removals inapplicable to solving. Identify any operation
requiring another solve during delivery and keep it out of single-pass
timing claims. Keep its full live result.

Read each row of the [solver card](../../../collider/internal/layoutreport/scorecard.go)
as follows. The first p50 and p99 cover `solve`, the sum of `mutation` and
`layout` on each sample. `layout` includes the scheduler through logical
placement. `delivery` spans the changed-view loop. `afterDelivery` covers
the rest of the flush, including releasing temporary results, scanning
scheduled branches and running hooks. Their per-sample sum is `apply`.
On a clean early return the full scheduler check falls in `layout`.
The fastest control is selected by p50. The combined verdict uses
every paired interval. Use the independent `native` ranking for the full
operation, including construction or removal.

Compare with each supported reference's `solve` using the
[paired method](#standalone-swift-comparison). Identify rounding modes
and show unrounded Taffy separately. Report wins, losses, unresolved
pairs and exclusions with the eligible counts for common and grid
operations. Preserve the first edit, warm edits and clean calls as
distinct cases. Never derive solver time by subtracting percentiles
or compare diagnostic clocks with release trials.
Check that the split run preserves the entire result and callback replay.
Repeat the original live run to detect measurement effects.

For each operation report the fastest supported control, both p50s,
p99s, paired interval, classification and number of trials for each
comparison. Use the replay to separate time inside the solver from
view mutation, scheduler traversal, publication and manual hooks.
Count allocations and retained bytes separately. Identify the limiting
stage and the next experiment for each loss. For unresolved pairs record
the allowance and repeat with fresh pairs. Keep unexplained time visible.

### Reference engines on the same views

In validation executables only, run the same NucleusUI hierarchy with
one engine at a time. Skip Aufbau work when a reference owns layout.
Keep view classes, style inputs, measurement callbacks, scheduling,
frame application and teardown identical. Charge each reference for
building and synchronizing its engine tree, crossing the language
boundary, reading back results and finding changed views. Include that
work even when an adapter defers it.
Keep reference code out of production modules, applications and the SDK.

Verify frames, delivered identities and order against the live replay
before timing. Report unsupported semantics and grid coverage explicitly.
Run matched trials through final delivery or removal. List adapter cost
separately in the diagnostic replay. This comparison answers what an
engine substitution costs in NucleusUI. It cannot replace a live win.

On Linux select `layout.views.linux-x86_64` by exact name. Follow
[the control procedure](#run-the-controls) with
`lane=benchmark.layout-views.linux-x86_64`. Request the report instead
of the lane and add these outputs to the same command.

```sh
  --output "$lane:adapter=$out-adapter.csv" \
  --output "layout.views.linux-x86_64:comparisons=$out-pairs.csv" \
  --output "layout.views.linux-x86_64:scorecard=$out-scorecard.csv"
```

The release driver with `LAYOUT_SUBSTITUTION` loads one provider per
reference process. The native process loads none. A reference attaches
ordinary children to the same view classes and calls the provider from
the root layout hook. It forwards measured leaves to Swift and reads
all attached frames after a dirty solve. The driver rebuilds postorder
after hierarchy edits and compares rectangles and propagated right and
bottom overflow before calling the batched frame setters. Clean passes
skip this work. The fixtures have integral inputs and need no baselines,
negative offsets or clipping. This adapter cannot qualify those semantics.
The pinned NitroLayout bindings have no grid API.

Before timing, check each delivery against a fresh native hierarchy
and compare the ordered callback stream across engines. In the adapter
CSV, `syncNS` includes construction, edit synchronization or destruction,
`solveReadbackNS` includes measurement callbacks and exporting frames,
and `diffNS` covers Swift frame import, overflow and change detection.
These single diagnostic observations exclude actual frame application.
Timed trials include it and disable the diagnostic clocks. Use only
`native` for this comparison. Keep the frozen budgets on the original
release lane.

### Incremental layout checks

Compare with the [row replay](#changed-contributions-on-linux) and
the [root queue replay](#root-edit-queue-on-linux).
Keep new diagnostic cases outside the ranked fixtures. For each edit
sequence compare a single flush with a fresh tree in the same final
state. Derive the expected changes from the previous and final results.
Repeat with a size query between edits. The query must reflect all edits
so far and leave the committed frames and outstanding work intact.

| Case | Evidence to collect |
| --- | --- |
| One leaf, repeated edits to that leaf, siblings, then separate branches | Count enqueue attempts, unique attachments, merged paths, queue allocations and nodes visited to drain and reset the queue. Include a large clean sibling subtree. |
| Move between dirty roots, reorder, detach and reuse a slot before flushing | Check both old and new parent contributions, membership order and generations. Reject stale work and deliveries. |
| Three edited labels in separate fixed rows | Count rows measured, feed redistributions and siblings assigned when all rows absorb their edits. Grow the middle row, then change only a baseline or visible overflow. Compare clipped overflow separately. |
| Edit and resize together | Change percentage bases, direction and environment. Check the final text width, both baselines and assignments against a fresh solve under the new offer. |
| Default flex and wrap | Cross the shrink threshold in both directions, change the tallest child, reorder and reverse. Record the first line revisited, lines rebuilt, translated siblings and the point where reuse resumes. |
| Grid | Change one fixed cell, then an intrinsic or spanning cell. Count cells placed, tracks recomputed and width-sensitive measurements. Compare retained track storage with rebuilding occupancy. |
| Proposal dependencies | Change each axis, percentage base, direction and environment independently and together. Check nested queries, assignment after eviction, width-sensitive text and a descendant whose changed contribution crosses a line or track boundary. |

Repeat the [live workloads](#live-view-workloads) after each affected
algorithm changes. On `place11-cpu6` the depth-16 wrapped intrinsic edit
took 76 sizing visits for two leaf calls. The 256-item freeze cascade
scanned 65,536 factors. Include visits and scans even when no additional
leaf measurement occurs. Track independent and coupled batches separately.

### Construction and delivery checks

Keep the [native timing boundary](#timing-boundaries) for ranking.
Use the [diagnostic replay](#costs-outside-the-solver) to separate
solver work from frame delivery. Instrumented times are for attribution only.

Count isolated slots, sibling ranges, frame writes, ancestor visits,
dirty child insertions, frame requests and actual host notifications.
Count scheduler visits separately from solver visits and hook calls.
Check the [delivery buffer](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
before and after a callback. During arrangement the pass owns the buffer
and the root has no borrowed pages. After delivery, the root may retain
empty capacity up to its placement limit. Check recycling after a large
mount, sparse changes and a contraction of the tree.
Compare order and identities with the [view replay](#replay-and-attribution).
Include an overridden
`arrange` that queues another edit, an exiting child, a manual sibling
and a result whose frame holds while its insets change. Check that the
next pass consumes queued edits and display sees settled geometry.
Read a sibling's frame before and after its arrangement. Verify geometry
generations, damage, animation policy and text input geometry after
batched changes. Schedule a manual hook without moving its view. Vary
fanout with one dirty child and with every sibling moving.

On the `place13-cpu6` release run, construction alone took 19.20 ms
at p50 on the 5,461-view cold mount. The complete operation took
34.72 ms. Report construction, mutation, layout, total native time
and removal from their own samples. Percentiles do not add. Repeat
with a small root and with a query during construction. Include first
edit, warm edit, retained capacity, peak memory and [resize payback](#default-views-and-preparation-cost).
Repeat the [root lifetime checks](#root-storage-on-linux) with complete
teardown, a surviving detached branch and a transfer between roots.

### Module and consumer checks

Run [Collider's invalidation matrix](../../collider/collider-build-qualification.md#invalidation-matrix)
on the graph before and after the move. Compare target paths, plans,
resolved keys and run records for a warm repeat, each edit and restoration.
Record build time and executable size. Before integration NucleusUI reached
AufbauCore directly and had no path to the owned tree. Both modules
are now absent from the graph.

| Edit after the move | Expected effect |
| --- | --- |
| Internal solver body | Rebuild NucleusUI. Relink and rerun affected UI, shell, app and layout clients. Check importer reuse against the actual serialized module inputs. Preserve independent reference binaries. |
| Public style or result | Check affected importers, SDK staging, public surface, documentation, browser and platform consumers. Preserve unrelated frameworks. |
| Reference engine or report | Rerun the affected comparisons. A report-only edit can reuse raw samples. Preserve shipping products. |
| NitroUI adapter after binding | Recheck mixed consumers. Preserve Swift-only clients. |

Run the [application lifetime cases](../../architecture/system-architecture-qualification.md#application-lifetime-and-native-layout),
Linux shell panel tests, [browser replay](../../platforms/web/web-platform-qualification.md#browser-application-host)
and affected Android checks. Review source and any required ABI descriptors
under the [current policy](../../architecture/system-architecture-qualification.md#baseline-review).
Verify [staged consumers](../../collider/collider-build-qualification.md#native-sdk-delivery)
and linker inputs. A Swift application using `Nucleus` must see the
documented view values and one solver in NucleusUI. Neither retired
product, a reference engine nor NitroUI belongs in that application.
After binding, verify the same solver in a mixed application. Record
macOS checks as outstanding until they run on that host.

### Aufbau redesign results on Linux

The original redesign used Phases 1–25. The following integration
records retain those identifiers. The [retained computation plan](aufbau-retained-computation-plan.md)
starts at Phase 0 with the final redesign results as its baseline.

In [redesign Phase 25](#dependencies-across-edits-on-linux) Aufbau
led 18/36 common operations on identical views, 11/33 in the solver
and 3/36 against retained frames. It met 33/38 live budgets twice.

| Phases | Achieved state and evidence |
| --- | --- |
| 1–2 | [Frozen replay](#linux-baseline-before-integration) survived [integration](#integration-on-linux). NucleusUI replaced both standalone products and passed Linux SDK checks. |
| 3–5 | [Root storage](#root-storage-on-linux) rejected stale deliveries. [Compiled rules](#compiled-rules-and-scratch-on-linux) reduced inbox time. [Query isolation](#separate-measurement-and-placement-on-linux) preserved committed placement. |
| 6–7 | [Merged edits](#changed-contributions-on-linux) stopped at unchanged parent inputs. [Ordered delivery](#committed-geometry-on-linux), batched damage and [sparse scheduling](#scheduling-pending-layout-hooks-on-linux) reduced frame work. |
| 9 then 8 | [Flex](#flex-line-reuse-on-linux), [wrap](#wrap-convergence-on-linux), [grid](#grid-resize-on-linux) and [resolved bounds](#resolved-bounds-on-linux) reused independent work before [hierarchy](#hierarchy-changes-on-linux) and [retirement](#root-retirement-on-linux) changes. |
| 10–11 | [Damage handling](#display-damage-on-linux) reduced delivery costs. The [integrated baseline](#integrated-qualification-on-linux) met 28/38 budgets twice. |
| 13 then 12 | [Compiled lines](#compiled-lines-on-linux) specialized fixed and equal shares. [Attribution](#execution-costs-on-linux) separated first use, solving and delivery. |
| 14–16 | [Constraint reuse](#constraint-reuse-on-linux), [membership repair](#hierarchy-repair-on-linux) and [wrap and grid repair](#wrap-and-grid-repair-on-linux) preserved unaffected assignments. |
| 17–20 | [Geometry transactions](#geometry-transactions-on-linux), [short paths](#first-use-and-small-layouts-on-linux), [dense access](#dense-record-traversal-on-linux) and [in-place commits](#in-place-frame-commits-on-linux) reduced delivery and allocation costs. |
| 21–23 | [View lifetime](#view-construction-and-retirement-on-linux) changes cut mounted cold heap by 36%. [Retained programs](#container-programs-on-linux) and [direct leaf assignment](#direct-leaf-lines-on-linux) reduced repeated layout work. |
| 24–25 | [Translations](#sibling-translations-on-linux) finish before observers. [Dependency checks](#dependencies-across-edits-on-linux) removed 64 measurements per track resize with unchanged frame writes across 931 steps. |

### Integration on Linux

The NucleusUI solver now consumes views directly. No algorithm, cache
capacity, scheduling rule or delivery boundary changed. The measurements
below use Swift 6.4.4, Linux x86_64 and the release configuration.
The controls in [the preceding phase](#linux-baseline-before-integration)
used an extra driver in the rotation. Compare each live run against its
own references. Cross-version differences are descriptive.

Run `20261217T074018.168Z-1106927986` passed all 810 UI and 63 shell
product tests and the application, umbrella, editing, embedder, public
source and Wasm application checks. Chromium and native exercised the
same fractional style edit. Android has no path to NucleusUI. The Linux
SDK consumer (`f1e0c4eb7d6a`) and release check (`5c2c78575be1`) passed.
The staged executable had a single NucleusUI layout entry point. Its
link inputs contained no standalone or reference modules. The Linux API
and ABI descriptors matched the [reviewed exports](../../architecture/system-architecture-qualification.md#baseline-review).
Formatting the fixture manifest reran only the staged consumer
(`28fd7b8aee98`), which passed. The warm plan matched all 300 resolved keys. macOS descriptor review,
staging, DocC and performance remain open.

Diagnostic key `2cc8173893d6` reproduced the 153-line change record,
callback stream, all 904 rows of deterministic counters and every type
stride. Chromium reproduced the same geometry. The shaped view replay
(`9abb64cf27d7`) matched the earlier record byte for byte. The live
comparison closure shrank from 50 tasks to 42. Taffy, Starlight, Yoga,
bindings and shaping reused their keys. The browser recipe changed
alongside the driver and emitted identical frames.

| Linux release file | Before (bytes) | Integrated (bytes) |
| --- | ---: | ---: |
| NucleusUI and its layout dependency | 11,493,224 | 11,401,728 |
| LayoutBenchmarks executable | 52,120 | 38,768 |

The original library total includes 1,059,632 bytes for AufbauCore.
The executable also lost the storage selector. Compare runtime libraries
separately from the driver. The integrated solver still uses a 712-byte
state, 488-byte style and 720-byte scratch item.

For the [private body edit](../../collider/collider-build-qualification.md#incremental-build-check)
the warm Linux selection included LayoutBenchmarks, AppTests, UITests,
ShellProductTests and the SDK surface. Reserving four changed views in
the solve branch executed 21 of 134 tasks. NucleusUI took 37.70 seconds.
Its objects and serialized module changed. Its imports and public interface
did not. The three test executables and benchmark recompiled and relinked.
UITests compilation took 45.92 seconds. Library importers reused their
compiles, dependent libraries relinked and the SDK surface stayed cached.
Restoring the line recovered all 134 original keys. The public move
itself changed the UI interface, application importers, SDK, browser and
shell. Collider's catalog tests also check the private and public edit
boundaries.

#### Live comparison after integration

The [live scorecard](#linux-scorecard) includes construction, mutation,
measurement and actual frame delivery. The references deliver to frame
storage. Two interrupted attempts overlapped unrelated Collider work
and were discarded. Each accepted run used 20 trials pinned to logical
CPU 6 and the original reference binaries. The five-driver lane produces
248 paired comparisons, including 92 diagnostic rows. The 67 scorecard
rows include 25 diagnostics. Rank the other 42 operations.

| Label | Measurement key | Results | Live budgets met |
| --- | --- | --- | ---: |
| `view05-cpu6` | `6037f5f378c3` | [Pairs](../../../integration-tests/layout/Reference/retained-view05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-view05-linux-x86_64.csv) | 14 / 38 |
| `view06-cpu6` | `1967299cb9e6` | [Pairs](../../../integration-tests/layout/Reference/retained-view06-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-view06-linux-x86_64.csv) | 12 / 38 |

Each cell below gives wins / losses / unresolved. A common win requires
a lead against every provider and both Taffy configurations.

| Comparison | First | Repeat |
| --- | ---: | ---: |
| Common against unrounded Taffy | 5 / 29 / 2 | 4 / 29 / 3 |
| Common against Taffy 1× | 9 / 27 / 0 | 9 / 27 / 0 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 2 / 33 / 1 | 1 / 33 / 2 |
| Grid against unrounded Taffy | 0 / 4 / 2 | 0 / 5 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 0 / 4 / 2 | 0 / 5 / 1 |

The last of 256 siblings led in both runs. The warm leaf edit led
unrounded Taffy by 2.91 and 2.83 µs in the paired medians. The repeat
did not clear its 7.07 µs noise allowance. The first edit was unresolved
against unrounded Taffy both times. Of the 36 common operations, 32 took
at least twice the fastest control's p50 in each run. The median ratio
was 7.45 and 7.47. The live path still includes view construction and
delivery missing from the reference engines.

| Native p50 in µs unless marked | Phase 1 repeat | First | Repeat |
| --- | ---: | ---: | ---: |
| Cold mount, 5,461 views | 38,102 | 36,891 | 36,798 |
| First leaf | 32.13 | 20.12 | 20.22 |
| Warm leaf | 7.68 | 7.02 | 7.01 |
| Resize, 341 views | 193.12 | 187.19 | 187.30 |
| First of 256 | 170.02 | 165.91 | 166.23 |
| Last of 256 | 14.84 | 14.31 | 14.29 |
| Bar reorder | 55.73 | 54.83 | 54.85 |
| Bar detach | 55.34 | 54.42 | 54.41 |
| Bar insert | 29.69 | 29.37 | 29.39 |
| Wrap resize | 151.41 | 147.95 | 148.20 |
| Shared tracks resize | 192.40 | 186.40 | 186.62 |
| Word resize p99 | 68.55 | 66.81 | 67.06 |

Both integrated medians fell below both Phase 1 medians on 41 of the
42 ranked operations. Cold removal overlapped. Twelve live budgets
passed both times. The word-resize tail stayed under 71.04 µs. On the
5,461-view retained tree, mount requested 45,172 allocations against
45,213 before integration. The last warm edit still allocated eight
times. The heap delta just before removal was 19,540,752 bytes and
after removal 161,664 bytes. Peak RSS was 43.50 and 43.68 MB. The
unchanged work counts and small storage difference leave per-view
state and allocation as the next targets.

The 19 default-view workloads used `view05-cpu6` (key `dbff4c7dd648`).
Excluding warmups, the median of summed native inbox time per launch
fell from 99.92 to 94.43 ms. Narrowing limits, percentages and wrapping
took 6.33, 10.50 and 99.06 µs respectively against 6.74, 11.12 and
99.79 µs before integration. Mount also fell in all three cases, so
there was no additional mount cost to recover. Wrapping still exceeds
the earlier 92.97 µs control. All measurement and report keys matched
their warm plans. Both report exports matched the saved CSVs byte for byte.

### Root storage on Linux

The [retained checks](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
run reorder, rejected moves, dense compaction, reuse of the same slot
by the same and different views, detached measurement and a move
requested by a measurement callback. They retain a queued delivery
across recycling and require it to resolve to no result. They also
release the last external root owner inside measurement and reuse the
surviving branch. Run these alongside the seeded edits and deep chain.

Linux x86_64 run `20261217T082746.727Z-3751078785` passed all 814 UI
tests, shell product, app, umbrella, editing, embedder, public source,
Wasm application and staged SDK checks. The Linux API and ABI descriptors
matched the reviewed exports. The staged client key was `a2d1d0e2ff42`
and release verification used `99683ac777f1`. All 300 resolved keys
matched the warm plan. Of those, 233 matched the integration baseline.
NucleusUI compiled in 49.9 seconds and UITests in 47.0 seconds. The
application framework reused its compile. The release UI library grew
from 11,401,728 to 11,548,432 bytes. The driver stayed at 38,768 bytes.

The diagnostic replay (`557f2ab3c85f`) matched the complete callback
stream and the 153-line change record. Shaping (`e8e57241499d`) and
Chromium geometry were byte-identical to the integrated run. Across
904 steps, mounts skipped 14,157 invalidation visits and state accesses
before the first attachment. In each bar cycle one entry was discarded
at detach instead of reinsertion. All other deterministic counters
matched, including peak scratch.

| Storage measured with Swift 6.4.4 | Bytes |
| --- | ---: |
| Previous inline state | 712 |
| State in the store, including inline geometry | 536 |
| Dense record including state, range, revision and token | 568 |
| Attachment in the view | 24 |
| Entry in a mixed parent range | 24 |
| Pending delivery | 24 |

The large removal test grows a column to 4,097 live views before
solving, retains its first child and grows it again after compaction.
Sum the capacities of the record buffers, page directory, slot map
and child ranges. This excludes allocator headers, objects, per-view
attachments and buffers created during solving. A single doubling
array reserved 4,816,888 bytes at peak and 37,344 after shrinking.
The [paged store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
reserved 2,406,776 bytes (587.4 per live view) and 2,320 after shrinking
to two. A surviving high slot can retain the integer mapping up to
that slot. The dense records still release whole pages.

Keep pages as independent owners. In a discarded trial forwarding a
borrow through nested `UniqueArray` values triggered a Swift 6.4.4
SIL verifier failure in `OwnershipModelEliminator` in both Wasm and
the staged client. Native release replay aborted on a double free
during growth. Recheck all three paths before revisiting that representation.

The first paged trial indexed every child twice. The optimized binary
showed dynamic exclusivity checks and retains in child lookup and
state access. The two measurements (`ead30b81fcbe`, `2bc50452b442`)
met nine budgets each. The 341-view resize took 204.25 and 204.58 µs.
Wrapping took 175.62 and 174.88 µs. The final implementation reads
the native prefix directly, builds ranges only for mixed order and
resolves slots and records in one scoped access. The page directory
owns independent Swift arrays. The Linux release `withState` entry
point now performs one dynamic exclusivity check and one uniqueness
check. The earlier page-owner implementation performed three dynamic
exclusivity checks and retained the page.

#### Live comparison with root storage

Both Linux x86_64 runs used Swift 6.4.4, release builds pinned to CPU 6
and 20 matched trials. Discard attempts interrupted by other work.
All 42 measurement keys and 43 report keys matched their warm plans.
The reference binaries, shaping and Chromium retained their integration
keys. Each saved report matched Collider's exported bytes. The scorecards
include both percentiles and the frozen limits for each budget miss.

| Label | Measurement key | Results | Live budgets met |
| --- | --- | --- | ---: |
| `dense12-cpu6` | `2d33c9a92cb4` | [Pairs](../../../integration-tests/layout/Reference/retained-dense12-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-dense12-linux-x86_64.csv) | 14 / 38 |
| `dense13-cpu6` | `f2d07813c454` | [Pairs](../../../integration-tests/layout/Reference/retained-dense13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-dense13-linux-x86_64.csv) | 12 / 38 |

Each cell gives wins / losses / unresolved. The live path delivers
to views. References deliver to frame storage. Neither Starlight nor
Yoga supports the grid comparison at these pins.

| Comparison | First | Repeat |
| --- | ---: | ---: |
| Common against unrounded Taffy | 6 / 29 / 1 | 4 / 29 / 3 |
| Common against Taffy 1× | 9 / 27 / 0 | 9 / 27 / 0 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 2 / 33 / 1 | 2 / 33 / 1 |
| Grid against unrounded Taffy | 1 / 4 / 1 | 1 / 4 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 1 / 4 / 1 | 1 / 4 / 1 |

Warm leaf and last of 256 led every control twice. The first leaf
remained unresolved. The clean spans pass took 158 and 157 ns against
188 ns for unrounded Taffy, the first repeatable combined grid win.
On 31 of 36 common operations the live median was at least twice the
fastest reference in both runs. The median ratio was 7.53 and 7.48.

| Native p50 in µs unless marked | Integration repeat | First | Repeat |
| --- | ---: | ---: | ---: |
| Cold mount, 5,461 views | 36,798 | 34,823 | 34,889 |
| First leaf | 20.22 | 16.94 | 17.27 |
| Warm leaf | 7.01 | 6.94 | 6.96 |
| Cold removal | 3,172 | 3,562 | 3,597 |
| Resize, 341 views | 187.30 | 191.78 | 191.94 |
| First of 256 | 166.23 | 174.77 | 175.42 |
| Last of 256 | 14.29 | 14.39 | 14.40 |
| Bar reorder | 54.85 | 56.42 | 56.47 |
| Bar detach | 54.41 | 56.30 | 56.35 |
| Bar insert | 29.39 | 29.60 | 29.55 |
| Wrap resize | 148.20 | 156.60 | 156.91 |
| Shared tracks resize | 186.62 | 188.06 | 188.18 |
| Word resize p99 | 67.06 | 71.19 | 71.45 |

Twelve budgets passed both times. Word resize exceeded its 71.044 µs
tail limit in both trials. The changes relative to
[integration](#live-comparison-after-integration) are unpaired.
Cold construction fell from 19.84 to 18.15 ms in the repeat. On the
retained tree, mount requests rose from 45,172 to 45,303 and the warm
edit still made eight requests. The heap delta fell from 19,540,752
to 19,069,840 bytes (3,492 per live view including the hierarchy).
After removal it rose from 161,664 to 165,936 bytes. Peak RSS was
43.68 and 43.36 MB.

The default-view workloads (`dense11-cpu6`, key `8780c7218e0b`)
matched all 112 warm keys. Excluding warmups, median total inbox time
per launch rose from 94.43 to 95.70 ms. The mixed and restore steps
accounted for most of the increase. Their p50 rose from 242 to 248 µs
and 282 to 287 µs. Narrowing limits, percentages and wrapping took
6.55, 10.80 and 98.83 µs. Neither limits nor percentages repaid the
extra mount time. Alternating wrap medians imply about 186 resizes
to recover the 31.83 µs mount increase, before teardown. The actual
full wrap trace rose from 21.73 to 21.85 ms. Treat the small difference
in resize medians as inconclusive.

Removal regressed on all 19 workloads. The release binary copies records
while filling holes and trims buffers during destruction. The same
path preserves surviving branches and releases vacant pages. Measure
bulk root retirement separately from individual detach before changing
that tradeoff. Keep the word tail, wrapping, first sibling, teardown
and total inbox time visible when measuring compiled rules.

### Compiled rules and scratch on Linux

Compare the [root storage runs](#live-comparison-with-root-storage)
with two separate changes. First compile rules and keep the old
container allocations. Then reuse scratch. Charge preparation to
attachment and style edits, including cold fields. The retained
NucleusUI path delivers frames to views. The references deliver to
frame storage. Cross-version differences are unpaired.

Across 904 steps the previous 49,442 solver style reads became 49,442
compiled rule reads. Of 14,042 compilations, 180 occurred outside
mount. A 341-view resize read 42 compiled rules and no authored styles.
The mixed inbox edit compiled one input and read 140 rules. All three
implementations recorded 71,919 cache hits, 44,000 plans, 16,780 leaf
measurements, 2,540 freeze rounds, 214,265 factor scans and 87,050
occupied cells. Fully explicit 1,024 × 1,024 placement marked none.

| Stride or capacity in bytes | Phase 3 | Rules | Rules and scratch |
| --- | ---: | ---: | ---: |
| Authored style | 488 | 488 | 488 |
| Dense record | 568 | 680 | 680 |
| Item | 720 | 344 | 344 |
| Store at 4,097 views before solve | 2,406,776 | 2,872,696 | 2,872,696 |
| Store after shrinking to two views | 2,320 | 2,768 | 2,768 |
| Active buffers at 5,461-view mount | 17,464 | 8,440 | 14,792 |
| Active buffers at 256-sibling mount | 187,992 | 88,136 | 88,600 |
| Active buffers at depth 64, stretch | 47,936 | 33,272 | 87,368 |
| Largest active buffers across diagnostic steps | 202,328 | 131,432 | 131,936 |

Each rule adds 112 inline bytes. The store figures exclude cold
allocations and traversal buffers. The original peak counters omitted
heap container objects. The new ones include the 464-byte sizing frame
and the 504-byte placement frame at reserved capacity. The deep stretch
case releases both stacks on return. The 5,461-view root kept 18,888
bytes after mount. The largest retained scratch was 90,336 bytes.
Check both deep and wide trees. Trim large buffers as the store shrinks
and drop all view references when the traversal finishes.

#### Ownership and build checks

Linux x86_64 run `20261217T091110.116Z-1386556127` passed all 816 UI
tests, including a leaf querying a wide sibling while both ancestors
have unfinished work. The test then removes that branch and verifies
capacity falls and the surviving branch lays out correctly. Repeat
the [lifetime cases](#root-storage-on-linux), 480 edits and 8,193-view
chain with the attached percentage and hidden style replacement test.

The application, umbrella, shell, editing, embedder, public source,
Wasm application, staged SDK client (`c55300f0d42b`) and release check
(`3c4fe0495d61`) passed. Both builds matched all 300 warm keys and
retained 233 from Phase 3, including the application framework compile.
The final NucleusUI and UITests compiles took 49.6 and 44.1 seconds.
The UI library grew from 11,548,432 to 11,610,200, then 11,760,736
bytes. The driver remained 38,768 bytes. The reviewed Linux API and
ABI descriptors matched. The diagnostic run (`a4553d2437ef`) and shaped
replay (`51e28b5e83e0`) preserved the callback stream, all 15 geometry
traces and 153 change lines. The three reference binaries kept their
keys. Chromium keyed on the changed Go diagnostic source but produced
identical geometry.

Keep the track element visible inside NucleusUI. With a file-private
element in the cross-file scratch type, Swift 6.4.4 passed native
release and Wasm but the staged client failed LLVM verification. The
generated module referenced private track metadata with invalid linkage.
Changing the element's visibility to internal passed all three builds.

#### Live comparison with compiled rules and scratch

Each Linux x86_64 release run used Swift 6.4.4 on CPU 6 with 20
matched trials. The 42 measurement, 43 report and 112 workload keys
matched the warm plans. All three report exports matched the saved
files byte for byte.

| Label | Measurement key | Results | Live budgets met |
| --- | --- | --- | ---: |
| `compile01-cpu6` | `61fbb746f45c` | [Rules pairs](../../../integration-tests/layout/Reference/retained-compile01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-compile01-linux-x86_64.csv) | 17 / 38 |
| `flat12-cpu6` | `79c3f962e9d2` | [Scratch pairs](../../../integration-tests/layout/Reference/retained-flat12-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-flat12-linux-x86_64.csv) | 16 / 38 |
| `flat13-cpu6` | `6a6752313d8c` | [Repeat pairs](../../../integration-tests/layout/Reference/retained-flat13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-flat13-linux-x86_64.csv) | 17 / 38 |

Cells give wins / losses / unresolved. Only Taffy supports grid at
these pins. Fifteen budgets passed in both scratch runs.

| Comparison | Rules | Scratch | Repeat |
| --- | ---: | ---: | ---: |
| Common against unrounded Taffy | 5 / 29 / 2 | 5 / 29 / 2 | 5 / 29 / 2 |
| Common against Taffy 1× | 9 / 27 / 0 | 9 / 27 / 0 | 9 / 27 / 0 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 32 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 2 / 33 / 1 | 2 / 33 / 1 | 2 / 33 / 1 |
| Grid against unrounded Taffy | 0 / 4 / 2 | 0 / 4 / 2 | 1 / 4 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 0 / 4 / 2 | 0 / 4 / 2 | 1 / 4 / 1 |

The warm leaf and last of 256 led every engine. The first leaf
remained unresolved. The clean spans pass took 156 ns against 188 ns
for unrounded Taffy in both scratch runs. The allowance fell from
36 to 10 ns on repeat. Only the repeat cleared it. The median ratio
to the fastest common reference fell from 7.48 in the Phase 3 repeat
to 7.11 with rules and 6.86 and 6.84 with scratch. On 31 common
operations the live path still took at least twice the reference time.

| Native p50 in µs unless marked | Phase 3 repeat | Rules | Scratch | Repeat |
| --- | ---: | ---: | ---: | ---: |
| Cold mount, 5,461 views | 34,889 | 34,350 | 33,765 | 33,807 |
| First leaf | 17.27 | 15.20 | 16.71 | 16.52 |
| Warm leaf | 6.96 | 6.60 | 6.76 | 6.80 |
| Cold removal | 3,597 | 3,572 | 3,564 | 3,595 |
| 341-view resize | 191.94 | 188.92 | 189.29 | 188.47 |
| First of 256 | 175.42 | 172.11 | 171.74 | 172.43 |
| Last of 256 | 14.40 | 14.38 | 14.45 | 14.47 |
| Feed, all rows | 365.96 | 345.90 | 317.90 | 316.80 |
| Bar reorder | 56.47 | 52.57 | 50.26 | 50.39 |
| Bar detach | 56.35 | 52.55 | 50.33 | 50.44 |
| Bar insert | 29.55 | 25.79 | 23.61 | 23.77 |
| Wrap resize | 156.91 | 148.15 | 148.34 | 153.45 |
| Shared tracks resize | 188.18 | 168.33 | 152.07 | 152.69 |
| Word resize p99 | 71.45 | 69.37 | 69.85 | 70.11 |
| Feed, all rows p99 | 400.93 | 361.29 | 431.71 | 340.24 |

The feed tail met its budget only on repeat. The word tail passed
both times. The 341-view resize p99 rose from 197.26 to 208.72 and
208.48 µs, within budget. Whole-root teardown still retires individual
records so surviving branches retain their geometry. The four-sibling
teardown regressed from 22.94 to 24.84 and 24.18 µs with unchanged
allocation count. Small roots now release scratch too. Treat teardown
as open even though live bar detach improved.

The 5,461-view tree requested 45,303 allocations with rules alone
and 41,210 with scratch. Warm leaf requests fell from eight to three,
341-view resize from 42 to 11 and full feed from 280 to 76. Tree heap
delta rose from 19,069,840 to 19,687,120 to 19,699,520 bytes, then fell
to 161,040 after removal. Peak RSS reached 44.17 MB on repeat. The
256-item freeze fixture exposes the higher cost of cold fields. Its
limits added 256 mount requests. With scratch it used 2,229 requests
and 1,158,112 bytes against 1,980 and 935,840 before Phase 4. Recheck
this case before adding per-child storage.

#### Default views and preparation cost

Compare the 19 workloads using keys `26c8ba55ba43`, `72ad5aec0c1f`
and `1b673bd64e16`. Sum native time by launch after excluding warmups,
then take the median of 20 launches. Include removal in these totals.

| Trace in ms | Phase 3 | Rules | Scratch | Repeat |
| --- | ---: | ---: | ---: | ---: |
| Mixed inbox | 95.70 | 87.05 | 80.12 | 79.69 |
| 192 alternating widths, wrapping | 21.85 | 19.71 | 17.62 | 17.61 |
| 192 alternating widths, limits | 1.537 | 1.512 | 1.516 | 1.513 |
| 192 alternating widths, percentages | 2.277 | 2.241 | 2.232 | 2.238 |
| Successive freezes, 256 items | 180.95 | 170.82 | 164.34 | 164.83 |
| Mixed occupancy, 128 × 128 | 2.213 | 2.124 | 1.987 | 2.058 |

All three drag fixtures mounted faster in both scratch runs than
in Phase 3, so there was no extra preparation cost to repay. With
rules alone the limits mount increase and saving per resize were
both about 0.08 µs, too small for a reliable break-even estimate.
Wrapping narrow fell from 98.83 to 77.64 and 77.42 µs. The inbox
interquartile ranges were 95.58–96.06 ms in Phase 3 and 79.68–80.67
and 79.27–80.36 ms with scratch. Inbox size-only requests still built
plans and made 108 allocations, down from 214. Separate measurement
from placement next.

### Separate measurement and placement on Linux

Retain the assigned offer and local geometry in the child slot. A
measurement entry holds a proposal, metrics and the kind of work that
placement can reuse. The parent keeps line contributions and an index
for a pending edit. Child assignments live only for one placement pass.
The stride of a proposal fell from 120 to 80 bytes, sizing from 184 to
144, state from 536 to 456 and a dense record from 680 to 600. A
transient child assignment takes 128 bytes. A retained flex rule grew
from 64 to 104 bytes because it now supplies the cross offer.

Repeat the [solver tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
with intervening queries, two consecutive edits, 80 distinct widths,
direction and environment changes, intrinsic grid tracks and both
baselines. Compare changed identities and geometry with fresh trees.
Exercise eviction inside a moving suffix and resize past the last
child's edge. A clean scheduled root must read zero rules and zero
children. Size-only and repeated queries must build zero assignments
and publish nothing. Require one cache hit on the repeated query.

Keeping the two most recent offers of each mode reused a paragraph
when a previous width returned. The shaping replay rejected the
changed call count. A single offer per mode passed shaping but an inbox
query displaced the measurements needed on restore. The median inbox
trace took 86.43 ms. Separate the last explicit query from provisional
layout measurements for each of four bounded axis combinations.
Share one intrinsic entry. A continuous width sweep can populate at
most nine entries per attachment, each 128 bytes before allocation
overhead and spare capacity.

Compare exact keys (`split04`) with ignoring redundant bounds on a
definite leaf axis (`leaf11`). A padded leaf measured once when only
its redundant minimum changed. A one-step change in the definite
width, a different resolved percentage, direction or environment
required a new measurement. The two runs had identical callback
streams and work counts on all 904 steps. The inbox took 75.59 and
75.48 ms. Credit no timing gain to the relaxed comparison.

Linux x86_64 run `20261217T174433.540Z-826330228` passed 820 UI tests,
including the 480 edits and the 8,193-view chain. Application, umbrella,
shell, editing, embedder, public source, Wasm, staged SDK client
(`f84343ede683`) and release checks (`7f772f1a4dba`) passed. The
reviewed Linux API and ABI descriptors matched. The warm plan matched
all 300 resolved keys, with 233 unchanged from Phase 4. NucleusApp
compilation, the three reference binaries, bindings and shaping kept
their keys. Chromium rebuilt against the changed diagnostic source.
UI and test compilation took 53.4 and 49.5 seconds. The UI library
grew from 11,760,736 to 11,889,904 bytes. The driver remained 38,768.

The final diagnostic run (`e8d372fd5664`) preserved all 15 traces,
153 change lines and every callback except measurement. All 206 fewer
measurements came from the inbox, bringing the replay to 16,574.
The second cycle's size query made zero leaf calls instead of 73 and
built zero child assignments instead of 100. The mixed edit fell
from 80 to 69 calls and each restore from 96 to 35. The shaped
record (`4b91823ec839`) and geometry oracle matched byte for byte.

On the 64-level stretched column, placement originally repeated
flex distribution even when a child kept its initial offer. Recording
that fact for a sole start-aligned or stretched child restored sizing
visits from 129 to 66 and freeze rounds from 126 to 63. On the first
edit of 256, looking up unchanged children to reconstruct the suffix
doubled child reads to 513. Advancing from committed extents during
placement brought reads back to 258 and rule reads from 257 to two.

Mounting 5,461 views fell from 41,210 to 39,847 allocation requests
and from 19,699,520 to 18,361,664 retained heap bytes. Active scratch
rose from 14,792 to 712,328 bytes because the pass now owns the
assignments previously retained in the tree. Reserving space once
on cold mount avoided growing the buffer during traversal. Only
17,032 spare bytes survived. The inbox mount took 1,067 allocations
against 997 before the split. Its warmed size query fell from 108
to five allocations and restore from 113 to 21. The mixed edit
rose from 38 to 56. Track this cost in the batch work.

#### Live comparison after separating measurement

Use native release on Linux x86_64 with Swift 6.4.4, CPU 6 and
20 matched trials per comparison. Keep the two cache trials separate
from the two final runs. The final runs also advance fixed siblings
during placement and skip redistribution of a sole child that kept its
offer. The live measurements include applying frames to real views.
The four controls deliver to retained frame storage.

| Label | Measurement key | Results |
| --- | --- | --- |
| `split04-cpu6` | `ef31c0fdf4f0` | [Exact pairs](../../../integration-tests/layout/Reference/retained-split04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-split04-linux-x86_64.csv) |
| `leaf11-cpu6` | `428b6e805b43` | [Definite leaf pairs](../../../integration-tests/layout/Reference/retained-leaf11-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-leaf11-linux-x86_64.csv) |
| `place11-cpu6` | `eba4bbb52bd3` | [Final pairs](../../../integration-tests/layout/Reference/retained-place11-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-place11-linux-x86_64.csv) |
| `place13-cpu6` | `d48ee3a0b0ca` | [Repeat pairs](../../../integration-tests/layout/Reference/retained-place13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-place13-linux-x86_64.csv) |

The repeat used `place12-cpu6` for the 19 workloads. Another build
interrupted the live comparison under that label. Exclude its samples. The fresh
`place13-cpu6` live comparison ran separately. In both final runs the
42 measurement, 43 report and 112 workload keys matched their warm
plans. All four pairs of exported reports matched the saved CSVs.

Each cell gives wins / losses / unresolved. Only Taffy supports grid
at these pins. The scorecards give both thresholds and both observed
percentiles for every budget.

| Comparison | Exact | Definite leaf | Final | Repeat |
| --- | ---: | ---: | ---: | ---: |
| Common against unrounded Taffy | 5 / 30 / 1 | 6 / 30 / 0 | 4 / 30 / 2 | 3 / 30 / 3 |
| Common against Taffy 1× | 9 / 26 / 1 | 9 / 26 / 1 | 9 / 26 / 1 | 9 / 26 / 1 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 32 / 0 | 4 / 32 / 0 | 4 / 32 / 0 | 3 / 32 / 1 |
| Common against all four | 2 / 34 / 0 | 2 / 34 / 0 | 2 / 34 / 0 | 0 / 34 / 2 |
| Grid against unrounded Taffy | 1 / 4 / 1 | 1 / 4 / 1 | 0 / 4 / 2 | 1 / 4 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 1 / 4 / 1 | 1 / 4 / 1 | 0 / 4 / 2 | 1 / 4 / 1 |
| Live budgets met out of 38 | 15 | 14 | 12 | 15 |

| Native p50 in µs unless marked | Exact | Definite leaf | Final | Repeat |
| --- | ---: | ---: | ---: | ---: |
| Cold mount, 5,461 views | 34,527.98 | 34,391.82 | 34,641.76 | 34,716.17 |
| First leaf | 21.47 | 21.31 | 23.01 | 22.75 |
| Warm leaf | 7.05 | 7.04 | 7.06 | 7.07 |
| Resize, 341 views | 186.94 | 186.23 | 187.35 | 187.07 |
| First of 256 | 195.13 | 193.87 | 154.18 | 155.91 |
| Last of 256 | 14.52 | 14.49 | 14.53 | 14.59 |
| Bar insert | 21.96 | 21.93 | 22.23 | 22.18 |
| Bar reorder | 48.67 | 48.55 | 48.96 | 48.85 |
| Bar detach | 48.70 | 48.59 | 48.99 | 48.85 |
| Wrap narrowing | 140.05 | 139.12 | 137.48 | 137.24 |
| Word resize p99 | 59.33 | 59.50 | 61.64 | 57.31 |
| Shared tracks resize | 159.00 | 158.53 | 158.67 | 158.85 |
| Feed, all rows | 306.29 | 305.01 | 306.28 | 306.02 |
| Cold removal | 3,890.52 | 3,908.26 | 4,016.74 | 4,047.57 |

The warm leaf and last of 256 led all four controls in the first run.
On repeat their leads over unrounded Taffy were 3.03 and 3.18 µs.
The allowances were 4.21 and 8.61 µs, leaving both unresolved.
Clean spans led both grid controls only on repeat. The common median
ratio to the fastest reference fell from 6.86 and 6.84 in Phase 4
to 6.39 twice. In both runs 31 operations still took at least twice
as long. Ten budgets passed in both runs, down from 15. Cold mount
p99 rose from 34.74 and 35.97 ms to 38.78 and 39.38 ms, missing the
37.02 ms target despite fewer allocations. Both runs also missed the
clean shaped and wrap tails. The performance gate remains open.

All 19 workloads kept preparation, delivery and removal in
the totals. Inbox p50 per launch was 79.74 and 75.64 ms against
80.12 and 79.69 in Phase 4. Size queries fell from 65.30 to 11.10
and 10.82 µs. The mixed edit rose from 221.03 to 245.24 and 240.45 µs.
Relative to `flat12`, the extra mount cost took five and four resizes
to repay on wrap and 75 and 58 on percentages. On limits, the first
run saved only 21 ns per resize and did not break even over 192 widths.
The repeat repaid mount in 70 resizes.

The 64-level stretch trace took 102.33 and 102.70 ms against 99.66.
Wrapped depth 16 took 20.35 and 20.27 ms against 18.75. It kept two
leaf measurements but reconstructed placement after provisional hits,
raising sizing visits from 48 to 76 on an intrinsic edit. The 256-item
freeze trace took 171.30 and 170.38 ms against 164.34. Each cascade
still scanned 65,536 factors and active scratch rose from 102,936 to
115,152 bytes. Mixed 128 × 128 occupancy took 1.98 ms in both runs.
Carry the wrapped and freeze regressions into the batch work.

### Root edit queue on Linux

The [batch replay](../../../collider/internal/layoutbench/workloads.go)
uses 32 columns of eight measured leaves under a 320-point root.
Stretch absorbs the first width edits. A height edit changes a column
before a size query. Another height edit changes a different column
before placement. Run it only in `layout.diagnose`. Keep all 19 timed
workloads and the ranked comparisons unchanged.

Compare `queue00-cpu6` before the queue (`8e62ff062dee`) with
`queue02-cpu6` after it (`3330314320e0`). Visit counts give before /
after. Each queued entry drained once.

| Edit | Attempts / entries | New dirty records | Invalidation visits | Sizing visits | Placement visits | Leaf calls |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| One leaf | 1 / 1 | 3 | 3 / 3 | 2 / 2 | 9 / 9 | 1 |
| Same leaf three times | 3 / 1 | 3 | 5 / 3 | 2 / 2 | 9 / 9 | 1 |
| Two siblings | 2 / 2 | 4 | 5 / 5 | 5 / 3 | 41 / 9 | 2 |
| Two columns | 2 / 2 | 5 | 6 / 6 | 7 / 7 | 49 / 49 | 2 |
| Edit and query | 1 / 1 | 3 | 3 / 3 | 3 / 3 | 0 / 0 | 1 |
| Other column after query | 1 / 1 | 2 | 3 / 3 | 5 / 5 | 49 / 49 | 1 |

Only the first sibling batch grew the queue. The query preserved pending
work and the next flush delivered all 41 changed children. The clean step
entered no views. Mount skipped 288 invalidation visits. The feed edit
across all rows went from 192 to 256 invalidation visits for 96 entries
and 97 newly dirty records. Each direct edit reaches its parent, even
when that parent was also edited. A query can skip an excluded child
and still cache the parent's size. The [visibility test](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
caught a stale hit when the child returned between queries.

All 913 steps matched the earlier callback and result stream byte for
byte. The 15 geometry traces, 153-line change record, shaped replay
and Linux SDK API and ABI matched Phase 5. All 822 UI tests passed,
including [slot reuse and moves between dirty roots](../../../frameworks/ui/Tests/UITests/LayoutReplayTests.swift)
and [deferred edits](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift).
The consumer run reproduced all 300 keys on a warm plan. It shared
233 keys with `place11`, including the NucleusApp module, SDK surface
and text editing tests. NucleusUI, linked consumers and SDK checks reran.

#### Live comparison with the root queue

Both runs used Swift 6.4.4 release builds on Linux x86_64, CPU 6 and
20 matched trials. No competing build was observed. The 42 measurement,
43 report and 112 workload keys matched each warm plan. The Taffy, Yoga,
Starlight and shaping products kept their keys. Chromium's key changed
and its geometry matched byte for byte. Both pairs of exported reports
matched the measured outputs.

| Run | Live key | Workload key | Evidence |
| --- | --- | --- | --- |
| `queue02-cpu6` | `90f7db465ef1` | `12be1970c2e6` | [Pairs](../../../integration-tests/layout/Reference/retained-queue02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-queue02-linux-x86_64.csv) |
| `queue03-cpu6` | `0553be418451` | `2f5170b171ab` | [Pairs](../../../integration-tests/layout/Reference/retained-queue03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-queue03-linux-x86_64.csv) |

Compare wins / losses / unresolved for the native operation. NucleusUI
applies frames to live views. The references deliver to retained frame
storage. Only Taffy supports grid at these pins.

| Comparison | First | Repeat |
| --- | ---: | ---: |
| Common against unrounded Taffy | 6 / 30 / 0 | 6 / 28 / 2 |
| Common against Taffy 1× | 9 / 26 / 1 | 9 / 26 / 1 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 30 / 2 | 4 / 32 / 0 |
| Common against all four | 2 / 34 / 0 | 2 / 33 / 1 |
| Grid against unrounded Taffy | 1 / 4 / 1 | 0 / 4 / 2 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 1 / 4 / 1 | 0 / 4 / 2 |
| Live budgets met out of 38 | 16 | 16 |

The warm leaf edit and the last of 256 led all four controls twice.
Clean spans led both grid controls once and remained unresolved on
repeat. The median ratio to the fastest common control fell from
6.39 in [Phase 5](#live-comparison-after-separating-measurement) to
6.29 and 6.31. Both runs still took at least twice as long on 31 common
operations. Fourteen budgets passed in both runs. Cold mount p99 was
37.86 and 38.10 ms against a 37.02 ms limit. The cost gate remains open.

| Native p50 in µs | Phase 5 | Phase 5 repeat | Queue | Queue repeat |
| --- | ---: | ---: | ---: | ---: |
| Cold mount, 5,461 views | 34,641.76 | 34,716.17 | 34,268.93 | 33,452.40 |
| First leaf | 23.01 | 22.75 | 21.88 | 19.91 |
| Warm leaf | 7.06 | 7.07 | 6.64 | 6.62 |
| First of 256 | 154.18 | 155.91 | 154.14 | 153.82 |
| Last of 256 | 14.53 | 14.59 | 14.48 | 14.49 |
| All feed rows | 306.28 | 306.02 | 300.69 | 300.68 |
| Resize, 341 views | 187.35 | 187.07 | 185.56 | 185.99 |
| Wrap narrowing | 137.48 | 137.24 | 137.33 | 137.08 |
| Shared tracks resize | 158.67 | 158.85 | 158.17 | 158.36 |
| Cold removal | 4,016.74 | 4,047.57 | 3,981.85 | 3,717.78 |

Record stride grew from 600 to 640 bytes, including eight more bytes
of layout state. On 5,461 views the mount heap delta rose from 18,361,664
to 18,582,352 bytes. Mount requests fell by one to 39,846. A warm leaf
still took three requests overall. The first all-row edit on each
fresh feed grew the buffer ten times and took 21 requests against 11.
The inbox reused its buffer and kept 56 requests per warmed mixed edit.

Across the 19 additional workloads, inbox p50 per launch including mount
and removal was 75.02 and 75.10 ms against 79.74 and 75.64 ms. A mixed
edit took 239.06 and 238.80 µs. Compared with `place11`, the first run
repaid extra mount cost in 38 resizes on limits and an estimated 239
on percentages, beyond the 192-width trace. Wrap mounted faster. On
repeat all three mounted faster than `place11`.

Wrapped depth 16 took 19.80 and 19.78 ms and retained 76 sizing visits
on an intrinsic edit. The 256-item freeze took 168.94 and 169.01 ms with
65,536 factor scans. The explicit 1,024-track resize regressed from
23.34 and 23.64 to 27.18 and 27.21 µs. It enqueued no edits and kept
two sizing visits, two placement visits, zero occupied cells and eight
allocation requests. Isolate the extra layout time in
[grid reuse](#grid-resize-on-linux).

### Changed contributions on Linux

The [row batch](../../../collider/internal/layoutbench/workloads.go)
adds eight diagnostic steps to the [queue replay](#root-edit-queue-on-linux).
Mount 32 fixed rows, each containing a measured label and a trailing
sibling. Edit the last, first and middle labels in that order. Then
grow the middle row, query between edits and narrow the viewport while
editing. The driver reconstructs a fresh tree at every step. Keep this
case outside the ranked operations and the 19 timed workloads.

Compare the original queue with these inputs (`inputs00-cpu6`, diagnostic
key `2ecfa9de30c9`) and the final solver (`inputs02-cpu6`, `234369798bf8`).
Pairs show before / after. The last column excludes the root.

| Batch | Root distributions | Sizing visits | Placement visits | Child plans built | Deliveries |
| --- | ---: | ---: | ---: | ---: | ---: |
| Three independent rows | 1 / 0 | 36 / 6 | 39 / 9 | 38 / 6 | 6 |
| Grow the middle row | 1 / 1 | 37 / 37 | 39 / 39 | 38 / 38 | 22 |
| Three rows across a query | 1 / 0 | 36 / 4 | 39 / 9 | 38 / 6 | 6 |
| Narrow and edit | 1 / 1 | 100 / 100 | 97 / 97 | 96 / 96 | 96 |
| Two independent columns | 1 / 0 | 7 / 4 | 49 / 18 | 48 / 16 | 0 |
| Two growing columns across a query | 1 / 1 | 5 / 4 | 49 / 49 | 48 / 48 | 41 |

The rows across a query and columns across a query show the subsequent
placement pass alone. Each query preserved all published results.
The [work checks](../../../collider/internal/layoutbench/diagnostics.go)
reject redistribution of independent rows and columns. The
[solver tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
also change the baseline of a fixed child, extend and retract visible
overflow beside a clipped branch, force shrink across edited siblings
and change percentage bases, direction and environment.

The first pass through the branch buffer (`inputs01-cpu6`) raised state
accesses on a warm leaf from 21 to 27 and at stretch depth 64 from 138
to 202. Assigning immediately when a single path settles restored both
counts. Passing complete child plans to a redistributing parent when the
offer still matches reduced the two growing columns from 64 rebuilt
plans to 48. A branch entry occupies 112 bytes while in use. The
5,461-view warm tree kept 18,056 spare scratch bytes against 17,200.
The layout record stayed at 640 bytes.

All 921 steps preserved the full result and callback trace, including
16,979 measurements, 27,318 deliveries and 21,957 hooks. The 15 geometry
traces, 153-line change record, shaping replay and SDK API and ABI matched.
All 824 UI tests passed. The Linux consumer run shared 230 of 300 keys
with `queue02`. NucleusUI, linked consumers, the benchmark drivers and
SDK checks reran. NucleusApp compilation and text editing tests reused
their products. The first repeat had unresolved diagnostic dependencies.
After rebuilding the missing inputs, the warm plan matched all 300 keys.

The 19 additional workloads ran as `inputs02-cpu6` (`b5fd6d9ccd6a`)
and `inputs03-cpu6` (`445b0495cdbc`). Inbox p50 per launch including
mount and removal was 74.90 and 75.23 ms against 75.02 and 75.10 ms.
The mixed edit changed constraints, so both solvers visited 101 views
during placement. It took 238.52 and 239.01 µs and retained 56 allocation
requests. Mount cost fell against `queue02` on all three continuous
resizes, leaving no extra cost to repay. The wrap trace took 16.49
and 16.68 ms against 16.64 and 16.59 ms.

The depth-16 wrapped edit still took 76 sizing visits for two leaf
measurements. The 256-item freeze still scanned 65,536 factors.
The 1,024-track resize took 23.26 and 27.15 µs, spanning the earlier
observations in [both phases](#live-comparison-with-the-root-queue).
The [grid investigation](#grid-resize-on-linux) continued in Phase 9C.

#### Live comparison after merging contributions

Run Swift 6.4.4 release on Linux x86_64, CPU 6 with 20 matched trials.
The build monitor interrupted ranked attempts `inputs03` and `inputs04`.
Exclude both. The completed `inputs03` workload run preceded the
interruption. The two accepted comparisons and two workload runs had
no observed overlap. All 42 measurement, 43 report and 112 workload keys
matched the corresponding warm plans. Both exports matched the measured
reports. Engine and shaping products kept their keys. The Chromium key
changed and its geometry stayed identical.

| Label | Measurement key | Evidence |
| --- | --- | --- |
| `inputs02-cpu6` | `47bcbbeee18d` | [Pairs](../../../integration-tests/layout/Reference/retained-inputs02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs02-linux-x86_64.csv) |
| `inputs05-cpu6` | `6c6d613499da` | [Pairs](../../../integration-tests/layout/Reference/retained-inputs05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs05-linux-x86_64.csv) |

Cells give wins / losses / unresolved. The native operation includes
applying live view frames for Aufbau. Reference drivers deliver to
retained frame storage. Only Taffy supports grid at these pins.

| Comparison | First | Repeat |
| --- | ---: | ---: |
| Common against unrounded Taffy | 6 / 30 / 0 | 6 / 29 / 1 |
| Common against Taffy 1× | 9 / 26 / 1 | 9 / 26 / 1 |
| Common against Starlight | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 2 / 34 / 0 | 2 / 33 / 1 |
| Grid against unrounded Taffy | 0 / 4 / 2 | 1 / 4 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 0 / 4 / 2 | 1 / 4 / 1 |
| Live budgets met out of 38 | 16 | 12 |

| Native p50 in µs unless marked | 6A | 6A repeat | 6B | 6B repeat |
| --- | ---: | ---: | ---: | ---: |
| Cold mount, 5,461 views | 34,268.93 | 33,452.40 | 34,274.06 | 33,379.26 |
| First leaf | 21.88 | 19.91 | 22.62 | 20.29 |
| Warm leaf | 6.64 | 6.62 | 6.66 | 6.67 |
| First of 256 | 154.14 | 153.82 | 153.52 | 153.72 |
| First of 256 p99 | 163.46 | 166.09 | 222.54 | 208.07 |
| Last of 256 | 14.48 | 14.49 | 14.54 | 14.50 |
| All feed rows | 300.69 | 300.68 | 299.14 | 299.40 |
| Resize, 341 views | 185.56 | 185.99 | 185.81 | 185.59 |
| Wrap narrowing | 137.33 | 137.08 | 136.94 | 136.73 |
| Word resize p99 | 57.77 | 57.40 | 62.94 | 56.80 |
| Shared tracks resize | 158.17 | 158.36 | 157.87 | 157.83 |
| Cold removal | 3,981.85 | 3,717.78 | 4,027.55 | 3,722.41 |

The warm leaf and last of 256 led all four references twice. Clean spans
led both grid controls only on repeat. The median ratio to the fastest
common control was 6.32 and 6.29 against 6.29 and 6.31 in 6A. Both runs
still took at least twice as long on 31 common operations. The independent
row and column improvements are outside the ranked fixtures.

Eleven budgets passed in both runs, down from 14. First of 256 missed
its 174.90 µs p99 target twice despite retaining one measurement, 257
placement visits and 256 deliveries. Check the tail with the sibling
and delivery work. Cold mount p99 was 37.94 and 38.69 ms against 37.02 ms.
The mount heap delta held at 18,582,352 bytes with 39,845 requests.
Warm edits still took three requests. The UI library grew from 11,962,368
to 12,040,544 bytes. The performance gate remains open.

#### Costs outside the solver

In the [two 6B runs](#live-comparison-after-merging-contributions),
19 of 36 common operations either skipped the solver or spent more
time before layout than the fastest reference spent on the full operation.
For each ranked row compare the live release summary's `construct` or
`mutation` p50 with the lowest reference `native` p50 from that run.
Count clean calls and removals first to keep the groups disjoint.

| Work outside solving | Rows | Operations in both runs |
| --- | ---: | --- |
| Clean scheduler return | 5 | Bar, shaped text, tree, words and wrap |
| Destruction | 3 | Cold tree, feed and 341-view tree |
| Construction alone exceeded the reference | 3 | Mount the same three trees |
| Mutation alone exceeded the reference | 8 | Bar detach and reorder, both recycle directions, all three limit changes and percentage resize |

For example, in `inputs05` constructing the cold tree took 18.51 ms
against 2.81 ms for the fastest complete mount. Reordering the bar
took 7.06 µs before layout against 3.76 µs for the complete reference
operation. These are descriptive comparisons of different intervals.
Use paired whole operations for win counts.

Compare the `inputs00` and `inputs02` diagnostic replays by fixture,
operation and step. All 36 common operations kept the same sizing visits,
placement visits, leaf measurements, plans built and deliveries. The
independent batch improvement occurred outside the ranking. The following
individual `inputs02` steps identify where to investigate delivery.

| Diagnostic step | Measurements | Deliveries | Solver µs | Delivery µs |
| --- | ---: | ---: | ---: | ---: |
| First of 256, step 1 | 1 | 256 | 37.91 | 112.95 |
| Resize of 341, step 2 | 0 | 84 | 56.16 | 136.54 |
| Wrap resize, step 4 | 0 | 241 | 35.33 | 104.26 |
| Shaped resize, step 2 | 0 | 93 | 14.40 | 40.43 |

### Solver and delivery costs on Linux

Phase 6C measures the existing implementation. It leaves the live
operation, fixture edits, reference pins and 38 budgets unchanged.
Reprocessing the saved `inputs02` and `inputs05` samples and summaries
with the shared estimator reproduced both [6B reports](#live-comparison-after-merging-contributions)
byte for byte, including all 248 pairs and both scorecards.

The [replay](#replay-and-attribution) matched the 6B transcript on all
921 steps, including 16,979 measurements, 27,318 deliveries and 21,957
layout hooks. The new counters recorded 27,827 scheduler visits, 28,017
frame writes, 150,355 ancestor updates across mutation domains and 85,950
frame requests before coalescing. The 15 Chromium traces, 153-line change
record, shaping replay and type strides matched. The diagnostic build
records callbacks with the split enabled. Both release drivers also
matched the checked frames and changed identities.

The Linux consumer run reused 217 of the 300 previous keys and added
35 tasks. The warm plan matched all 335 keys. The UI interface and SDK
surface stayed identical. The SDK release check and consumer passed,
as did Collider's Go suite and all 824 UI tests. An earlier run timed
out awaiting the second observation in
`writesCoalesceAndPublishOneRetainedMutation`. The same test key passed
on retry without edits. The cause remains open.

#### Independent release comparisons

Swift 6.4.4 release, Linux x86_64, CPU 6. Each run used 20 matched
trials per fixture. Discard the interrupted `cost03` live attempt
because another build started. No accepted run overlapped an observed
build. The six shared inputs, including the rebuilt reference binaries,
matched by key and digest. All 43 keys per comparison matched the warm
plans. The exported reports matched the measured outputs byte for byte.

| Series | Label | Measurement key | Evidence |
| --- | --- | --- | --- |
| Solve | `cost03-cpu6` | `b9e60e3fa8c8` | [Pairs](../../../integration-tests/layout/Reference/solve-cost03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-cost03-linux-x86_64.csv) |
| Solve repeat | `cost04-cpu6` | `7c7d44848676` | [Pairs](../../../integration-tests/layout/Reference/solve-cost04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-cost04-linux-x86_64.csv) |
| Live | `cost04-cpu6` | `b259dedda1e7` | [Pairs](../../../integration-tests/layout/Reference/retained-cost04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-cost04-linux-x86_64.csv) |
| Live repeat | `cost05-cpu6` | `da786ceb8f9d` | [Pairs](../../../integration-tests/layout/Reference/retained-cost05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-cost05-linux-x86_64.csv) |

Cells give wins / losses / unresolved. Solve covers 33 common rows
including five clean returns. Live adds three removals and includes
construction and delivery to real views. Controls apply to retained
frame storage. Only Taffy supports the six grid operations at these pins.

| Comparison | Solve | Solve repeat | Live | Live repeat |
| --- | ---: | ---: | ---: | ---: |
| Common against unrounded Taffy | 2 / 30 / 1 | 3 / 29 / 1 | 5 / 29 / 2 | 5 / 29 / 2 |
| Common against Taffy 1× | 12 / 19 / 2 | 12 / 19 / 2 | 9 / 26 / 1 | 9 / 26 / 1 |
| Common against Starlight | 13 / 20 / 0 | 13 / 20 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 13 / 20 / 0 | 13 / 20 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 2 / 30 / 1 | 3 / 29 / 1 | 2 / 33 / 1 | 2 / 33 / 1 |
| Grid against unrounded Taffy | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 4 / 2 | 0 / 4 / 2 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 4 / 2 | 0 / 4 / 2 |
| Median common p50 ratio to fastest | 3.04× | 3.03× | 6.31× | 6.29× |
| Live budgets met out of 38 | — | — | 15 | 19 |

Both solve runs led on shaped resize and last of 256. The warm leaf
also led on repeat. In the first run the unrounded Taffy allowance
of 3.08 µs exceeded the paired lead of 1.23 µs. On repeat the 341-view
leaf was unresolved against that engine at a 274 ns allowance.
Each pairs file records all allowances and intervals. The two live
wins were the warm leaf and last of 256. The cold first leaf and both
clean grid calls remained unresolved live. Fourteen budgets passed in
both runs. The [performance gate](#linux-scorecard) remains open.

| Operation in µs | Solve p50 | Repeat | Live p50 | Repeat | Live p99 | Repeat |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Cold mount, 5,461 views | 4,170.08 | 4,012.48 | 32,932.77 | 32,844.84 | 36,297.09 | 34,686.25 |
| First leaf | 15.66 | 13.58 | 19.18 | 18.49 | 38.53 | 36.41 |
| Warm leaf | 3.15 | 3.14 | 6.66 | 6.64 | 10.10 | 6.91 |
| First of 256 | 32.24 | 32.15 | 153.22 | 153.37 | 217.80 | 218.67 |
| Last of 256 | 2.17 | 2.17 | 14.50 | 14.51 | 20.37 | 20.67 |
| Bar reorder | 25.78 | 25.73 | 48.57 | 48.57 | 52.78 | 52.28 |
| Bar detach | 26.27 | 26.19 | 48.60 | 48.63 | 54.20 | 52.24 |
| Bar insert | 19.32 | 19.24 | 21.92 | 21.96 | 24.76 | 24.62 |
| All feed rows | 154.16 | 153.75 | 299.51 | 298.14 | 346.50 | 332.55 |
| Resize, 341 views | 49.32 | 49.18 | 185.86 | 185.11 | 265.80 | 205.66 |
| Wrap narrowing | 34.36 | 34.13 | 137.82 | 136.69 | 193.29 | 150.60 |
| Word resize | 13.99 | 13.97 | 53.47 | 53.40 | 62.56 | 56.68 |
| Shaped resize | 14.00 | 13.95 | 53.82 | 53.76 | 57.40 | 69.39 |
| Shared tracks resize | 65.79 | 65.75 | 157.82 | 157.45 | 172.63 | 171.65 |
| Cold removal | — | — | 3,603.25 | 3,567.20 | 4,688.36 | 4,384.13 |

In both runs, frame assignment took longer than the entire solve on
17 of the 28 common operations that entered layout. Shaped resize
beat Starlight's 19.09 and 19.08 µs through placement, then spent
39.94 and 39.90 µs assigning frames. Starlight finished its live
operation in 19.43 and 19.42 µs. Conversely, on 24 of 28 operations
the `layout` p50 alone exceeded the fastest reference's `solve` p50
even before counting mutation. Delivery improvements alone cannot
close those gaps. These stage comparisons are descriptive.

Live construction took 18.35 ms on the cold tree in both runs. The
retained 5,461-view mount used 39,845 allocation requests and a heap
delta of 18,582,352 bytes. Peak RSS at that step was 43.18 and 43.20 MB.
Warm leaf and last sibling used three requests each. First sibling and
341-view resize used eleven each.

All 19 additional workloads ran under `cost03-cpu6` (`f1e31b3e0374`).
The warm plan matched all 146 keys. Median total inbox time was 74.84 ms
per launch against 74.90 and 75.23 in 6B. Mixed edits took 238.35 µs
and 56 requests. The wrap trace took 16.55 ms. Mount cost decreased
on each continuous resize against `inputs02`, leaving no preparation
cost to repay. The 1,024-track resize took 23.32 µs.

#### Where each operation spends time

Use the first split run's p50s in µs and the first replay step for
each operation. The scorecards give the individual stages on both runs.
Counts describe work. A visit count alone cannot identify the cost of
an individual instruction. Keep [delivery](#committed-geometry-on-linux),
[view lifetime](#view-storage-on-linux)
and [solver reuse](#flex-line-reuse-on-linux)
as separate experiments.

The separate phase replay (`a0afaa4ec9c8`) distinguishes work within
each stage. For example, bar insertion took 9.65 µs sizing and 7.96
placing. Wrap resize spent 2.64 sizing and 30.83 placing. Shared
tracks resize spent 44.40 sizing and 21.61 placing. On the last sibling
the two manual hooks together took 0.05 µs. Check scheduler traversal
and temporary storage release separately before assigning the full
post-delivery cost to either.

| Ranked operations | Measured work | Next check |
| --- | --- | --- |
| Clean bar, tree, wrap, words, shaped, tracks and spans | 0.14–0.16 through the unchanged viewport assignment and scheduler return. Zero solver calls, scheduler visits or frame writes. | In 7C time the root check separately from setting the same frame and the clock floor. |
| Mount cold tree, feed and 341 views | Solving visits every node. Delivery alone takes 10,127, 280 and 551 respectively. Construction precedes both. | In 7A track changed-buffer growth. In 8A and 8B separate ordinary view allocation from attachment and distribution. |
| Remove those three trees | No solver entry or delivery. The live interval covers releasing views and retained state. | In 8C measure root storage release and subtree survivors independently. |
| First cold leaf, warm leaf and 341-view leaf | Each measures one leaf and visits two placements. First solve takes 15.66 against 3.15 warm and 3.49 in the smaller tree. Scheduling visits 25, 25 and 17 views for two hooks each. | In 7C skip clean branches. In 8A trace first-use allocations before attributing the cold gap. |
| First and last of four | 2.42 and 2.03 through placement, against 0.72 and 0.71 for unrounded Taffy. Each measures one leaf. Four and one frames follow. | In 7A check small-buffer costs. Profile fixed overhead per edit in Phase 10. |
| First and last of 256 | 257 and two placement visits, then 256 and one deliveries. Both spend about 11 more after delivery, visiting 257 views for two hooks. | In 7A and 7B measure frame delivery and invalidation. Use the last edit to isolate scheduler fanout in 7C. |
| Bar detach, reorder and insert | Detach and reorder spend 7–8 in mutation alone and deliver 47–48 frames. Insert spends 17.71 in layout despite one delivery. All redistribute the bar. | In 8B isolate relinking and invalidation. In 9A count independent assignments reused after reordering. |
| Recycle front and back | About 4.2 in mutation, 10.2 in layout and 11.2 in delivery. Both place 25 and move 24 views. | In 7B batch shared ancestor updates. In 8B measure one move through the final callback. |
| One feed row and all rows | One row measures once and delivers 18. All rows take 39.52 in mutation, measure 32 leaves, place 193 and deliver 96. | In 7B count shared ancestor paths. In 9A separate dependent rows from translated rows. |
| Limits grow, shrink and restore, percentage resize | Setting the viewport costs about 0.99, exceeding each fastest solve. All four remeasure three leaves and write four or five frames. | In 7B isolate root size invalidation. In 9D check which offers genuinely changed. |
| Resize 341 views | No leaf measurements. Layout takes 48.28 for 86 sizing and 89 placement visits. Delivery takes 129.40 for 84 views. The step marks 228 ancestors. | In 7A and 7B track publication and ancestor updates separately. In 9D vary one constraint. |
| Wrap edit and resize | One or zero measurements, 257 placement visits, 256 or 241 deliveries. Frame assignment takes 110.74 or 103.33. | In 7B batch frame invalidation. In 9B measure lines revisited through convergence. |
| Words and shaped text, resize and text edits | Resizing measures no leaves and delivers 92–93 frames in about 40. Editing measures one leaf and delivers 96 in about 42. Both visit 97 placements. | In 7A compare translation with individual publication. In 9B check retained breaks against actual shaping. |
| Tracks and spans, intrinsic edits and resize | Layout costs 55–71. Each edit revisits 129 or 97 sizing nodes. Spans resize measures no leaves and still places 65 views. | In 7B isolate delivery of 32–96 frames. In 9C retain cell placement and follow only dependent tracks. |

#### First sibling tail

Inspect the 5,120 first-of-256 edits per run by launch and step, excluding
warmup. In 6A, 14 and 19 edits exceeded the 174,895 ns live p99 budget.
In 6B, 341 and 78 did. Launches 0, 16 and 17 accounted for 279 of 341
in the first run and launch 16 for 59 of 78 in the repeat. Even in the
slowest 52 edits, mutation took at most 1.16 µs. The old samples combine
placement, delivery and the rest of the flush. They cannot identify
which of these stages caused the increase.

Both live repeats also missed the budget. Launch 15 accounted for 90
of 107 misses in `cost04` and launch 2 for 129 of 141 in `cost05`.
Group each pair of first-sibling edits with the following pair of
last-sibling edits. When either first edit exceeded budget, the
following last edits had medians of 20.20 and 20.42 µs against
14.50 µs otherwise. The slowdown also affected edits moving one view.

For each split sample sum `solve` and `apply` from the same step.
The resulting p99s of 164.69 and 165.36 µs did not reproduce the
6B clusters. Group the slowest 52 whole edits in each run and read
their stages directly. Frame assignment occupied 70.6% and 70.7% of
their total elapsed time. Its median in those groups was 124.45 and
123.59 µs against 110.70 and 110.38 across all edits. Solve medians
in the same groups were 36.00 and 32.45 µs against 32.24 and 32.15.

Individual stalls occurred on both sides of the boundary. In `cost03`
launch 11 step 33, solving took 32.11 µs and assigning frames took
217.61. In `cost04` launch 7 step 58, solving took 125.78 and assigning
frames took 111.89. Keep the tail open. At the next cluster capture
on-CPU time and scheduling interruptions alongside the split timestamps.
Use the uninstrumented live series for the budget.

### Committed geometry on Linux

Phase 7A keeps logical results in the [root store](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift).
[Placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
records consecutive siblings in a [delivery buffer](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
when the native prefix supplies their order. A changed descendant
interrupts a run. Mixed slots keep individual identities. Delivery
checks the attachment generation, membership revision and live slot
before reading the committed rectangle. The store releases its page
access before the callback. Only the empty buffer returns to the root.

The [callback tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
read a later sibling's committed result and previous frame, query size
during delivery, change the assigned frame and queue a new child.
They also cover retained capacity, reorder, root transfer, recycled
slots, manual siblings, an exiting member and an inset change at fixed
size. Keep the view's semantic frame. It can differ from committed
geometry during delivery, after an override and after detachment.

In the first trial (`pub02-cpu6`), reading the record through its
yielding subscript took one allocation per changed node. The Linux
release disassembly showed a 1,914-byte allocation and whole-record
copies in the read accessor. First of 256 needed 258 requests against
11 in [6C](#solver-and-delivery-costs-on-linux). Read the token and
rectangle directly on the page. The next trial (`pub03-cpu6`) used
two requests. Building the range still cost 36.84 µs through placement
against 32.15 in the 6C repeat. The final version tracks the active
range in the parent's placement cursor. Its stride stays 440 bytes.

The 921-step replay (`e09556b3d662`) matched every 6C callback, result
and pre-existing work count. Only retained scratch capacity changed.
The 28,017 logical changes used 4,984 individual entries and 3,545
sibling ranges. Each entry occupies 32 bytes against 24 per view in
6C. The largest active buffer used 76,704 bytes on the 5,461-view mount.
It exceeded the 64 KiB ceiling and was released. A subsequent leaf edit
retained 32 bytes. The highest retained scratch total was 117,000 bytes.

| Step | Logical changes | Individual | Ranges | Active capacity in bytes |
| --- | ---: | ---: | ---: | ---: |
| Mount, 5,461 views | 5,461 | 1,365 | 1,024 | 76,704 |
| First of 256 | 256 | 0 | 1 | 64 |
| Last of 256 | 1 | 1 | 0 | 64 |
| Resize, 341 views | 85 | 21 | 16 | 6,720 |
| Shaped resize | 94 | 1 | 1 | 64 |
| Wrap resize | 242 | 1 | 1 | 64 |
| All feed rows | 96 | 96 | 0 | 4,480 |

The replay still made 27,318 deliveries, 28,017 frame writes, 150,355
ancestor updates and 85,950 frame requests. Only 14,210 dirty child
insertions were new. No frame handler was installed. Use an attached
host to verify actual notification coalescing in 7B.

All 827 UI tests passed. The 15 Chromium traces, 153-line change
record and shaping replay (`2b4992ffecc6`) matched. The application,
umbrella, shell, embedder, editing, public source, Wasm application,
SDK release check (`7d713718af62`) and staged consumer (`1028d04f4b4f`)
passed. The warm plan matched all 335 keys. Of these, 263 matched
6C, including NucleusApp compilation. The UI interface and SDK surface
matched. The UI library grew from 12,040,552 to 12,095,536 bytes.

#### Live comparison with grouped delivery

The two Linux x86_64 runs used the [6C timing boundaries](#solver-comparison-inside-nucleusui)
on CPU 6. Each warm plan matched all 43 keys. The exported reports
matched the measured outputs byte for byte. Read the pairs for the
intervals and allowances, and the live scorecards for every actual
and target percentile.

| Series | Label | Measurement key | Evidence |
| --- | --- | --- | --- |
| Solve | `pub04-cpu6` | `af9fb824e153` | [Pairs](../../../integration-tests/layout/Reference/solve-pub04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-pub04-linux-x86_64.csv) |
| Solve repeat | `pub05-cpu6` | `2bddfafca027` | [Pairs](../../../integration-tests/layout/Reference/solve-pub05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-pub05-linux-x86_64.csv) |
| Live | `pub04-cpu6` | `1386c109e44f` | [Pairs](../../../integration-tests/layout/Reference/retained-pub04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-pub04-linux-x86_64.csv) |
| Live repeat | `pub05-cpu6` | `2be38fc30356` | [Pairs](../../../integration-tests/layout/Reference/retained-pub05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-pub05-linux-x86_64.csv) |

Cells give wins / losses / unresolved. The 33 common solves include
five clean returns. Live adds three removals and uses real views.
References apply results to retained frame storage. Only Taffy
supports the six grid operations at these pins.

| Comparison | Solve | Solve repeat | Live | Live repeat |
| --- | ---: | ---: | ---: | ---: |
| Common against unrounded Taffy | 3 / 29 / 1 | 3 / 29 / 1 | 6 / 28 / 2 | 7 / 28 / 1 |
| Common against Taffy 1× | 12 / 21 / 0 | 12 / 21 / 0 | 10 / 26 / 0 | 10 / 26 / 0 |
| Common against Starlight | 13 / 20 / 0 | 13 / 20 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against Yoga | 13 / 20 / 0 | 13 / 20 / 0 | 4 / 32 / 0 | 4 / 32 / 0 |
| Common against all four | 3 / 29 / 1 | 3 / 29 / 1 | 2 / 33 / 1 | 2 / 33 / 1 |
| Grid against unrounded Taffy | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 4 / 2 | 1 / 4 / 1 |
| Grid against Taffy 1× | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 | 2 / 4 / 0 |
| Grid against both modes | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 4 / 2 | 1 / 4 / 1 |
| Median common p50 ratio to fastest | 3.06× | 3.07× | 5.99× | 5.99× |
| Live budgets met out of 38 | — | — | 19 | 22 |

Warm leaf and last of 256 won live on both runs. Shaped resize also
won through placement, then spent another 28 µs assigning frames.
Starlight took 19.08 and 19.11 µs through solve and 19.42 and 19.44 µs
live. Against unrounded Taffy the live shaped resize moved from
unresolved to faster on repeat, as did the clean spans grid. The
341-view leaf solve, first cold leaf live and clean tracks grid live
remained unresolved against that control. Nineteen budgets passed
twice against fourteen in 6C. The [cost gate](#linux-scorecard) stays open.

The first three columns of measurements come from the split build.
Solve includes preparing the delivery buffer. The final two columns
come from independent live runs. Each cell gives first run / repeat.

| Operation in µs | Solve p50 | Frame assignment p50 | After delivery p50 | Live p50 | Live p99 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold mount, 5,461 views | 4,299.09 / 4,013.63 | 9,792.95 / 9,628.15 | 536.81 / 476.64 | 32,456.26 / 32,302.41 | 35,458.41 / 34,763.29 |
| First leaf | 16.36 / 13.67 | 3.40 / 3.01 | 1.66 / 1.63 | 19.19 / 18.42 | 29.23 / 26.08 |
| Warm leaf | 3.11 / 3.11 | 2.27 / 2.26 | 1.32 / 1.32 | 6.64 / 6.65 | 6.91 / 6.87 |
| First of 256 | 36.21 / 36.25 | 77.18 / 77.15 | 10.99 / 10.99 | 125.25 / 125.09 | 137.61 / 139.16 |
| Last of 256 | 2.16 / 2.17 | 1.38 / 1.38 | 10.98 / 10.98 | 14.45 / 14.46 | 16.69 / 16.89 |
| Resize, 341 views | 49.41 / 49.28 | 122.15 / 122.23 | 6.97 / 6.96 | 179.69 / 179.16 | 209.51 / 199.36 |
| Bar reorder | 24.81 / 24.90 | 14.66 / 14.66 | 2.21 / 2.21 | 41.73 / 41.69 | 45.13 / 45.20 |
| Bar detach | 25.34 / 25.46 | 14.30 / 14.32 | 2.17 / 2.17 | 41.89 / 41.85 | 46.13 / 46.71 |
| Bar insert | 19.39 / 19.50 | 0.45 / 0.45 | 2.21 / 2.21 | 21.95 / 21.92 | 24.16 / 24.29 |
| All feed rows | 157.40 / 156.97 | 127.82 / 127.66 | 13.24 / 13.24 | 300.13 / 300.28 | 343.41 / 337.03 |
| Wrap narrowing | 37.91 / 37.77 | 71.58 / 71.44 | 0.15 / 0.15 | 110.10 / 110.09 | 125.62 / 120.37 |
| Word resize | 15.41 / 15.36 | 27.62 / 27.57 | 0.15 / 0.16 | 43.49 / 43.44 | 47.25 / 46.87 |
| Shaped resize | 15.35 / 15.38 | 27.92 / 27.93 | 0.15 / 0.15 | 43.79 / 43.82 | 46.75 / 48.30 |
| Shared tracks resize | 65.48 / 65.67 | 80.79 / 80.60 | 6.01 / 5.99 | 152.44 / 152.17 | 192.17 / 165.20 |
| Cold removal | — | — | — | 3,646.41 / 3,607.13 | 4,892.63 / 4,441.75 |

Compared with [6C](#solver-and-delivery-costs-on-linux), first of 256
spent about 4 µs more through placement and saved 33 µs assigning
frames. Wrap narrowing spent about 3.6 µs more and saved 31 µs. First
of four used a 64-byte buffer and assignment fell from 2.68 to 2.26 µs.
The feed had 96 isolated changes and little net improvement. Clean
tree p50 rose from 137 and 135 ns to 151 and 150 ns. That return
skips placement. Recheck it with the scheduler in 7C.

Both first-of-256 live p99s cleared the [original target](#first-sibling-tail)
of 174,895 ns. Of 5,120 edits per run, two exceeded it in the first
run and 20 in the repeat. Eighteen of those 20 fell in launch 8,
steps 422–542. The p99s of same-step solve plus apply were 139.45 and
135.34 µs in the split runs. Keep checking for intermittent clusters.

Allocation requests fell from 11 to 2 on first of 256, 11 to 3 on
341-view resize, 10 to 1 on wrap narrowing, 9 to 1 on shaped resize
and 21 to 13 on all feed rows. Warm leaf and last sibling each fell
from three to two. Cold construction took 18.27 and 18.24 ms. The
retained 5,461-view mount used 39,849 requests, up four, with a heap
delta of 18,582,000 bytes and peak RSS of 43.21 and 43.13 MB.
Smaller trees can retain more memory between edits. Heap deltas
increased by 4,768 bytes on 341-view resize, 4,000 on all feed rows
and 2,336 on tracks resize. The first two kept 6,720 and 4,480 bytes
of empty delivery capacity respectively. On first of 256 the heap
delta decreased by 1,312 bytes.

All 19 additional workloads ran under `pub04-cpu6` (`101c65a13b75`).
The warm plan matched all 146 keys. Median total inbox time fell from
74.84 to 72.10 ms. Mixed edits took 233.34 µs and 48 requests. The
continuous wrap trace took 16.31 ms. All three continuous resizes cost
less to mount than in 6C, leaving no preparation cost to repay.
The 1,024-track resize took 23.38 µs.

### Batched geometry invalidation on Linux

Phase 7B records each changed child's identity immediately. Its
[parent](../../../frameworks/ui/Sources/NucleusUI/View.swift) propagates
the latest geometry generation when the next changed view belongs to
another parent, an observer reads subtree generations, an independent
geometry mutation occurs or delivery ends. A missing action policy
already means no animation in the [layer diff](../../../frameworks/ui/Sources/NucleusUI/ViewLayerDiff.swift).
An unanimated mutation removes the previous policy for that domain.

The [callback test](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
observed the first child through two ancestors during arrangement,
all three dirty identities after delivery, the last generation on both
ancestors and one notification with a frame handler installed.
The 921-step replay preserved the 7A results, callback order and every
work count except ancestor updates. These dropped from 150,355 to
97,658 across 565 affected steps. New dirty child insertions stayed at
14,210. The 96 isolated feed changes still updated 192 ancestors.
Combining paths across unrelated parents would require retaining
additional pending work and flushing it on reentrant reads.

| Step | 7A ancestor updates | 7B ancestor updates |
| --- | ---: | ---: |
| Cold mount | 56,436 | 38,004 |
| First of 256 | 256 | 1 |
| Last of 256 | 1 | 1 |
| Resize, 341 views | 228 | 84 |
| Wrap narrowing | 241 | 1 |
| Shaped resize | 93 | 1 |

The Linux release comparisons against both Taffy modes, Starlight and
Yoga used CPU 6. Live includes real views while controls use retained
frame storage. The 43 keys in each warm plan matched. The eight reports
reproduced byte for byte.

- `batch03-cpu6` [solve](../../../integration-tests/layout/Reference/solve-batch03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-batch03-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-batch03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-batch03-linux-x86_64.csv).
- `batch04-cpu6` [solve](../../../integration-tests/layout/Reference/solve-batch04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-batch04-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-batch04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-batch04-linux-x86_64.csv).

Both runs recorded 3 wins, 29 losses and one unresolved common solve
(341-view leaf). Both had 2 wins, 33 losses and one unresolved common
live result (first cold leaf). Warm leaf and last sibling won both
comparisons. Shaped resize won through placement. Median common p50
ratios to the fastest reference were 3.05× twice through solve and
5.91× and 5.92× live. Grid lost six solves against unrounded Taffy.
Clean spans won live, clean tracks remained unresolved and the four
grid edits lost. Live met 20 then 19 of 38 budgets, 19 twice.

| Operation in µs | Frame assignment p50 | Live p50 | Live p99 |
| --- | ---: | ---: | ---: |
| First of 256 | 59.78 / 59.75 | 108.32 / 108.38 | 120.10 / 139.87 |
| Resize, 341 views | 109.07 / 109.05 | 164.04 / 164.31 | 181.60 / 180.21 |
| Wrap narrowing | 55.62 / 55.68 | 94.29 / 94.62 | 100.77 / 109.96 |
| Shaped resize | 21.97 / 21.93 | 37.78 / 37.86 | 41.24 / 45.08 |

Two first-sibling samples in launches 3 and 14 and one on repeat in
launch 1 exceeded 174,895 ns out of 5,120 per run. The root frame edit
alone still took about 1 µs on limits and percentage resize. All feed
rows took 300 and 301 µs live. The 5,461-view retained mount used
33,018 requests and 18,057,904 bytes of heap growth against 39,849
and 18,582,000 in 7A.

All 828 UI tests and the Linux consumer checks passed, including
the staged SDK and Wasm app. Chromium, shaped text and the direct
change record matched 7A. The warm consumer plan reported an evicted
Renderer input, leaving downstream keys pending.
The 19 additional workloads (`2f3f28f40ee7`) matched all 146 warm
keys. Median inbox total fell from 72.10 to 70.75 ms. Continuous
wrap took 16.47 ms against 16.31 in 7A.

### Scheduling pending layout hooks on Linux

The [scheduler](../../../frameworks/ui/Sources/NucleusUI/ViewLayoutAndDisplay.swift)
records the first pending child's identity inline. Sparse queues use
current child indices to order pending work. At one eighth of the
children with at least two requests, scan in native order. Check the
attachment again before executing a queued hook. The [callback test](../../../frameworks/ui/Tests/UITests/LayoutTests.swift)
reorders siblings, transfers a queued child and requests an earlier
sibling during a later hook.

All 829 UI tests and Linux consumers passed. The warm plan matched
335 keys. Chromium, shaping, direct changes and all 921 replay steps
matched 7B. The only counter change was scheduler visits, from 27,827
to 22,369 across 225 affected steps. The replay kept all 21,957 hooks.

| Operation | Visits before / after | Live p50 in µs | Live p99 in µs |
| --- | ---: | ---: | ---: |
| First of 256 | 257 / 2 | 96.31 / 96.17 | 102.51 / 102.88 |
| Last of 256 | 257 / 2 | 3.90 / 3.88 | 4.65 / 4.24 |
| Warm leaf | 25 / 7 | 6.52 / 6.52 | 6.77 / 6.78 |
| Resize, 341 views | 85 / 85 | 170.66 / 170.14 | 190.82 / 189.20 |
| All feed rows | 193 / 97 | 302.24 / 301.93 | 340.40 / 335.47 |

Both 256-sibling edits used zero allocation requests. One first-sibling
edit exceeded 174,895 ns in launch 5, with none on repeat. On the
341-view resize all scheduled branches still needed visits. Time after
delivery rose from 6.98 to 9.20 µs on the first run. Check dense
queue overhead in Phase 10. The 5,461-view mount used 33,022 requests
and 18,232,624 bytes of heap growth. Check the extra 174,720 bytes
against sparse storage in 8A.

Both Linux runs met 22 of 38 budgets. Each had 2 wins, 33 losses
and one unresolved live comparison against all controls. Median live
p50 ratios were 5.30× and 5.29×. Warm leaf and last of 256 led.
First cold leaf stayed unresolved. Through placement, shaped resize
also led. Three of 33 solves won twice, with one unresolved in the
first run and none on repeat. Median solve ratios were 3.06× twice.
Against both Taffy modes, clean spans won live, clean tracks remained
unresolved and all four edits lost. All six grid solves lost.
References use retained frame storage. Live uses real views.

- `hooks01-cpu6` [solve](../../../integration-tests/layout/Reference/solve-hooks01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-hooks01-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-hooks01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-hooks01-linux-x86_64.csv).
- `hooks02-cpu6` [solve](../../../integration-tests/layout/Reference/solve-hooks02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-hooks02-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-hooks02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-hooks02-linux-x86_64.csv).

All eight reports match the timed outputs byte for byte. Rebuilding
evicted Skia before the repeat changed the shaping task key. Its output
digest stayed identical. On the 19 additional workloads (`52ce9b43eb84`),
median inbox time rose from 70.75 to 71.63 ms with 52 requests per
mixed edit against 48 previously. Wrap fell from 16.47 to 16.25 ms.

### Flex line reuse on Linux

Phase 9A allows local stretch on a fixed line with a definite cross
axis. For a single edit to a retained flexible line, compare the old
and new preferred totals with available space in source order. Only
use the partial assignment when neither line can shrink, no child can
grow and limits, alignment, overflow and baselines permit it.
Rechecking totals scans the retained rules, and replacing one rule
can copy that array. The [fresh-tree test](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
crosses the shrink threshold in both directions with 16, 64 and 256
items. Include a minimum change, a cross-axis resize and reverse order.

The [factor solver](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Flex.swift)
retains the partial subtraction at the end of a frozen prefix. It
skips the prefix in both the next violation check and the subsequent
weight accumulation. This preserves subtraction order. A cascade
still takes one round per child. The counter below counts the length
of the violation scan per round. The second scan uses the same range
when correction is necessary.

| Items | Scanned before / after | Live cascade p50 in µs before / after |
| ---: | ---: | ---: |
| 16 | 256 / 136 | 35.49 / 35.26 |
| 64 | 4,096 / 2,080 | 143.06 / 139.61 |
| 256 | 65,536 / 32,896 | 699.32 / 646.39 |

The 19 additional workloads ran as `flex02b-cpu6` (`b546df5fcc93`)
after discarding a build overlap. All 146 warm keys matched. Median
inbox time was 71.01 ms against 71.63 in 7C. Continuous wrap took
16.06 ms against 16.25. The deferred basis edit took 125.82 µs
against 126.48. Its eligibility check added three host accesses.
All 830 UI tests passed. The 921-step replay matched published results,
callbacks and hook counts. The 335 warm consumer keys matched, including
the staged SDK, application, shell, shaping, Chromium and Wasm checks.

- `flex02-cpu6` [solve](../../../integration-tests/layout/Reference/solve-flex02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-flex02-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-flex02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-flex02-linux-x86_64.csv).
- `flex03-cpu6` [solve](../../../integration-tests/layout/Reference/solve-flex03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-flex03-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-flex03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-flex03-linux-x86_64.csv).

Against all controls, the two CPU 6 runs each recorded 3 wins, 29
losses and one unresolved common solve (341-view leaf), and 2 wins,
33 losses and one unresolved common live comparison (first cold leaf).
Median p50 ratios to fastest were 3.04× and 3.05× through placement
and 5.29× and 5.31× live. Views met 22 and 21 budgets, 21 twice.
References use retained frame storage. The six grid solves lost to
unrounded Taffy. Clean spans led live once and remained unresolved on
repeat. Clean tracks stayed unresolved and all four grid edits lost.
First-of-256 live p50s were 96.15 and 96.02 µs, p99s 108.41 and
111.25 µs. Two samples in launches 1 and 2 exceeded 174,895 ns, with
none on repeat. Last-of-256 and warm leaf retained their leads.

### Wrap convergence on Linux

Phase 9B restarts from the preceding edge, including when an item
can move onto the preceding line. Committed origins and the retained
metrics suffice. Stop once a shared break has the same offset and
the remaining inputs match. An unchanged contribution needs only
one assignment. Revisit every moved item when offsets differ.
Overflow and baseline dependencies retain full reflow. The
[interior edit test](../../../frameworks/ui/Tests/UITests/LayoutAlgorithmsTests.swift)
checks both axes against fresh layouts, including zero extents and
change order. All 831 UI tests passed. All four replays matched 7A.
Depth 16 still took 76 sizing visits and two leaf measurements.

- `wrap01-cpu6` [solve](../../../integration-tests/layout/Reference/solve-wrap01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-wrap01-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-wrap01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-wrap01-linux-x86_64.csv).
- `wrap02-cpu6` [retained](../../../integration-tests/layout/Reference/retained-wrap02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-wrap02-linux-x86_64.csv).

The ranked edit moves all 256 children. Both runs took 257 placement
visits and one measurement. Checking for convergence increased child
reads from 258 to 273–274. Live edit medians rose from 98.18 and
98.14 µs to 101.79 and 100.48 µs. Resize took 95.40 and 94.70 µs
against 93.31 and 92.97 µs. Both stayed within their budgets and
lost to all four controls.
Both live runs led on warm leaf and last sibling, with 33 and 32
losses and one and two unresolved common comparisons. Median ratios
were 5.36× and 5.35× against the fastest retained frame control.
Views met 22 and 21 budgets, 21 twice. Clean spans led both grid
runs, clean tracks stayed unresolved and four operations lost.
One solve run recorded three wins, 29 losses and one unresolved
comparison at 3.05× median. All six grid solves lost. Another
worktree started building before the second solve and stock run.
Leave those repeats to the next phase.

### Grid resize on Linux

Phase 9C retains cell coordinates and intrinsic widths only for a
definite-width grid with intrinsic contributions. Both axes of those
offers are independent of viewport size. Changes to direction, environment,
membership or descendants require fresh placement. Recompute track sizes
and height offers, including spanning items and baseline groups. Allocate
baseline scratch only for participating grids. For fixed implicit tracks
with zero gaps and start distribution, use integer products through 2⁵³
to preserve the ordered sums exactly.

The Linux diagnostic replay reduced resize sizing visits from 129 to
97 for tracks and 97 to 65 for spans. Leaf calls stayed at 64 and zero.
The explicit 1,024-track resize with no edits reduced peak sizing
scratch from 131,968 to 936 bytes. All 832 UI tests passed, including
[fresh grid comparisons](../../../frameworks/ui/Tests/UITests/LayoutAlgorithmsTests.swift).
All four replays matched 7A.

### Resolved bounds on Linux

Phase 9D compares consumed inputs for containers and leaves. Once
a definite axis consumes its percentage base, ordinary bounds that
resolve to the same size provide identical limits to descendants.
Preserve intrinsic modes, direction, environment and the inherited
containing block. Preserve the original offers too. Rewriting them
changed 6,692 measurement records despite identical results. Comparing
on lookup kept all four replays byte-identical. The root now consumes
the independent line proof during placement as a nested line already
could. No new per-node fields. LayoutState stride stayed at 464 bytes.
All 833 UI tests passed. Rebuilding after shared cache eviction
confirmed all 335 keys in the warm plan.

Time 9C and 9D together because another build occupied the machine
after 9C. Compare with 9B for the ranked grids and with 9A for the
19 stock cases. The 1,024-track case took 126.56 / 2.72 / 19.77 µs
to mount, resize and remove against 166.73 / 23.48 / 21.79 µs.
The inbox took 71.79 ms per launch. In the first live run tracks
retained 64 more bytes at mount and spans 400 fewer. Both added one
allocation at mount and three per intrinsic edit. Resize allocation
counts stayed at 13 and nine.

- `offers03-cpu6` [solve](../../../integration-tests/layout/Reference/solve-offers03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-offers03-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-offers03-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-offers03-linux-x86_64.csv).
- `offers04-cpu6` [retained](../../../integration-tests/layout/Reference/retained-offers04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-offers04-linux-x86_64.csv).

Against 9B, spans resize fell from 101.63 / 101.34 to 95.76 /
95.95 µs and tracks from 152.07 / 151.64 to 146.19 / 147.27 µs.
Intrinsic edits rose from 143.54 / 144.31 to 145.35 / 145.11 µs
and 193.13 / 192.96 to 194.02 / 195.30 µs respectively. Spans
mount plus removal fell from 955 / 959 to 953 / 947 µs. Tracks
rose on repeat from 689 to 711 µs after falling from 702 to 686 µs.
Allow five resizes to repay the larger difference. Each grid run led
on clean spans, tied within uncertainty on clean tracks and lost four.

The live runs recorded 2 / 1 common wins, 34 losses each and 0 / 1
unresolved at median ratios 5.29× / 5.33× to the fastest retained frame
control. Last sibling led twice. Warm leaf p50 was 6.51 / 6.55 µs,
but p99 rose from 6.79 to 10.44 µs. Bar removal p99 rose from 58 to
225 µs. Recheck both tails during hierarchy work. Views met 21 / 18
budgets, 17 twice. The solve comparison recorded three common wins,
29 losses and one unresolved at 3.13× median. Six grid solves lost.

### View storage on Linux

The first trial stored weak registrations directly in the dictionary
and moved accessibility properties into a per-view record on first
mutation. Default reads need no heap record. The initial write now
allocates one, and further writes reuse it. Linux cold mount dropped
from 33,021 requests to 27,564, from 18,232,800 bytes to 17,184,192
heap growth and from 43,151,360 to 42,110,976 bytes peak RSS. Cold
mount rose from 30.44 / 30.53 to 31.53 / 31.57 ms, including 18.30 ms
construction and 13.02 ms first arrangement in the first trial. Feed
mount stayed near 831 µs and nested stretch at depth four moved from
160 to 154 µs. The inbox took 71.65 ms per launch.

Both live runs won two common operations and lost 34 against retained
frame controls. Median ratios were 5.29× / 5.25×. Views met 17 / 19
budgets. Both grid comparisons won clean spans, lost four operations
and left clean tracks unresolved. Warm leaf p99 recovered to 7.73 /
7.17 µs. Bar removal took 78 / 64 µs at p99.

The second trial replaces the dictionary with weak reusable slots.
Iteration snapshots the current registrations. The last unregister
releases the array. Until then capacity tracks peak registrations in
that context. All 834 tests passed including replacement during
notification. All four replays matched. The isolated 8A run reduced
cold construction to 17.87 ms and removal to 3.28 ms. First arrangement
took 13.13 ms. Cold mount at 31.20 ms still exceeded 9D. Heap growth
was 17,270,480 bytes and peak RSS 42,188,800 bytes. Views met 18
budgets with two common wins, 34 losses and 5.36× median. Grid
retained one win, four losses and one unresolved comparison.
The cost of first accessibility mutation remains unmeasured.

- `viewcost05-cpu6` [retained](../../../integration-tests/layout/Reference/retained-viewcost05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-viewcost05-linux-x86_64.csv).

- `viewcost01-cpu6` [retained](../../../integration-tests/layout/Reference/retained-viewcost01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-viewcost01-linux-x86_64.csv).
- `viewcost02-cpu6` [retained](../../../integration-tests/layout/Reference/retained-viewcost02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-viewcost02-linux-x86_64.csv).

### Hierarchy changes on Linux

Use one identity-to-index mapping and retrieve the child from the
native array. Finish reindexing before notifying layout observers.
Reserve space for new children in validated replacements. Preserve
per-attachment callbacks so an intermediate query sees current membership.
The existing store skips invalidation before the first query and
transfers compiled rules on reparenting. All 834 UI tests passed and
all four replays matched.

Against the first 9D run, 8A and 8B together cut cold mount from 30.44
to 28.87 ms. Construction took 16.55 ms and first arrangement 12.31 ms.
Requests fell from 33,021 to 23,466. Heap growth was 16,899,072 bytes
and peak RSS 41,848,832 bytes. Feed and 341-view mounts fell to 801 and
1,452 µs. Bar insertion, removal and reorder took 19.27, 44.02 and
33.23 µs. The inbox took 72.46 ms including both recycle directions.
Live comparisons against retained frames recorded two common wins,
33 losses, one unresolved and 5.35× median. Views met 19 budgets.
Clean spans led, four grid operations lost and clean tracks remained
unresolved.

- `hier01-cpu6` [retained](../../../integration-tests/layout/Reference/retained-hier01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-hier01-linux-x86_64.csv).

### Root retirement on Linux

After the root disappears, invalidate each retired slot, discard
queued work, release scratch and count remaining attachments by page.
Keep a page until its last survivor moves or dies. A survivor keeps
its published result and gets a fresh store on independent use. A
pending delivery from a retiring store cannot publish. Live partial
removal still compacts records and trims capacity. All 835 UI tests
passed, including [repeated release](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
and the four replays matched.

Against 8B, removal fell from 103.73 to 93.72 µs on feed, 176.52
to 162.29 µs on 341 views and 2.97 to 2.91 ms on 5,461 views.
Cold mount rose from 28.87 to 30.22 ms, including 16.88 ms
construction and 13.04 ms first arrangement. Recheck in Phase 10.
The inbox took 71.78 ms. Views met 18 budgets. Against retained
frames, two common comparisons led and 34 lost at 5.34× median.
One grid comparison led, four lost and one remained unresolved.

- `release01-cpu6` [retained](../../../integration-tests/layout/Reference/retained-release01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-release01-linux-x86_64.csv).

### Display damage on Linux

The CPU 6 profile `lowprofile01` sampled 296,092 cycles events across
Collider and its children. Filter LayoutBenchmark stacks containing
`layoutIfNeeded`. Count a solver frame first, then `solveLayout`, then
remaining scheduler work. Across launches including verification, this
gave 17,790 solver samples, 26,686 delivery samples and 1,855 others.
The bounds getter alone accounted for 1,159 delivery samples. Release
disassembly showed repeated indirect calls and geometry accessors while
clipping. Snapshot the bounds once. Full damage at zero origin skips
clipping. Scrolled and partial rectangles retain the same arithmetic.
This removes scalar work before any vector packing. UI library text
grew from 4,139,227 to 4,159,019 bytes. All 836 tests and four replays
passed, including scrolled clipping after a partial update.

- `damage01-cpu6` [solve](../../../integration-tests/layout/Reference/solve-damage01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-damage01-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-damage01-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-damage01-linux-x86_64.csv).
- `damage02-cpu6` [solve](../../../integration-tests/layout/Reference/solve-damage02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-damage02-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-damage02-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-damage02-linux-x86_64.csv).

Against 8C, cold mount fell from 30.22 to 26.64 / 26.56 ms. The inbox
fell from 71.78 to 56.24 ms over a full launch. Live 341-view resize
fell from 169.82 to 118.66 / 120.81 µs. The split runs spent 49.71 /
49.84 µs solving and 58.96 / 59.05 µs delivering. Grid resize fell
from 147.62 to 107.97 / 108.08 µs. First sibling remained near 96 µs.
Warm leaf p99 varied from 6.22 to 10.31 µs and 341-view resize p99
from 152.59 to 211.36 µs. Repeat tail checks before claiming a budget.

Common live runs led twice each, lost 34 / 32 and left zero / two
unresolved against retained frame controls. Median ratios were 5.13× /
5.09×. Views met 21 / 23 budgets, 18 twice. Grid led only on clean
spans with four losses and clean tracks unresolved. Both solve runs
won three common operations, lost 29 and left one unresolved at 3.15× /
3.14× median. All six grid solves lost. Linux leadership remains open.

### Integrated qualification on Linux

Phase 11 repeated the release lanes on CPU 6 with Swift 6.4.4. All
372 tasks matched the warm plan, including the staged SDK consumer,
application, shell, UI tests, browser and validation adapters. The four
Phase 7A replays matched byte for byte. Discard any observation that
overlaps another build. The second live run used a fresh label after
the guard stopped the previous attempt during verification.

- `qual04-cpu6` [retained](../../../integration-tests/layout/Reference/retained-qual04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-qual04-linux-x86_64.csv).
- `qual04-cpu6` [solve](../../../integration-tests/layout/Reference/solve-qual04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-qual04-linux-x86_64.csv).
- `qual05r1-cpu6` [retained](../../../integration-tests/layout/Reference/retained-qual05r1-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-qual05r1-linux-x86_64.csv).
- `qual05-cpu6` [solve](../../../integration-tests/layout/Reference/solve-qual05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-qual05-linux-x86_64.csv).

| Comparison | Leads | Losses | Unresolved | Median p50 ratio to fastest |
| --- | ---: | ---: | ---: | ---: |
| Live vs retained frames, common | 2 | 33 | 1 | 5.12× / 5.14× |
| Live vs retained frames, grid | 1 | 4 | 1 | 2.39× / 2.39× |
| Solve, common | 3 | 29 | 1 | 3.135× / 3.145× |
| Solve, grid | 0 | 6 | 0 | 2.17× / 2.17× |

Both live runs led on the warm leaf and last sibling. Cold first edit
was unresolved. Grid led on clean spans with clean tracks unresolved.
The solver also led on shaped resize. Its 341-view leaf was unresolved.
The 341-view resize spent 49.53 / 49.77 µs through solve against
44.17 / 44.22 µs for unrounded Taffy. Delivery added 58.96 / 58.98 µs
and scheduling after delivery another 9.16 / 9.15 µs.

| Native p50 unless noted | Phase 7A | First | Repeat |
| --- | ---: | ---: | ---: |
| Cold mount, ms | 32.46 | 25.36 | 25.34 |
| Cold removal, ms | 3.65 | 2.64 | 2.65 |
| First leaf, µs | 19.19 | 16.25 | 16.09 |
| Warm leaf, µs | 6.64 | 5.97 | 5.99 |
| 341-view resize, µs | 179.69 | 117.98 | 118.43 |
| First of 256, µs | 125.25 | 96.15 | 96.30 |
| Last of 256, µs | 14.45 | 3.29 | 3.30 |
| Bar insert, µs | 21.95 | 19.69 | 19.62 |
| Bar reorder, µs | 41.73 | 33.47 | 33.44 |
| Wrap resize, µs | 110.10 | 93.31 | 93.70 |
| Words resize p99, µs | 47.25 | 39.80 | 46.38 |
| Shared tracks resize, µs | 152.44 | 107.32 | 107.51 |

The live runs met 30 and 28 of 38 budgets, 28 twice. Both missed
bar clean, cold first edit, feed removal, limits restore, tracks clean
and resize, and both tree leaf edits. The cold first edit took
16.25 / 16.09 µs against 7.41 µs. Bar insert and feed mount missed
only on repeat at p99. The scorecards retain every actual and target.

Across the 19 additional workloads (`qual04-cpu6`, key `eddd3da6704a`),
the mixed inbox fell from 72.10 to 56.17 ms per launch against 7A.
The 192-resize totals fell from 16.31 to 15.26 ms for wrapping,
1.45 to 1.10 ms for limits and 2.13 to 1.57 ms for percentages.
All three mounted faster, so no extra preparation cost needed repayment.
The 256-item freeze trace fell from 156.75 to 113.36 ms and the
1,024-track occupancy trace from 6.22 to 0.70 ms. These are independent
observations including mount and teardown, excluding warmups.

Cold mount requested 23,466 allocations against 39,849 in 7A. The
heap delta fell from 18,584,096 to 16,899,216 bytes and after removal
from 152,384 to 19,888 bytes in both runs. Cold process peak RSS was
41.89 / 42.15 MB against 43.13 MB. These observations cover the fixture
lifetimes. First accessibility mutation remains unpriced.

#### Same-view results

The [substitution driver](#reference-engines-on-the-same-views)
passed all 71 supported engine and fixture combinations on each run.
Both runs led on the same ten common operations, lost 17 and left
nine unresolved. Median ratios to the fastest substitute were
1.041× / 1.045×. Individual common leads were 12 / 12 against
unrounded Taffy, 16 / 15 against rounded Taffy, 16 / 17 against
Starlight and 19 / 19 against Yoga. Grid led on clean tracks twice
and clean spans once. The other clean spans result was unresolved.
Four grid operations lost twice.

- `same02-cpu6` [same views](../../../integration-tests/layout/Reference/views-same02-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-same02-linux-x86_64.csv) and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-same02-linux-x86_64.csv).
- `same03-cpu6` [same views](../../../integration-tests/layout/Reference/views-same03-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-same03-linux-x86_64.csv) and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-same03-linux-x86_64.csv).

| Native p50 in µs | Aufbau | Fastest substitute | Provider |
| --- | ---: | ---: | --- |
| Warm leaf | 6.00 / 6.01 | 166.32 / 163.69 | Taffy unrounded |
| Last of 256 | 3.36 / 3.36 | 23.52 / 23.50 | Taffy unrounded |
| 341-view resize | 118.89 / 118.54 | 124.69 / 124.74 | Taffy unrounded |
| Bar insert | 19.55 / 19.56 | 8.79 / 8.78 | Taffy unrounded |
| Feed all rows | 244.42 / 244.97 | 179.64 / 180.25 | Starlight |
| Cold mount | 25,814 / 25,620 | 22,898 / 22,758 | Starlight |

The resize comparison was unresolved. Adapter design matters on
sparse edits. A preliminary two-pass Swift scan spent 906 µs on step
three of the unrounded Taffy tree replay. Consuming descendant extents
in postorder and materializing rectangles only for changed views cut
that diagnostic to 182 / 146 µs. Common leads fell from 17 to ten.
The remaining scan still reads every attached frame on dirty passes.
An adapter that exports changed subtrees could narrow this gap.
These figures characterize the tested integrations. Continue to use
the original release scorecard for Linux leadership and frozen budgets.

### Compiled lines on Linux

Phase 13 compared the rebased baseline with two runs of the same
implementation on CPU 6. Live includes mutation and frame delivery.
Solve stops before delivery. Use each run's paired references for
leadership. The separate diagnostic replay explains the work.

- `linebase13-cpu6` [solve](../../../integration-tests/layout/Reference/solve-linebase13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-linebase13-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-linebase13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-linebase13-linux-x86_64.csv).
- `mixed13-cpu6` [solve](../../../integration-tests/layout/Reference/solve-mixed13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-mixed13-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-mixed13-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-mixed13-linux-x86_64.csv).
- `mixed13b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-mixed13b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-mixed13b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-mixed13b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-mixed13b-linux-x86_64.csv).

A fixed line writes prefix positions into 128-byte child plans without
building 320-byte items. A late incompatible child discards provisional
positions and keeps exact measurements. The bar still read 49 rules
and delivered one frame on insertion. Peak diagnostic scratch fell
from 22,480 to 7,072 bytes. A leaf-only trial took 252 µs for the full
feed. Handling nested children in the same line covered 33 containers
and cut peak scratch from 55,600 to 35,832 bytes. Host calls rose from
1,644 to 1,772 because descent reads the unresolved container rules again.

For visible zero bases with unit growth and identical fixed cross sizes,
one cross extent replaces the retained 104-byte rule per child.
On 341-view resize, 21 lines resumed without the previous 84 factor
scans. A temporary column of origins read through a borrowed span
took 46.70 µs in one solve run. It showed no advantage over writing
directly to the owned plan buffer. The general solver keeps its
contiguous factors and limits. These lines need no separate dirty
range or limit columns. The store still drops oversized buffers as
membership shrinks. Store records stayed at 640 bytes. Diagnostics
now count plans from resumed lines too, so the earlier plan count
understates their work.

| Operation p50 in µs | Live before | Live repeats | Solve before | Solve repeats |
| --- | ---: | ---: | ---: | ---: |
| Bar insert | 19.54 | 16.37 / 16.32 | 19.20 | 15.78 / 15.88 |
| Bar reorder | 33.10 | 29.73 / 29.68 | 21.83 | 18.49 / 18.59 |
| 341 resize | 117.47 | 114.12 / 114.16 | 49.65 | 46.01 / 46.23 |
| 341 mount | 1240.16 | 1210.18 / 1208.12 | 224.15 | 188.74 / 189.02 |
| Feed all | 243.30 | 237.88 / 238.56 | 158.33 | 152.91 / 152.71 |
| Cold mount | 25569.87 | 25398.82 / 25128.45 | 4068.81 | 4085.31 / 3718.75 |
| First cold edit | 18.54 | 19.72 / 19.64 | 12.86 | 17.40 / 14.68 |
| Cold teardown | 2704.76 | 2775.33 / 2720.87 | — | — |
| Four-child mount | 145.57 | 142.11 / 142.63 | 27.46 | 26.62 / 26.41 |
| Four-child teardown | 22.19 | 21.20 / 22.37 | — | — |
| First of 256 | 95.06 | 94.75 / 94.70 | 36.18 | 36.11 / 36.06 |
| Last of 256 | 3.31 | 3.30 / 3.29 | 2.16 | 2.15 / 2.16 |
| Warm leaf | 5.93 | 5.97 / 5.98 | 3.17 | 3.18 / 3.18 |

Bar insertion p99 fell from 22.27 to 19.23 / 18.52 µs and 341-view
resize from 132.06 to 126.49 / 124.41 µs. That tree incurred no added
mount cost to recover. The first cold edit and cold teardown regressed
in both runs. Summing mount and first edit per launch gave p50 of
25.59 to 25.42 / 25.15 ms and p99 of 29.56 to 30.59 / 26.07 ms.
Leave cold tail cost open. All 19 guard workloads passed. Against
Phase 11 the median full inbox launch took 58.94 ms from 59.79 ms.
Wrap, limits and percentage drags took 15.23, 1.08 and 1.55 ms
from 15.26, 1.10 and 1.57 ms. Treat these as single-run checks.

Both live runs led on the warm leaf and last sibling, lost 33 common
operations and left one unresolved. Median ratios to the fastest
control fell from 5.09× to 4.64× in both runs. Grid led on clean spans,
lost four and left one unresolved in each. Live budgets passed 30 and
34 of 38, with 30 repeated. Both solve runs led on three common operations,
lost 28 and left two unresolved, at 2.93× / 2.94× from 3.15×. All six
grid solves lost. The 341-view resize solve beat Yoga, Starlight and
rounded Taffy but remained unresolved against unrounded Taffy at
44.09 / 43.97 µs. Bar insertion still trailed unrounded Taffy at
3.70 µs and full feed trailed Starlight at 47.98 µs.

The cold trace's largest observed heap delta fell from 16,901,200
to 16,891,568 bytes, with 23,466 to 23,461 mount allocations. After
teardown the delta rose from 19,888 to 20,608 bytes. The four-child
trace fell from 23,376 to 22,032 bytes and 118 to 116 mount allocations.
The 341-view peak fell from 1,167,552 to 1,150,352 bytes. Warm bar
insertion and reorder each recorded zero allocations on all 128 samples.
Resize and full-feed updates still recorded four and 17 respectively,
unchanged. These counts cover the operation and cannot isolate solver
allocations.

UI tests compare both axes with the general solver across membership,
growth, visibility and direction changes. They cover overflow, gaps,
manual children, partial fallback and baselines in mixed lines.
Chromium geometry, change replay, direct and shaping records matched
Phase 11 byte for byte. The broader Linux checks matched 331 task keys
on the warm plan, including the application, shell, UI, text editing,
browser, SDK checks and staged consumer.

### Execution costs on Linux

Phase 12 finished after [compiled lines](#compiled-lines-on-linux).
Use the [live](../../../integration-tests/layout/Reference/scorecard-mixed13b-linux-x86_64.csv)
and [solve](../../../integration-tests/layout/Reference/solve-scorecard-mixed13b-linux-x86_64.csv)
scorecards for performance. The [diagnostic medians](../../../integration-tests/layout/Reference/attribution-linux-x86_64.csv)
explain where the work goes. Do not combine clocks across builds.

Five separate `layout.diagnose.linux-x86_64` runs on CPU 6 used
`NUCLEUS_LAYOUT_RUN=cost12f1-cpu6` through `cost12f5-cpu6`. Each
matched all 921 prior steps on every shared non-timing field, including
16,979 measurements and 27,318 deliveries. The geometry, callback,
change and shaping checks and UI tests passed. The warm plans matched
178 verification keys and 145 keys per diagnostic run.

Group the five work files by fixture and operation, omit removal and
take each field's median over all matching steps. Compute residuals
[per step](#replay-and-attribution) first. The table uses µs. Other
covers solver work outside the named stages. Outside covers flush
work outside solver and delivery. The medians need not sum to the total.

| Trace | Mutation | Drain | Descent | Sizing | Refit | Placement | Other | Delivery | Outside |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| feed32.row | 2.90 | 0.65 | 0.54 | 2.17 | 0.86 | 4.19 | 1.81 | 6.07 | 1.24 |
| feed32.all | 63.84 | 9.46 | 0.23 | 57.31 | 0.00 | 49.38 | 1.04 | 69.24 | 18.79 |
| tree341.resize | 0.50 | 0.00 | 0.00 | 21.32 | 0.00 | 26.35 | 0.61 | 58.24 | 12.70 |
| tree.first-leaf | 4.46 | 1.03 | 2.89 | 1.88 | 1.79 | 2.39 | 4.25 | 2.50 | 2.15 |
| tree.leaf | 0.72 | 0.29 | 0.87 | 0.33 | 0.36 | 0.48 | 1.29 | 1.88 | 1.32 |
| bar.reorder | 5.85 | 0.21 | 0.00 | 6.48 | 0.00 | 7.78 | 0.80 | 11.61 | 0.47 |
| bar.insert | 6.31 | 0.09 | 0.00 | 6.46 | 0.00 | 7.52 | 0.64 | 0.57 | 0.40 |
| siblings4.first | 0.73 | 0.13 | 0.21 | 0.33 | 0.36 | 0.90 | 0.88 | 1.65 | 0.63 |
| siblings4.last | 0.71 | 0.12 | 0.18 | 0.32 | 0.34 | 0.47 | 0.82 | 0.91 | 0.58 |
| siblings256.first | 0.77 | 0.15 | 0.23 | 0.34 | 0.40 | 34.72 | 0.93 | 58.71 | 0.60 |
| siblings256.last | 0.73 | 0.12 | 0.18 | 0.33 | 0.36 | 0.49 | 0.83 | 0.93 | 0.59 |
| cold.first-leaf | 3.92 | 0.95 | 2.76 | 1.67 | 1.91 | 1.42 | 3.73 | 2.58 | 2.26 |

**First edit.** In the release tree trace the first leaf cost 19.54 µs
and a warm leaf 5.98 µs. Both read three rules, made 36 host calls,
visited seven scheduled views, refit one child, placed two nodes and
delivered one frame. The diagnostic first edit spent 842 ns updating
the rule, 268 ns enqueuing and 241 ns requesting root layout, against
107, 63 and 90 ns warm. The dirty path starts empty. Cold mount's
5,460 plans and 76,704-byte delivery buffer exceed their respective
256 and 64 KiB retention caps. The first edit grows the path, plan
and delivery buffers seven times in total, with 1,232 logical bytes
of live prefixes. The growth appends took 979 ns combined, already
inside the measured stages. Warm edits had none. The release allocation
probe independently counted seven allocations then zero.

Growth alone cannot explain the first edit. Even outside the measured
solver stages, 4.25 µs remains on first use against 1.29 µs warm.
This includes setup, branch bookkeeping and ancestor completion.
Cache misses, runtime initialization and actual bytes moved remain
unresolved. In Phase 18 isolate these before moving work into mount.

**Bar.** Insertion rebuilt all 48 plans, read 49 rules and visited
49 placements for one delivery. No growth or flex factor scan occurred.
In the separate counter build the fixed scan spent 3.52 µs reading
children, selecting rules and forming proposals, and 0.95 µs writing
prefixes including baseline handling. These include per-item probes.
Reorder repeated the scan but delivered 48 frames.
[Phase 15](#hierarchy-repair-on-linux) removed the repeated rule scan
and preserved the unchanged prefix on insertion.

**Feed and siblings.** One row enqueued three edits, placed 22 nodes
and delivered 18 frames. All rows enqueued 96 edits, ran 33 fixed
and 32 general containers, placed 193 nodes and delivered 96 frames.
The release live medians were 15.14 and 238.56 µs. Moving the first
sibling increases the refit range from four to 256. The last sibling
always refits one item with 19 host calls. Prioritize the cost of
publishing and applying shifted ranges in Phase 17.

**Clean calls.** Tree and bar both recorded 10 ns per empty clock
interval and 32 ns including an unchanged setter. Their clean flush
medians were 107 and 112 ns with zero scheduler visits, frame writes
and solver calls. The remaining check reads the root and dirty flags.
The full mutation interval also includes viewport construction and
driver bookkeeping.

**Resize.** The 341-view tree compiled 64 fixed and 21 equal-share
containers on mount. Resize resumed all 21 without factor scans.
Narrowing the limits and percentage drags resumed one and two flexible
lines with five and four scans respectively. Their factor loops took
38 and 48 ns. The 16, 64 and 256 item clamp cascades instead required
136, 2,080 and 32,896 scans, taking 0.74, 8.89 and 132.70 µs in the
factor loop alone. [Phase 14](#constraint-reuse-on-linux) addressed
that cascade without enlarging the retained rules.

**Shared driver check.** One [same-view run](../../../integration-tests/layout/Reference/views-cost12v-linux-x86_64.csv)
with its [scorecard](../../../integration-tests/layout/Reference/views-scorecard-cost12v-linux-x86_64.csv)
and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-cost12v-linux-x86_64.csv)
used `cost12v-cpu6`. Common operations led on 11, lost 17 and left
eight unresolved at a 1.039× median ratio. Grid led twice and lost four.
The 341-view resize led at 113.89 µs against unrounded Taffy at
123.45 µs, rounded Taffy at 135.02 µs, Starlight at 153.77 µs and
Yoga at 187.33 µs. Bar insertion still trailed unrounded Taffy
16.30 to 8.78 µs. Full feed trailed Starlight 237.88 to 178.75 µs.
Keep the repeated Phase 11 substitution baseline until the next
independent paired substitution runs.

### Constraint reuse on Linux

A definite forward line can reuse the existing cross offers while
its environment, membership and rules hold. The strategy lives in
the reuse tag. Measured strides are unchanged, including the 104-byte
flex rule, 144-byte sizing and 640-byte store record.

- With no growth or limits, resolve each percentage at the new length.
  Skip distribution if nothing can shrink, free space is positive or
  ordered subtraction leaves zero. A rounded sum equal to the available
  space alone is insufficient. Otherwise use ordinary distribution.
- With identical positive point bases and unit growth and shrink,
  the first child may have point limits containing the basis. Compare
  the unconstrained share with that interval on each resize. If it binds,
  subtract the fixed extent first and calculate one peer proposal.
  Keep source-order sums and subtractions even for identical peers.
- For zero bases, no minima and positive normal caps, a growing line
  can freeze a prefix when each weight falls by at least half and each
  cap falls by at most half. Any violating share implies a violating
  predecessor. The weight range keeps ratios normal. Rebuild the
  active weight sum in order until an addition rounds away. Every
  subsequent weight is smaller. This costs at most 55 additions per
  round. The first nonviolating share ends the prefix. A round without
  violations assigns the whole remaining suffix. Mixed constraints
  retain the general solver and can still require quadratic work.

| Cascade size | Prior share checks | New share checks | New weight reads | Rounds |
| --- | ---: | ---: | ---: | ---: |
| 16 | 136 | 31 | 136 | 16 |
| 64 | 2,080 | 127 | 1,414 | 64 |
| 256 | 32,896 | 511 | 6,790 | 256 |

The weight column counts the new sum loop separately from share checks.
Eligibility adds one linear scan. The general solver also rebuilt weight
sums, outside its share count. The [Phase 12](#execution-costs-on-linux)
256-item factor loop took 132.70 µs. Diagnostic replays now measured
5.26 and 4.23 µs. Across 921 steps, 198 balanced and 392 percentage
resumes bypassed ordinary distribution. Every existing non-timing field
other than factor scans and freeze rounds matched Phase 12, including
16,979 measurements and 27,318 deliveries.

The [algorithm tests](../../../frameworks/ui/Tests/UITests/LayoutAlgorithmsTests.swift)
compare active prefixes with the general loop by adding an inert item.
Fresh row and column solves check exact offers, results, overflow and
baselines across limit crossings and alternating widths. A width-sensitive
text edit followed by a query preserves committed frames. The UI suite,
Chromium geometry, callback, change and shaping checks passed. All 178
verification keys matched the follow-up plan.

**Sustained edits.** The [Linux workload medians and tails](../../../integration-tests/layout/Reference/resize-linux-x86_64.csv)
use `base14-cpu6` before the change and `caps14-cpu6` and
`caps14b-cpu6` after it. Select non-warmup native samples and use
nearest-rank percentiles. Combine narrow and widen for resize.
For launch totals, sum those native operations within each launch
before ranking. All 19 workload traces passed in each run.

| Live p50 in µs | Before | First | Repeat |
| --- | ---: | ---: | ---: |
| Cascade 16 | 25.79 | 25.31 | 25.23 |
| Cascade 64 | 101.27 | 93.88 | 93.18 |
| Cascade 256 | 492.05 | 365.30 | 364.21 |
| Release caps 256 | 359.43 | 361.15 | 360.14 |
| Limits mount | 137.64 | 133.19 | 144.75 |
| Limits resize | 4.553 | 4.506 | 4.526 |
| Percentages mount | 141.57 | 138.72 | 150.21 |
| Percentages resize | 7.135 | 7.090 | 7.094 |

The 256-item cascade p99 fell from 520.44 to 393.81 / 407.59 µs.
The full alternating trace fell from 110.79 to 94.70 / 94.81 ms
including the small slowdown on release. Mount also improved, so
that trace needed no resizes to recover setup. For ordinary drags
the first run showed no extra mount cost. The repeat would need
264 limit resizes (7,110 ns divided by 27 ns, rounded up) or 211
percentage resizes (8,641 ns divided by 41 ns). Both exceed the
192 measured resizes. Limits launch p50 moved from 1.085 to
1.074 / 1.087 ms and percentages from 1.543 to 1.533 / 1.555 ms.
The inbox took 55.55 to 55.37 / 55.74 ms. Treat ordinary drag
payback as unresolved. No additional per-child storage was needed.

- `caps14-cpu6` [solve](../../../integration-tests/layout/Reference/solve-caps14-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-caps14-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-caps14-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-caps14-linux-x86_64.csv).
- `caps14b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-caps14b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-caps14b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-caps14b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-caps14b-linux-x86_64.csv).

The cascade is a native stress trace. The paired common live runs
led on two of 36, lost 33 / 34 and left one / zero unresolved at
4.66× / 4.64× median ratios. Grid led on clean spans, lost four and
left one unresolved twice. The solve runs led three of 33, lost 28
and left two unresolved at 2.95× / 2.96×. Grid lost all six solves.
Limits restore took 2.84 / 2.84 µs against unrounded Taffy at
0.52 µs. Percentage resize took 3.66 / 3.64 µs against 0.73 µs.

Live budgets passed 31 / 29 of 38, with 29 repeated against 30 in
Phase 13. Limits restore now passed twice. Tracks resize p99 reached
118.58 / 121.02 µs against 118.11 µs. Clean shaped text reached
171 / 208 ns against 199 ns. Both misses lie outside the new
distribution paths. Repeat tail checks during qualification.

### Hierarchy repair on Linux

Intersect unchanged prefixes and suffixes across membership edits.
Translate native indices to arranged ordinals after each edit, including
when manual children trail the arranged prefix. Read the current
attachment at each affected ordinal. A transferred view keeps its last
published geometry but loses its sizing and ordinal. A pending descendant
edit requires checking the whole current order. A zero-width item can
change ordinal without moving, so position alone cannot end the scan.

Resume definite, forward, independent lines at the same proposal with
no prior baseline or overflow. Translate clean children and measure
eligible changed leaves. Rebuild on new subtrees, baseline dependencies,
changed inherited visibility or dependent distribution. A partial
placement cannot prove that skipped descendants will fit after a resize.
Recheck overflow then. Percentage and equal-share programs compile again
from the current membership.

The Linux UI run passed 844 tests in 83 suites. All 178 executed or
reused keys matched the subsequent plan. Chromium geometry, diagnostic
replay, direct output and shaping replay matched the controls byte for
byte. Across 921 diagnostic steps against Phase 14, sizing visits,
measurements, changed results, deliveries and frame writes agreed.
State stride fell from 464 to 456 bytes and record stride from 640 to
632 bytes using the view namespace bound for ordinals.

| Edit | Rule reads before → after | Plans before → after | Placement visits before → after | Deliveries |
| --- | ---: | ---: | ---: | ---: |
| Bar insert | 49 → 2 | 48 → 1 | 49 → 2 | 1 |
| Bar reorder | 49 → 1 | 48 → 48 | 49 → 49 | 48 |
| Bar detach | 48 → 1 | 47 → 47 | 48 → 48 | 47 |
| Recycle either way | 26 → 2 | 24 → 24 | 25 → 25 | 24 |

Each edit recorded one membership repair. Insertion skipped 47 members.
The other edits moved every survivor. Recycle measured one changed leaf.

Two independent release runs on CPU 6 matched all 43 keys per report.

- `test15-cpu6` [solve](../../../integration-tests/layout/Reference/solve-test15-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-test15-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-test15-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-test15-linux-x86_64.csv).
- `member15b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-member15b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-member15b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-member15b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-member15b-linux-x86_64.csv).

Compare live medians in µs with `caps14b-cpu6`. The solve column
includes mutation and layout. Component medians from the second solve
run show where the time went. Delivery follows solve. The live driver
times the whole operation independently.

| Edit | Prior live | Live pair | Solve pair | Mutation | Layout | Delivery | Fastest solve reference |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Insert | 16.32 | 3.66 / 3.66 | 3.00 / 3.01 | 1.47 | 1.53 | 0.51 | 3.69 |
| Reorder | 29.68 | 26.36 / 26.35 | 15.00 / 15.01 | 4.23 | 10.78 | 11.34 | 3.69 |
| Detach | 30.11 | 26.80 / 26.84 | 15.66 / 15.65 | 5.08 | 10.57 | 11.11 | 3.66 |
| Recycle front | 18.72 | 15.33 / 15.32 | 9.03 / 9.06 | 2.78 | 6.27 | 6.04 | 2.72 |
| Recycle back | 18.74 | 15.37 / 15.37 | 9.06 / 9.08 | 2.80 | 6.28 | 6.05 | 2.72 |

Insert layout fell from 14.50 to 1.53 µs. Both solve runs beat
unrounded Taffy, the fastest control on these five edits. Both live
runs beat rounded Taffy, Starlight and Yoga on insert. Unrounded Taffy
took 3.77 / 3.76 µs live, within the 5% margin. Reorder and detach
still spend more in mutation alone than the fastest reference solve.

Common solve wins rose from three to four of 33, with 27 losses and
two unresolved at 2.68× median twice. All six grid solves lost.
Common live wins held at two of 36 with 32 losses and two unresolved
at 4.62× / 4.61×. Grid recorded zero / one live wins, four losses
each and two / one unresolved. Clean spans led only on the repeat.

Live budgets passed 32 / 30 of 38, with 30 repeated against 29 before.
The second run missed first of four and 341-view removal at p99.
Insert p99 fell from 18.89 to 3.96 / 3.90 µs. Warm leaf p99 held at
6.23 / 6.22 µs. Bar teardown p99 rose from 50.73 to 63.72 / 56.18 µs.
Keep teardown open for Phase 18. Cold mount p50 went from 25.96 to
25.28 / 25.31 ms. All 19 guard workloads passed with 146 matching
keys. Median inbox launch excluding warmups took 55.46 ms against
55.74 ms previously.

One [same-view run](../../../integration-tests/layout/Reference/views-member15v-linux-x86_64.csv)
with its [scorecard](../../../integration-tests/layout/Reference/views-scorecard-member15v-linux-x86_64.csv)
and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-member15v-linux-x86_64.csv)
used `member15v-cpu6` with 43 matching keys. Common operations led
on 14, lost 13 and left nine unresolved at a 0.983× median ratio.
Grid led once, lost twice and left three unresolved. Insertion led
at 3.61 µs against unrounded Taffy at 8.82 µs, rounded Taffy at
10.40 µs, Starlight at 13.69 µs and Yoga at 17.09 µs. Reorder and
both recycling directions were unresolved. Detach lost. Keep this
single substitution check separate from the paired live results.

### Wrap and grid repair on Linux

Independent wrapping retains each line's range, occupied length,
breadth and cross origin. A surviving line must still fit or have just
one item. The next item must still overflow. An edit can pull the first
changed item onto the preceding line. Stop at a preserved suffix only
when the ordinal and cross origin also match. Recheck the full placement
for changes that can affect baselines or prior overflow. Translating a
line keeps its break but still delivers individual changed frames.

Intrinsic grids retain column contributions and pre-stretch row metrics
for dense in-flow membership. Follow the dirty list only in unchanged
dense order. Rebuild occupancy after placement or membership changes.
Read clean contributions by committed ordinal and require the same
column for a width contribution or the same row and area width for a
row probe. Recompute spans, baseline groups and coupled track sizes.
Never index a second sizing by old ordinals before the first assignment
publishes. The seeded transfer replay caught a stale 58-point width
where a fresh grid gave 43 points.

| Independent wrap edit | Recomputed lines | Retained breaks | Placements including root | Changed frames |
| --- | ---: | ---: | ---: | ---: |
| Local width | 1 | 15 | 17 | 16 |
| Translate following lines | 1 | 15 | 129 | 128 |
| Spill | 9 | 8 | 129 | 128 |
| Restore | 8 | 8 | 129 | 128 |
| First item in ranked wrap | 17 | 0 | 257 | 256 |

Each edit measured one item. Narrowing the ranked wrap to 240 points
recomputed 18 lines and changed 242 frames without measuring a child.
The shaped text edit measured one label, recomputed 18 lines and changed
96 frames. Explicit 1,024 × 1,024 occupancy stayed at zero bits.

All 846 UI tests and Collider's Go tests passed. The subsequent plan
matched all 178 keys. Chromium geometry, direct records, shaping and
the original replay matched byte for byte after separating the ten
new local-wrap steps. All 921 earlier steps kept their measurements,
placement visits, changed results, deliveries and frame writes.

| Grid edit | Sizing visits before → after | Column probes | Row probes | Changed results |
| --- | ---: | ---: | ---: | ---: |
| Content text | 161 → 66 | 0 | 1 | 64 |
| Tracks intrinsic | 129 → 98 | 1 | 96 | 96 |
| Tracks resize | 97 → 65 | 0 | 64 | 65 |
| Spans intrinsic | 97 → 66 | 1 | 64 | 64 |
| Spans resize | 65 → 33 | 0 | 32 | 33 |

The [native samples summary](../../../integration-tests/layout/Reference/repair-linux-x86_64.csv)
uses nearest ranks over non-warmup native samples. Compare Phase 15
(`test15-cpu6`), checking every cell (`cells16-cpu6`) and following
the dirty list (`range16-cpu6`). Tracks intrinsic went from 849 host
calls to 979 then 790. Content text went from 102.25 to 92.47 then
87.63 µs. The local edit took 8.96 µs, translation 49.05 µs and spill
49.36 µs. Both latter edits move 128 frames. The 96-step default wrap
drag took 66.98 µs narrowing and 66.90 µs widening. All 20 workloads
passed with 146 matching keys.

Live mount heap deltas against `member15b-cpu6` grew by 6,912 bytes
for tracks, 4,608 for spans and 688 for wrap. Grid retained an extra
72 bytes per cell in these controls. Wrap used two additional allocation
requests. The 632-byte view record and 320-byte scratch item held.

- `range16-cpu6` [solve](../../../integration-tests/layout/Reference/solve-range16-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-range16-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-range16-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-range16-linux-x86_64.csv).
- `range16b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-range16b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-range16b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-range16b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-range16b-linux-x86_64.csv).

Both runs pinned the Linux release drivers to CPU 6. Each report
matched all 43 keys. Compare live medians in µs against Phase 15's
`member15b-cpu6`. The last two columns use the second run's reference
medians. Both Taffy modes support grid. The other pins do not.

| Operation | Prior live | Live pair | Solve pair | Taffy rounded | Taffy unrounded |
| --- | ---: | ---: | ---: | ---: | ---: |
| Tracks intrinsic | 136.02 | 130.86 / 130.72 | 67.98 / 67.95 | 34.57 | 31.32 |
| Tracks resize | 106.51 | 103.19 / 102.69 | 56.35 / 56.37 | 33.35 | 30.13 |
| Tracks clean | 0.165 | 0.168 / 0.169 | 0.169 / 0.171 | 3.416 | 0.162 |
| Spans intrinsic | 105.02 | 99.11 / 99.61 | 57.02 / 56.88 | 43.03 | 38.75 |
| Spans resize | 75.38 | 70.88 / 71.35 | 45.20 / 45.28 | 41.66 | 37.38 |
| Spans clean | 0.165 | 0.165 / 0.167 | 0.168 / 0.167 | 4.487 | 0.188 |

Wrap leaf p50 held near 97.5 µs. Resize took 90.77 / 91.08 µs
against 91.77 µs. Leaf p99 rose from 102.65 to 116.06 / 113.50 µs
and resize from 97.68 to 107.51 / 103.18 µs. Shaped text edits took
39.19 / 39.31 µs against 40.48 µs. Recheck tails after Phase 17.

Both live runs led two of 36 common operations, lost 32 and left two
unresolved at 4.62× / 4.60× median. Both lost four grid operations.
Clean spans led only in the repeat and clean tracks stayed unresolved.
Live budgets passed 29 / 28 of 38 and 27 twice against 30 previously.
Bar clean took 156 ns against 155 ns twice. The second run missed
feed mount and cold teardown at p99 by 1.86 and 562 µs respectively.

Common solves led four of 33 twice, lost 27 and left two unresolved
at 2.66× / 2.67× median. Shaped resize kept its lead. All six grid
solves lost to unrounded Taffy. The median grid ratio narrowed from
2.15× to 2.03× / 2.02×.

### Geometry transactions on Linux

Each [delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
validates the attachment and membership revision before using native
child indices. Commit frames in callback order. Only an actual frame
write contributes damage. Keep clipping, action policy, custom
arrangement and text input invalidation per view. Share the parent
reference and ancestor propagation until the parent changes or an
observer needs the committed prefix.

Each parent retains one contiguous interval of dirty child indices
(two 32-bit bounds). Mixed and disjoint edits use IDs. Layer traversal
merges the interval with sorted sparse indices in native order and
visits overlaps once. A structure mutation discards the interval and
requires a full child walk. A rejected publication retains damage
for retry. Only acceptance clears it. Classify frame changes and clip
display damage in NucleusGeometry, where the rectangle representation
is visible. Skip duplicate frame requests while one is pending.

All 847 UI and 16 foundation type tests passed. Coverage includes
sibling reads during arrangement, a held frame, manual children,
overlapping sparse damage, rejection and retry, removal, active input
geometry and the first accessibility snapshot followed by a clean one.
All four replay controls matched Phase 16. Across 931 diagnostic rows,
28,374 deliveries, 29,074 frame writes, 22,642 scheduler visits and
17,243 measurements held row by row. Frame requests fell from 87,801
to 15,210. The replay has no host handler. The callback test observed
one notification. Dirty child insertions rose from 14,466 to 14,758
across 14 rows, including rebuilt membership.

- `rect17-cpu6` [solve](../../../integration-tests/layout/Reference/solve-rect17-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-rect17-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-rect17-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-rect17-linux-x86_64.csv).
- `rect17b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-rect17b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-rect17b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-rect17b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-rect17b-linux-x86_64.csv).

Each Linux release report matched 43 keys on CPU 6. Compare p50 in
µs with `range16b-cpu6`. Delivery comes from the split solve driver.
Live includes encoding and consuming the changes through display
readiness. The last column gives the repeat's fastest standalone
reference. Neither driver times actual compositing or the first
accessibility query. Check those separately before final qualification.

| Operation | Prior delivery | Delivery pair | Prior live | Live pair | Fastest reference |
| --- | ---: | ---: | ---: | ---: | ---: |
| First of 256 | 58.38 | 43.82 / 43.70 | 94.61 | 80.22 / 80.15 | Taffy unrounded 18.00 |
| Last of 256 | 0.869 | 0.780 / 0.779 | 3.303 | 3.162 / 3.170 | Taffy unrounded 18.03 |
| All feed rows | 69.20 | 59.26 / 58.93 | 236.82 | 224.43 / 224.18 | Starlight 48.39 |
| Wrap resize | 54.36 | 40.96 / 40.97 | 91.08 | 78.14 / 78.01 | Taffy unrounded 23.45 |
| Resize 341 | 58.16 | 48.58 / 48.53 | 112.96 | 103.21 / 103.12 | Taffy unrounded 44.37 |

Live p99 fell on all five rows twice. Wrap leaf p99 fell from 113.50
to 95.78 / 89.08 µs. In the separate stock replay, local wrap
translation fell from 49.05 to 41.93 µs. Narrow drag p50 rose from
66.98 to 67.43 µs while p99 fell from 173.84 to 157.16 µs.

Cold mount took 24.15 / 24.74 ms against 25.58 ms. Median mount
allocation requests fell from 23,461 to 20,387 and heap growth from
16,845,312 to 16,785,568 bytes. The layout record stayed at 632 bytes.
Cold teardown p50 fell from 2.78 to 2.60 / 2.70 ms. Its p99 took
2.77 / 4.08 ms against 4.11 ms and missed budget once. Feed teardown
missed twice. Keep teardown tails and first edits open for Phase 18.

Live passed 33 / 32 of 38 budgets. The 31 repeated passes include all
27 previous passes plus bar clean, first of four, tree leaf and tracks
resize. Both runs led two of 36 common operations, lost 32 and left two
unresolved at 4.36× / 4.32× median. Clean spans led on grid, clean
tracks stayed unresolved and four lost. Common solves led four of 33,
lost 27 and left two unresolved at 2.67× / 2.65× median. All six grid
solves lost.

In the separate [same-view comparison](#reference-engines-on-the-same-views),
`rect17v-cpu6` matched all 43 keys. Aufbau led 19 of 36 common
operations, lost 12 and left five unresolved at 0.905× median. It led
one grid operation, lost three and left two unresolved. First of 256
took 80.31 µs against 88.74 for unrounded Taffy, 96.99 for rounded
Taffy, 114.70 for Starlight and 132.35 for Yoga. All feed rows still
took 224.80 µs against Starlight's 169.60. This single run includes
adapter overhead and does not replace the standalone comparisons.
See the [comparisons](../../../integration-tests/layout/Reference/views-rect17v-linux-x86_64.csv),
[scorecard](../../../integration-tests/layout/Reference/views-scorecard-rect17v-linux-x86_64.csv)
and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-rect17v-linux-x86_64.csv).

### First use and small layouts on Linux

An isolated [refit](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
stores up to eight ancestor references locally and passes one child plan
straight to placement. The proof requires a single dirty path, a single
proposal per edge, an eligible line and zero prior overflow. A failed
proof uses the iterative traversal. It can reread up to nine edges.
A failed refit that measured a child skips the second refit attempt.
A [delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
with no retained capacity holds one entry inline until a second arrives.
A clean nonparticipating view can skip the weak root lookup. An arranged
member must still find work elsewhere in its tree.

The first leaf edit after a 5,461-node mount lost all seven allocation
requests. The first phase replay previously grew the branch, plan and
delivery buffers seven times with 1,232 bytes of logical prefixes.
Both first edits now showed zero growth. Warm edits remained allocation
free. Mount on the tree allocation probe went from 20,388 to 20,389
requests. A discarded inline array of full optional branch records
also reported zero growth, but the release driver counted 63 allocation
requests on first use and 54 warm. Check both probes on any replacement.

All 849 UI tests passed, including 8,192 levels, measurement before
placement, overflow at seven through nine ancestors, reverse-order
forks and flushing through a clean member. All four replay controls
matched. Across 931
steps, measurements (17,243), deliveries (28,374), frame writes (29,074)
and hooks (22,230) held row by row. Host calls rose from 407,456 to
407,864 across 98 steps. The stock replay's local wrapping edit took
8.37 / 11.23 µs at p50 / p99 against 8.03 / 8.37 µs. The 37 separate
[accessibility probes](#replay-and-attribution) had median first and
second label costs of 5.270 and 0.431 µs. These include first-use
runtime costs. They do not isolate the lazy allocation.

- `short18-cpu6` [solve](../../../integration-tests/layout/Reference/solve-short18-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-short18-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-short18-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-short18-linux-x86_64.csv).
- `short18b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-short18b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-short18b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-short18b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-short18b-linux-x86_64.csv).

Linux release reports ran on CPU 6 and matched 43 keys apiece.
The verification plan matched 178 keys and stock matched 146.
Read each cell as live p50 / p99 in µs, except rows labeled ms.
Use the frozen budgets unchanged. The combined row sums mount and
first edit by launch before taking nearest ranks over 300 processes.

| Operation | rect17 | rect17b | short18 | short18b | Budget |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold mount (ms) | 24.15 / 24.88 | 24.74 / 28.42 | 25.24 / 27.38 | 25.27 / 28.43 | 35.23 / 37.02 |
| Mount plus first edit (ms) | 24.16 / 24.90 | 24.76 / 28.45 | 25.26 / 27.41 | 25.29 / 28.45 | — |
| Cold first edit | 16.65 / 22.79 | 18.95 / 44.67 | 17.50 / 35.46 | 17.82 / 44.07 | 7.409 / 8.942 |
| Warm leaf | 5.832 / 6.059 | 5.828 / 6.054 | 5.575 / 6.300 | 5.585 / 6.725 | 5.902 / 6.153 |
| Clean tree | 0.132 / 0.155 | 0.132 / 0.161 | 0.105 / 0.133 | 0.106 / 0.135 | 1.093 / 1.124 |
| Clean bar | 0.141 / 0.162 | 0.140 / 0.161 | 0.111 / 0.137 | 0.110 / 0.133 | 0.155 / 0.184 |
| First of four | 4.022 / 4.225 | 4.026 / 4.288 | 4.042 / 4.313 | 4.044 / 4.433 | 4.492 / 4.898 |
| Last of four | 3.083 / 3.228 | 3.083 / 3.252 | 3.089 / 3.310 | 3.093 / 3.375 | 3.740 / 4.134 |
| Cold removal (ms) | 2.60 / 2.77 | 2.70 / 4.08 | 2.79 / 4.10 | 2.81 / 4.26 | 2.88 / 3.55 |

Keep the allocation and clean-call gains. There is no repeatable cold
edit latency gain. Paired mount medians rose in both runs. The separate
tree first edit took 16.53 / 18.20 µs at p50 and 50.00 / 63.81 µs at
p99. Recheck construction, first use and removal under final qualification.
Live passed 31 of 38 budgets twice. Feed mount joined the repeated passes
and warm leaf left them on p99. Both live runs led two of 36 common
operations, lost 32 and left two unresolved at 4.35× / 4.37× median.
Both clean grid operations led Taffy and the other four lost.
Both split runs led four of 33 common solves, lost 27 and left two
unresolved at 2.70× median. All six grid solves lost. In the repeat,
cold mutation and layout took 3.74 and 9.15 µs against 0.45 and
2.49 µs warm. Cold solve took 13.00 µs against unrounded Taffy's
6.85 µs. The live and split drivers have independent reference samples.

The separate [same-view comparison](#reference-engines-on-the-same-views)
`short18v-cpu6` matched 43 keys. Aufbau led 16 of 36 common operations,
lost 12 and left eight unresolved at 0.959× median. Grid lost three
and left three unresolved. Against `rect17v-cpu6`, clean bar, words
and wrap moved from leads to unresolved. The scheduling shortcut also
helps the adapters. Clean bar took 112 ns from 140 for Aufbau and
114 ns from 167 for Taffy. Treat this single run separately from
the repeated live results. See the
[comparisons](../../../integration-tests/layout/Reference/views-short18v-linux-x86_64.csv),
[scorecard](../../../integration-tests/layout/Reference/views-scorecard-short18v-linux-x86_64.csv)
and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-short18v-linux-x86_64.csv).

### Remaining costs after Phase 18

The [Phase 18 runs](#first-use-and-small-layouts-on-linux) informed
the order of [Phases 19–25](#aufbau-redesign-results-on-linux).
For each of `short18` and `short18b`, take the 36 common and six grid
operations in the live scorecard. Exclude the three removals, which
have no layout interval. Group non-warmup `RetainedSolve` samples by
fixture, operation, launch and step. For each sample sum the retained
stages below, using zero construction outside mount. Take the median
of those sums per operation. Compare it with the lowest supported
reference `native` median in that run's live comparisons.

| Stages retained | Operations still at or above the reference median in each run |
| --- | ---: |
| Construction, mutation and apply | 28/39 |
| Construction, mutation and layout | 31/39 |
| Construction and apply | 24/39 |

`apply` includes delivery and the rest of the flush. The same 28
operations exceeded the reference in both of the first two scenarios
in both runs. This arithmetic holds every other cost fixed. It estimates
where work must change and cannot establish wins or predict the cost
of a fused implementation. Use the original independent trials and
paired decision rule for all rankings.

Selected p50s in µs from `short18b` show where to start. Each stage
has its own median. The last column includes the entire fastest
standalone operation.

| Operation | Construct | Mutation | Layout | Apply | Reference |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold mount | 17,223.07 | 8.03 | 4,091.42 | 4,042.41 | 2,832.55 |
| All feed rows | — | 40.14 | 113.34 | 74.26 | 48.49 |
| Resize 341 | — | 0.38 | 46.05 | 58.20 | 44.40 |
| First of 256 | — | 0.47 | 35.92 | 45.12 | 17.78 |
| Grow with limits | — | 0.35 | 2.51 | 2.26 | 0.58 |

For the separate `short18v` comparison, calculate the fraction of
Aufbau time needed to match the fastest same-view median as
`1 - fastest / Aufbau`. The 12 common losses group into six small
operations (17–32%), three mounts (9–16%), two removals (9–10%)
and all feed rows (25%). The three grid losses need 10–23%.
These rounded estimates omit the margin needed for a classified lead.
Repeat both baseline and candidate on the same views before attributing
new leads to the engine. Keep adapter cost visible when shared view
improvements benefit all engines.

### Dense record traversal on Linux

Use the Phase 18 controls and CPU 6. Keep the connected view tree as
the owner. A slot below the store's dense prefix is already an index.
Filling a hole shortens that prefix in constant time. Resolve the rest
through the slot map. Keep token checks for adjacency and delivery.
Use the attachment on the current view after a callback. An additional
index on each stack frame would need independent invalidation across
nested work and compaction.

The diagnostic replay counts logical child reads, including the
`mixedChildReads` subset. `recordPages` counts token resolutions for
solver rule and state access, including each page run start. It excludes
frame delivery, hierarchy maintenance and hardware memory events.
`slotLookups` counts the subset requiring the indirect map. Reconstruct
the old one-per-access counts here from state accesses plus rule reads.
Divide whole operation totals by 256 and 192 non-root placements
respectively, including the root's work in the numerator.

| Per child | First of 256 before → after | All feed rows before → after |
| --- | ---: | ---: |
| Page resolutions | 1.04 → 0.07 | 5.05 → 4.39 |
| Indirect slot reads | 1.04 → 0 | 5.05 → 0 |
| Logical child reads | 1.01 → 1.01 | 2.51 → 2.51 |
| Observed retain and release calls | 15.49 → 7.56 | 57.20 → 55.22 |
| Observed copy bytes | 323 → 194 | 6,510 → 6,339 |

The totals fell from 267 to 17 and 970 to 842 resolutions. Direct
slots alone removed indirection but left those totals unchanged.
All 931 replay rows used native prefixes. Only the two window
recycle-back steps added one child and state access each on fallback.
Measure mixed performance separately if it becomes representative.
The 138-child test checks arrangement order and frames across page
boundaries, compaction, reorder, slot reuse and a manual child.

For the last two rows only, instrument the Linux memory replay between
checkpoints in a separate build. Count process-wide calls to
`swift_retain` and `swift_release` via RTLD_NEXT and lengths at
`memcpy` and `memmove` via glibc checked forwards. Compare first
(step 1) and all (step 2) in `probe19` and `runs19`. These totals miss
inlined copies and other ARC entry points. Last of 256 rose from
141 to 149 calls and 16,361 to 16,649 bytes. Remove the interposer
before ranking.

Inspect the release NucleusUI library with nm and objdump. The first
borrowed-record experiment materialized 632- and 456-byte copies
in `AssignedLine.compile`. Scoped inout access left one 144-byte
memcpy site. Revisit borrowing if code generation changes. Extending
only fixed suffixes increased wrap resize from 77.8 to 86.0 µs.
Using planned translations too and extending delivery runs by ordinal
brought it to 49.2 µs in the trial. Release text fell from 4,210,253
to 4,199,036 bytes.

The verification run matched 178 resolved keys, four byte-identical
controls (Chromium, replay, direct and shaping) and 850 passing UI
tests. Both split and live runs matched 43 keys each. The stock run
matched 146. Compare independent p50s in µs with Phase 18.

| Operation | Solve before | Solve after | Live before | Live after |
| --- | ---: | ---: | ---: | ---: |
| First of 256 | 36.39 / 36.39 | 6.97 / 6.98 | 80.56 / 80.65 | 51.62 / 51.67 |
| All feed rows | 153.96 / 153.65 | 145.89 / 145.29 | 226.68 / 226.12 | 219.56 / 218.97 |
| Wrap resize | 36.53 / 36.40 | 7.39 / 7.38 | 77.89 / 77.90 | 48.93 / 48.96 |
| Shaped resize | 14.48 / 14.49 | 3.66 / 3.63 | 30.87 / 30.86 | 20.12 / 20.22 |
| Resize 341 | 46.30 / 46.43 | 46.61 / 46.81 | 103.85 / 103.88 | 104.52 / 104.42 |
| Last of 256 | 2.11 / 2.11 | 2.02 / 2.02 | 3.16 / 3.16 | 3.08 / 3.09 |

- `dense19-cpu6` [solve](../../../integration-tests/layout/Reference/solve-dense19-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-dense19-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-dense19-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-dense19-linux-x86_64.csv).
- `dense19b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-dense19b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-dense19b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-dense19b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-dense19b-linux-x86_64.csv).

Common solve leads rose from four to 11 / 10 of 33, with 22 losses
each and the 341-view leaf unresolved on repeat. Median ratios fell
from 2.70× to 2.31×. All six grid solves lost. Live led two of 36,
lost 31 and left three unresolved in both runs at 2.97× / 2.98×
median. Only the two clean grid operations led among six. On repeat,
delivery alone took 43.43 µs for first of 256. The live operation
remained behind unrounded Taffy (17.81 µs) and Starlight (41.87 µs)
and unresolved against Yoga (52.16 µs). Starlight took 48.32 µs
for all feed rows. Keep geometry next and revisit feed distribution
with retained container programs.

Live met 32 of 38 budgets twice. Warm leaf rejoined at 5.39 / 5.37 µs
with p99 of 5.58 / 5.56 µs. First of 256 live p99 fell to 61.78 /
64.11 µs. Feed p99 varied from 279.32 / 256.57 to 280.58 / 248.03 µs.
Stock local wrap translation fell from 42.26 to 27.66 µs and spill
from 42.56 to 28.02 µs. Drag narrow rose from 67.31 to 68.08 µs.
These single stock comparisons establish no repeatable lead.

Paired cold mount and edit took 24.96 / 24.02 ms with p99 of
27.06 / 25.84 ms. First edit still missed budget at 17.39 / 15.61 µs.
Removal p99 ranged from 4.88 to 3.18 ms. All 6,675 retained memory
checkpoints preserved measurement counts. Tree mount added three
allocations and 19,632 heap bytes over 16,785,360. Feed mount added
six and 18,032 over 675,520. The difference fell to 1,872 bytes after
cold removal and −96 after feed removal. Type strides matched and
tree edits stayed allocation-free. Accept the mount cost for the
repeated translation gains. Isolate first-page growth and directory
capacity from allocator overhead in Phase 21.

The separate same-view run `dense19v-cpu6` matched 43 keys and led
18 of 36 common operations with 12 losses and six unresolved at
0.855× median. Grid lost three with three unresolved. Treat the
change from 16 leads in `short18v` as a single comparison pending
repetition. See the
[comparisons](../../../integration-tests/layout/Reference/views-dense19v-linux-x86_64.csv),
[scorecard](../../../integration-tests/layout/Reference/views-scorecard-dense19v-linux-x86_64.csv)
and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-dense19v-linux-x86_64.csv).

### In-place frame commits on Linux

The logical result can precede arrangement or differ from a custom,
manual or exiting frame. Keep the committed Rect on the view so that
it survives detachment. Read the logical frame once for delivery,
call the override once and commit only the rectangle it accepts. In
the release library, inspect `View.arrange` and `View.commitFrame`
with nm and objdump. The default delivery calls a borrowing helper
directly. One modifying access in NucleusGeometry replaces copying
the prior Rect across the module boundary for classification and
assigning the whole new value. End that access before callbacks.

For a translated sibling the helper reads the old and incoming
components, writes two origin components and leaves the dimensions
alone. A stationary resized row writes the two dimensions and schedules
layout and display. A simultaneous move and resize writes both pairs.
The publisher reads the committed frame into one canonical Rect,
compares against the accepted frame and stages its candidate separately.
This removes the intermediate SnapshotRect and conversion back to
Rect. Keep the snapshot and accepted cache independent during rejection.
These are source-level accesses. The compiler can combine scalar stores.

The diagnostic runs matched Phase 19 on every prior non-timing counter
across 931 rows. Of 29,074 frame writes, 7,057 were translations.
First of 256 delivered 256 arrangements with 255 translations. Wrap
resize delivered 241 translations plus a viewport write. Resize 341
delivered 84 arrangements and recorded 85 writes including the root,
with no pure translations. All feed rows delivered 96 frame changes with no pure translations.
The four byte controls matched and 181 keys agreed after verification.
All 851 UI and 16 foundation type tests passed, including alternate
frames, deferred edits, scrolling, input geometry, animation, clipping,
detachment and rejected publication followed by retry. The 256-child
test checks all frames through transaction lowering and the render model.

Run [arranged publication](../../graphics/render-benchmarking.md#arranged-geometry)
with the same workload on Phase 19 and Phase 20. Both headless builds
matched 41 keys on Linux CPU 6. These three-iteration medians in µs
check for displaced work. They cannot establish a timing lead. The
first read includes collecting an array and the layer readback checks
all committed frames. Neither sample measures GPU presentation.

| Phase | Initial publish | Layout | First reads | Changed publish | Consume layers | Clean publish |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 19, run 084734 UTC | 1,097 | 59 | 3 | 910 | 46 | 2 |
| 20, run 090230 UTC | 1,119 | 55 | 4 | 918 | 46 | 2 |

Both authored 257 initial snapshots and 256 changed snapshots and
property updates. Neither emitted another snapshot or transaction on
the clean pass. All layers were released. Follow the
[incremental UI layer publication plan](incremental-ui-layer-publication-plan.md)
before projecting layout savings onto rendering.

- `frame20-cpu6` [solve](../../../integration-tests/layout/Reference/solve-frame20-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-frame20-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-frame20-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-frame20-linux-x86_64.csv).
- `frame20b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-frame20b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-frame20b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-frame20b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-frame20b-linux-x86_64.csv).

Each live and split run matched 43 keys on CPU 6. Compare p50 in
µs with the [Phase 19 runs](#dense-record-traversal-on-linux).
Delivery comes from split samples. Live ends at display readiness.

| Operation | Prior delivery | Delivery pair | Prior live | Live pair |
| --- | ---: | ---: | ---: | ---: |
| First of 256 | 43.48 / 43.43 | 37.80 / 37.71 | 51.62 / 51.67 | 45.62 / 45.68 |
| Wrap resize | 40.65 / 40.71 | 35.73 / 35.70 | 48.93 / 48.96 | 43.75 / 43.81 |
| Resize 341 | 48.51 / 48.63 | 46.05 / 45.97 | 104.52 / 104.42 | 102.34 / 102.09 |
| All feed rows | 59.07 / 58.94 | 56.51 / 56.55 | 219.56 / 218.97 | 218.81 / 218.63 |
| Shaped resize | 16.04 / 16.02 | 14.24 / 14.22 | 20.12 / 20.22 | 18.11 / 18.18 |

Both runs led four of 36 common live operations, lost 31 and left one
unresolved at 2.86× / 2.87× median. Bar insertion and shaped resize
joined last of 256 and warm leaf. On repeat first of 256 beat Yoga
(52.27 µs) but trailed Starlight (42.42) and unrounded Taffy (17.94).
Only the two clean grid operations led among six. Both split runs led
ten of 33 common solves with 22 losses and one unresolved at
2.32× / 2.31× median. All six grid solves lost.

An early setter checked arrangement identity before detecting a no-op.
The driver reassigns the viewport even on clean steps. Checking only
on resize brought clean tree from 114 ns to 106 / 107 ns, still above
103 ns. Clean bar rose from 109 / 110 to 114 / 115 ns. The initial
repeat also missed both feed budgets. All twelve slowest full-feed
samples were in launch five, also eleven of Yoga's twelve. Keep the
outlier in the trial. Final full-feed p99 was 297 / 282 µs and both
feed budgets passed twice. The same 32 of 38 budgets passed twice as
in Phase 19. First of 256 p99 fell to 53.47 / 55.52 µs. Resize 341
p99 rose to 127.08 / 120.48 µs from 122.63 / 115.63 µs despite lower
split delivery and live medians. Recheck these tails under controlled
load. The 146-key stock replay put local wrap translation at 24.83 µs
from 27.66 and drag narrow at 67.19 from 68.08.

All 6,675 retained checkpoints matched prior allocation, measurement
and heap delta counts. Paired cold mount and edit took 25.18 / 24.64 ms
with p99 of 27.35 / 28.69 ms. First edit at 17.62 / 17.94 µs and
removal at 2.80 / 2.77 ms missed budget twice. Continue with view
lifetime costs in Phase 21.

The single 43-key same-view run `frame20v-cpu6` led 18 of 36
common operations, lost 12 and left six unresolved at 0.846× median.
The same operations led in Phase 19. Grid lost three and left three
unresolved. See the
[comparisons](../../../integration-tests/layout/Reference/views-frame20v-linux-x86_64.csv),
[scorecard](../../../integration-tests/layout/Reference/views-scorecard-frame20v-linux-x86_64.csv)
and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-frame20v-linux-x86_64.csv).

### View construction and retirement on Linux

Keep every ranked View and charge destruction in the removal step.
Compare with [Phase 20](#in-place-frame-commits-on-linux) on CPU 6.

- `life21-cpu6` [solve](../../../integration-tests/layout/Reference/solve-life21-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-life21-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-life21-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-life21-linux-x86_64.csv).
- `life21b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-life21b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-life21b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-life21b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-life21b-linux-x86_64.csv).

Live times in µs. Pair mount, first edit and removal within each
cycle before taking percentiles. Omit the intervening resize or all-row
edit from the sum but keep its effect on removal. Construction includes
attachment and is part of mount. Cold has 300 cycles per run, the
other trees 480 each.

| Tree | Prior combined p50 | Construction p50 | Mount p50 | Edit p50 | Removal p50 | Combined p50 | Combined p99 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5,461 | 28034 / 27413 | 12022 / 12025 | 19119 / 19128 | 16.37 / 16.66 | 2162 / 2155 | 21297 / 21299 | 24103 / 22329 |
| 341 | 1310 / 1306 | 601 / 602 | 977 / 977 | 4.89 / 4.84 | 133 / 133 | 1116 / 1116 | 1164 / 1155 |
| Feed | 751 / 750 | 335 / 335 | 571 / 571 | 11.55 / 11.53 | 77 / 77 | 660 / 661 | 693 / 694 |

Both repeats agreed on median allocation counts and heap deltas in
bytes from the fixture baseline. Peak RSS is the larger process peak
across runs and includes allocator retention and unrelated memory.

| Tree | Prior mount allocations | Mount / edit / removal allocations | Prior mount heap | Mount / edit / removed heap | Prior / current peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| 5,461 | 20392 | 20374 / 0 / 5465 | 16805104 | 10688240 / 10688240 / 19408 | 42033152 / 35758080 |
| 341 | 1332 | 1331 / 0 / 342 | 1158896 | 777880 / 777880 / 22176 | 25378816 / 24969216 |
| Feed | 762 | 763 / 2 / 194 | 698944 | 481304 / 481368 / 21552 | 24899584 / 24645632 |

Most of the saving came from smaller records. Moving optional view
state alone put cold mount at 22.52 ms and 12435776 bytes. Compact
authored rules brought that to 21.86 ms and 10600848 bytes before
the detached result slot and membership changes. Preserve original
padding, border, gaps and grid inputs for readback. Each field write
now recompiles the style. The freeze-256 trace rose from 257 to 769
style reads. Assign the final value together where possible.

Reserve slots together for initial plain arranged lists with no
observable intermediate callbacks. Keep ordinary insertion for
subclasses and mixed lists. During incremental construction stop
repeated ancestor marking at an already dirty, unobserved branch.
A structure read fences the next edit. Cold ancestor marks fell from
38004 to 18888, 341 from 1396 to 712 and feed from 480 to 352.
Keep immediate page retirement at root death. Transfer surviving
subtrees and preserve a detached leaf's last frame without an empty
root store.

The diagnostic run matched 178 keys. All 931 steps preserved
measurement, frame write and callback counts. Reset counters before
the post-history accessibility check to exclude its path growth.
In one instrumented cold mount, creating items took 5870 µs including
1553 to reach the subclass initializer, 590 in View initialization
plus 354 for environment registration and 2456 for style
assignment (including 374 for compilation). Entry includes allocation,
defaults and call overhead. Attachment took 8835 µs. Record retirement
accounted for 435 of 2491 µs on removal. Treat these nested timers as
attribution only. The four replay, Chromium, direct and shaping controls
matched byte for byte. All 855 UI tests passed, including reentrant
animation completion, detached geometry and intervening structure reads.

The [view lifetime check](../../graphics/render-benchmarking.md#view-lifetime)
matched 41 keys. Over three iterations, the original 512-view workload
fell from 4.031 to 3.353 ms. Compare phase medians in µs with the
expanded probe, which adds work after reset and takes 4.325 ms.

| Interval for 512 views | Prior | Expanded |
| --- | ---: | ---: |
| Empty views | 157 | 117 |
| Layout style | 111 | 150 |
| Attach | 759 | 238 |
| Arrange | 509 | 497 |
| Detach | 594 | 488 |
| Release | 261 | 135 |
| Menu | 5 | 10 |
| Presentation | 77 | 131 |
| Decoration | 75 | 137 |
| Palette | 109 | 90 |
| Animation | 415 | 453 |
| Reset | 592 | 650 |

First transform, shadow, drag and drop took 77, 85, 240 and 111 µs
respectively. Clearing drag took 152 and final reset 263 µs. Recheck
the extra first-use cost on heavily decorated lists. The 146-key
stock run put median full inbox time across 20 launches at 51.11 ms
from 51.78. Local wrap translation took 24.78 µs from 24.83 and
drag narrow 67.20 from 67.19.

Each live and split run matched 43 keys. Both live runs led bar insert,
shaped resize, last of 256 and warm leaf. Cold first edit was unresolved
then led at 16.66 µs against unrounded Taffy 18.59, Yoga 147.11 and
Starlight 298.01. Cold mount still took 19.13 ms against 2.90, 3.12
and 2.94 ms respectively. Both lost 31 of 36 at 2.87× / 2.86× median.
Only the two clean grid rows led. Both budgets passed twice on 36 of 38
rows, up from 32 with all three removals and clean tracks added.
Both split runs led ten of 33, lost 22 and left one unresolved at
2.30× / 2.31× median. Nine leads repeated. Words text led only
in the first and the 341 leaf only in the second. All six grid solves lost.

The separate 43-key same-view run `life21v-cpu6` led 18 of 36,
lost twelve and left six unresolved at 0.830× median. Grid lost three
and left three unresolved. See the
[comparisons](../../../integration-tests/layout/Reference/views-life21v-linux-x86_64.csv),
[scorecard](../../../integration-tests/layout/Reference/views-scorecard-life21v-linux-x86_64.csv)
and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-life21v-linux-x86_64.csv).

#### Generated structural elements

Keep ordinary views. Even eliminating the entire empty construction
cost at the small probe's rate would save about 1.25 ms across 5,461
views, compared with 12.02 ms for ranked construction and attachment.
This scale estimate assumes every view qualifies and ignores replacement
storage. It gives no credit for skipping style, layout or membership.

Reopen only with a measured population of unobservable generated
wrappers and a separate consumer contract review. Require stable
generation-checked identity, foreign slot ownership, frame reads,
environment propagation and native child order. Preserve subclass
callbacks, accessibility, input, focus, animation and reentrant
cancellation on detach. Keep the ranked hierarchy intact and retain
the [native binding prerequisite](../nitro-ui/nitro-ui-native-integration-plan.md#phase-1--establish-native-ownership).

### Container programs on Linux

Use the same Linux CPU 6 inputs as [Phase 21](#view-construction-and-retirement-on-linux)
and the [Phase 18 baseline](#first-use-and-small-layouts-on-linux).
The prediction was fewer assignments in a feed batch, fewer rule
reads after edits and fewer distributions during continuous resize.
Check delivery and construction separately before accepting the saving.

- `program22-cpu6` [solve](../../../integration-tests/layout/Reference/solve-program22-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-program22-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-program22-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-program22-linux-x86_64.csv).
- `program22b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-program22b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-program22b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-program22b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-program22b-linux-x86_64.csv).

Both live and split pairs matched 43 keys per run. Compare median µs
through placement in solve and through display readiness in live.

| Operation | Live 18 | Live 21 | Live 22 | Solve 21 | Solve 22 |
| --- | ---: | ---: | ---: | ---: | ---: |
| All feed rows | 226.68 | 216.66 / 216.89 | 205.46 / 205.02 | 146.49 / 146.49 | 134.75 / 134.87 |
| Track intrinsic | 118.75 | 115.72 / 116.01 | 108.42 / 108.01 | 68.14 / 68.55 | 60.60 / 60.02 |
| Track resize | 96.89 | 94.90 / 95.42 | 87.15 / 86.86 | 57.79 / 57.90 | 49.89 / 49.45 |
| Span intrinsic | 91.87 | 90.39 / 90.22 | 73.32 / 73.20 | 58.18 / 57.59 | 40.58 / 40.84 |
| Span resize | 69.84 | 68.89 / 68.84 | 51.47 / 51.17 | 46.87 / 46.88 | 29.81 / 29.68 |
| Resize 341 | 103.85 | 102.15 / 101.90 | 102.19 / 102.02 | 46.87 / 46.83 | 46.99 / 46.91 |
| Start-aligned wrap resize | 77.89 | 43.68 / 43.68 | 43.55 / 43.68 | 7.60 / 7.49 | 7.59 / 7.50 |

Fixed lines leave clean ends in place only with matching offers,
ordinals, origins, visibility and contained geometry. Propagate new
inherited hiding across both ends. Include plain auto-sized leaves in
the scan. All-feed plans fell from 192 to 128, placement visits from
193 to 129 and rule reads from 353 to 321. Keep equal shares when
edited inputs still agree. Patch percentage and constrained operands
in affected-child order, then classify the resulting line. Keep the
general distribution for interacting limits. Each 256-child constraint
edit read three rules instead of 258. The ordinary small resize cases
already reuse their programs and showed no material gain.

Stretched horizontal wraps retain the interval of widths preserving
every break. Require positive free space for each line, a fixed cross
offer, no trailing child overflow and room for the final stretched
frames. Recheck at equality and rebuild on changed inputs. Of 192
drag steps, 153 needed no child plans. Total plans fell from 24576 to
4992 with the same 768 measurements. An inline interval increased
every LayoutState from 456 to 464 bytes. Keep it only on qualifying
containers. The 144-byte Sizing and 128-byte ChildPlan strides held.

Dense grids retain an immutable rule column and span ordering alongside
the cell contributions. Reuse pre-distribution column sizes with definite
space and unchanged contributions. Recompute percentage bases and
remeasure width-sensitive rows when their area changes. Rebuild topology
on changed membership or child style. The track and span edits and
resizes read one rule each from 97 and 65 respectively. Row probe
counts held. Retaining complete track records gave 89.40 / 52.56 µs
live track / span resize in a single trial. Keep the contiguous size
column at eight bytes per track. The 40-byte record also retained
limits, factors and offsets reconstructible from the rules. The trial
included the inline interval, so it cannot isolate the timing difference.

The extra operands cost memory. Track mount rose from 287648 to
298800 heap bytes and 343 to 350 allocations. Span mount rose from
406656 to 414928 and 609 to 616. Span resize fell from ten to seven
allocations while track resize rose from seven to eight. Recheck
compact rule storage if that tradeoff dominates larger grids. Feed
mount fell from 763 to 761 allocations. The root reuses cleared plan storage within its capacity limit.

Track mount rose from 435 / 440 to 450 / 452 µs. Span mount rose
from 627 / 626 to 639 / 639. At the measured medians two track
resizes or one span resize repay preparation. First mount plus first
intrinsic edit per launch took 569 / 575 µs from 562 / 569 on tracks
and 722 / 724 from 728 / 729 on spans. Feed mount fell from 571 to
569 µs, though the fresh-process mount and first row edit rose from
792 / 787 to 798 / 798. Keep the first launch separate from warmed
cycles.

Both 146-key stock runs measured these median totals per launch in
ms, including mount. Stretch drag mount and first resize together
took 600 / 588 µs from 598. Setup differences are unresolved. Most
of the saving came from subsequent steps.

| History | Phase 18 | Phase 21 | Phase 22 |
| --- | ---: | ---: | ---: |
| Stretch wrap drag | 14.50 | 14.29 | 4.14 / 4.13 |
| Constraint cascade, 256 | 86.01 | 84.28 | 66.99 / 66.98 |
| Content rows | 43.86 | 42.43 | 39.68 / 39.65 |
| Limits drag | 1.036 | 0.987 | 0.992 / 0.992 |
| Percentage drag | 1.483 | 1.420 | 1.435 / 1.430 |
| Inbox | 52.64 | 51.11 | 51.31 / 51.34 |

Neither small drag nor inbox repaid preparation. The diagnostic
and test run matched 181 keys. All 858 UI tests passed, including
fresh comparisons for changing line roles, hidden ends, saturation,
spans, baseline text and fractional break boundaries. All 931 steps
matched measurement, remeasurement, change, delivery, callback and
frame-write counts. Replay, Chromium, direct and shaping outputs
matched Phase 21 byte for byte.

Both live runs led four of 36 common operations and lost 32 at
2.85× / 2.88× median relative to the fastest reference. Clean tracks
and spans led among six grid rows. The other four lost. On repeat
all feed rows still trailed Starlight (48.28 µs), unrounded Taffy
(55.82) and Yoga (64.54). Both solve runs led eleven of 33 common
operations and lost 22 at 2.52× / 2.39×. Phase 21 had nine common
leads in both runs. Grid solve led one, lost four and left one
unresolved in each. Span resize beat unrounded Taffy at 29.68
versus 37.18 µs on repeat. Delivery took another 16.62 µs and the
live comparison still lost at 51.17 versus 37.32 µs.

Cold first edit rose from 16.37 / 16.66 to 22.64 / 23.02 µs, losing
the tentative Phase 21 lead. The separate tree first edit confirmed
the regression at 22.57 / 24.34 from 15.50 / 15.90. Cold split layout
rose from 9.06 / 9.15 to 14.45 / 13.25 µs with one sizing visit,
two placements, three rule reads and zero plans throughout. Delivery
stayed near 2.5 µs. The cause remains open. Check first-use code and
allocation costs before attributing it to line arithmetic. Paired cold
mount and edit rose to 19.46 / 19.51 ms from 19.13 / 19.14.
The 341 leaf and cold first edit missed budget twice. Cold removal
passed once at p99 of 3.13 / 4.44 ms against 3.55. The five slowest
repeat samples exceeded 4 ms in launches 98–137. Median removal held
at 2.16 ms and mounted heap at 10688240 bytes. Keep the tail in the
score. That leaves 35 of 38 repeated passes from 36. Recheck cold
costs and the higher mount tails during small-line work.

The two 43-key same-view runs led the same 18 of 36 common
operations, lost 12 / 11 and left six / seven unresolved at
0.846× / 0.849× median. Both led span intrinsic and resize, lost
both track edits and left two clean grid rows unresolved. Phase 21
had no same-view grid leads. On repeat, span resize took 51.18 µs
against unrounded Taffy's 61.35. This comparison charges the adapters
for driving the same views. Keep it separate from standalone timings.

- `program22v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-program22v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-program22v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-program22v-linux-x86_64.csv).
- `program22w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-program22w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-program22w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-program22w-linux-x86_64.csv).

### Direct leaf lines on Linux

Retained percentage, balanced and flexible lines can distribute directly
into clean native plain leaves. Check the whole line first, release the
page borrow before measuring and publish in source order only after all
final offers are stored. A fixed edit can use its one assignment and
translate a proven suffix locally. Resume traversal at the first child
that needs it. Limit both operations to 64 affected slots, even when the
slots cross pages. Keep the shared distribution kernel and exact offers.

The [leaf line sweep](../../graphics/render-benchmarking.md#leaf-line-sweep)
on CPU 6 used three iterations and 256 edits per phase. Compare matching
phases only. The final sweep adds 63 and 65. At four children, first and
last edits fell from 0.834 / 0.682 to 0.776 / 0.638 ms per phase.

| Children | Balanced resize before (ms) | Direct or fallback (ms) |
| --- | ---: | ---: |
| 4 | 1.385 | 1.142 |
| 8 | 2.358 | 1.865 |
| 16 | 4.281 | 3.309 |
| 32 | 8.170 | 6.228 |
| 63 | — | 11.839 |
| 64 | 15.591 | 12.039 |
| 65 | — | 16.289 |
| 128 | 30.659 | 31.157 |

One page of records bounds the eligibility scan and temporary factor
storage (64 × 56 bytes). Gains persisted through 64. The sweep leaves
the crossover above that open. In the x86_64 release disassembly the
combined placement prototype reserved 5,896 bytes on entry. Splitting
iterative traversal keeps its 4,888-byte reservation off the direct path.

Across 931 diagnostic steps, measurement, remeasurement, change,
delivery, hook and frame-write counts matched. The four-child refit
reduced peak traversal and item buffer bytes from 1,024 to 64 and cold
first edit from 3,648 to 64. These counters exclude the machine stack.
Limits dropped from three plans to zero and percentage resize from
four to two (outer container retained). Preflight raised host accesses
from 156 to 174 over six limits steps and 148 to 164 over four percentage
steps. The corresponding 192-step drags used 0 and 384 plans, down
from 576 and 768.

| Live p50 in µs | Phase 18 | Phase 22 pair | Phase 23 pair |
| --- | ---: | ---: | ---: |
| First of four | 4.042 | 3.553 / 3.546 | 3.403 / 3.374 |
| Last of four | 3.089 | 2.986 / 2.982 | 2.826 / 2.803 |
| Grow | 5.069 | 4.910 / 4.911 | 4.048 / 4.035 |
| Shrink | 5.070 | 4.914 / 4.909 | 4.054 / 4.039 |
| Restore | 5.071 | 4.909 / 4.905 | 4.047 / 4.036 |
| Percentage resize | 6.830 | 6.650 / 6.643 | 6.139 / 6.129 |
| Cold first edit | 17.496 | 22.64 / 23.02 | 17.45 / 17.69 |

Median allocation counts stayed at zero for four-child edits, two for
limits and percentage resize and five for cold first edit. Mounted heap
held steady. Cold removal p99 fell from 3.13 / 4.44 to 2.36 / 2.34 ms.
Median fresh mount plus first edit took 19.11 ms in both cold runs,
down from 19.46 / 19.51. Full limits and percentage drags took
0.827 / 0.821 and 1.326 / 1.323 ms against 0.992 / 0.992 and
1.435 / 1.430. Inbox took 51.11 / 51.06 ms against 51.31 / 51.34.

Live budgets passed 35 / 37 of 38, with 35 repeated. Cold first edit
still missed. First and last of four missed p99 once at 5.803 / 4.829 µs,
then passed at 3.535 / 2.942. Launch 17 supplied 35 and 36 of their
slowest 52 samples and 47 and 45 for rounded Taffy. Keep every sample.

Against standalone engines both live runs led four of 36 common rows,
lost 31 and left one unresolved. Both led two of six grid rows. Grow
on repeat took 4.035 µs against 0.576 for unrounded Taffy, 0.884 for
Starlight and 1.362 for Yoga. Both solver runs led 11 of 33 common
rows and one of six grid rows (span resize). The median common solver
ratio to the fastest reference was 2.328× / 2.330×.

- `leaf23-cpu6` [solve](../../../integration-tests/layout/Reference/solve-leaf23-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-leaf23-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-leaf23-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-leaf23-linux-x86_64.csv).
- `leaf23b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-leaf23b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-leaf23b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-leaf23b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-leaf23b-linux-x86_64.csv).

Driving the same views, both runs led the same 18 of 36 common rows
and two of six grid rows. Nine / eleven common rows lost and nine /
seven were unresolved. The median common ratio was 0.861× / 0.857×.
First of four remained unresolved against Taffy and beat Starlight
and Yoga. Last of four and percentage resize went from unresolved to
slower on repeat. Grow, shrink and restore beat Yoga but trailed both
other engines. Grow took 4.059 µs on repeat against unrounded Taffy's
3.450, Starlight's 3.754 and Yoga's 4.440.

- `leaf23v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-leaf23v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-leaf23v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-leaf23v-linux-x86_64.csv).
- `leaf23w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-leaf23w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-leaf23w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-leaf23w-linux-x86_64.csv).

### Sibling translations on Linux

Retain one uniform shift over a consecutive native range during
delivery. An exact `View` can accept a translation directly when its
size matches, an outstanding frame request covers it, text input has
no active client and neither an action policy nor a cancellation needs
recording. Check that adding the delta reproduces each final coordinate.
Write only the moving axes from the absolute target. Preserve individual
generations and finish the parent damage interval before calling any
override. A resize, exit, policy change, gap or different delta splits
the run. No extra index, view field or delayed work survives delivery.

A whole-line offset fails even for the first resize because the first
child stays put. The [plain-view workload](../../graphics/render-benchmarking.md#sibling-translations)
has one 255-member shift after that resize. Bar reorder moves 43 peers
by 12 points and one by −516. Window rotation moves 31 peers by −12
points and one by 372. The wrap change produces 31 contiguous shifts
over 241 moved children. A single damage interval can cover them all
without proving a common offset. Ranges let these views skip full
rectangle construction and individual arrangement. The next edit
starts from committed frames, so a prefix sum or lazy read barrier has
no outstanding shifts to compose.

Compare Phase 23 and Phase 24 on Linux x86_64 CPU 6. Both headless
runs matched 41 keys. Each cell gives the before and after median in
ms over three iterations. The first three columns time 128 alternating
edits. The last times 64 including publication and all layer reads.
The controls cover both directions. They exclude GPU presentation.

| Plain views | No reads | Four reads | All frames | Through layer reads |
| --- | ---: | ---: | ---: | ---: |
| First of 256 | 5.694 → 4.263 | 5.742 → 4.258 | 6.202 → 4.698 | 62.305 → 60.769 |
| Bar reorder | 4.363 → 4.275 | 4.364 → 4.371 | 4.465 → 4.417 | 14.565 → 14.542 |
| Window rotation | 3.087 → 2.907 | 3.066 → 2.947 | 3.127 → 3.018 | 10.477 → 10.457 |
| Wrap resize | 5.214 → 4.351 | 5.230 → 4.310 | 5.719 → 4.844 | 59.107 → 57.934 |

The earlier single-edit publication trial was mixed. First of 256
took 0.955 → 0.992 ms including readback, while all-frame edits
improved from 5.846 to 4.762 ms per 128. Wrap improved from 5.739 to
4.761 ms per 128. The longer control confirms the layout gains on
both. Treat small publication differences as directional and bar and
rotation as unresolved. The separate arranged control still published
256 changed snapshots, read every layer and published nothing on the
clean pass. Revisit longer retention only with
[publication Phase 4](incremental-ui-layer-publication-plan.md#phase-4--consume-retained-sibling-translations)
and charge proof maintenance through acceptance.

The ranked drivers override every arrangement to observe order. They
retain eager delivery. The four byte controls matched and all 931
diagnostic steps agreed on every non-timing counter. Verification
matched 181 keys and 861 UI tests passed, including prefix observation
inside a callback, nested bounds origins, hit testing, fractional
reversals, detachment and resize.

| Ranked live p50 in µs | Phase 18 | Phase 23 | Phase 24 | Phase 24 solver |
| --- | ---: | ---: | ---: | ---: |
| First of 256 | 80.56 | 45.64 / 45.58 | 45.74 / 45.70 | 6.88 / 6.97 |
| Bar reorder | 23.76 | 16.80 / 16.75 | 16.91 / 16.88 | 9.36 / 9.35 |
| Recycle front | 14.06 | 10.70 / 10.71 | 10.60 / 10.64 | 6.31 / 6.32 |
| Recycle back | 14.06 | 10.68 / 10.68 | 10.58 / 10.62 | 6.28 / 6.29 |
| Wrap resize | 77.89 | 43.68 / 43.62 | 44.07 / 44.19 | 7.45 / 7.38 |

Median allocations and heap deltas held for these rows. Wrap p99 rose
from 50.65 / 50.41 to 51.30 / 51.66 µs. Fresh mount plus first edit
took 918 / 922 µs on the 256-child line and 922 / 920 µs on wrap,
against 923 / 918 and 916 / 911. The 19-workload controls matched
146 keys each. Total inbox time held near 51 ms. Drag-wrap rose from
4.135 / 4.118 to 4.142 / 4.149 ms. Mount rose by 12 / 33 µs with
no clear per-resize payback.

Both live runs led three of 36 common operations, lost 31 and left
two unresolved. Median ratios to the fastest reference were 2.895×
and 2.879×. The fourth Phase 23 lead, shaped resize, took 18.34 /
18.31 µs against Starlight's 19.44 / 19.43. Paired savings of
1.09 / 1.12 µs missed the 1.33 / 1.39 µs decision thresholds, up
from 0.97 µs. Both runs led two grid rows and lost four. Both passed
37 of 38 live budgets. Cold first edit took 17.95 / 18.06 µs p50
and 27.34 / 25.64 µs p99 against 7.41 and 8.94 µs. Both solver runs
led 11 of 33 common rows and lost 22. Grid had one lead, four losses
and one unresolved. Each ranked run matched 43 keys.

- `shift24-cpu6` [solve](../../../integration-tests/layout/Reference/solve-shift24-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-shift24-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-shift24-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-shift24-linux-x86_64.csv).
- `shift24b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-shift24b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-shift24b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-shift24b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-shift24b-linux-x86_64.csv).

Both same-view runs led the same 18 of 36 common rows, lost 11
and left seven unresolved. Median ratios were 0.843× / 0.852×.
Both led two grid rows, lost two and left two unresolved. First of
256 on repeat took 45.93 µs against 82.44 for unrounded Taffy,
90.83 for rounded Taffy, 107.90 for Starlight and 126.00 for Yoga.
These results include the reference adapters and their frame delivery.

- `shift24v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-shift24v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-shift24v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-shift24v-linux-x86_64.csv).
- `shift24w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-shift24w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-shift24w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-shift24w-linux-x86_64.csv).

### Dependencies across edits on Linux

Track the contribution an assignment consumes. A repeated grid solve
can derive a clean unpadded leaf's size directly when both axes are tight,
the height has no remaining percentage dependency and the leaf has no
baseline provider. Retain that eligibility in the grid cell. Resolve
the new column area before deriving the metrics and install the final
offer during placement. A width-sensitive paragraph or a baseline
provider still gets its row probe. Revalidate the cell on invalidation,
membership change, direction or environment change.

For an intrinsic edit, drop the answer but keep a single committed leaf
offer. On a general line, collect affected ordinals in one local 64-bit
mask before calling out. Probe in native order. Stop when all sizes and
baselines hold and the leaves still have empty overflow. On a miss,
reuse the exact probes in ordinary distribution. Larger ordinals and
uncertain inputs take the general path. A measured line can omit its
first clean leaf at the same offer. Widening a wrap with no baselines
or escaping overflow can omit the old first line. Keep a plan to recover
the prefix when inherited visibility changes.

The 181-key check passed 863 UI tests. Compare `inputs25` with
`shift24` on Linux x86_64 CPU 6. Chromium, shaping and change records
matched byte for byte. The event replay removed exactly 512 tight
measurements over eight grid edits. All 931 steps matched on changed
and delivered counts, hooks, frame writes and scratch bytes. A separate
Boolean initially increased wrap scratch by 4,096 bytes. Use one enum
for the three measurement states. ChildPlan, Item and LayoutState
strides remained 128, 320 and 456 bytes.

| Operation | Phase 24 → 25 work |
| --- | --- |
| Shared tracks, mount | 1,130 → 1,258 host calls to establish eligibility |
| Shared tracks, intrinsic edit | 97 → 33 measurements, 96 → 32 row probes |
| Shared tracks, resize | 64 → 0 measurements, 457 → 201 host calls |
| Feed, all rows | 129 → 97 placement visits, 128 → 96 plans |
| Widen wrap, words, shaped text | 257 → 242, 97 → 92, 97 → 93 placement visits |
| Two stable branches | 18 → 0 placement visits, 123 → 41 host calls, two measurements in both |
| Three rows with changed contributions | 97 → 109 host calls, nine placement visits in both |

Live p50 in µs compares separate runs. Phase 25 solver time stops at
logical placement. The live comparison includes NucleusUI delivery
against reference engines writing retained frames.

| Operation | Phase 18 | Phase 24 | Phase 25 | Phase 25 solver |
| --- | ---: | ---: | ---: | ---: |
| Tracks mount | 502.41 | 441.93 / 445.38 | 460.91 / 461.01 | 131.13 / 130.09 |
| Tracks intrinsic | 118.75 | 107.88 / 107.89 | 93.08 / 93.19 | 45.31 / 45.11 |
| Tracks resize | 96.89 | 86.96 / 86.97 | 72.13 / 72.04 | 34.30 / 34.25 |
| Feed all | 226.68 | 205.52 / 205.05 | 203.55 / 203.40 | 131.73 / 131.69 |
| Feed row | 13.79 | 11.55 / 11.50 | 11.55 / 11.49 | 6.52 / 6.48 |
| Shaped resize | 30.87 | 18.34 / 18.31 | 18.36 / 18.35 | 3.60 / 3.67 |
| Wrap resize | 77.89 | 44.07 / 44.19 | 44.28 / 44.44 | 7.36 / 7.19 |

Two shared-track resizes repay the extra mount cost in each pair.
Median launch sums for mount plus first edit were 565.50 / 567.12 µs
against 564.27 / 568.76. The feed pair rose from 791 / 792 to
812 / 806 µs. Keep the wrap and text observations as reductions in
work only. Median allocations and retained heap held on the listed
rows. Both 146-key runs of the 19 live workloads put inbox at 50.99 /
50.98 ms against 51.02 / 51.03. Drag-wrap stayed near 4.15 ms and
content rows rose from 39.53 / 39.40 to 39.91 / 39.74 ms.

Each ranked run matched 43 keys. Live common wins, losses and
unresolved counts were 4/32/0 and 3/32/1. Three wins repeated.
Shaped resize won twice. Bar insertion's paired advantage of 594 ns
on repeat missed the 1,076 ns threshold. Both led two grid rows
and lost four. Both solver runs led 11 of 33 common rows and lost 22.
Grid had one solver win each, four / five losses and one / zero
unresolved. Solver resize closed from 49.60 to 34.25 µs against
unrounded Taffy at 29.98 µs on repeat.

Both live runs met 34 of 38 budgets and 33 repeated. Cold first edit
took 22.00 / 22.03 µs p50 and 50.23 / 47.23 µs p99 against 7.41 /
8.94. The 341-view leaf and removal missed p99 twice at 14.41 /
13.90 and 197.91 / 188.74 µs against 7.03 and 183.66. Feed removal
missed once at 103.61 against 99.15 µs and clean tracks once at 194
against 183 ns. The slow samples spanned multiple launches.

A subsequent back-to-back live control restored the Phase 24 sources
(`control25`) and then the measured Phase 25 sources (`confirm25`).
Both led four common and two grid rows. Grid resize went from 87.18
to 71.76 µs and mount from 449.60 to 459.31. Cold first edit rose
from 19.39 to 20.64 µs. The 341-view tails recovered, while first
and last of four missed p99 at 5.40 and 4.60 µs against 4.90 and
4.13. The control passed 37 budgets and the confirmation passed 35.
These checks leave the original pair intact. Recheck cold costs
and tail variability in [retained computation Phase 0](aufbau-retained-computation-plan.md#phase-0--establish-the-baseline-and-attribute-execution-costs).

- `inputs25-cpu6` [solve](../../../integration-tests/layout/Reference/solve-inputs25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-inputs25-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-inputs25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs25-linux-x86_64.csv).
- `inputs25b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-inputs25b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-inputs25b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-inputs25b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs25b-linux-x86_64.csv).
- `control25-cpu6` [retained](../../../integration-tests/layout/Reference/retained-control25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-control25-linux-x86_64.csv).
- `confirm25-cpu6` [retained](../../../integration-tests/layout/Reference/retained-confirm25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-confirm25-linux-x86_64.csv).

With the same NucleusUI views, both runs led 18 common operations,
lost 11 and left seven unresolved. Both led the two span edits and
left four grid rows unresolved. The two shared-track edits previously
lost. On repeat, resize took 72.17 µs against 72.30 for unrounded
Taffy. Intrinsic edits took 93.61 against 97.59. Keep both differences
unresolved. Yoga and Starlight have no ranked grid rows.

- `inputs25v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-inputs25v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-inputs25v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-inputs25v-linux-x86_64.csv).
- `inputs25w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-inputs25w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-inputs25w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-inputs25w-linux-x86_64.csv).

### Retained computation Phase 0 on Linux

The [redesign Phase 25 runs](#dependencies-across-edits-on-linux)
remain the baseline. Replanning both trials matched all 43 keys each
for live, solve and same-view and 146 each for the workload controls.
Keep 18/36 same-view, 11/33 solver and 3/36 live common leads, with
33/38 repeated budgets. No implementation change enters this baseline.

Use [Tracy](../../../bindings/tracy/README.md) for a frame timeline
when layout interacts with scheduling, layer publication or rendering.
Keep individual cache requests and slot accesses in the diagnostic
replay. Use the separate phase clocks for attribution and the ordinary
release driver for rankings. A trace capture changes short intervals.

#### First edit and tails

Compare the first edit after mount with the next edit of the same
leaf in each fresh tree process, retaining warmup steps. Step 2 is
clean, step 3 restores the width and step 4 repeats the original
width change. The separate cold trace exits after removal. Median
times in µs from the archived split samples follow.

| Trial | Cold layout, 300 launches | Tree layout steps 1 / 3 / 4, 20 launches | Tree delivery steps 1 / 3 |
| --- | ---: | ---: | ---: |
| life21b | 9.15 | 8.46 / 2.57 / 2.36 | 2.58 / 1.73 |
| program22b | 13.28 | 15.59 / 2.68 / 2.40 | 2.51 / 1.73 |
| inputs25 | 13.79 | 14.75 / 2.52 / 2.19 | 2.58 / 1.76 |
| inputs25b | 14.08 | 15.27 / 2.55 / 2.19 | 2.59 / 1.75 |

In the last tree run mutation took 3.97 / 0.70 µs on steps 1 / 3.
The first-use opportunity inside layout is bounded by approximately
13 µs if warmed execution is the floor. A separate clock replay
(`rc0`) recorded drain 1.00 / 0.27, first descent 0.89 / 0.63,
refit 2.16 / 0.53 and placement 2.27 / 0.37 µs. These nested probes
leave work outside the timed scopes. Never subtract their sum from
the release medians.

The unmodified memory probe recorded zero allocation requests on
step 1 in life21b and five in program22b and inputs25b. Step 3 stayed
at zero. No branch buffer grew. To attribute requests, temporarily
collect guarded Linux backtraces in the [memory probe](../../../integration-tests/layout/diagnostics/memory.c)
between the 5,461-view mount and first edit. Exclude that process
from allocation counts because unwinding itself allocates. In
`rcstack`, four stacks in both tree and cold passed through Swift type
lookup. The release library at tree digest `ee09ed8784f3` loads the
optional tuple metadata for `(sizing: Sizing, plan: ChildPlan, refit: LineRefit)`
at offset `0x174c19` in the inlined [refit path](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift).
The fifth stack stopped in the Swift runtime.

A [single diagnostic comparison](../../../integration-tests/layout/Reference/retained-computation-refit-linux-x86_64.csv)
replaced only the optional tuple with an optional private struct
containing the same three fields. Both live plans matched 43 keys
each. The memory observer runs separately from timing. Over 300
launches each, control `rcstack` (measurement key `7ae7bfb471ea`)
took 19.35 / 27.86 µs p50 / p99. The named result `rcnamed`
(`192bc2e115bb`) took 15.64 / 25.18 µs and left one allocation
request in both tree and cold. Unrounded Taffy took 17.52 µs p50.
The paired interval of −2.03 to −1.60 µs overlapped the 1.87 µs
allowance. Keep that comparison unresolved and the budget open.
This isolates a candidate for Phase 1. Restore the original result
for the baseline. Repeat independently and trace the residual request
before assigning the remaining gap to metadata or instruction fetch.

For 341 views, count samples exceeding the p99 budget among 480
post-warmup edits per run. Leaf exceeded 7,031 ns 29 times in each
run, across 14 / 15 launches. Removal exceeded 183,663 ns 9 / 5 times
across 8 / 4 launches. The later control and confirmation had 3 / 4
leaf exceedances and one removal each. Keep both original misses.
The data rules out a single unlucky launch. Correlate scheduler slices
and page faults with launch and step if the cluster returns. The cause
of that variation remains open.

#### Work available to remove

The [931-step diagnostic extract](../../../integration-tests/layout/Reference/retained-computation-attribution-linux-x86_64.csv)
comes from a temporary shadow cache and counters in `rc0`. All 145
diagnostic keys matched the resolved plan. The full replay and change
record matched inputs25 byte for byte. All previous non-time counters
agreed except page reads added by the history inspection. Discard the
instrumented record sizes. Original state and record strides were
456 and 632 bytes.

Count direct-line eligibility tests, scoped state accesses, assignment
stores, results passed to publish and frame reads inside delivery.
Translated children can bypass publish. A frame read includes a root
entry even when arrangement skips it. The last two columns are release
p50 in µs from [inputs25b](../../../integration-tests/layout/Reference/solve-scorecard-inputs25b-linux-x86_64.csv).
Each bounds savings confined to that stage. Required observer work
remains inside the delivery bound.

| Operation | Scan | State | Store | Publish | Read | Layout | Delivery |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| First of four | 0 | 13 | 2 | 2 | 4 | 1.40 | 1.21 |
| Last of four | 0 | 10 | 2 | 2 | 1 | 1.31 | 0.74 |
| Limits grow, shrink or restore | 3 | 17 | 4 | 4 | 4 | 1.59 | 1.62 |
| Percentage resize | 3 | 22 | 5 | 5 | 5 | 2.81 | 2.34 |
| Feed row | 0 | 39 | 4 | 4 | 18 | 4.92 | 4.30 |
| Feed all | 0 | 521 | 97 | 97 | 96 | 92.67 | 56.37 |

Start Phase 1 with the fixed refit and test scan removal on limits.
The four-sibling path already skips that scan. Percentage resize built
two plans and admitted only two of three inspected leaves. Test crossing
the inner container in Phase 2. All-feed mutation alone took 38.70 µs.
Preserve 96 frame writes while reducing 96 plans and repeated accesses.
Compare the [same-view controls](../../../integration-tests/layout/Reference/views-inputs25w-linux-x86_64.csv)
to distinguish adapter cost from the original live gap.

For lifetime work use the phase-clock driver to time shared item
construction separately from arranged attachment and store retirement
inside destruction. Values in µs are single observations. The last
two columns compare complete same-view p50 with the fastest provider.

| Tree | Construct | Attach | Retire | Mount vs reference | Remove vs reference |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold | 5,791 | 8,953 | 390 | 19,136 / 18,986 | 2,354 / 2,222 |
| 341 | 371 | 615 | 30 | 993 / 891 | 146 / 131 |
| Feed | 225 | 382 | 16 | 575 / 503 | 85 / 76 |

Attachment includes ordinary hierarchy work. Treat the entire attach
interval as a loose ceiling. Retirement bounds only record cleanup.
Time ordinary linking and survivor handling independently before
choosing the range representation in Phase 4.

#### Measurement opportunity

Replay each lookup against all earlier stored proposals on the same
attachment since invalidation. Compare with `hasSameInputs`. Keep
expired keys for classification only. Count misses with no history as
cold, matching expired inputs as invalidated, unseen inputs on a known
attachment as incompatible, and matches in current history as displaced.
Classify in that order with current matches taking precedence. Record
the requesting intent. The unlimited history deliberately ignores
capacity and intent isolation to bound potential metric reuse. A
container assignment still needs valid descendant work.

| Intent | Hit | Cold | Invalidated | Incompatible | Displaced |
| --- | ---: | ---: | ---: | ---: | ---: |
| Assignment | 25,776 | 13,692 | 393 | 3,574 | 2,709 |
| Provisional | 5,885 | 815 | 455 | 286 | 122 |
| Query | 193 | 0 | 10 | 109 | 0 |

Time the actual leaf call including constraints and baselines before
consulting history. Of 16,731 calls, 2,576 repeated a stored offer,
246 µs of 2,224 µs observed across this replay. These totals include
clock overhead and depend on fixture frequency. They bound direct
leaf work only. The repeating limits and percentages fixtures had
12 / 9 candidate calls. Continuous drags had one of 448 and zero of
579 respectively. Cold, both feed edits, four siblings and shaped text
had none. Freeze-256 had 765 of 1,280 (81 µs), content rows 475 of
804 (39 µs) and inbox 114 of 450 (10 µs). Recheck those three in
Phase 7 after changing the evaluation path. Preserve query isolation,
baseline requirements and shaping semantics when testing actual reuse.

### Retained computation Phase 1 on Linux

For a [Tracy capture](../../../bindings/tracy/README.md), start at
`nucleus.layout.schedule` after the clean guard. Compare the inclusive
`nucleus.layout.evaluate` zone with its sibling `nucleus.layout.deliver`.
Within evaluation, `nucleus.layout.invalidate` drains pending edits and
`nucleus.layout.commit` covers placement, including any sizing it needs.
A measurement query can also drain edits outside evaluation. Do not
sum nested zones. Use the replay for per-node counts.

Isolate the named refit result before changing evaluation. In 300
launches each, cold first edit took 15.64 / 15.91 µs p50 and 25.18 /
21.12 µs p99 (`rcnamed`, `rcnamed2`). Both made one allocation request
against five in the tuple control. On repeat, the paired difference
against unrounded Taffy at 17.49 µs stayed inside the 2.46 µs threshold.
The separate allocation stack replay (`rcnamedstack`) ended at
`swift_slowAlloc` and a Swift runtime frame for the remaining 80-byte
request. Its caller remains unknown. Reopen with a deeper runtime
stack if the request still matters after reducing entry work.

The 181 check keys matched replanning. UI passed 864 tests in 83
suites. Types, Chromium, shaping, direct geometry and change replay
passed. All 931 steps matched the Phase 0 outputs. The new regression
reads an earlier sibling during measurement, promotes it to a container
and consumes the queued edit in a query before publication. The next
layout publishes the child and the following pass reports no changes.

| Replay count | Phase 0 | Phase 1 |
| --- | ---: | ---: |
| State accesses | 101,823 | 100,485 |
| Page accesses | 113,344 | 112,522 |
| Host calls | 262,479 | 260,227 |
| Sizing stores | 23,103 | 23,077 |
| Displacements | 7,288 | 7,262 |
| Misses | 22,165 | 21,967 |

Record strides held. The first limits resize still needs 17 state
accesses to establish eligibility. Subsequent resizes need 11.
First and last of four dropped from 13 / 10 to 12 / 9. Nested
percentages still need 22. Phase 2 must cross the container boundary
to remove that work.

Live led 3 / 4 of 36 common operations with 3 / 1 unresolved.
Bar insertion, last of 256 and the tree leaf repeated. Bar insertion
actually rose from 3.17 to 3.30 µs on repeat. The comparison threshold
against unrounded Taffy narrowed from 1,076 to 189 ns. Shaped resize
at 18.38 µs narrowly missed a lead against Starlight at 19.42 in the
first run. Grid led 1 / 2 of six. Clean tracks at 145 ns rose from
131 on the baseline repeat and cleared Taffy only once.

Cold first edit took 19.35 / 19.27 µs against 22.00 / 22.03 before,
with one allocation. On repeat it beat Yoga at 131.18, Starlight at
299.30 and rounded Taffy at 225.88 µs. Both comparisons with unrounded
Taffy were unresolved. Limits grow, restore and shrink fell from
4.00–4.02 to 3.84 µs. First and last of four rose from 3.35 / 2.77
to 3.41 / 2.83 µs and the warm tree leaf from 5.09 to 5.21 µs on
repeat. Check disabled tracing overhead separately in Phase 8.

Live met 33 / 34 budgets, with 33 of 38 repeated. Cold first edit
still missed both targets (52.67 / 45.33 µs p99). Feed removal,
clean tracks and the 341-view leaf missed p99 twice. Removal of that
tree missed once. The largest live heap delta held at 10,688,240 bytes.

Solver led 11 / 10 of 33 common operations and one of six grid rows
twice. On repeat the 341-view leaf at 2.70 µs against unrounded Taffy
at 3.16 was unresolved (497 ns threshold). Limits grow fell from 1.92
to 1.73 µs, still behind unrounded Taffy at 0.55, Starlight at 0.86
and Yoga at 1.34 µs.

Continuous limits narrowing fell from 3.52 to 3.35 µs in both controls.
Including mount and removal, median measured launch totals fell from
846 / 851 to 832 / 835 µs. Percentage drags rose from 1,367 / 1,360
to 1,397 / 1,403 µs and wrap drags from 4,153 / 4,156 to 4,201 /
4,190 µs. Check complete launches again in Phase 2.

With identical NucleusUI views, 18 of 36 common wins repeated. Clean
tree won once. Six / eight were unresolved. Both runs led two grid
operations and left four unresolved. On repeat, limits grow at 3.86 µs
beat Yoga at 4.44, was unresolved against Starlight at 3.76 and lost
to unrounded Taffy at 3.45. Replanning matched 43 keys per live,
solver and same-view run and 146 per workload control.

- `fused1-cpu6` [solve](../../../integration-tests/layout/Reference/solve-fused1-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-fused1-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-fused1-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-fused1-linux-x86_64.csv).
- `fused1b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-fused1b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-fused1b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-fused1b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-fused1b-linux-x86_64.csv).
- `fused1v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-fused1v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-fused1v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-fused1v-linux-x86_64.csv).
- `fused1w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-fused1w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-fused1w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-fused1w-linux-x86_64.csv).

## Run the controls

Run on each host with no other builds or measurements in progress.
The local release tasks require Bun, Cargo and Rust. On Linux, Collider
mounts Bun and the selected Rust toolchain for their offline steps.
Its pinned system tree provides Clang, CMake and Ninja. On macOS install
CMake and Ninja alongside Xcode. Select the exact name for the host. The following example
uses Linux. Set `lane=benchmark.layout.macos-arm64` on macOS.

```sh
lane=benchmark.layout.linux-x86_64
run=$(date -u +%Y%m%dT%H%M%SZ)
out=.nucleus/$lane-$run
export NUCLEUS_LAYOUT_RUN=$run
collider build "$lane" \
  --results "$out-run.json" \
  --output "${lane}:summary=$out-summary.json" \
  --output "${lane}:samples=$out-samples.csv" \
  --output "${lane}:memory=$out-memory.csv"
```

Keep all four artifacts. The run record identifies the inputs, binaries
and result digests. The samples CSV records launch, order, operation, metric and elapsed
nanoseconds, including warmup. The JSON summary gives nearest-rank p50,
p95, p99, maximum and count for each engine, fixture, operation and
metric. It also reports the median of the individual trial medians.
Use a fresh run label for each observation. A cache hit repeats the
previous observation. Wildcard builds omit the comparison.

On a hybrid CPU, bind Collider and its children to one performance core
and record the logical CPU in the run label. For example, prefix
`collider build` with `taskset --cpu-list 6` on the Linux host below.
Check for competing builds throughout the observation.

The [reference recipes](../../../collider/internal/layoutbench/reference/reference.go)
build [Taffy 0.17.0](../../../integration-tests/layout/taffy/Cargo.lock)
and the two providers at the [NitroUI 0.6.1 platform pin](../nitro-ui/nitro-ui-upstream-compatibility-plan.md#phase-1--reproduce-the-dependency-set).
Use that revision's [Lynx](https://github.com/lynx-family/lynx/tree/b7eb5a809c0526bcfdca8c629848e01475f70ad9)
and [Yoga](https://github.com/react/yoga/tree/0fd2a96ea46dd2898eeeb37583ccb5bc6cf819ae)
gitlinks. Each control runs in a separate process. Applications and SDK
products link none of them.

All cross-engine timing lanes require the [binding check](../../../collider/internal/layoutbench/reference/bindings.go).
It acquires the release, checks the lockfile, runs the upstream Clang
header generator under Bun and compiles the generated TypeScript with
the release's host `shermes`. All five files must match the release.
To compare the archives independently, select the matching role below.

```sh
bindings=layout-reference.bindings.linux-x86_64
collider build "$bindings" --output "${bindings}:tree=.nucleus/layout-bindings.tar"
shasum -a 256 .nucleus/layout-bindings.tar
```

## Workloads and timing

Cover the five operations in the [NitroUI benchmark](https://nitro-ui.com/docs/layout-engine#starlight-and-yoga-benchmarks)
and the five additional operations in the [original comparison](https://github.com/margelo/nitro-ui/pull/623).
These are native reconstructions. The published results include React,
Hermes and platform view updates on phones. The desktop controls start
with decoded edits and use the following explicit geometry.

| Fixture | Work per cycle |
| --- | --- |
| `feed32` | Mount 32 rows. Update row 17, update all 32 in one batch, then remove the feed. |
| `tree341` | Mount four levels below the root. Widen the last leaf, resize the root from 1,024 to 768 points, then remove the tree. |
| `tree` | Mount 5,461 nodes and immediately widen the last leaf. Record this first edit separately. Then repeat a clean call and two opposite width edits on the retained tree. |
| `cold` | In a fresh process, mount the same 5,461 nodes, widen the last leaf once and tear down immediately. |
| `wrap` | Mount 256 squares of side 16. Repeat a clean call, double and restore the first width, then narrow the viewport from 256 to 240 points and restore it. |
| `bar` | Move the last of 48 status items to the front. Detach it, insert it at the end and run a clean pass. Preserve identity throughout. |
| `window` | Recycle the last of 24 visible rows at the front with a new intrinsic height, then restore the original window. This measures the layout part of list reuse. |
| `words` | Change the first of 96 measured word advances, narrow the line from 320 to 224 points, restore the word and width, then run a clean pass. |
| `tracks` | Auto-place 32 rows across a max-content column and two equal fractional tracks with 8-point gaps. Change one intrinsic contribution, resize, restore and run a clean pass. |
| `siblings4`, `siblings256` | At depth one, widen and restore the first child and then the last. The first edit moves every later sibling. The last moves none. |
| `limits` | Resize three 100-point items with two 8-point gaps from 316 to 256 to 376 and back. Clamp the first to 90 or 110 and redistribute the rest between the other two. |
| `percentages` | Divide a row into halves and its first half into 25% and 75%. Resize from 320 to 448 and back. |
| `spans` | Repeat the shared track edits with a flex row spanning both fractional tracks. Verify its own children keep their local positions. |
| `shaped` | Repeat the word edits with 96 real labels. Replace “Office” with “Display settings” and back while varying the line width. |

The [feed](../../../collider/internal/layoutbench/fixture.go) has 193 nodes.
A 320-point row contains an avatar, a column of two measured labels and
a trailing accessory. Use deterministic intrinsic sizes. A subtitle
change grows one row from 48 to 64 points and shifts the next 15 rows.
The batch changes every subtitle and sets all heights to 56 points,
including the previously edited row. Repeat with shaped text when
qualifying the application.

Each tree has four children per container. The 341-node tree divides
the available width equally among sibling containers at every level.
A resize moves descendant frames. The larger tree fixes container widths
under an 8,192-point root. Widening the last leaf from one point to two
leaves every sibling in place.

The pinned NitroLayout providers expose flexbox. Taffy supports both
grid fixtures in both rounding modes. The original UI comparison had
69 combinations because `GridView` lacked spans and `FlexView` lacked
percentage bases. The live driver covers all 15 fixtures. With
both Taffy modes and the two flex providers this gives 71 combinations.
The pre-integration live lane also ran the separate tree, giving 86.

The [shared text callback](../../../integration-tests/layout/shaping/shape.cpp)
loads only for `shaped`. Use [Roboto Regular](https://github.com/google/skia/blob/8545bf8ac90e133321053bad6cce3f8c33788984/resources/fonts/Roboto-Regular.ttf)
at 16 logical points. Shape each requested label as English, Latin,
left to right with Skia's pinned HarfBuzz. Reuse the face and scratch
buffer. Charge every actual shaping call to the requesting engine.
Round the total advance once. Chromium independently measures the same
embedded font at geometric precision. Compare the eight advances before
checking line breaks. Keep multilingual paragraph breaking, fallback
and the live virtual list in application qualification.

### Geometry

Before timing, replay two cycles of each repeating fixture and check every delivered
parent-local rectangle at every step. Compare against independent integer
row, column, equal-share, grid and wrap calculations in stable identity order.
Check the empty result
on removal and the original positions on remount. Fail on missing, stale
or extra frames. Reading only solver state would hide missed callbacks.
The references use single precision and Swift uses double precision.
Use exact equality here and qualify fractional cases separately.

Linux requires a separate [Chromium replay](../../../integration-tests/layout/browser/geometry.js)
of the same traces. Its [pinned offline shell](../../../collider/internal/headless/headless.go)
uses explicit CSS defaults and reads parent-local DOM rectangles after
each operation. Compare with the same expectations used on both native
hosts. Export the verified browser frames independently of a timing run.

```sh
browser=layout-reference.chromium.linux-x86_64
collider build "$browser" --output "${browser}:geometry=.nucleus/layout-geometry.json"
```

The JSON records fractional `advances`, rounded `widths` and the
`geometry` map from fixture name to frame stream. Each step
starts with the attached node count followed by x, y, width and height
for each node. The [negative controls](../../../collider/internal/layoutbench/fixture_test.go)
change the main axis, reuse a stale intrinsic size and drop a sibling's
frame update. Require the first incorrect operation and node in each error.

### Timing boundaries

The `native` interval runs from construction or the first mutation through
frame delivery. For removal it covers releasing the entire tree and frame
storage. Input decoding, verification and file output stay outside it.
Record `construct` separately on mount. Split the next interval into
`mutation` through the last input change and `layout` through the layout
call. Keep their sum for comparisons so eager invalidation counts. The UI
driver sets its root frame during mutation. The other drivers pass viewport
constraints to the solver. A phase with no edits still pays for the clock.

| Driver | Layout | Delivery |
| --- | --- | --- |
| [Taffy](../../../integration-tests/layout/taffy/src/main.rs) | `solve` includes edits and `compute_layout_with_measure`, with 1× rounding and in a separate run without rounding | `apply` reads every frame into retained storage |
| [Starlight and Yoga](../../../integration-tests/layout/providers/main.cpp) | `solve` includes edits and `NLSolve` at 1× | `apply` calls `NLApplyLayout` and writes callback results to retained frames |
| [Retained](../../../integration-tests/layout/Benchmarks/LayoutBenchmarks/LayoutBenchmarks.swift) | `arrange` includes edits, measurement and `layoutIfNeeded()` on native views | Live view assignment is part of `arrange` |
| [RetainedSolve](#solver-comparison-inside-nucleusui) | `solve` covers edits through logical placement on native views | `apply` covers delivery and the rest of the flush. Only the independent live run ranks `native`. |

The [runner](../../../collider/internal/layoutbench/benchmark.go) rotates
and reverses order across 20 trials per configuration and fixture.
Use one fresh process per trial except for `cold`. For the feed and
small tree, warm up for six cycles and measure
24 per process, giving 480 samples per operation. For the retained trees
record one mount and removal per process. Take the large tree's first
leaf sample before warmup. Then warm up for eight cycles and measure
128 per process, giving 2,560 calls per single operation and 5,120 per paired
edit or resize. Some clean calls fall below clock resolution. Use traversal
and measurement counts to qualify clean work.

For `cold`, group 15 consecutive launches per trial, giving 300 separate
processes per configuration. No warmup precedes the first edit. Use this
trace for the cold budget and retain the first edit on `tree` as a check.
Cold refers to fresh driver state. Process startup and decoding remain
outside the clock. Divide the zero-based CSV launch number by
`LaunchesPerTrial` and take the integer part to recover each trial.

Pair adjacent trials in launch order within each engine, fixture,
operation and metric. The ten differences between trial medians give
the one-sided [repeatability allowance](../../graphics/render-benchmarking.md#acceptance-and-reporting).
`NoiseNS` is the nonnegative nearest-rank p95 of second minus first.
`NoiseFraction` uses second divided by first minus one and is null if
any first median is zero. Report the absolute value in that case.
These measure same-build variability. Collect fresh interleaved candidate
pairs for a speed claim. Treat tails from 20 first events as descriptive.

### Memory and intrinsic measurements

Run the same warmup, edits and teardown once per configuration in a
separate process with the [allocation probe](../../../integration-tests/layout/diagnostics/memory.c).
The timed processes never load it. Start the baseline after decoding the
trace and reserving sample storage. The memory CSV includes the baseline,
every update and each teardown, with these observations per step.

| Field | Interpretation |
| --- | --- |
| `allocations` | Process allocation requests including reallocations. Linux counts glibc entry points, including aligned allocations. macOS counts libmalloc allocation events. Private allocator calls can bypass the observer. |
| `measurements` | Calls for measured leaves only. Count Taffy's intrinsic closure, the provider callback or Swift intrinsic-size reads. Exclude fixed leaves. |
| `heapBytes`, `heapDeltaBytes` | Allocator usage and signed change since baseline. Linux sums `mallinfo2` arena usage and mapped bytes. macOS uses malloc zone bytes in use. |
| `peakRSSBytes` | Process resident high-water mark from `getrusage`, including startup and runtime memory. |

Compare steady-state edits, the last mounted sample and the final
post-removal delta on the same host. Allocator caches and runtime
metadata can survive teardown. Check ownership separately before
attributing any residual to a leak. Reject a missing baseline, unobserved
mount, decreasing peak or incomplete trace.

## Public module boundaries

Check the [retained SDK consumer](../../../integration-tests/sdk-consumer/Sources/RetainedLayoutConsumer/main.swift)
and [browser fixture](../../../integration-tests/wasm-app/main.swift) on Linux.
Use the [baseline procedure](../../architecture/system-architecture-qualification.md#baseline-review)
for any public change. Migrate former standalone consumers with the
[SDK instructions](../../../sdk/package/README.md).

```sh
host=linux-x86_64
collider graph NucleusApp --platform linux
collider build test.UITests.$host test.wasm-app.$host sdk.consumer.$host sdk.release-check.$host
```

Check fractional placement after a resize, a percentage edit and a clean
repeat through `import Nucleus`. The [algorithm tests](../../../frameworks/ui/Tests/UITests/LayoutAlgorithmsTests.swift)
exercise limits, positioning, intrinsic sizing, baselines and track
placement. The [solver tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
drive real views, including bounded stretch probes, grid remeasurement,
overflow, invalidation and partial eviction. Compare changes against
fresh views in the [seeded replay](../../../frameworks/ui/Tests/UITests/LayoutReplayTests.swift).
Keep arranged and manual ownership, reentrant measurement, lifetime
and delivery checks in [UI tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift).

### Measurement reuse

Run the non-timed [replay](../../../collider/internal/layoutbench/replay.go)
on each host with the same `host` setting. It supplies the 96 labels,
edits and pinned HarfBuzz callback from `shaped`. Keep this probe
independent of flex line breaking. The row passes unconstrained inline
space to labels. A separate paragraph measures under the actual width.

```sh
collider build layout.replay.$host --output layout.replay.$host:record=.nucleus/labels.csv
```

Both hosts returned these counts. Each query made one shaping call.
The paragraph changed from 16 to 32 logical points high and back.

| Step | Width | Label queries | Label shapes | Paragraph queries | Paragraph shapes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mount | 320 | 96 | 96 | 1 | 1 |
| Replace Office | 320 | 1 | 1 | 0 | 0 |
| Narrow | 224 | 0 | 0 | 1 | 1 |
| Restore Office | 224 | 1 | 1 | 0 | 0 |
| Widen | 320 | 0 | 0 | 1 | 1 |
| Clean | 320 | 0 | 0 | 0 | 0 |

## Standalone Swift comparison

The compact and owned drivers are historical controls. Their `solve`
interval included edits and layout. Their `apply` interval copied changed
results into fixture storage. The separate-tree driver synchronized a
second tree with live views and mapped results back. Each standalone lane
ran its own references. Only compare drivers against their own controls.
Keep the method below for live `native` observations.

Report pooled counts, p50, p95, p99 and maximum. Within each lane subtract the reference trial median from the
corresponding Swift trial median. Report the median difference and the
2.5th and 97.5th percentiles of 5,000 bootstrap medians (PCG seeds 17 and
96). Resample the 20 matched trials. Keep repeated edits within a trial
together, including the groups of 15 launches for `cold`.

Classify a difference only if the whole interval clears the largest of
5%, both same-build allowances and the [frozen allowance](#swift-solver-targets)
where available. Apply that fraction to the reference median of medians
and include the absolute allowance when a ratio is undefined. Otherwise
report an unresolved comparison. Mark a single sample per trial diagnostic.

### Phase 3 results

Both hosts matched all 15 traces. The changed records had the same SHA-256
digest, `28776662a326ca910d53ec74cbb8a92b44ecdfc140b9c64566921194ebc59a65`.
Each lane produced 3,052,340 timing samples including warmup and 30,643
memory observations. Both desktops ran normal applications with no
competing build observed. The tables link to all 880 comparisons per host.

| Host and report | Conditions | Run label | Compact / owned key prefixes |
| --- | --- | --- | --- |
| [Linux](../../../integration-tests/layout/Reference/aufbau-linux-x86_64.csv) | Core i9-13900KF, CPU 6, Swift 6.4.3, Clang 21, Rust 1.94.0 | `p3-core6-final-1` | `4b7fe2874e5a` / `9be438a9f3cf` |
| [macOS](../../../integration-tests/layout/Reference/aufbau-macos-arm64.csv) | M2 Ultra, default scheduler, Xcode 27.3, Rust 1.100.1 | `p3-studio-final-1` | `82025736bfc3` / `d6f6875b8c2e` |

Both Swift drivers missed the logical solver targets. Counts below are
**slower / unresolved / faster** for `solve` and for `native` on removal.
Omit 25 diagnostic operations for Taffy and 21 for each flex-only provider.
The two unresolved Linux results against unrounded Taffy were shaped text
resize and cold removal.

| Host | Swift driver | Taffy unrounded | Taffy 1× | Starlight 1× | Yoga 1× |
| --- | --- | ---: | ---: | ---: | ---: |
| Linux | Compact | 40 / 2 / 0 | 30 / 3 / 9 | 30 / 0 / 6 | 32 / 0 / 4 |
| Linux | Owned | 42 / 0 / 0 | 33 / 0 / 9 | 34 / 0 / 2 | 34 / 0 / 2 |
| macOS | Compact | 42 / 0 / 0 | 33 / 0 / 9 | 31 / 0 / 5 | 31 / 1 / 4 |
| macOS | Owned | 42 / 0 / 0 | 33 / 1 / 8 | 31 / 2 / 3 | 34 / 0 / 2 |

Selected pooled `solve` p50 times in microseconds, **Linux / macOS**.
The unrounded Taffy column uses the compact lane's reference.

| Operation | Compact | Owned | Taffy unrounded |
| --- | ---: | ---: | ---: |
| One feed row | 23.49 / 34.62 | 38.05 / 51.33 | 4.71 / 4.71 |
| 5,461 cold mount | 6,034.38 / 8,330.04 | 11,095.13 / 15,612.96 | 1,243.93 / 1,238.33 |
| 5,461 warm leaf | 19.40 / 27.29 | 29.87 / 40.92 | 4.32 / 4.58 |
| 5,461 clean | 0.22 / 0.21 | 0.36 / 0.50 | 0.07 / 0.08 |
| Last of 4 | 4.12 / 5.92 | 6.83 / 9.75 | 0.71 / 0.62 |
| First of 256 | 128.62 / 189.54 | 210.32 / 298.83 | 17.72 / 20.75 |
| Last of 256 | 120.68 / 175.08 | 170.05 / 227.08 | 17.75 / 20.71 |
| Shared track | 124.51 / 177.00 | 219.50 / 316.08 | 31.19 / 29.83 |
| Grid resize | 110.37 / 156.42 | 184.31 / 260.67 | 30.02 / 28.71 |
| Shaped reflow | 51.12 / 74.08 | 81.72 / 112.88 | 50.02 / 51.04 |

On the clean 5,461-node tree, including delivery changed the comparison.
The compact driver took 0.23 / 0.25 µs and the unrounded Taffy driver
took 5.42 / 9.25 µs because it read every frame. On a warm leaf edit
the compact driver still took 19.52 / 27.42 µs through delivery against
9.80 / 13.71 µs for Taffy. A clean pass cannot predict the cost of a dirty path.

Memory on the final warm leaf edit and following removal, **Linux / macOS**.

| Driver | Allocation requests on edit | Mounted heap (MiB) | After removal (bytes) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Compact | 93 / 117 | 7.70 / 7.71 | 19,312 / 16,752 | 25.93 / 13.17 |
| Owned | 165 / 189 | 11.26 / 11.22 | 22,000 / 18,928 | 32.13 / 24.91 |

The original fixture host isolated traversal from measurement and delivery.

- Changing either end of a 256-item row required 768 child reads, 515
  style reads and one leaf measurement. The first edit changed 256 frames
  and the last changed one. A clean repeat read no children. The compact
  benchmark recorded 538 / 793 allocation requests for a first edit and
  275 / 531 for a last edit.
- Resizing a width-sensitive 32-row grid took 384 child reads. The 64
  fractional cells measured once each. The root and 95 cells changed.
  In the timed `tracks` case those cells are empty. The compact driver
  made zero intrinsic calls on resize and still allocated 545 / 736 times.
- Both drivers measured one label on a text change and none on shaped
  reflow. Investigate line formation and placement separately from shaping.

Inspect host access, state copies and scratch allocations first. Optimized
Linux placement and line formation both contain memory copies. Attribute
their cost with a profile before changing the public boundary. Revisit
[vectorization](native-layout-plan.md#cpu-and-gpu-experiments) when a
contiguous arithmetic loop accounts for a measured share of the update.

## Retained integration

Run the [view replay](../../../integration-tests/layout/Benchmarks/ViewBenchmarkSupport/ViewRun.swift)
with the [control command](#run-the-controls). Keep that run label in
the environment. Reuse the live samples for the [paired report](../../../collider/internal/layoutreport/report.go).
Only the analysis should rerun after a report change.

```sh
host=linux-x86_64
check=layout.diagnose.$host
collider build "$check" --output "$check:record=$out-changes.txt" \
  --output "$check:replay=$out-events.txt" --output "$check:work=$out-work.csv" \
  --output "$check:types=$out-types.csv"
collider build layout.retained.$host \
  --output "layout.retained.$host:comparisons=$out-comparisons.csv" \
  --output "layout.retained.$host:scorecard=$out-scorecard.csv"
collider plan layout.retained.$host --results "$out-plan.json"
```

Check the [record digest](#phase-4-measurements) and compare the
callback trace with the preceding version. Compare the `native` interval
including construction on mount and release on removal. Apply the
[paired rules](#standalone-swift-comparison) to each reference. Compare
the original live targets separately as historical observations.

Replay every operation against a fresh solve. Diff the previous and
current results to verify the exact changed set. In diagnostic passes
count child visits, measurements, cache hits, frame writes, allocations
and retained bytes. Check these cases explicitly.

- A clean root returns without enumerating children or measuring leaves.
- A single independent edit in 5,461 views skips clean branches and
  writes only the changed leaf. Separate first and warmed edits.
- A row height change, wrapping, a shared grid track and a reparent
  update every dependent result. Unchanged descendants retain valid
  local frames when only an ancestor moves.
- Teardown releases host references, measurements and cache storage.

Inspect the actual optimized NucleusUI code for allocation, state access
and callback costs. Record binary sizes and changed build keys. Report
neutral results and regressions alongside any improvements.

### Phase 4 measurements

All four Swift paths passed the common oracle on 15 fixtures. The
standalone and live change records on both hosts had SHA-256
`28776662a326ca910d53ec74cbb8a92b44ecdfc140b9c64566921194ebc59a65`.
The [view tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
also count actual deliveries and measurements on the independent tree.
The first and warmed edits each place only the changed leaf. The
instrumented core host read 514 children and 260 styles for either end
of a row of 256, down from 768 and 515. Only one leaf measured. The
first edit changed 256 frames and the last changed one. The shared
track resize still read 384 children and measured 64 cells.

Both hosts used release builds at the original source pins, with desktop
applications open. Linux used Swift 6.4.3 on logical CPU 6 of the Core
i9-13900KF. macOS used Xcode 27.3 on the M2 Ultra with default scheduling.
Discard observations that overlap another build. The final runs had no
observed competing builds. All three executed keys on each host matched
the subsequent cached plan. Both report digests matched the saved CSVs.

| Host and label | Compact key | Owned key | Live key | Reports |
| --- | --- | --- | --- | --- |
| Linux `p4-core6-c` | `3026d89286d2` | `86934dfde8f1` | `b6d0bb7e3ddb` | [Standalone](../../../integration-tests/layout/Reference/aufbau-phase4-linux-x86_64.csv), [live](../../../integration-tests/layout/Reference/retained-linux-x86_64.csv) |
| macOS `p4-studio-a` | `a54f91963605` | `1a8de79a92e7` | `440bca435656` | [Standalone](../../../integration-tests/layout/Reference/aufbau-phase4-macos-arm64.csv), [live](../../../integration-tests/layout/Reference/retained-macos-arm64.csv) |

Each standalone report contains 880 comparisons. Each live report contains
315. Counts below give **slower / unresolved / faster**, excluding one-shot
diagnostics. Standalone uses `solve` and `native` for removal. Live uses
`native` throughout. Only Separate and Retained assign the same live views.

| Host | Candidate | Separate | Unrounded Taffy | Rounded Taffy | Starlight | Yoga |
| --- | --- | --- | --- | --- | --- | --- |
| Linux | Compact | — | 39 / 2 / 1 | 30 / 2 / 10 | 30 / 0 / 6 | 32 / 0 / 4 |
| Linux | Owned | — | 42 / 0 / 0 | 33 / 0 / 9 | 33 / 1 / 2 | 34 / 0 / 2 |
| Linux | Retained | 1 / 5 / 36 | 40 / 0 / 2 | 33 / 0 / 9 | 34 / 0 / 2 | 34 / 0 / 2 |
| macOS | Compact | — | 41 / 1 / 0 | 32 / 1 / 9 | 31 / 0 / 5 | 31 / 1 / 4 |
| macOS | Owned | — | 42 / 0 / 0 | 33 / 0 / 9 | 32 / 1 / 3 | 34 / 0 / 2 |
| macOS | Retained | 2 / 4 / 36 | 38 / 2 / 2 | 33 / 0 / 9 | 34 / 0 / 2 | 34 / 0 / 2 |

Compact warm leaf solves fell from 19.40 / 27.29 µs in Phase 3 to
4.46 / 6.29 µs (Linux / macOS). Owned solves fell from 29.87 / 40.92 µs
to 8.43 / 11.38 µs. Unrounded Taffy took 4.33 / 4.58 µs in the compact
lane. Including delivery, compact took 4.58 / 6.46 µs against Taffy's
9.87 / 13.71 µs. The compact driver requested 30 / 31 allocations for
the warm edit and 17 / 18 for the last of 256 siblings.

Live p50 in microseconds, **Linux / macOS**. The original column gives
the frozen Swift UI measurements. Compare p99 in the linked reports
with the [targets](#swift-solver-targets).

| Operation | Retained | Separate | Original |
| --- | ---: | ---: | ---: |
| One feed row | 42.11 / 51.88 | 48.56 / 60.21 | 85.33 / 133.29 |
| All feed rows | 418.09 / 508.29 | 490.98 / 622.42 | 332.74 / 456.92 |
| 341 resize | 420.66 / 508.17 | 449.36 / 540.62 | 623.63 / 918.58 |
| 5,461 first leaf | 32.49 / 25.42 | 34.15 / 31.04 | 7.41 / 8.25 |
| 5,461 warm leaf | 11.14 / 13.83 | 13.04 / 16.58 | 5.90 / 7.46 |
| 5,461 clean | 0.19 / 0.25 | 0.26 / 0.38 | 1.09 / 1.33 |
| Bar insertion | 33.12 / 40.12 | 31.02 / 36.83 | 21.00 / 34.42 |
| Last of 256 | 156.13 / 188.21 | 147.49 / 173.62 | 101.30 / 161.88 |
| Grid resize | 245.34 / 326.96 | 257.31 / 331.17 | 109.52 / 132.79 |
| Shaped reflow | 98.82 / 126.50 | 119.29 / 161.00 | 107.89 / 136.96 |

On warm leaf edits the paired median difference favored direct
storage by 1.916 µs on Linux (95% interval 1.831–1.949) and 2.708 µs on
macOS (2.667–2.751). Heap figures below use the last edit and the following
removal. Both drivers released the root. Residual bytes include runtime
and allocator state.

| Driver | Allocation requests | Mounted heap (MiB) | After removal (bytes) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Retained | 32 / 33 | 18.55 / 18.72 | 162,480 / 167,536 | 41.87 / 28.61 |
| Separate | 66 / 67 | 28.54 / 28.60 | 165,440 / 184,112 | 51.43 / 46.91 |

**Cost gate open.** Direct storage met both historical p50 and p99 on
7 of 38 comparable operations per host. Warm leaf p99 was 12.79 / 17.88 µs
against 6.15 / 7.75 µs. Isolate the remaining 9.34 / 11.75 µs median
layout interval from the 1.79 / 2.08 µs mutation interval. Investigate
bar insertion on both hosts and the final sibling on macOS first. Both
lost to Separate during layout despite cheaper mutations. Linux's
last-sibling result was unresolved. Profile shared track sizing and
placement separately. Even the compact grid resize still used 417 / 608
allocation requests without intrinsic calls.

The original Linux release UI library imported the generic core measure, layout
and invalidate functions. The core library occupied 821,008 / 336,896
bytes and the UI library 10,432,512 / 5,190,432 bytes on disk. The
direct driver linked the core alone. Separate also linked the owned tree.

### Linux solver profile

Collect user-space call stacks on a separate run label. Use the
performance core's event on this hybrid host. Keep profiler output out
of the latency reports.

```sh
NUCLEUS_LAYOUT_RUN=p4-core6-profile perf record --clockid mono \
  --all-user --user-callchains -e cpu_core/cycles/u -c 1400000 \
  --call-graph fp -o .nucleus/p4-core6-profile.perf.data -- \
  taskset --cpu-list 6 collider build benchmark.layout.linux-x86_64 \
  --results .nucleus/p4-core6-profile-run.json
```

Run `20261217T011823.656Z-3086135167` used the same binary and fixture
digests as the Linux live run. Match each driver's exec records from
`perf script --show-task-events --no-inline` in order to its 610 Collider
actions. Check that one monotonic clock offset places every launch
inside the corresponding action. Use only measurement launches and
stacks containing `NucleusUI.LayoutSolver.layout` (formerly `AufbauCore.LayoutSolver.layout`). Count each sample
once by its innermost symbol. The reference column includes Swift retain,
release, weak loads and reference count slow paths.

| Direct view fixture | Solver samples | Reference management | `memmove` |
| --- | ---: | ---: | ---: |
| Feed | 1,162 | 28.4% | 15.4% |
| Bar | 960 | 30.1% | 17.3% |
| Shared tracks | 6,916 | 30.0% | 13.1% |
| 256 siblings | 6,352 | 29.5% | 19.2% |
| Wrapping | 6,606 | 30.4% | 18.0% |

The bar had 107 reference-management samples below child access. Shared
tracks had 574. Sizing appeared in 5,123 shared-track solver samples.
The stacks cover all operations in each fixture, including warmup. They
cannot attribute costs to a particular insertion or predict the speedup
from eliminating a copy. The [state access probes](#scoped-state-access)
compare alternate ways to update cached results.

### Fixed lines and owned storage

The retired compact driver measured traversal separately from delivery. On the 256-item row, editing
the first child took 258 child reads and four style reads. The last took
three and four. Both edits measured one leaf. The first changed 256 frames
and the last changed one. Compare each edit with a fresh solve when varying
fractional gaps, baselines, exclusion, overflow and flex factors. A column
edit that moves a later baseline must update the parent.

The retired owned tree tests checked order snapshots and stale handles after partial removal, slot reuse
and complete teardown. Both hosts reproduced the Phase 4 change digest
for all 15 fixtures across both standalone and both live drivers. Both
SDK interface and ABI records matched their checked-in baselines.

An exploratory macOS run using unretained view identities produced the
same digest. Across 42 repeated live operations the median ratio of
p50 to the earlier direct run was 1.046. These runs were unpaired.
They supplied no evidence to justify unchecked view lifetimes.

The optimized runs used the [Phase 4 conditions](#phase-4-measurements).
The Linux desktop and browser remained active. Two interrupted
measurements overlapped desktop tests and were discarded. No competing builds
were observed during the six completed measurements. Each executed key
matched the subsequent cached plan. Each report digest matched its CSV.

| Host and label | Compact key | Owned key | Live key | Reports |
| --- | --- | --- | --- | --- |
| Linux `p4-core6-opt2` | `a99b0514cbbc` | `1b40cb386df2` | `aa86d9fcdaab` | [Standalone](../../../integration-tests/layout/Reference/aufbau-optimized-linux-x86_64.csv), [live](../../../integration-tests/layout/Reference/retained-optimized-linux-x86_64.csv) |
| macOS `p4-studio-opt` | `aa96beacdcbb` | `c6518ef68afa` | `026ed36e010a` | [Standalone](../../../integration-tests/layout/Reference/aufbau-optimized-macos-arm64.csv), [live](../../../integration-tests/layout/Reference/retained-optimized-macos-arm64.csv) |

Paired comparisons use **slower / unresolved / faster** in the same
order and metrics as [Phase 4](#phase-4-measurements). Each host has
880 standalone and 315 live comparisons including diagnostics.

| Host | Candidate | Separate | Unrounded Taffy | Rounded Taffy | Starlight | Yoga |
| --- | --- | --- | --- | --- | --- | --- |
| Linux | Compact | — | 38 / 1 / 3 | 27 / 2 / 13 | 27 / 0 / 9 | 29 / 0 / 7 |
| Linux | Owned | — | 39 / 0 / 3 | 29 / 1 / 12 | 29 / 1 / 6 | 31 / 0 / 5 |
| Linux | Retained | 7 / 13 / 22 | 37 / 1 / 4 | 32 / 0 / 10 | 33 / 0 / 3 | 33 / 0 / 3 |
| macOS | Compact | — | 39 / 0 / 3 | 31 / 0 / 11 | 28 / 2 / 6 | 29 / 1 / 6 |
| macOS | Owned | — | 40 / 0 / 2 | 32 / 1 / 9 | 32 / 0 / 4 | 33 / 0 / 3 |
| macOS | Retained | 8 / 8 / 26 | 36 / 2 / 4 | 32 / 0 / 10 | 33 / 0 / 3 | 33 / 0 / 3 |

Both standalone paths beat unrounded Taffy on the warm 5,461-node
edit and the last of 256 siblings on both hosts. The compact warm edit
took 2.13 / 3.54 µs against 4.30 / 4.58 µs for Taffy. The owned path
took 2.78 / 4.29 µs. The two Swift paths made 25 and 26 allocation
requests respectively on each host. Most workloads still favored Taffy.

Live p50 in microseconds, **Linux / macOS**. Earlier and current builds
were measured separately. Only the current engines ran in matched pairs.

| Operation | Earlier Retained | Retained | Separate |
| --- | ---: | ---: | ---: |
| One feed row | 42.11 / 51.88 | 26.23 / 33.46 | 29.08 / 37.83 |
| All feed rows | 418.09 / 508.29 | 406.12 / 496.08 | 398.69 / 508.71 |
| 5,461 first leaf | 32.49 / 25.42 | 25.97 / 21.00 | 22.60 / 20.21 |
| 5,461 warm leaf | 11.14 / 13.83 | 8.15 / 10.17 | 7.35 / 9.50 |
| Bar insertion | 33.12 / 40.12 | 30.40 / 38.00 | 22.69 / 28.75 |
| First of 256 | 267.86 / 341.71 | 172.20 / 227.75 | 194.97 / 285.08 |
| Last of 256 | 156.13 / 188.21 | 15.86 / 19.58 | 16.22 / 20.33 |
| Grid resize | 245.34 / 326.96 | 244.37 / 322.21 | 213.40 / 280.04 |

The faster owned tree also improved Separate. On warm leaf edits
Retained trailed it by 0.799 µs on Linux (95% interval 0.765–0.838) and
0.666 µs on macOS (0.625–0.708). Direct mutation took 1.61 / 1.83 µs
versus 1.62 / 2.00 µs. Layout including delivery took 6.53 / 8.33 µs
versus 5.73 / 7.50 µs. These intervals include manual layout hooks.
The direct path used 18.63 / 18.72 MiB mounted versus 28.83 / 31.15 MiB
for Separate. Both released the root.

Check clean calls and teardown independently of edits. The owned clean
solve rose from 287 / 417 ns to 349 / 458 ns. Cold removal on macOS
rose from 335.50 to 379.33 µs. On Linux it fell from 513.07 to 401.96 µs.
The measurements across revisions do not establish paired differences.

**Cost gate open.** Both hosts met the original p50 and p99 for 9 of 38
live operations. The two additions were shaped text edits and the last
of 256 siblings. Warm leaf p99 remained 9.16 / 13.08 µs against
6.15 / 7.75 µs. Retain the [original budgets](#swift-solver-targets).

### Leaf placement and line reflow

The [core tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
compare wrapping rows and columns with a fresh solve after every edit.
Changing only the available line length for independent items reads at
most two styles and performs no measurements. Editing one intrinsic size
measures one child. Changing the environment measures all five. Check
fractional gaps, both baselines, a cross-axis change, percentage limits
and a change in direction. The shared grid resize reads at most 98 styles
for 96 children and measures the same 64 cells.

The [grid cases](../../../frameworks/ui/Tests/UITests/LayoutAlgorithmsTests.swift)
check automatic placement, including a column span wrapping to the next
row. A row span or explicit start requires occupancy tracking. Removing
that item restores automatic placement. A box with only absolute children
still publishes those children and their overflow. Changing a measured
leaf's padding or border must update its insets and baselines.

All four drivers reproduced the [Phase 4](#phase-4-measurements) change
digest on both hosts. The SDK API and ABI matched their baselines. Both
hosts used the same toolchains and scheduling as the previous comparison.
Discarded one Linux attempt that overlapped a desktop test. No competing
builds were observed during the six completed measurements. Their keys
matched the cached plans and all four CSV digests matched the reports.

| Host and label | Compact key | Owned key | Live key | Reports |
| --- | --- | --- | --- | --- |
| Linux `p4-core6-flow` | `8ee46ab80cf6` | `96962bb07e26` | `3c23247b6ac0` | [Standalone](../../../integration-tests/layout/Reference/aufbau-reflow-linux-x86_64.csv), [live](../../../integration-tests/layout/Reference/retained-reflow-linux-x86_64.csv) |
| macOS `p4-studio-flow` | `05defcec8e02` | `966b62bc4ace` | `296fc4f873e4` | [Standalone](../../../integration-tests/layout/Reference/aufbau-reflow-macos-arm64.csv), [live](../../../integration-tests/layout/Reference/retained-reflow-macos-arm64.csv) |

Paired counts are **slower / unresolved / faster** using the same metrics
and exclusions as [Phase 4](#phase-4-measurements).

| Host | Candidate | Separate | Unrounded Taffy | Rounded Taffy | Starlight | Yoga |
| --- | --- | --- | --- | --- | --- | --- |
| Linux | Compact | — | 37 / 2 / 3 | 23 / 4 / 15 | 21 / 0 / 15 | 23 / 1 / 12 |
| Linux | Owned | — | 39 / 0 / 3 | 29 / 2 / 11 | 23 / 7 / 6 | 25 / 1 / 10 |
| Linux | Retained | 8 / 17 / 17 | 38 / 1 / 3 | 32 / 0 / 10 | 33 / 0 / 3 | 33 / 0 / 3 |
| macOS | Compact | — | 39 / 0 / 3 | 31 / 0 / 11 | 25 / 5 / 6 | 23 / 0 / 13 |
| macOS | Owned | — | 39 / 0 / 3 | 31 / 0 / 11 | 31 / 1 / 4 | 29 / 2 / 5 |
| macOS | Retained | 8 / 13 / 21 | 36 / 2 / 4 | 32 / 0 / 10 | 33 / 0 / 3 | 33 / 0 / 3 |

Of 36 operations shared by all engines, Compact beat both Taffy modes,
Starlight and Yoga on warm leaf edits and final sibling edits on both
hosts. It also beat all four controls on shaped reflow on Linux. Compare
the same operation and metric across all references before counting a win.

Retained p50 in microseconds, **Linux / macOS**. The earlier measurements
come from [fixed lines and owned storage](#fixed-lines-and-owned-storage).
Treat differences across revisions as unpaired observations.

| Operation | Earlier | Reflow |
| --- | ---: | ---: |
| Wrap resize | 234.57 / 307.62 | 171.55 / 220.58 |
| Shaped reflow | 92.36 / 120.92 | 67.41 / 86.62 |
| Grid resize | 244.37 / 322.21 | 241.91 / 300.75 |
| Spanning grid resize | 284.55 / 372.58 | 314.21 / 388.71 |
| First of 256 | 172.20 / 227.75 | 191.05 / 245.67 |
| Warm leaf | 8.15 / 10.17 | 9.53 / 11.12 |

Compact wrap resize fell from 86.57 / 126.79 to 30.20 / 39.46 µs.
Compact grid resize requested 17 / 16 allocations, down from 417 / 608.
Fewer allocations did not always improve latency. Retained warm edits
requested 10 allocations per host, down from 27. Their p99 rose from
9.16 / 13.08 to 11.84 / 13.71 µs.

**Cost gate open.** Retained met both original targets on 7 of 38 Linux
operations and 12 of 38 macOS operations. Both Linux window recycling
operations still met p50 but missed p99. Mac gained cold mount, word
resize and word edits. Isolate host state reads and writes from reflow
before attributing the regressions to a specific change.

### Scoped state access

The solver borrows one node's state at a time. It returns the index and
proposal for a pending edit without retaining a copy of the parent's
child array. A fixed line can then update its plan in place. A translated
sibling needs one access to compare, move and publish. The fanout tests
check each sibling for 4, 32 and 256 children. They also require a single
root access on a clean pass. Copied hosts preserve independent intrinsic
measurements, bounded measurements and published results.

In the 256-child test, changing the first item read 258 child identities
and delivered 256 frames. Changing the last read three and delivered
one. Both edits read two styles and measured one leaf. The shared grid
still read 384 child identities and measured 64 cells.

Two compact host probes ruled out simpler changes. Using the mutable
subscript for writes raised allocation requests on the first of 256
siblings from 13 / 12 to 271 / 270 (Linux / macOS). Grouping placement
under that subscript still required 272 / 271. Boxing the intrinsic cache
separately reduced mounted memory on macOS but wrap resize rose from
39.46 to 44.21 µs. Keep both caches inline. [View state access](../../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
ends before measuring or fetching another view.

Check the first edit in a fresh process separately. The compact host
returned the prior key, result, metrics and reuse policy as a tuple in
the `access` trial. Replacing only that tuple with a named Swift struct
in `borrow` reduced first-edit allocation requests from 14 / 12 to 9 / 7.
Median solve time fell from 13.14 / 13.08 to 10.37 / 9.54 µs. The
previous revision took 10.86 / 9.38 µs. These are separate runs.

The [common trace](../../../integration-tests/layout/Benchmarks/ViewBenchmarkSupport/Trace.swift)
sets explicit styles. It uses start alignment even for live views.
Qualify [default view columns](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
separately with stretch and shrink enabled. The
[core tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
observed 2, 8 and 64 leaf measurements through one, three and six
stretched columns before the solver offered the known cross size
immediately. Each depth now needs one measurement per width. The live
six-level case went from 64 measurements on mount and 64 more on a
sibling edit to one on mount and none on the edit. A deferred flex basis
also keeps the single-proposal path after shrink when the cross size is
known. The incremental test checks its results against a fresh solve.

With wrapping enabled, the line still needs a preliminary measurement.
One, four and eight nested rows measured the leaf 2, 16 and 256 times.
Retaining two exact bounded proposals when the set of definite axes
changes reduced those counts to 2, 2 and 2, including after intrinsic
invalidation. The alternate entry is immutable and allocated on demand.
The existing intrinsic contribution remains independent.

Two stretched grid cells spanning fixed, percentage and fractional
tracks each needed three measurements. With definite space they now
need one each. A fully explicit grid skips occupancy tracking. In a
256-child fixed column, a width edit that introduces overflow touches
only the column and edited child. The test verifies a subsequent overflow
removal against fresh placement.

All four drivers on both hosts reproduced the 153-line change record
for the [Phase 4 fixtures](#phase-4-measurements). The shaped replay
digest also matched. Native integration, the browser suites and the
[SDK checks](../../architecture/system-architecture-qualification.md#baseline-review)
passed after updating the custom host requirement.

The final release runs used the [Phase 4 conditions](#phase-4-measurements).
Discard observations overlapping builds or tests in another checkout.
No competing builds were observed during the six runs below. The keys
matched the cached plans and the CSV digests matched the report outputs.

| Host and label | Compact key | Owned key | Live key | Reports |
| --- | --- | --- | --- | --- |
| Linux `p4-core6-bounded` | `6a7ffa78f043` | `c42b56408db1` | `5e3f3e4f72f5` | [Standalone](../../../integration-tests/layout/Reference/aufbau-access-linux-x86_64.csv), [live](../../../integration-tests/layout/Reference/retained-access-linux-x86_64.csv) |
| macOS `p4-studio-bounded` | `b7f2027d2047` | `2ab5f2fd0752` | `91902f5d73b1` | [Standalone](../../../integration-tests/layout/Reference/aufbau-access-macos-arm64.csv), [live](../../../integration-tests/layout/Reference/retained-access-macos-arm64.csv) |

Paired counts are **slower / unresolved / faster**. Each host has 880
standalone and 315 live comparisons including diagnostics. Exclude
diagnostics and use solve time for standalone, native time for removal
and native time throughout for live views.

| Host | Candidate | Separate | Unrounded Taffy | Rounded Taffy | Starlight | Yoga |
| --- | --- | --- | --- | --- | --- | --- |
| Linux | Compact | — | 33 / 5 / 4 | 22 / 2 / 18 | 20 / 1 / 15 | 22 / 0 / 14 |
| Linux | Owned | — | 38 / 0 / 4 | 28 / 1 / 13 | 23 / 1 / 12 | 24 / 0 / 12 |
| Linux | Retained | 5 / 11 / 26 | 38 / 0 / 4 | 31 / 0 / 11 | 32 / 0 / 4 | 32 / 0 / 4 |
| macOS | Compact | — | 36 / 2 / 4 | 27 / 2 / 13 | 21 / 0 / 15 | 21 / 2 / 13 |
| macOS | Owned | — | 38 / 1 / 3 | 30 / 0 / 12 | 30 / 1 / 5 | 26 / 2 / 8 |
| macOS | Retained | 5 / 11 / 26 | 37 / 1 / 4 | 32 / 0 / 10 | 32 / 0 / 4 | 32 / 1 / 3 |

Compact beat all four controls on **4 of 36** shared operations per
host. Those wins were shaped resize, the last of 256 siblings and the
leaf edits in both warm trees. Owned won the same four on Linux and
only the large warm edit and final sibling on macOS. Six further grid
operations support only the Taffy controls. Neither Swift path won
those. Only Separate and Retained include delivery to live views.

For each of the other 32 shared operations divide compact p50 by the
lowest control p50. The median ratio was 3.26 on Linux and 3.98 on
macOS. On 20 / 21 operations the ratio reached at least 2. Ratios
describe the distance to parity. A win requires all paired intervals
to clear their thresholds. Linux wrap resize took 23.20 µs against
23.23 µs for unrounded Taffy. The paired comparison was unresolved.

Compact p50 in microseconds, **Linux / macOS**. The [previous revision](#leaf-placement-and-line-reflow)
ran separately. The current Taffy column uses the unrounded engine.

| Operation | Earlier | Current | Taffy |
| --- | ---: | ---: | ---: |
| Warm leaf | 2.63 / 3.50 | 1.73 / 2.63 | 4.30 / 4.58 |
| Last of 256 | 2.20 / 3.42 | 1.17 / 1.54 | 17.61 / 21.21 |
| Grid resize | 88.50 / 112.21 | 64.01 / 77.46 | 29.98 / 28.79 |
| Spanning grid resize | 181.42 / 227.83 | 96.03 / 127.71 | 37.20 / 33.58 |
| Percentage resize | 4.96 / 6.25 | 4.25 / 5.46 | 0.74 / 0.71 |

Spanning resize requested 150 / 149 allocations, down from 280 / 277.
The compact warm tree held about 44 / 48 KiB more heap. Compact removal
of the 341-node tree rose from 4.39 / 5.58 to 10.36 / 6.04 µs. Owned
clean solves took 329 / 458 ns versus 341 / 417 ns previously.

Live warm leaf p50 fell from 9.53 / 11.12 to 7.64 / 9.29 µs. Spanning
resize fell from 314.21 / 388.71 to 179.26 / 224.83 µs. Both still lost
to Separate on both hosts, as did grid resize and bar insertion. First
leaf edits after mount rose from 26.22 / 21.50 to 33.65 / 23.13 µs.
Retained held 18.63 / 18.70 MiB against Separate's 28.90 / 31.14 MiB.
Recheck teardown and the first edit separately from warm throughput.

**Cost gate open.** Retained met both original targets for 8 of 38 Linux
and 16 of 38 macOS operations. Linux recycling met p50 in both directions.
Its p99 reached 44.23 / 44.28 µs for back / front against 36.87 / 39.42 µs.

### Live view workloads

Use these local release tasks to attribute work in the retained host.
Keep the 15 cross-engine controls and their win counts fixed. The
[additional 20 workloads](../../../collider/internal/layoutbench/workloads.go)
use the [native constructors](../../../integration-tests/layout/Benchmarks/LayoutWorkloads/Workloads.swift)
and preserve default shrink and stretch except where the trace specifies
independent wrapping. Their timings include the
cost of the live hierarchy. They carry no competitor ranking.

Use the [control conditions](#run-the-controls), including CPU affinity
on a hybrid host. Select `macos-arm64` on macOS. Select just the
`layout.diagnose` task for a replay without the release trials.

```sh
host=linux-x86_64
export NUCLEUS_LAYOUT_RUN=$(date -u +%Y%m%dT%H%M%SZ)
check=layout.diagnose.$host
lane=benchmark.layout-workloads.$host
out=.nucleus/$lane-$NUCLEUS_LAYOUT_RUN
collider build "$lane" --results "$out-run.json" \
  --output "${check}:work=$out-work.csv" \
  --output "${check}:types=$out-types.csv" \
  --output "${check}:replay=$out-replay.txt" \
  --output "${check}:record=$out-changes.txt" \
  --output "${lane}:summary=$out-summary.json" \
  --output "${lane}:samples=$out-samples.csv" \
  --output "${lane}:memory=$out-memory.csv"
```

The [replay](../../../collider/internal/layoutbench/diagnostics.go)
checks the ordinary release driver against separate builds for counters
and phase clocks. Common controls use the existing frame oracle. The
new traces rebuild a fresh tree after each edit and compare full
results, actual frames and delivered identities. Queries check the
returned size and preservation of every published result. Removal must
release the mounted root. Compare the two hosts' work counts excluding
times and platform-dependent buffer capacities.

| Input | What to check |
| --- | --- |
| Default columns at depths 4, 16 and 64 | A sibling edit measures only that sibling. Separate an idle flush from a scheduled clean root. |
| Wrapped stretch and definite grids at depths 4 and 16 | Count preliminary and final leaf calls, alternate entries and work after an intrinsic edit. |
| Deferred shrink and content-sized grid rows | Change a definite basis or a width-sensitive paragraph, then change the viewport. |
| Inbox | Mix a toolbar style edit, two synthetic text edits, resize and reorder across 101 live views. Compare a new size query with its immediate repeat. |
| Wrap, three flex limits and nested percentages | Narrow through 96 even widths and widen through 96 odd widths. Every offer is new since mount. |
| Independent wrapping | Give 256 items zero shrink and start alignment. Change item 129 to edit one line, shift later lines together, spill into subsequent lines and restore. |
| Successive flex freezes | Alternate one relaxed cap with a geometric series of binding caps for 16, 64 and 256 items. Verify the resulting widths. |
| Grid occupancy | Compare mixed placement after a 32 × 32 or 128 × 128 span with a fully explicit 1,024 × 1,024 span. |
| Diagnostic batches | Change siblings and separate columns, then labels in three fixed rows. Include row growth, a query between edits and a resize with edits. |

The work CSV covers mount, two cycles and teardown, one continuous
drag, the nine-step [edit batch](#root-edit-queue-on-linux) or the
eight-step [row batch](#changed-contributions-on-linux). A
sizing visit enters the iterative sizing loop. A placement visit processes
a placement root or child. `rootDistributions` counts sizing frames opened
for the connected root, including during a query. Cache counts include preliminary lookups,
dirty misses and placement lookups. Displacements count stores that
replace a retained entry. Invalidation discards are separate.
Remeasurements count calls after the first for a given identity within
the step. `plansBuilt` includes assignments emitted by wrap repair.
`wrapLines` counts recomputed independent lines and `reusedBreaks`
counts preserved breaks including translated lines. `columnProbes` and
`rowProbes` count grid contribution requests before the child cache.
Compare measurements separately, including final stretch offers.
`factorScans` adds the line length once per redistribution round.
`occupiedCells` sums the bits set in each grid occupancy map.

`enqueueAttempts` counts edits once a root has been measured or placed.
`queuedEdits` counts distinct entries added and `drainedEdits` counts
entries consumed and reset. Detach retires its entry before the drain.
`queueGrowths` counts capacity increases beyond the inline entry.
`invalidationVisits` counts records touched while tracing paths, including
the merge point. `dirtyBranches` counts only newly marked records.
These direct store accesses are separate from `hostCalls`. Before 6A
the invalidation walk entered views through state and parent accessors.

`schedulerVisits` counts every view popped by `layoutIfNeeded()`, including
clean siblings skipped immediately. `hookCalls` counts actual `layout()`
calls. `frameWrites` counts assignments that change the stored frame,
including the viewport. `translatedFrames` counts the subset that
only changed origin. `ancestorMarks` counts ancestors visited by
`recordMutation` across all domains. `dirtyChildInsertions` counts new
entries in ancestors' sparse sets and extensions of geometry intervals
for children outside the sparse set. A structural edit can discard an
interval before publication. `frameRequests` counts calls that reach
the coalescer. `hostNotifications` counts actual calls to an installed
frame request handler. The in-memory replay has no such handler.

`isolatedChanges` counts individual attachments, including changed
roots. `siblingRanges` counts groups of two or more consecutive native
siblings. `changed` counts all logical results represented by those
entries. `deliveryBytes` gives the largest active delivery buffer capacity
for that step, including spare entries. It excludes the inline entry,
which can represent a single sibling run. The retained portion is included
in `scratchBytes` once the buffer returns to the root.

`styleReads` counts authored inputs compiled on assignment. Through
Phase 20 compilation happened on attachment and edits. The diagnostic
mount records `constructNs` including `allocationEntryNs`, `initializeNs`,
`registerNs` and `styleNs` (including `compileNs`). Record `attachNs`
separately and `retireNs` inside removal.
`ruleReads` counts solver reads of the compiled record. Before the
split, `styleReads` counted solver reads. Include both in `hostCalls`.
`peakStackAndItemBytes` tracks the capacity in use by the sizing and
placement traversals, including frames, items, lines, grid tracks,
row baselines, occupancy words, temporary flex factors, child assignments
and, since 6B, the affected branch buffer. Count assignments once when
placement initiates sizing.
`scratchBytes` reports the root's spare buffer capacity after the step,
including affected branches and the edit queue. `alternateBytes` counts the capacity of
the measurement cache. Before Phase 5 it counted alternate sizing
payloads and their plan and wrapping buffers. These counters exclude
allocator metadata and other temporaries. Use the independent
[memory replay](#memory-and-intrinsic-measurements) for allocation
requests and process memory. The type CSV gives Swift size, stride and
alignment. Multiplying reads by stride does not measure actual copies.

The phase replay times solver entry, sizing, placement, invalidation,
frame delivery and manual hooks. Since 6A `invalidationNs` times enqueue
and `drainNs` times invalidation inside the solver. Solver time includes
drain, sizing and placement. Placement excludes nested sizing. Clock overhead matters
for short intervals. Use these observations for attribution only.
The release trials run without either probe or the allocation library.
Each workload has 20 launches. Each cyclic workload warms up for
eight cycles and measures 128. Use `query` for size requests, `arrange`
for edits through the layout flush and `native` for entire operations.

#### Baseline before retaining rules

Both hosts passed 904 replay steps across 34 workloads and timed 206,840
operations per host on the additional workloads. The work counts agreed.
The 153-line change records, shaped replay and SDK API and ABI checks
matched their previous results. Both plans reproduced all 124 run keys.
The Linux observation used CPU 6. No competing build was observed.

| Host and run | Diagnostic key | Release workload key |
| --- | --- | --- |
| Linux `stock05-cpu6` | `a7046a6dd77d` | `d771cdd2ad5e` |
| macOS `stock05-studio` | `c7d1c3946005` | `5e8fbe5d5828` |

Times are release p50 / p99 in microseconds. Counts in the last column
are median allocation requests in the separate Linux / macOS replay.

| Live operation | Linux | macOS | Allocations |
| --- | ---: | ---: | ---: |
| Inbox idle flush | 0.20 / 0.32 | 0.21 / 0.38 | 0 / 0 |
| Inbox clean root | 0.54 / 0.90 | 0.58 / 0.79 | 1 / 1 |
| Inbox new size query | 115.18 / 127.36 | 144.88 / 165.75 | 213 / 211 |
| Inbox repeated query | 0.40 / 0.53 | 0.46 / 0.58 | 0 / 0 |
| Inbox mixed edit | 257.96 / 288.99 | 305.54 / 347.50 | 63 / 62 |
| Edit beside a 64-level column | 5.55 / 7.51 | 7.00 / 8.71 | 11 / 11 |
| Wrapped intrinsic edit at depth 16 | 92.25 / 99.60 | 110.38 / 119.88 | 166 / 163 |
| Grid intrinsic edit at depth 16 | 38.11 / 40.73 | 46.75 / 53.42 | 117 / 115 |
| Deferred basis edit | 155.77 / 175.76 | 183.63 / 193.71 | 20 / 19 |
| Grid paragraph edit | 182.36 / 257.27 | 217.21 / 230.38 | 20 / 19 |
| Narrow wrap | 98.20 / 319.14 | 116.13 / 383.42 | 14 / 14 |
| Narrow limits | 8.61 / 12.91 | 10.71 / 15.79 | 12 / 12 |
| Narrow percentages | 13.82 / 18.04 | 16.83 / 23.17 | 21 / 20 |
| 256 items, relaxed cap | 617.64 / 662.58 | 723.33 / 812.63 | 22 / 21 |
| 256 items, successive caps | 1,623.45 / 1,890.86 | 1,834.42 / 2,000.67 | 22 / 21 |
| Mixed 128 × 128 span resize | 625.69 / 648.62 | 757.21 / 802.29 | 29 / 29 |
| Explicit maximum span resize | 23.48 / 25.99 | 32.83 / 37.79 | 12 / 12 |

On 167 of 192 wrap resizes, no leaf needed measurement and no child
received a frame. Each still required 904 host calls, including 129
style reads, and built 128 plans. A new inbox query needed 892 host
calls and 100 plans without entering placement. The repeat took two
host calls. Sixteen nested wrapped rows measured their leaf twice and
kept 5,224 bytes in alternate payloads. The definite grid measured once.

The 256-item cascade used 256 redistribution rounds and 65,536 scanned
positions against one round and 256 positions with the relaxed cap.
Both made 2,319 host calls and delivered all 256 children. Resizing
the mixed grid rebuilt 16,385 occupied cells. The maximum explicit
span used zero. These costs vary independently of host dispatch.

Both platforms reported strides of 120 bytes for a proposal, 152 for
a child plan, 184 for optional sizing, 488 for a style, 712 for state
and 736 for an item. Review specialization whenever the solver boundary
or compiler settings change. Inspect the `NucleusUI` library task's
`tree` with `llvm-objdump` and `swift-demangle`, and check the resolved
compiler inputs. Linux and macOS release used `-enable-testing -O`.
Apple shipping used `-allow-non-resilient-access -package-cmo -O`.
All three called generic core functions for layout, measurement and
invalidation. Compare matched builds to isolate the cost. Time per input
node alone cannot establish the time per visit across engines.

#### Host specialization experiment

The SDK retained library evolution during this experiment. Private builds
used the same sources, `-wmo -enable-testing -O`, host types, fixture streams
and [paired trials](#standalone-swift-comparison) as release. Only the
experimental builds of AufbauCore omitted library evolution and the
textual interface. Clients imported the binary module in both cases.
The generic control used `-disable-cmo`. The specialized build used
`-cross-module-optimization -Xfrontend -enable-cmo-everything`.
The ordinary release driver ran alongside both and the four controls.
The compact and live lanes each had their own reference processes.

Check demangled symbols in the compact executable and the NucleusUI
library. Both generic builds imported the solver entry points. The
optimized clients emitted host-specific layout and sizing functions.
Some closures still called into the core. The difference includes
inlining and other cross-module optimizations. It cannot isolate
witness calls alone. Keeping evolution enabled during the compiler
probe left the entry points generic. Forcing `@inline(always)` on
the public entry points would require making internal helpers ABI-visible.
The experiment changed no shipped flags or API.

All variants reproduced the 153-line changed-node record on both hosts.
Linux used CPU 6. Discard the first Linux compact run that overlapped
another test. The accepted compact and live keys were `9d9edf652cfb`
and `d3125fa37e88` on Linux and `370d9461b82d` and `2ffe2e9d7ff1`
on macOS. Use solve for compact, native for removal and native for live.
Each cell gives the number of operations where the experimental
specialized build was faster under the paired threshold.

| Host and driver | Generic binary / 42 | Release / 42 | Unrounded Taffy / 42 | Rounded Taffy / 42 | Starlight / 36 | Yoga / 36 | All four / 36 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Linux compact | 17 | 20 | 4 | 17 | 16 | 15 | 4 |
| macOS compact | 30 | 32 | 7 | 15 | 15 | 15 | 7 |
| Linux live | 5 | 10 | 4 | 11 | 4 | 4 | 2 |
| macOS live | 12 | 19 | 5 | 10 | 4 | 4 | 3 |

The remaining differences against either Swift control were unresolved.
The extra compact wins on macOS were the first leaf edit, shaped text
edit and synthetic text resize. On Linux the first edit's median fell
below unrounded Taffy but its interval failed to clear the noise allowance.
Live times include view construction and delivery. Only the Swift live
drivers own a NucleusUI hierarchy.

Times are p50 microseconds in release / generic binary / specialized order.

| Operation | Linux | macOS |
| --- | ---: | ---: |
| Compact cold mount | 4,144 / 3,921 / 3,641 | 4,655 / 4,357 / 3,730 |
| Compact first leaf | 11.42 / 10.24 / 5.97 | 10.92 / 10.42 / 5.17 |
| Compact warm leaf | 1.72 / 1.64 / 1.14 | 2.63 / 2.46 / 1.33 |
| Compact 341-node resize | 186.91 / 173.57 / 167.83 | 230.17 / 200.38 / 189.04 |
| Compact limits restore | 3.23 / 3.00 / 2.64 | 4.13 / 3.71 / 3.00 |
| Compact percentage resize | 4.26 / 4.03 / 3.46 | 5.54 / 5.13 / 4.08 |
| Live first leaf | 29.07 / 26.29 / 18.17 | 25.33 / 23.00 / 15.50 |
| Live 341-node resize | 401.28 / 388.73 / 383.40 | 471.92 / 451.04 / 434.25 |
| Inbox scheduled clean root | 0.53 / 0.52 / 0.48 | 0.58 / 0.58 / 0.58 |
| Inbox size query | 114.79 / 104.76 / 100.95 | 144.42 / 126.17 / 120.13 |
| Inbox repeated query | 0.39 / 0.42 / 0.39 | 0.46 / 0.46 / 0.42 |

The inbox rows come from a separate rotation of all three live Swift
drivers over the 19 additional workloads (`62a6e1b77bb5` on Linux and
`6cbece990d8e` on macOS). Each verified against a fresh tree and all
three delivery records agreed. The mixed 128 × 128 grid took 624 / 754 µs
with or without specialization of the binary build. The 256-item
cascade took 1.61 / 1.79 ms in both. Optimize these repeated scans
independently of the host boundary.

Against the generic binary, specialization added 93,080 / 48,528 bytes
to the compact driver and 70,592 / 42,768 bytes to NucleusUI on Linux /
macOS. AufbauCore itself grew 14,544 / 7,568 bytes. Exclude separate
debug symbols. The compact first edit dropped from 10 / 8 allocations
to six on both hosts. Cold mount still required 9,625 / 8,238 allocations.
Mounted heap deltas changed by less than 1 KiB in each driver.

Keep host access narrow. Use plain values for repeated line arithmetic.
For an application that rebuilds the solver and its clients together,
compare ordinary optimized binary modules with the aggressive experiment
and the actual shipping configuration. Key clients on the imported
binary modules whenever they can embed implementation details. Change
a private body and verify the rebuild. Check emitted calls, build time,
code size and live p50 and p99 before widening the policy.

Verify both layout products from external sources in the
[native Swift deployment plan](../../collider/native-swift-deployment-plan.md).
Test host specialization in the actual SwiftPM consumer. The existing
[replacement check](../../collider/collider-build-qualification.md#native-sdk-delivery)
exercises GPU and Foundation clients. It does not exercise layout.

#### Flex and grid scratch storage

After the compiler experiment, keep the release configuration unchanged.
Compare the [baseline](#baseline-before-retaining-rules) with the same
19 live workloads. Linux used CPU 6. All 124 resolved keys per platform
matched the final plans. All 904 replay steps agreed with the baseline
on work counts, excluding timings and scratch capacities. The compact
and live change records and the shaped replay also matched.

| Host and run | Diagnostic key | Release workload key |
| --- | --- | --- |
| Linux `scratch02-cpu6` | `8fb33f148451` | `22e3cc697300` |
| macOS `scratch02-studio` | `a24a6471fb4b` | `ee8fc73b7c2e` |

The table gives baseline and current arrange p50 in microseconds.
The individual launches differ between the two runs. Treat small
changes as descriptive. These workloads have no cross-engine ranking.

| Live operation | Linux before | Linux after | macOS before | macOS after |
| --- | ---: | ---: | ---: | ---: |
| Deferred shrink | 155.93 | 151.65 | 183.83 | 179.71 |
| 16 successive caps | 45.88 | 41.34 | 53.75 | 49.25 |
| 64 successive caps | 221.07 | 164.52 | 254.00 | 195.00 |
| 256 successive caps | 1,623.45 | 785.54 | 1,834.42 | 920.54 |
| 256 items, relaxed cap | 617.64 | 602.80 | 723.33 | 707.42 |
| Mixed 32 × 32 span | 29.74 | 5.24 | 40.29 | 6.58 |
| Mixed 128 × 128 span | 625.69 | 8.08 | 757.21 | 10.46 |
| Fully explicit 1,024 × 1,024 span | 23.48 | 23.18 | 32.83 | 32.79 |

Flex redistribution now scans 56-byte factors in a scoped
`OutputSpan`. The next round's sums accumulate during freezing in
source order. The 256-item cascade still takes 256 rounds and 65,536
positions by the existing counter. Its p99 fell to 837 / 946 µs.
The item stride fell from 736 to 720 bytes. Scratch adds one allocation
per redistribution in the 64- and 256-item cases. At 16 items the
56-byte record avoids an allocation seen with a 72-byte prototype.

The mixed 128 × 128 grid still covers 16,385 cells. The bitmap skips
occupied runs, stores at most 16 words per row and takes no space for
fully explicit grids. Allocation requests fell from 29 to 16 per resize
on both platforms and p99 fell to 9.94 / 11.38 µs. Recheck sparse grids
with a late explicit row if bitmap capacity becomes material.

Repeat the 20-trial comparison under ordinary release flags. Count only
operations that clear the paired threshold against both Taffy modes,
Starlight and Yoga. Use solve for both standalone drivers, native for
removal and native throughout for live views. The six grid operations
have only Taffy controls and stay outside the common set.

| Host | Compact key | Owned key | Compact wins / 36 | Owned wins / 36 |
| --- | --- | --- | ---: | ---: |
| Linux | `06c6435f5922` | `4fe821f98c3c` | 5 | 4 |
| macOS | `a9a0a17f6c37` | `2822f467878d` | 4 | 2 |

Compact won both warm leaf edits, the last of 256 siblings and shaped
resize on both hosts, plus shaped text replacement on Linux. The large
warm edit took 1.70 / 2.63 µs against unrounded Taffy's 4.29 / 4.58 µs.
Cold mount still took 4.07 / 4.63 ms against the fastest reference,
unrounded Taffy at 1.19 ms on Linux and Starlight at 1.07 ms on macOS.
The stress workload gains do not close the general layout cost gate.

The live driver beat all four controls on the large warm edit and
last-sibling edit on both hosts. It beat the separate tree on 25 of 42
Linux operations and 27 on macOS. It met the original live p50 and p99
targets on 10 of 38 Linux and 15 of 38 macOS operations. Use the macOS
live key `32879bf09ac7`. Discard the Linux live run that overlapped a
GPU test and use `75e5113c6d95` from `scratch04-cpu6`. All six
benchmark keys matched the post-run plans.

#### Retained flex rules on Linux

Keep the release flags and CPU 6 fixed. Compare the 192 previously
unseen widths of each drag against `rulesBase-cpu6` (diagnostic
`81a522dc80b5`, release `cdae1feb9465`). Charge the first allocation of
rules to mount. Compare the sum of all measured native inbox operations
per launch, including the size queries, with warmups removed. These
before and after launches are independent. Use the paired report within
each release driver for the cross-engine comparison.

The first solve keeps a rule per child on eligible definite flex lines.
An independent fixed line uses its existing plans. Reuse requires matching
direction, environment and cross-axis constraints. Retain the unresolved
limits and factors, then run the same flex freezing arithmetic for the
new main size. A fresh child assignment still passes through the host's
measurement contract. Only a full placement can establish that the last
child determines the trailing edge. Invalidation clears that evidence.

All 904 replay steps preserved measurement, remeasurement, change,
delivery and hook counts. Both 153-line change records and the shaped
replay matched the baseline byte for byte. The standalone, UI and SDK
checks passed with all 154 resolved keys matching the final plan.
The 341-node resize still delivers 84 frames.
One of its 64 fixed rows follows a partial edit, so that row visits
its four children again. The other 63 skip their children.

| Operation | Host calls before → after | Style reads | Plans built | Placement visits |
| --- | ---: | ---: | ---: | ---: |
| First limits narrowing | 32 → 24 | 4 → 1 | 3 → 0 | 4 → 4 |
| First percentages narrowing | 47 → 37 | 6 → 3 | 4 → 0 | 5 → 5 |
| 341-node resize | 2,296 → 495 | 425 → 42 | 340 → 0 | 341 → 89 |
| 5,461-node mount | 69,621 → 61,429 | 6,825 → 6,825 | 5,460 → 5,460 | 5,461 → 5,461 |

The measured rule stride is 64 bytes. Limits retains 192 bytes across
four nodes and percentages retains 256 across five, or 48 and 51.2
bytes per mounted node respectively. These are rule payloads before
allocator overhead and spare capacity. Keeping the two independent
axes as separate cases preserves the 184-byte sizing and 712-byte
state strides. An optional axis increased them to 192 and 728 bytes.

The live workload run `rules11-cpu6` used diagnostic key
`e81738f7f22d` and release key `c5d8a13a9326`. All 124 resolved keys
matched the post-run plan. No competing build was observed. The table
gives arrange p50 / p99 in microseconds.

| Live operation | Baseline | Retained rules |
| --- | ---: | ---: |
| Narrow limits | 8.30 / 12.64 | 6.74 / 10.92 |
| Widen limits | 8.30 / 11.14 | 6.72 / 8.67 |
| Narrow percentages | 13.43 / 17.75 | 11.15 / 15.43 |
| Widen percentages | 13.43 / 15.41 | 11.13 / 13.15 |
| Narrow wrap | 92.97 / 310.58 | 100.62 / 311.95 |

Native median mount rose from 169.43 to 178.93 µs for limits and
179.00 to 187.20 µs for percentages. Dividing the entire mount delta
by the median saving per narrowing gives about seven and four resizes
respectively, rounded up. Mount has only 20 samples. Narrowing allocation
requests fell from 12 to 9 and 21 to 15.

An independent repeat (`rules12-cpu6`, diagnostic `18f2f9283e74`,
release `0a6a00865a9a`) reproduced the narrowing medians at 6.72
and 11.13 µs. Mount took 164.27 and 179.25 µs, so the preparation
cost and break-even estimates remain uncertain. Median total native
inbox time per launch moved from 98.88 ms to 99.95 and 98.71 ms.
Both differences fall within the practical threshold. The wrap slowdown
exceeds it in both trials at 100.62 and 100.61 µs. A narrowing still
builds 128 plans, makes 904 host calls and measures no leaves.

The Linux Swift 6.4.4 standalone run `rules11-cpu6` used compact key
`c4f739d6b499` and owned key `5fd4b29fd091`. Both post-run plans matched
the resolved keys. No concurrent Collider build was observed. The table
gives pooled solve p50 in microseconds from the compact driver and its
own controls. The prior compact column uses the
[scratch storage run](#flex-and-grid-scratch-storage) for context.

| Operation | Prior compact | Compact | Taffy unrounded | Taffy 1× | Starlight | Yoga |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Resize 341 nodes | 180.88 | 35.46 | 44.23 | 56.38 | 72.17 | 92.18 |
| Restore flex limits | 3.03 | 1.73 | 0.52 | 0.67 | 0.82 | 1.22 |
| Resize nested percentages | 4.28 | 2.58 | 0.74 | 0.92 | 1.13 | 1.62 |
| Mount 5,461 nodes | 4,073 | 3,748 | 1,198 | 1,413 | 1,339 | 1,813 |
| Resize spanning grid | 93.51 | 57.90 | 37.26 | 41.64 | — | — |
| Resize shared tracks | 62.69 | 62.06 | 29.92 | 33.13 | — | — |

Compact cleared all four comparisons on 6 of 36 common operations.
The wins were both warm tree edits, the last of 256 siblings and the
341-node, word and shaped resizes. Shaped text replacement became
unresolved against unrounded Taffy. The 341-node resize used 38 allocation
requests, down from 357. Its paired interval against unrounded Taffy was
−9.11 to −8.36 µs with a 2.21 µs threshold. The owned driver won 4 of 36.
Its 42.08 µs resize remained unresolved against its own unrounded Taffy
control at 44.19 µs.

Keep the distinction between the two grid traces. The spanning cells
contain fixed lines that can reuse their assignment. Restricting that
reuse to children of flexible lines raised the spanning resize from
456 to 744 host calls. The shared tracks have no such lines.
Returning just the child's metrics to the parent on a cache hit leaves
the complete sizing in host storage. The root still receives its plans.

**Cost gate open.** The live driver (`rules11-cpu6`, `ea407e6f0a2e`)
beat all four controls on the large warm leaf edit and the last sibling,
and the separate tree on 26 of 42 operations. The 341-node native
resize fell from 395.36 to 193.12 µs. Direct storage met 9 of 38
original live budgets. Word resize still met the median but its p99
rose from 69.96 to 72.36 µs against a 71.04 µs target. Recheck the
tail alongside the compact wrap edit (24.58 to 26.74 µs) and wrap
resize (23.48 to 25.04 µs). Keep macOS confirmation outstanding.

### What the reference engines skip

Review the pinned sources when the engine revisions or provider wrappers
change. These observations guide experiments. They do not isolate the
cause of any timing difference.

| Implementation | Observation | Aufbau experiment |
| --- | --- | --- |
| [NitroUI Starlight provider](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout-starlight/Sources/Node.cpp#L200-L214) | A clean root with unchanged viewport constraints returns before solving. Frame application is a separate call. | Test the original root proposal before reading style. Include direction, environment and root attachment changes. Compare solve and delivery separately. |
| [Lynx Starlight](https://github.com/lynx-family/lynx/blob/b7eb5a809c0526bcfdca8c629848e01475f70ad9/core/renderer/starlight/layout/layout_object.cc#L521-L568) | Trial measurement can reuse sizes that do not establish a synchronized subtree for placement. | Separate measurement hits from valid placement and test intervening measurement, eviction and subtree movement. |
| [Taffy cache](https://github.com/DioxusLabs/taffy/blob/c74da34971bf2dceb597dedb937e7dbbf83a96dc/src/tree/cache.rs#L205-L214) and [flex sizing](https://github.com/DioxusLabs/taffy/blob/c74da34971bf2dceb597dedb937e7dbbf83a96dc/src/compute/flexbox.rs#L299-L330) | Preliminary entries store sizes separately from the final layout. A size query can stop when the requested dimensions are known. | Test storing only the metrics needed by a preliminary request. Keep final child plans available for placement. Check actual cache hits and bytes per node. |
| [Yoga flex basis](https://github.com/react/yoga/blob/0fd2a96ea46dd2898eeeb37583ccb5bc6cf819ae/yoga/algorithm/CalculateLayout.cpp#L781-L842) | In a definite main axis, one flexible child with both growth and shrink can avoid an initial basis measurement. | Prove the assigned extent is independent of the basis before skipping a probe. Test wrapping, fractional factors, opposing bounds, baselines and overflow. |

The Linux bar clean solve took 163 ns versus 26 ns for the Starlight
provider. Restoring the three-item flex line took 3.17 / 4.04 µs versus
0.52 / 0.50 µs for unrounded Taffy. These have different costs in a
frame. Prioritize absolute time saved on real trees alongside win counts.

## Initial measurements

On 2026-12-16 Chromium 159.0.8154.59 passed all 15 fixtures. Both native
hosts passed all 69 supported combinations at NitroUI 0.6.1. Each
complete run produced 1,282 timing summaries, 2,843,640 raw phase and
interval samples including warmup and 29,685 memory records including
baselines. Recomputing the intervals, percentiles, trial medians and noise
from the raw samples reproduced every summary.

| Host | Local tools and conditions | Collider run |
| --- | --- | --- |
| Core i9-13900KF, Ubuntu | Clang 21, Rust 1.94.0, logical CPU 6 | `20261216T231627.101Z-3744913860` |
| Same Linux host, cold trace | Same executable digests and CPU | `20261216T231900.441Z-2027144299` |
| M2 Ultra, macOS | Xcode 27.3, Rust 1.100.1, default scheduler | `20261216T231545.182Z-485395442` |
| Linux Chromium | Headless, offline, software rendering | `20261216T231445.229Z-2077233640` |

Both desktops ran normal background applications. On Linux an unrelated
Swift build started during the cold trace. Use the first listed Linux
run for all other traces and memory. Use the entire cold timing trace
from the second run. Process monitoring and Collider action timestamps
place that trace between unrelated builds. No trial pairs cross runs.
Only the observation label changed in the benchmark inputs.

The table gives **Linux / macOS** in microseconds using the median of
20 trial medians for each `native` interval. Reference engines deliver
to frame storage. Swift assigns live views using FlexView or, for the
shared track and grid resize, GridView. Dashes mark unsupported cases.
Use `cold` for the 5,461-node mount and first edit and `tree` for the
warm edit.

| Operation | Taffy unrounded | Taffy 1× | Starlight 1× | Yoga 1× | NucleusUI |
| --- | ---: | ---: | ---: | ---: | ---: |
| Feed mount | 70.9 / 77.5 | 77.2 / 79.9 | 68.2 / 60.2 | 80.1 / 75.1 | 785.8 / 994.2 |
| One row | 4.9 / 4.9 | 11.4 / 6.9 | 15.1 / 11.1 | 11.4 / 9.5 | 85.3 / 133.1 |
| All rows | 55.7 / 58.7 | 62.3 / 61.0 | 48.8 / 41.3 | 64.6 / 57.9 | 332.5 / 456.6 |
| Feed removal | 1.6 / 2.7 | 1.6 / 2.5 | 10.2 / 11.6 | 4.8 / 6.3 | 93.7 / 119.5 |
| 341 mount | 91.7 / 107.0 | 103.7 / 109.8 | 114.2 / 96.5 | 134.0 / 123.7 | 1664.9 / 2139.1 |
| 341 leaf | 3.6 / 3.6 | 15.5 / 7.2 | 20.1 / 12.4 | 11.4 / 8.8 | 5.2 / 6.8 |
| 341 resize | 44.6 / 46.5 | 56.6 / 50.6 | 73.2 / 61.3 | 93.9 / 81.9 | 623.2 / 918.5 |
| 341 removal | 2.5 / 4.3 | 2.5 / 4.2 | 18.5 / 19.2 | 7.2 / 10.8 | 168.3 / 214.9 |
| 5,461 mount | 2780.4 / 2083.6 | 3131.5 / 2200.7 | 2851.9 / 2005.5 | 3126.2 / 2379.3 | 35158.2 / 43969.1 |
| 5,461 first leaf | 18.1 / 22.4 | 230.6 / 116.0 | 298.8 / 168.5 | 148.1 / 145.4 | 7.4 / 8.3 |
| 5,461 warm leaf | 9.8 / 13.8 | 217.4 / 69.3 | 279.1 / 154.5 | 123.3 / 79.2 | 5.9 / 7.4 |
| Wrap leaf | 18.3 / 20.8 | 26.9 / 23.2 | 44.1 / 42.1 | 60.6 / 57.1 | 161.6 / 220.9 |
| Wrap resize | 23.1 / 26.5 | 31.6 / 28.9 | 44.4 / 42.5 | 60.8 / 57.1 | 157.8 / 216.3 |
| Bar reorder | 3.8 / 3.8 | 5.4 / 4.2 | 8.3 / 6.5 | 10.3 / 8.9 | 67.7 / 95.9 |
| Bar detach | 3.7 / 3.8 | 5.3 / 4.2 | 8.2 / 6.4 | 10.0 / 8.8 | 38.9 / 56.1 |
| Bar insert | 3.8 / 3.8 | 5.4 / 4.2 | 8.4 / 6.7 | 10.2 / 8.9 | 21.0 / 34.4 |
| Recycle to front | 2.8 / 2.5 | 3.6 / 2.8 | 5.0 / 4.1 | 7.0 / 5.8 | 35.7 / 50.7 |
| Recycle to back | 2.8 / 2.5 | 3.6 / 2.8 | 5.0 / 4.1 | 7.0 / 5.8 | 33.8 / 48.2 |
| Word width | 9.4 / 9.8 | 12.7 / 10.7 | 19.2 / 15.8 | 31.8 / 28.2 | 68.6 / 98.1 |
| Word reflow | 11.2 / 12.1 | 14.6 / 13.0 | 19.0 / 16.3 | 31.7 / 28.0 | 67.4 / 96.4 |
| Shared track | 31.3 / 29.9 | 34.5 / 30.8 | — | — | 146.8 / 172.8 |
| Grid resize | 30.1 / 28.8 | 33.3 / 29.7 | — | — | 109.5 / 132.7 |
| First of 4 | 0.74 / 0.67 | 0.91 / 0.71 | 1.1 / 0.88 | 1.3 / 1.1 | 4.5 / 6.3 |
| Last of 4 | 0.73 / 0.67 | 0.91 / 0.71 | 1.1 / 0.88 | 1.3 / 1.1 | 3.7 / 5.5 |
| First of 256 | 17.9 / 21.1 | 26.2 / 23.5 | 42.5 / 40.6 | 52.1 / 47.7 | 166.5 / 236.8 |
| Last of 256 | 18.0 / 21.0 | 26.2 / 23.5 | 42.5 / 41.2 | 52.0 / 47.8 | 101.2 / 161.8 |
| Shrink at minimum | 0.57 / 0.54 | 0.71 / 0.58 | 0.88 / 0.71 | 1.4 / 1.1 | 7.1 / 10.0 |
| Grow at maximum | 0.58 / 0.54 | 0.73 / 0.58 | 0.88 / 0.75 | 1.4 / 1.1 | 7.1 / 10.0 |
| Nested percentages | 0.76 / 0.75 | 0.94 / 0.79 | 1.2 / 0.96 | 1.6 / 1.4 | — |
| Spanning flex row | 38.6 / 34.6 | 42.9 / 36.0 | — | — | — |
| Spanning row resize | 37.2 / 33.3 | 41.5 / 34.7 | — | — | — |
| Shape new label | 11.7 / 12.0 | 15.2 / 12.8 | 19.8 / 16.4 | 33.1 / 29.3 | 108.5 / 138.1 |
| Shaped reflow | 50.2 / 51.2 | 53.7 / 52.1 | 19.5 / 16.4 | 32.7 / 29.2 | 107.8 / 137.0 |

### Retained memory

For the 5,461-node tree, compare the final warm leaf edit with the next
step, removal. Figures are **Linux / macOS**. The heap columns show
deltas from the process baseline. Peak RSS includes the whole process.

| Driver | Allocation requests on edit | Mounted heap (MiB) | After removal (bytes) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Taffy unrounded | 22 / 22 | 6.88 / 6.90 | 6,720 / 0 | 9.84 / 9.52 |
| Taffy 1× | 22 / 22 | 6.88 / 6.90 | 6,720 / 0 | 10.03 / 9.52 |
| Starlight 1× | 6 / 6 | 4.93 / 4.92 | 26,032 / 592 | 10.20 / 8.16 |
| Yoga 1× | 6 / 6 | 4.73 / 4.88 | 14,656 / 0 | 10.11 / 7.20 |
| FlexView | 22 / 18 | 11.44 / 12.47 | 144,912 / 183,184 | 34.50 / 20.97 |

In the last one-row feed update, both hosts recorded eight intrinsic
calls for Taffy, two each for Starlight and Yoga, and 68 for FlexView.
Each driver counts its own measurement boundary.

When restoring the width in the last shaped cycle, Taffy requested 97
runs, FlexView 96 and both NitroLayout providers one each. All delivered
the same frames. Check whether a new line width changes the measurement
proposal before discarding cached advances. Use a clean pass to verify
that no shaping calls repeat without a change.

### Swift solver targets

The [frozen targets](../../../integration-tests/layout/Reference/targets.csv)
record nanoseconds and same-build allowances for both hosts. Use the
unrounded Taffy `solve` series for logical layout and its `native`
series for removal. Use the matching Swift `native` series for the live
view budget through frame assignment. Include operations with more than
20 samples. The independent cold trace supplies mount and first-edit
budgets for the large tree. Other one-shot operations remain diagnostic.

For each host and operation, aim for the recorded median and p99 or
better. Compare the median of paired trial regressions with the larger
of the 5% practical threshold and the recorded relative allowance.
Use absolute nanoseconds where a ratio is undefined. Investigate a
repeated tail increase separately. Use [independent candidate pairs
and confidence intervals](native-layout-plan.md#comparative-layout-benchmarks)
before calling a gain or regression. Keep the original reference when
repeating the comparison on a new toolchain.

Figures below are pooled p50 / p99 in microseconds for unrounded Taffy
`solve`. The final column gives **Linux / macOS** same-build noise on the
trial median. Use the unrounded CSV values for comparisons.

| Operation | Linux | macOS | Noise |
| --- | ---: | ---: | ---: |
| Feed mount | 58.7 / 68.8 | 60.8 / 71.3 | 0.6% / 9.1% |
| One row | 4.7 / 5.5 | 4.7 / 6.5 | 0.5% / 1.8% |
| All rows | 55.5 / 69.4 | 58.5 / 68.5 | 0.5% / 9.1% |
| 341 mount | 71.7 / 83.1 | 79.1 / 86.4 | 0.3% / 3.0% |
| 341 leaf | 3.2 / 3.7 | 3.3 / 3.5 | 0.6% / 2.6% |
| 341 resize | 44.2 / 55.7 | 45.9 / 52.1 | 0.1% / 2.3% |
| 5,461 mount | 1220.5 / 1437.3 | 1237.1 / 1346.6 | 1.4% / 0.7% |
| 5,461 first leaf | 6.7 / 9.2 | 6.5 / 8.1 | 7.5% / 3.9% |
| 5,461 warm leaf | 4.3 / 4.6 | 4.6 / 6.2 | 1.6% / 0.9% |
| Wrap leaf | 18.1 / 21.1 | 20.4 / 26.1 | 5.6% / 5.1% |
| Wrap resize | 22.8 / 26.5 | 26.2 / 33.5 | 5.2% / 4.9% |
| Bar reorder | 3.7 / 4.9 | 3.8 / 4.8 | 1.7% / 7.8% |
| Bar detach | 3.7 / 4.7 | 3.7 / 4.5 | 1.5% / 8.0% |
| Bar insert | 3.7 / 4.4 | 3.7 / 4.7 | 1.6% / 7.8% |
| Recycle to front | 2.7 / 3.3 | 2.5 / 2.8 | 2.6% / 1.6% |
| Recycle to back | 2.7 / 3.3 | 2.5 / 3.3 | 2.6% / 1.6% |
| Word width | 9.3 / 10.7 | 9.7 / 13.5 | 0.8% / 5.6% |
| Word reflow | 11.1 / 13.5 | 12.0 / 17.0 | 0.7% / 6.4% |
| Shared track | 31.2 / 34.2 | 29.8 / 37.4 | 0.9% / 6.2% |
| Grid resize | 30.0 / 32.7 | 28.7 / 36.0 | 0.4% / 6.3% |
| First of 4 | 0.71 / 0.79 | 0.63 / 0.79 | 1.1% / 6.6% |
| Last of 4 | 0.71 / 0.73 | 0.63 / 0.83 | 0.6% / 6.6% |
| First of 256 | 17.7 / 20.4 | 20.8 / 27.3 | 1.6% / 5.7% |
| Last of 256 | 17.7 / 20.7 | 20.7 / 27.3 | 1.9% / 5.2% |
| Shrink at minimum | 0.54 / 0.60 | 0.54 / 0.58 | 0.7% / 8.4% |
| Grow at maximum | 0.55 / 0.63 | 0.54 / 0.63 | 0.7% / 8.4% |
| Nested percentages | 0.74 / 0.84 | 0.71 / 0.96 | 1.8% / 0.1% |
| Spanning flex row | 38.4 / 41.6 | 34.4 / 40.3 | 0.3% / 4.7% |
| Spanning row resize | 37.1 / 39.9 | 33.1 / 39.5 | 0.3% / 5.0% |
| Shape new label | 11.7 / 13.3 | 11.8 / 14.1 | 1.3% / 0.7% |
| Shaped reflow | 50.1 / 57.4 | 51.1 / 57.8 | 11.0% / 1.0% |

With only 20 fresh starts, the earlier first-edit allowance exceeded 33%
on both hosts. With 300 independent launches it was 7.5% on Linux and
3.9% on macOS. Use 7.5% and the 5% practical threshold respectively
for this comparison, retaining the exact Linux fraction in the CSV.

Preserve Swift's sparse edit cost through frame assignment. On a warm
5,461-node leaf edit the unrounded Taffy driver spent a median 5.5 µs
on Linux and 9.2 µs on macOS reading all frames. That readback alone
exceeded the corresponding 4.3 µs and 4.6 µs solve times. Compare
[retained integration](#retained-integration) with incremental delivery.
Limit publication and pixel alignment to affected views.

The first and last edits in a row of 256 took almost identical time in
unrounded Taffy. The first edit moves 255 other views and costs more
in FlexView. Profile the sibling scan and frame assignment separately
when evaluating [Swift SIMD](native-layout-plan.md#cpu-and-gpu-experiments).
Neither comparison measures a vectorized implementation.
