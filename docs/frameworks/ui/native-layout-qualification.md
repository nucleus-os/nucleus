# Native layout qualification

Compare engines only on traces that produce the same geometry. Keep the
cost of a logical solve separate from pixel alignment and from applying
frames to live views. Use each host's own results to budget Swift layout.

## Run the controls

Run on each host with no other builds or measurements in progress. The
local release tasks require Cargo, Rust, CMake and Ninja alongside the
native toolchain. Select the exact name for the host. The following example
uses Linux. Set `lane=benchmark.layout.macos-arm64` on macOS.

```sh
lane=benchmark.layout.linux-x86_64
run=$(date -u +%Y%m%dT%H%M%SZ)
out=.nucleus/$lane-$run
NUCLEUS_LAYOUT_RUN=$run collider build "$lane" \
  --results "$out-run.json" \
  --output "${lane}:summary=$out-summary.json" \
  --output "${lane}:samples=$out-samples.csv" \
  --output "${lane}:memory=$out-memory.csv"
```

Keep all four artifacts. The run record identifies the inputs, binaries
and result digests. The samples CSV records trial, order, operation, metric and elapsed
nanoseconds, including warmup. The JSON summary gives nearest-rank p50,
p95, p99, maximum and count for each engine, fixture, operation and
metric. It also reports the median of the individual process medians.
Use a fresh run label for each observation. A cache hit repeats the
previous observation. Wildcard builds omit the comparison.

On a hybrid CPU, bind Collider and its children to one performance core
and record the logical CPU in the run label. For example, prefix
`collider build` with `taskset --cpu-list 6` on the Linux host below.
Check for competing builds throughout the observation.

