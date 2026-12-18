# Native layout qualification

Compare engines only on traces that produce the same geometry. Keep the
cost of a logical solve separate from pixel alignment and from applying
frames to live views. Use each host's own results to budget Swift layout.

## Integrated redesign checks

Use the live NucleusUI hierarchy to decide whether the
[retained computation plan](aufbau-retained-computation-plan.md) meets
the cost gate. Start with the [Linux scorecard](#linux-scorecard).
Use the [controls](#run-the-controls) to reproduce a comparison and
the [gap review](#competitive-gap-review) to qualify a change.

### Linux scorecard

**Cost gate open.** Linux x86_64, Swift 6.4.4, CPU 6. The latest accepted
pair is [retained computation Phase 3](#latest-accepted-results).
Each triple gives wins / losses / unresolved against all applicable
controls. A repeated win requires the same operation to win twice.

| Comparison | First | Repeat | Repeated wins |
| --- | ---: | ---: | ---: |
| Live common | 4 / 31 / 1 | 4 / 31 / 1 | 4/36 |
| Live grid | 2 / 4 / 0 | 2 / 4 / 0 | 2/6 |
| Same views common | 18 / 11 / 7 | 16 / 11 / 9 | 16/36 |
| Same views grid | 3 / 0 / 3 | 3 / 0 / 3 | 3/6 |
| Solver common | 12 / 21 / 0 | 12 / 21 / 0 | 12/33 |
| Solver grid | 1 / 4 / 1 | 0 / 4 / 2 | 0/6 |

The median live p50 ratio to the fastest reference on each common
operation was 2.85× / 2.86×. Live common wins against individual
providers were 8 / 8 versus unrounded Taffy, 11 / 11 versus Taffy 1×,
8 / 8 versus Starlight and 13 / 13 versus Yoga. A loss against any
provider counts as a combined loss. Otherwise a single unresolved pair
prevents a win. Exclude diagnostic rows. Grid compares both Taffy modes.
Starlight and Yoga have no ranked grid support at these pins.

The [frozen budgets](#swift-solver-targets) cover 38 operations.
37 passed both percentiles twice. Resume macOS confirmation after
Linux leads all 36 common and six grid operations in the original live
comparison. Closing the gate also requires all 38 budgets on each host.

Use the [timing boundaries](#timing-boundaries). Charge allocation and
rule compilation to mount, eager updates to edits and cleanup to removal.
Live `native` includes real views. The reference drivers deliver to
retained frame storage. Report that difference with the score. Keep
the [solver comparison](#solver-comparison-inside-nucleusui) and the
[same-view comparison](#reference-engines-on-the-same-views) separate
from the live ranking and the frozen budgets. Keep the ten NitroUI
operations, cold launches, clean passes and first versus sustained
edits distinct. Judge each operation on each host independently.

### Execution cost checks

Preserve the [redesign Phase 11 observations](#integrated-qualification-on-linux)
through retained computation Phase 11.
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

Keep the current pair, the two [fixed controls](#aufbau-redesign-results-on-linux)
and evidence used by open investigations. At each accepted phase replace
the current tables and linked reports together. Keep new failure modes,
tests and reopening conditions with their checks. Leave superseded
experiments in repository history. Never overwrite the frozen targets.

### Latest accepted results

Retained computation Phase 3 on Linux x86_64, Swift 6.4.4, CPU 6.
UI passed 869 tests in 83 suites. All 181 check keys matched
replanning. All 931 replay steps, direct geometry and delivery,
Chromium, shaping and every non-timing counter matched Phase 2.

A [record](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
fell from 632 to 504 bytes and its state from 456 to 328. A full
64-entry page needs 32,256 bytes instead of 40,448. Splitting the
same fields into identity, execution and geometry columns could
narrow frame-only reads. At equal capacity it saves no field bytes
and needs three coordinated moves on swap removal. Keep one page
lookup and one move. The column comparison models storage only.

The region computes sibling origins. Delivery reads the token and
committed frame directly. A query or measurement callback can see
the previous result while the next offer is being sized. Keep both
offers until placement checks descendant reuse. Visibility belongs
to the published frame. Store nonzero insets, overflow, baselines and
the inherited containing block in one optional immutable snapshot.
Reuse it on translation and drop it on return to plain geometry.
Detach preserves observable fields only. Test padding changes around
a query and reattachment, label baselines, mixed children and slot reuse.

| Mount, Phase 2 → 3 | Allocations | Heap delta, bytes | After removal, bytes | Peak RSS, MiB |
| --- | ---: | ---: | ---: | ---: |
| Four siblings | 82 → 82 | 13,520 → 13,776 | 4,832 → 5,712 | 23.4 → 23.4 |
| 256 siblings | 633 → 633 | 588,304 → 544,016 | 8,208 → 8,736 | 23.8 → 23.6 |
| Stretch depth 64 | 535 → 535 | 227,616 → 207,856 | 20,000 → 20,000 | 23.6 → 23.7 |
| 5,461 views | 20,375 → 20,373 | 10,688,176 → 9,980,384 | 19,488 → 19,968 | 34.7 → 33.8 |

Use the repeat process for RSS. Heap deltas include allocator
retention. Tiny roots can cost more. Limits and spans each added
one mount allocation. Check extended boxes before widening the
snapshot. In four grow/shrink cycles with one survivor, store plus
scratch capacity in bytes peaked and finished as follows. These
capacities exclude heap objects and views. Check a bound after
each contraction because spare capacity can vary between cycles.

| Added views | Phase 2 peak / final | Phase 3 peak / final |
| --- | ---: | ---: |
| Four siblings | 8,384 / 8,384 | 7,360 / 7,360 |
| 256 siblings | 339,344 / 6,248 | 294,672 / 5,224 |
| Chain of 64 | 121,768 / 9,672 | 101,672 / 8,648 |

Live shaped resize and clean tracks joined the repeated wins.
Mount plus first edit on 5,461 views fell from 19.48 / 19.57 to
18.77 / 18.72 ms. The first edit alone still missed both budgets
at p50 16.64 / 16.61 and p99 20.79 / 21.38 µs against 7.41 and 8.94.
Mount through resize on 341 views fell from 1,087 / 1,086 to
1,066 / 1,066 µs. Live resize took 83.63 / 83.67 µs. On repeat it
beat Yoga at 94.06 and trailed Starlight at 73.16, Taffy 1× at
56.50 and unrounded Taffy at 44.37.

Solver-only resize 341 fell from 30.36 µs twice to 27.92 / 27.87.
It beat unrounded Taffy at 43.97 µs on repeat. All 12 common leads
held. Spans resize improved from 30.01 / 29.83 to 29.53 / 29.24 µs
but lost its repeated lead. Against rounded Taffy the repeat paired
interval of −12.32 to −11.92 µs fell inside the 21.81 µs threshold.
Keep it unresolved. Inbox totals fell from 51.16 / 51.09 to
49.87 / 50.00 ms. Sustained percentage drags fell from 5.87 / 5.88
to 5.72 / 5.73 µs. Mount plus first drag was mixed at 140 / 149 µs
against 143 / 141. Wrap launch totals stayed within 1%.

Same-view resize 341 took 83.44 / 83.79 µs against 112.95 / 112.92
for unrounded Taffy. Bar detach and reorder lost repeated leads.
On repeat they rose from 17.39 and 17.00 to 17.76 and 17.44 µs.
Rounded Taffy took 24.92 and 24.87 µs but the decision thresholds
exceeded 10 µs. Recheck both operations in Phase 4. All six report
exports matched 43 keys and output digests each. Both supplemental
runs matched 146 keys.

- `leaf3-cpu6` [solve](../../../integration-tests/layout/Reference/solve-leaf3-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-leaf3-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-leaf3-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-leaf3-linux-x86_64.csv).
- `leaf3b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-leaf3b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-leaf3b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-leaf3b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-leaf3b-linux-x86_64.csv).
- `leaf3v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-leaf3v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-leaf3v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-leaf3v-linux-x86_64.csv).
- `leaf3w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-leaf3w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-leaf3w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-leaf3w-linux-x86_64.csv).

### Aufbau redesign results on Linux

In [redesign Phase 25](#dependencies-across-edits-on-linux) Aufbau
led 18/36 common operations on identical views, 11/33 in the solver
and 3/36 against retained frames. It met 33/38 live budgets twice.

### Integration on Linux

NucleusUI absorbed the solver and retired both standalone modules.
The view hierarchy owns identity and order. Each root owns compiled
rules, cached measurements, dirty paths and scratch storage. Validate
root transfers and the [module graph](#module-and-consumer-checks)
whenever ownership changes.

### Integrated qualification on Linux

Phase 11 repeated the release lanes on CPU 6 with Swift 6.4.4. All
372 tasks matched the warm plan, including the staged SDK consumer,
application, shell, UI tests, browser and validation adapters. The four
Phase 7A replays matched byte for byte.

- `qual04-cpu6` [retained](../../../integration-tests/layout/Reference/retained-qual04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-qual04-linux-x86_64.csv).
- `qual04-cpu6` [solve](../../../integration-tests/layout/Reference/solve-qual04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-qual04-linux-x86_64.csv).
- `qual05r1-cpu6` [retained](../../../integration-tests/layout/Reference/retained-qual05r1-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-qual05r1-linux-x86_64.csv).
- `qual05-cpu6` [solve](../../../integration-tests/layout/Reference/solve-qual05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-qual05-linux-x86_64.csv).
- `same02-cpu6` [same views](../../../integration-tests/layout/Reference/views-same02-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-same02-linux-x86_64.csv) and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-same02-linux-x86_64.csv).
- `same03-cpu6` [same views](../../../integration-tests/layout/Reference/views-same03-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-same03-linux-x86_64.csv) and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-same03-linux-x86_64.csv).

### Dependencies across edits on Linux

Retaining grid dependencies removed 64 measurements per track resize
without changing frame writes across 931 steps. This is the cumulative
control for direct evaluation. The paired runs met 33/38 live budgets,
led two live grid operations and led one solver grid operation twice.

- `inputs25-cpu6` [solve](../../../integration-tests/layout/Reference/solve-inputs25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-inputs25-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-inputs25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs25-linux-x86_64.csv).
- `inputs25b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-inputs25b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-inputs25b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-inputs25b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs25b-linux-x86_64.csv).
- `inputs25v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-inputs25v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-inputs25v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-inputs25v-linux-x86_64.csv).
- `inputs25w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-inputs25w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-inputs25w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-inputs25w-linux-x86_64.csv).

## Run the controls

Run on each host with no other builds or measurements in progress.
The local release tasks require Bun, Cargo and Rust. On Linux, Collider
mounts Bun and the selected Rust toolchain for their offline steps.
Its pinned system tree provides Clang, CMake and Ninja. On macOS install
CMake and Ninja alongside Xcode. Use exact task names. For macOS
confirmation change the host to `macos-arm64` and omit Linux affinity.

Use fresh `NUCLEUS_LAYOUT_RUN` labels. A cache hit repeats a prior
observation. On hybrid CPUs select one performance core and record it.
Discard trials overlapping another build. Compare the task keys in
each run record against the warm plan. Keep summaries, samples including
warmup, memory records and reports together. Reuse the same measurement
key for analysis-only changes.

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

## Retained integration

Export accepted CSVs with Collider's `--output`. Reuse the exact
run label, verify the task keys against the original run and compare
the exported files byte for byte. Use distinct destinations for each
trial. Keep the [frozen targets](#swift-solver-targets) read-only.

**Tooling follow-up.** Have Collider resolve paired run records for each
lane, reject incomplete or mismatched inputs, export comparison,
scorecard and adapter files, and derive the tables above by operation
identity. Test that two runs with equal win counts but different winners
report only the intersection. Keep the written interpretation separate.

Run the [diagnostics](#replay-and-attribution) first. For each
[report](../../../collider/internal/layoutreport/report.go) use the
matching lane below. Export the adapter CSV only for same-view runs.

| Comparison | Lane prefix | Report prefix |
| --- | --- | --- |
| Live | `benchmark.layout` | `layout.retained` |
| Solver | `benchmark.layout-solve` | `layout.solve` |
| Same views | `benchmark.layout-views` | `layout.views` |

```sh
host=linux-x86_64
lane=benchmark.layout.$host
report=layout.retained.$host
export NUCLEUS_LAYOUT_RUN=$(date -u +%Y%m%dT%H%M%SZ)-cpu6
out=.nucleus/$lane-$NUCLEUS_LAYOUT_RUN
collider plan "$report" --results "$out-plan.json"
taskset --cpu-list 6 collider build "$report" --results "$out-run.json" \
  --output "$lane:summary=$out-summary.json" --output "$lane:samples=$out-samples.csv" \
  --output "$lane:memory=$out-memory.csv" --output "$report:comparisons=$out-pairs.csv" \
  --output "$report:scorecard=$out-scorecard.csv"
collider plan "$report" --results "$out-post.json"
```

### Solver comparison inside NucleusUI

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

Use the solver card for 33 common operations and six grid operations.
Report removals only under `native`. Verify that the split preserves
the full [callback replay](#replay-and-attribution).

### Reference engines on the same views

In validation executables only, run the same NucleusUI hierarchy with
one engine at a time. Skip Aufbau work when a reference owns layout.
Keep view classes, style inputs, measurement callbacks, scheduling,
frame application and teardown identical. Charge each reference for
building and synchronizing its engine tree, crossing the language
boundary, reading back results and finding changed views. Include that
work even when an adapter defers it.
Keep reference code out of production modules, applications and the SDK.

Append `--output "$lane:adapter=$out-adapter.csv"` to the
[report build](#retained-integration) for this lane.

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

### Same-view breakdown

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

### Live view workloads

Use these local release tasks to attribute work in the retained host.
Keep the 15 cross-engine controls and their win counts fixed. The
[additional 20 workloads](../../../collider/internal/layoutbench/workloads.go)
use the [native constructors](../../../integration-tests/layout/Benchmarks/LayoutWorkloads/Workloads.swift)
and preserve default shrink and stretch except where the trace specifies
independent wrapping. Their timings include the
cost of the live hierarchy. They carry no competitor ranking.

For diagnostics alone request only `layout.diagnose.$host` and its
four outputs. For timed controls use the same affinity as the live run.

```sh
host=linux-x86_64
export NUCLEUS_LAYOUT_RUN=$(date -u +%Y%m%dT%H%M%SZ)-cpu6
check=layout.diagnose.$host
lane=benchmark.layout-workloads.$host
out=.nucleus/$lane-$NUCLEUS_LAYOUT_RUN
taskset --cpu-list 6 collider build "$lane" --results "$out-run.json" \
  --output "${check}:work=$out-work.csv" \
  --output "${check}:types=$out-types.csv" \
  --output "${check}:replay=$out-replay.txt" \
  --output "${check}:record=$out-changes.txt" \
  --output "${lane}:summary=$out-summary.json" \
  --output "${lane}:samples=$out-samples.csv" \
  --output "${lane}:memory=$out-memory.csv"
```

Check fresh trees after each edit and release after removal. Compare
work counts across hosts except for clocks and platform-dependent capacity.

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

## Standalone Swift comparison

The retired compact and owned drivers included edits and layout in
`solve` and copied changed results into fixture storage during `apply`.
Their controls belong to those runs. Apply the same paired method
independently within each current lane.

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

Both standalone paths missed the unrounded Taffy targets on Linux
and macOS. Use the integrated drivers for current comparisons.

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

## Correctness and attribution

### Competitive gap review

Compare each candidate against the last accepted design under the
[control conditions](#run-the-controls). Start with a single mechanism
and its regression control. Predict which counter should fall. Verify
fresh geometry, measurement semantics, delivery order and a subsequent
clean pass before timing. Explain every changed work count.

Repeat live, solver, same-view and workload runs independently. Keep
the raw samples and resolved keys. Report p50, p99, paired intervals,
thresholds, new and lost leads and all budget misses. Include the median
of the 36 live p50 ratios to the fastest control on each row. Investigate
tails and memory growth. Interleave fresh control and candidate pairs
for inconsistent results and keep the original observations.

Use matched traces to identify removable work. Never add overlapping
stages or subtract independent percentiles. Measure [layer publication](incremental-ui-layer-publication-plan.md#phase-1--attribute-publication-cost)
separately. At the [Phase 9 review](aufbau-retained-computation-plan.md#phase-9--review-remaining-competitive-gaps)
record the next experiment or reopening condition for each gap.

For retained regions count compilations, invalidations by reason,
cross-container evaluations, changed operands, full container solves
and writes per destination. Compare returning widths with unseen ones.
Measure promotion of compact leaves, program bytes, compilation cost
and the number of updates needed to repay it. Include transfers with
survivors and failed eligibility checks. Verify fallback against fresh
evaluation before and after a strategy change.

Sum mount and first edit within each launch. For sustained resize,
divide extra mount time by positive savings per resize and round up.
Distinguish no extra preparation, no payback and unresolved noise.
Check full inbox and drag traces before accepting a gain.

### Replay and attribution

The [diagnostic replay](../../../collider/internal/layoutbench/diagnostics.go)
compares release, counter, phase-clock and split results. Check each
fixture's inputs and ordered events in `replay`. Compare frames,
insets, visibility, overflow, baselines, measurement offers, arrangement
and hooks by stable identity. Read `work` by fixture, step and operation.
Use `types` for measured strides. Keep instrumentation outside rankings.

For each sample compute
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

For a [Tracy capture](../../../bindings/tracy/README.md), start at
`nucleus.layout.schedule` after the clean guard. Compare the inclusive
`nucleus.layout.evaluate` zone with its sibling `nucleus.layout.deliver`.
Within evaluation, `nucleus.layout.invalidate` drains pending edits and
`nucleus.layout.commit` covers placement, including any sizing it needs.
A measurement query can also drain edits outside evaluation. Do not
sum nested zones. Use the replay for per-node counts.

The 153-line change record for all 15 shared fixtures has SHA-256
`28776662a326ca910d53ec74cbb8a92b44ecdfc140b9c64566921194ebc59a65`.
Reject missing invalidation, omitted deliveries and stale attachments
even when geometry matches.

- Require all 15 geometry traces and the 153-line change record. Keep
  Chromium and the [geometry oracle](#geometry) independent of Swift.
  Check the 931 live steps including the batch cases against fresh views.
  Repeat the 480 seeded edits and 8,193-node depth check through UI.
  Compare complete results and delivered identities. Size queries must
  preserve prior results, pending work and frames.
- Keep [shaped text and allocation replay](#memory-and-intrinsic-measurements)
  separate from release timings. Verify width-sensitive measurements
  and shaping counts. Trace measurement proposals to explain changed
  call counts. Require unchanged externally observable behavior.

### Incremental layout checks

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

### Construction and delivery checks

Keep the [native timing boundary](#timing-boundaries) for ranking.
Use the [diagnostic replay](#replay-and-attribution) to separate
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

### View construction and retirement on Linux

Keep every ranked View and charge destruction in the removal step.

Sum mount, first edit and removal within each cycle before computing
percentiles. Exclude intervening resizes from that sum while preserving
their effects on removal. Measure mounted heap, retained capacity,
peak usage and final release. Check a query during construction, a
surviving detached branch and a transfer between roots.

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

### In-place frame commits on Linux

Keep the committed frame through detachment. Call a custom override
once, commit only the accepted rectangle and end the modifying access
before callbacks. Keep the candidate snapshot separate from the
accepted cache through rejection and retry.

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

### Separate measurement and placement on Linux

Repeat the [solver tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
with intervening queries, two consecutive edits, 80 distinct widths,
direction and environment changes, intrinsic grid tracks and both
baselines. Compare changed identities and geometry with fresh trees.
Exercise eviction inside a moving suffix and resize past the last
child's edge. A clean scheduled root must read zero rules and zero
children. Size-only and repeated queries must build zero assignments
and publish nothing. Require one cache hit on the repeated query.

Keeping two offers per mode reused a paragraph on width restore and
broke the shaping counts. A shared single offer let inbox queries evict
provisional layout work. Keep explicit queries and provisional offers
separate for each definite-axis combination. Share only the intrinsic
entry. Changing direction, environment or a resolved percentage can
require a fresh measurement even when the frame holds.

### Retained computation Phase 0 on Linux

Replanning all eight Phase 25 runs matched the stored keys. Use the
[diagnostic extract](../../../integration-tests/layout/Reference/retained-computation-attribution-linux-x86_64.csv)
to estimate removable work across 931 steps. The temporary history
probe increased page reads and storage. Exclude both from comparisons.
The [refit experiment](../../../integration-tests/layout/Reference/retained-computation-refit-linux-x86_64.csv)
isolated tuple metadata on the first cold edit.

The named result reduced allocation requests from five to one across
two fresh cold trials. A stack replay stopped in `swift_slowAlloc`
for the remaining 80 bytes. Reopen with a deeper runtime stack if
first-use cost remains material after reducing entry work.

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

### Module and consumer checks

Run [Collider's invalidation matrix](../../collider/collider-build-qualification.md#invalidation-matrix)
before and after a module change. Compare target paths, plans,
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
