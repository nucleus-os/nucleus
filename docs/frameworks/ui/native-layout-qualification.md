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
  --output "${lane}:samples=$out-samples.csv"
```

Keep all three artifacts. The run record identifies the inputs, binaries
and result digests. The CSV records trial, order, operation, metric and elapsed
nanoseconds, including warmup. The JSON summary gives nearest-rank p50,
p95, p99, maximum and count for each engine, fixture, operation and
metric. It also reports the median of the individual process medians.
Use a fresh run label for each observation. A cache hit repeats the
previous observation. Wildcard builds omit the comparison.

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

Before timing each fixture, replay two cycles and check every delivered
parent-local rectangle at every step. Compare against independent integer
row, column, equal-share and wrap calculations. Check the empty result
on removal and the original positions on remount. Fail on missing, stale
or extra frames. Reading only solver state would hide missed callbacks.
The references use single precision and Swift uses double precision.
Use exact equality here and qualify fractional cases separately.

### Timing boundaries

The `native` interval runs from construction or the first mutation through
frame delivery. For removal it covers releasing the entire tree and frame
storage. Input decoding, verification and file output stay outside it.
Record `construct` separately on mount. Use the following subdivisions
for the remaining work.

| Driver | Layout | Delivery |
| --- | --- | --- |
| [Taffy](../../../integration-tests/layout/taffy/src/main.rs) | `solve` includes edits and `compute_layout_with_measure`, with 1× rounding and in a separate run without rounding | `apply` reads every frame into retained storage |
| [Starlight and Yoga](../../../integration-tests/layout/providers/main.cpp) | `solve` includes edits and `NLSolve` at 1× | `apply` calls `NLApplyLayout` and writes callback results to retained frames |
| [FlexView](../../../integration-tests/layout/Benchmarks/LayoutBenchmarks/LayoutBenchmarks.swift) | `arrange` includes edits, measurement and `layoutIfNeeded()` | Live Swift view assignment is part of `arrange` |

The [runner](../../../collider/internal/layoutbench/benchmark.go) rotates
and reverses order across ten fresh processes per configuration and
fixture. For the feed and small tree, warm up for six cycles and measure
24 per process, giving 240 samples per operation. For the retained trees
record one mount and removal per process. Take the large tree's first
leaf sample before warmup. Then warm up for eight cycles and measure
128 per process, giving 1,280 clean calls and 2,560 samples per paired
edit or resize. Some clean calls fall below clock resolution. Use traversal
and measurement counts to qualify clean work.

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

On 2026-12-16 all five configurations passed the four fixture replays
on both hosts. The table reports **Linux / macOS** in microseconds,
using the median of ten process medians for each `native` interval.
The three reference engines deliver to frame storage. FlexView operates
on live views. Use these boundaries when interpreting the differences.

| Operation | Taffy unrounded | Taffy 1× | Starlight 1× | Yoga 1× | FlexView |
| --- | ---: | ---: | ---: | ---: | ---: |
| Feed mount | 70.3 / 75.3 | 76.5 / 79.4 | 67.1 / 59.8 | 79.2 / 75.5 | 786.5 / 994.4 |
| One row | 4.8 / 4.8 | 11.2 / 6.8 | 14.6 / 11.1 | 11.2 / 9.5 | 85.0 / 134.9 |
| All rows | 55.1 / 57.7 | 61.6 / 61.5 | 47.9 / 41.2 | 64.4 / 57.8 | 331.9 / 460.9 |
| Feed removal | 1.5 / 2.6 | 1.5 / 2.6 | 10.2 / 11.4 | 4.7 / 6.3 | 93.4 / 119.8 |
| 341 mount | 91.8 / 101.6 | 103.1 / 105.6 | 108.6 / 95.8 | 133.0 / 123.4 | 1667.9 / 2128.9 |
| 341 leaf | 3.5 / 3.5 | 15.5 / 7.1 | 19.8 / 12.5 | 11.3 / 8.8 | 5.2 / 6.8 |
| 341 resize | 44.2 / 45.8 | 56.2 / 50.0 | 72.1 / 61.3 | 94.8 / 81.6 | 622.8 / 915.4 |
| 341 removal | 2.3 / 4.2 | 2.3 / 4.3 | 17.7 / 19.0 | 6.9 / 10.7 | 167.5 / 214.2 |
| 5,461 mount | 3237.9 / 2130.6 | 3383.4 / 2228.0 | 3168.4 / 2027.7 | 3249.3 / 2483.5 | 35943.3 / 44031.7 |
| 5,461 first leaf | 18.0 / 21.9 | 228.4 / 120.2 | 302.9 / 173.2 | 146.2 / 147.5 | 7.9 / 8.3 |
| 5,461 warm leaf | 9.4 / 13.6 | 217.5 / 69.5 | 282.3 / 156.0 | 138.3 / 79.1 | 5.9 / 7.3 |
| Wrap leaf | 18.2 / 20.3 | 26.6 / 22.8 | 42.8 / 42.2 | 60.9 / 56.5 | 161.8 / 220.5 |
| Wrap resize | 23.0 / 25.9 | 31.2 / 28.3 | 43.1 / 42.6 | 61.0 / 56.9 | 158.0 / 216.1 |

### Swift solver targets

Use unrounded Taffy `solve` as the starting point for Swift logical
layout. Figures are pooled p50 / p99 in microseconds. Omit the tail
where only ten fresh samples exist. Removal has no solve interval.

| Operation | Linux | macOS |
| --- | ---: | ---: |
| Feed mount | 58.0 / 123.0 | 59.6 / 69.1 |
| One row | 4.6 / 8.4 | 4.6 / 6.4 |
| All rows | 55.0 / 98.7 | 57.5 / 67.0 |
| 341 mount | 71.2 / 115.8 | 75.5 / 83.0 |
| 341 leaf | 3.1 / 5.2 | 3.2 / 3.7 |
| 341 resize | 43.8 / 71.5 | 45.3 / 51.9 |
| 5,461 mount | 1335.1 / — | 1264.0 / — |
| 5,461 first leaf | 7.7 / — | 6.4 / — |
| 5,461 warm leaf | 4.3 / 7.9 | 4.5 / 6.0 |
| Wrap leaf | 17.9 / 40.2 | 20.0 / 25.9 |
| Wrap resize | 22.7 / 47.6 | 25.5 / 32.5 |

| Host | Local tools | Collider run |
| --- | --- | --- |
| Core i9-13900KF, Ubuntu | Clang 21, Rust 1.94.0 | `20261216T222512.176Z-2208257984` |
| M2 Ultra, macOS | Xcode 27.3, Rust 1.100.1 | `20261216T222516.658Z-2110838483` |

Preserve Swift's sparse edit cost through frame assignment. On a warm
5,461-node leaf edit, the unrounded Taffy driver spent a median 5.2 µs
on Linux and 9.1 µs on macOS reading all frames. That readback alone
exceeded the corresponding 4.3 µs and 4.5 µs solve times. This reflects
the driver's full traversal. Measure the [retained integration](#retained-integration)
against an incremental control to isolate the effect of storage.
Limit publication and pixel alignment to affected views. Check first
layout, batch invalidation and wrapping independently.

These development runs used shared desktops with normal background
applications. Repeat after changes to pins, fixtures, tools or hardware.
The [layout plan](native-layout-plan.md#comparative-layout-benchmarks)
requires matched noise trials, independent pairs and fixed practical
thresholds before drawing comparative conclusions. Real text shaping,
grid, allocation and retained memory, and React updates through native
view delivery remain open.