The [reference recipes](../../../collider/internal/layoutbench/reference/reference.go)
build [Taffy 0.17.0](../../../integration-tests/layout/taffy/Cargo.lock)
and the two providers at the [NitroUI review revision](https://github.com/margelo/nitro-ui/tree/069a53a5bb62a13b3ad681419e7ad5a87550131a).
Use that revision's [Lynx](https://github.com/lynx-family/lynx/tree/b7eb5a809c0526bcfdca8c629848e01475f70ad9)
and [Yoga](https://github.com/react/yoga/tree/0fd2a96ea46dd2898eeeb37583ccb5bc6cf819ae)
gitlinks. Each control runs in a separate process. Applications and SDK
products link none of them.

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
| `wrap` | Mount 256 squares of side 16. Repeat a clean call, double and restore the first width, then narrow the viewport from 256 to 240 points and restore it. |
| `bar` | Move the last of 48 status items to the front. Detach it, insert it at the end and run a clean pass. Preserve identity throughout. |
| `window` | Recycle the last of 24 visible rows at the front with a new intrinsic height, then restore the original window. This measures the layout part of list reuse. |
| `words` | Change the first of 96 measured word advances, narrow the line from 320 to 224 points, restore the word and width, then run a clean pass. |
| `tracks` | Auto-place 32 rows across a max-content column and two equal fractional tracks with 8-point gaps. Change one intrinsic contribution, resize, restore and run a clean pass. |
| `siblings4`, `siblings256` | At depth one, widen and restore the first child and then the last. The first edit moves every later sibling. The last moves none. |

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

The pinned NitroLayout providers expose flexbox. Run grid on Taffy in
both rounding modes and the current Swift `GridView`. This gives 48
supported combinations across ten fixtures per host. Use explicit word
metrics to isolate wrapping and invalidation. Qualify text shaping, glyph
breaking and the live virtual list separately in the application.

### Geometry

Before timing, replay two cycles of every fixture and check every delivered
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

The resulting JSON maps each fixture name to its frame stream. Each step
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
call. Keep their sum for comparisons so eager invalidation counts. Swift
sets its root frame during mutation. The other drivers pass viewport
constraints to the solver. A phase with no edits still pays for the clock.

| Driver | Layout | Delivery |
| --- | --- | --- |
| [Taffy](../../../integration-tests/layout/taffy/src/main.rs) | `solve` includes edits and `compute_layout_with_measure`, with 1× rounding and in a separate run without rounding | `apply` reads every frame into retained storage |
| [Starlight and Yoga](../../../integration-tests/layout/providers/main.cpp) | `solve` includes edits and `NLSolve` at 1× | `apply` calls `NLApplyLayout` and writes callback results to retained frames |
| [FlexView and GridView](../../../integration-tests/layout/Benchmarks/LayoutBenchmarks/LayoutBenchmarks.swift) | `arrange` includes edits, measurement and `layoutIfNeeded()` | Live Swift view assignment is part of `arrange` |

The [runner](../../../collider/internal/layoutbench/benchmark.go) rotates
and reverses order across 20 fresh processes per configuration and
fixture. For the feed and small tree, warm up for six cycles and measure
24 per process, giving 480 samples per operation. For the retained trees
record one mount and removal per process. Take the large tree's first
leaf sample before warmup. Then warm up for eight cycles and measure
128 per process, giving 2,560 calls per single operation and 5,120 per paired
edit or resize. Some clean calls fall below clock resolution. Use traversal
and measurement counts to qualify clean work.

Pair adjacent trials in launch order within each engine, fixture,
operation and metric. The ten differences between process medians give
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

When the [two public modules](native-layout-plan.md#public-library) land,
build independent clients from the staged package on macOS and Linux.
Check the selected products, compiler inputs, linked libraries and
runtime loads against these expected layout dependencies.

| Client selection | Expected layout modules | Behavior to exercise |
| --- | --- | --- |
| `AufbauCore` | `AufbauCore` | Supply storage and measurements using only the public host API. |
| `Aufbau` | `Aufbau`, `AufbauCore` | Use the owned tree and shared types through one import. |
| `Nucleus` after integration | `AufbauCore` | Lay out retained views without the owned tree library. |
| `NucleusNitroUI` after integration | `AufbauCore` | Run Swift and React roots through the same retained host. |
| `Nucleus` and `Aufbau` together | One of each layout module | Use the same core style value with an owned tree and a retained view. Check type identity and a single linked solver. |

Run separate benchmarks for a compact fixture host importing only
`AufbauCore` and an owned tree importing only `Aufbau`. Keep identical
proposals, measurements and mutations. Report construction, solve,
changed-result iteration and teardown for each. Check geometry and changed
sets before comparing timings. Keep both executables independent of UI.
Differences here include storage policy and access costs.

## Retained integration

After measuring the standalone paths, compare the same NucleusUI workload
with two storage arrangements. Build each as a separate executable so
the direct integration cannot acquire the owned tree through the control.

| Path | Storage and work charged |
| --- | --- |
| Separate tree control | The benchmark adds an `Aufbau` tree to the live views. Forward only actual mutations and apply only changed results back to views. Charge identity mapping, synchronization, measurement and delivery. |
| Direct integration | NucleusUI implements the public `AufbauCore` host interface over its retained views. Use the views' caches and apply changed results during the same scheduled layout pass. |

Keep the separate tree inside the control executable. Use the same
solver revision, style, proposals, leaf metrics, edit order and logical
precision. Start both view timers before mutating a view and stop after
assigning the final changed frame or releasing the root. Include all work
needed to keep the two representations in sync in the control. Give
both paths the same opportunities to skip clean work. Compare against
the original FlexView measurements separately.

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

Test optimized external consumers and the actual NucleusUI shipping
configuration. For the same host and workload, inspect specialization
and profile child access, cache lookup and measurement calls across the
`AufbauCore` boundary. Check dispatch costs, allocations and binary size
before committing to any [inlining or layout guarantees](../native-framework-architecture.md#invariant).
Use the [paired comparison rules](native-layout-plan.md#comparative-layout-benchmarks)
for latency and memory. Attribute a gain to retained storage only when
the direct path beats the separate tree control on matched work. Report
neutral results and regressions even when the standalone solver is fast.

## Initial measurements

On 2026-12-16 Chromium 159.0.8154.59 passed all ten fixtures. Both native
hosts passed all 48 supported combinations. The provider gitlinks matched
the NitroUI review revision. Each host produced 920 timing summaries,
2,057,000 raw phase and interval samples including warmup and 21,729
memory records including baselines. A new observation reused the same
release executables. The browser task also stayed cached.

| Host | Local tools and conditions | Collider run |
| --- | --- | --- |
| Core i9-13900KF, Ubuntu | Clang 21, Rust 1.94.0, logical CPU 6 | `20261216T225934.883Z-4162243475` |
| M2 Ultra, macOS | Xcode 27.3, Rust 1.100.1, default scheduler | `20261216T230007.957Z-2709973699` |
| Linux Chromium | Headless, offline, software rendering | `20261216T225622.646Z-1880988682` |

Both desktops ran normal background applications. Exclude earlier
observations that overlapped other builds. Check the toolchain, fixture
and host conditions before reusing these results.

The table gives **Linux / macOS** in microseconds using the median of
20 process medians for each `native` interval. Reference engines deliver
to frame storage. Swift assigns live views using FlexView or, for the
two grid rows, GridView. Dashes mark unsupported cases.

| Operation | Taffy unrounded | Taffy 1× | Starlight 1× | Yoga 1× | NucleusUI |
| --- | ---: | ---: | ---: | ---: | ---: |
| Feed mount | 69.8 / 76.4 | 76.1 / 78.7 | 65.1 / 60.2 | 79.5 / 74.0 | 785.1 / 990.4 |
| One row | 4.9 / 4.9 | 11.3 / 6.9 | 14.7 / 11.1 | 11.3 / 9.5 | 85.1 / 132.0 |
| All rows | 55.6 / 58.7 | 62.0 / 60.9 | 47.9 / 41.7 | 64.4 / 56.8 | 332.0 / 453.1 |
| Feed removal | 1.5 / 2.7 | 1.6 / 2.6 | 9.9 / 11.4 | 4.7 / 6.2 | 93.4 / 118.8 |
| 341 mount | 89.1 / 101.2 | 100.7 / 106.7 | 113.5 / 96.5 | 133.3 / 124.3 | 1659.7 / 2132.5 |
| 341 leaf | 3.6 / 3.6 | 15.2 / 7.2 | 19.6 / 12.5 | 11.3 / 8.8 | 5.2 / 6.8 |
| 341 resize | 44.8 / 46.0 | 56.7 / 50.1 | 72.5 / 61.9 | 94.6 / 82.1 | 621.9 / 910.7 |
| 341 removal | 2.4 / 4.4 | 2.4 / 4.4 | 18.4 / 19.1 | 7.1 / 10.7 | 167.6 / 213.6 |
| 5,461 mount | 2774.0 / 2103.1 | 2985.8 / 2204.7 | 2824.6 / 2020.5 | 3103.6 / 2460.5 | 35114.2 / 43622.0 |
| 5,461 first leaf | 21.1 / 19.4 | 223.2 / 112.5 | 300.8 / 168.6 | 126.0 / 134.8 | 7.1 / 8.2 |
| 5,461 warm leaf | 9.8 / 13.5 | 214.0 / 69.3 | 273.2 / 156.2 | 120.0 / 79.3 | 5.9 / 7.5 |
| Wrap leaf | 18.1 / 20.6 | 26.7 / 23.1 | 42.9 / 42.5 | 60.7 / 57.2 | 161.4 / 220.3 |
| Wrap resize | 22.9 / 26.1 | 31.3 / 28.6 | 43.2 / 42.9 | 60.8 / 57.3 | 157.7 / 215.8 |
| Bar reorder | 3.7 / 3.8 | 5.3 / 4.2 | 8.2 / 6.5 | 10.4 / 9.0 | 67.7 / 95.8 |
| Bar detach | 3.7 / 3.7 | 5.3 / 4.1 | 8.0 / 6.4 | 10.1 / 8.6 | 38.8 / 56.1 |
| Bar insert | 3.7 / 3.8 | 5.3 / 4.2 | 8.2 / 6.7 | 10.4 / 8.8 | 21.0 / 34.4 |
| Recycle to front | 2.8 / 2.5 | 3.6 / 2.8 | 4.9 / 4.0 | 7.0 / 5.8 | 35.8 / 50.7 |
| Recycle to back | 2.8 / 2.5 | 3.6 / 2.8 | 4.9 / 4.0 | 7.0 / 5.8 | 33.9 / 48.1 |
| Word width | 9.5 / 9.8 | 12.8 / 10.6 | 19.2 / 15.7 | 32.2 / 28.3 | 68.5 / 97.4 |
| Word reflow | 11.2 / 12.0 | 14.6 / 12.9 | 19.0 / 16.2 | 32.1 / 28.3 | 67.5 / 96.0 |
| Shared track | 31.2 / 29.9 | 34.3 / 30.8 | — | — | 146.6 / 172.2 |
| Grid resize | 30.0 / 28.8 | 33.2 / 29.6 | — | — | 109.4 / 132.1 |
| First of 4 | 0.75 / 0.67 | 0.93 / 0.71 | 1.1 / 0.88 | 1.3 / 1.1 | 4.5 / 6.3 |
| Last of 4 | 0.74 / 0.67 | 0.92 / 0.71 | 1.1 / 0.92 | 1.3 / 1.1 | 3.7 / 5.5 |
| First of 256 | 17.5 / 20.9 | 25.7 / 23.4 | 40.5 / 40.3 | 52.7 / 47.8 | 166.4 / 236.2 |
| Last of 256 | 17.5 / 20.9 | 25.7 / 23.4 | 40.5 / 40.8 | 52.6 / 47.4 | 101.2 / 161.4 |

### Retained memory

For the 5,461-node tree, compare the final warm leaf edit with the next
step, removal. Figures are **Linux / macOS**. The heap columns show
deltas from the process baseline. Peak RSS includes the whole process.

| Driver | Allocation requests on edit | Mounted heap (MiB) | After removal (bytes) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Taffy unrounded | 22 / 22 | 6.88 / 6.90 | 6,720 / 0 | 9.91 / 9.52 |
| Taffy 1× | 22 / 22 | 6.88 / 6.90 | 6,720 / 0 | 10.07 / 9.52 |
| Starlight 1× | 6 / 6 | 4.93 / 4.92 | 26,032 / 592 | 10.14 / 8.17 |
| Yoga 1× | 6 / 6 | 4.73 / 4.88 | 14,656 / 0 | 10.14 / 7.23 |
| FlexView | 22 / 18 | 11.44 / 12.47 | 144,912 / 183,184 | 34.44 / 20.89 |

In the last one-row feed update, both hosts recorded eight intrinsic
calls for Taffy, two each for Starlight and Yoga, and 68 for FlexView.
Each driver counts its own measurement boundary. Check repeated proposals
and invalidation scope in the retained host before optimizing arithmetic.

### Swift solver targets

Use unrounded Taffy `solve` as the starting point for Swift logical
layout. Figures are pooled p50 / p99 in microseconds. Omit the tail
where only 20 fresh samples exist. Removal has no solve interval.
The last column gives **Linux / macOS** same-build noise on the
process median. Keep the unrounded values in the JSON for comparisons.

| Operation | Linux | macOS | Noise |
| --- | ---: | ---: | ---: |
| Feed mount | 58.6 / 97.6 | 60.7 / 68.0 | 11.9% / 0.8% |
| One row | 4.7 / 7.2 | 4.7 / 4.9 | 1.3% / 1.4% |
| All rows | 55.4 / 84.9 | 58.5 / 67.8 | 0.5% / 0.7% |
| 341 mount | 71.6 / 84.6 | 76.2 / 87.5 | 0.7% / 3.5% |
| 341 leaf | 3.2 / 3.7 | 3.3 / 4.3 | 0.3% / 2.6% |
| 341 resize | 44.4 / 58.9 | 45.4 / 53.8 | 0.7% / 3.6% |
| 5,461 mount | 1176.5 / — | 1274.6 / — | 3.9% / 4.8% |
| 5,461 first leaf | 6.6 / — | 6.6 / — | 33.3% / 34.4% |
| 5,461 warm leaf | 4.3 / 5.1 | 4.5 / 6.1 | 2.0% / 0.9% |
| Wrap leaf | 17.9 / 21.3 | 20.3 / 26.6 | 0.9% / 0.2% |
| Wrap resize | 22.7 / 27.0 | 25.8 / 33.0 | 1.1% / 0.2% |
| Bar reorder | 3.7 / 4.5 | 3.7 / 3.9 | 0.9% / 1.1% |
| Bar detach | 3.6 / 4.8 | 3.7 / 3.8 | 0.8% / 0.0% |
| Bar insert | 3.7 / 4.4 | 3.7 / 3.9 | 0.8% / 0.0% |
| Recycle to front | 2.7 / 3.4 | 2.5 / 2.7 | 0.2% / 0.0% |
| Recycle to back | 2.7 / 3.3 | 2.5 / 3.2 | 0.5% / 0.8% |
| Word width | 9.4 / 10.8 | 9.7 / 12.9 | 7.2% / 5.6% |
| Word reflow | 11.1 / 13.2 | 12.0 / 15.8 | 5.6% / 5.6% |
| Shared track | 31.1 / 42.7 | 29.8 / 36.9 | 1.3% / 5.2% |
| Grid resize | 29.9 / 40.8 | 28.6 / 36.3 | 1.0% / 4.9% |
| First of 4 | 0.72 / 0.79 | 0.63 / 0.83 | 1.5% / 0.2% |
| Last of 4 | 0.72 / 0.74 | 0.63 / 0.88 | 1.9% / 0.2% |
| First of 256 | 17.2 / 20.0 | 20.6 / 27.2 | 1.6% / 0.2% |
| Last of 256 | 17.3 / 20.1 | 20.6 / 27.3 | 1.8% / 0.4% |

For the first solver comparison use a 5% practical threshold on the
process median, with the larger observed noise allowance taking
precedence. Keep per-host and per-operation results separate. The first
leaf edit varied by more than 33% on both hosts. Collect more independent
cold starts before fixing a first-edit budget. Confirm these initial
targets at the selected platform pin before freezing acceptance budgets.

Preserve Swift's sparse edit cost through frame assignment. On a warm
5,461-node leaf edit the unrounded Taffy driver spent a median 5.6 µs
on Linux and 8.9 µs on macOS reading all frames. That readback alone
exceeded the corresponding 4.3 µs and 4.5 µs solve times. Compare
[retained integration](#retained-integration) with incremental delivery.
Limit publication and pixel alignment to affected views.

The first and last edits in a row of 256 took almost identical time in
unrounded Taffy. In FlexView the first cost more because the edit moves
255 other views. Profile the sibling scan and frame assignment separately
when evaluating [Swift SIMD](native-layout-plan.md#cpu-and-gpu-experiments).
Neither comparison measures a vectorized implementation.
