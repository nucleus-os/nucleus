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
and result digests. The CSV records trial, order, operation and elapsed
nanoseconds, including warmup. The JSON summary gives nearest-rank p50,
p95, p99, maximum and count for each engine, fixture and operation.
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

The [fixture generator](../../../collider/internal/layoutbench/fixture.go)
supplies integer boxes, parent indices and ordered edits to every driver.
Before timing a fixture, replay the first layout and one full edit cycle
outside the sample population. Check every parent-local rectangle at
each step against the expected row and wrap positions. Require exact
equality. Stop on the first mismatch or incomplete result.

- **Tree.** Four children per container, six levels below the root, 5,461
  boxes. Lay out at 8,192 points wide, repeat unchanged, then widen the
  final leaf from one point to two and restore it. No sibling moves.
- **Wrap.** Place 256 squares of side 16 in a 256-point row with wrapping.
  Repeat unchanged, double the first item's width and restore it, then
  narrow the viewport to 240 and restore it. Check the resulting line
  breaks. Report item edits and viewport changes separately.

| Driver | Interval |
| --- | --- |
| [Taffy](../../../integration-tests/layout/taffy/src/main.rs) | Style change through `compute_layout` on a retained `TaffyTree`. Run once with rounding to whole points and once with rounding disabled. |
| [Starlight and Yoga](../../../integration-tests/layout/providers/main.cpp) | NitroLayout style change through `NLSolve` at one pixel per point. Call `NLApplyLayout` after timing to acknowledge results before the next edit. |
| [FlexView](../../../integration-tests/layout/Benchmarks/LayoutBenchmarks/LayoutBenchmarks.swift) | Change the basis or root frame and call `layoutIfNeeded()` on live Swift views. This includes measuring items and assigning frames. |

Tree construction, input decoding, frame checks, output and teardown
stay outside these intervals. The first layout starts with an unsolved
tree. A clean pass changes nothing. The references use single precision
and Swift uses double precision. Whole-point results agree at both
rounding settings. Fractional cases need their own comparison.

The [runner](../../../collider/internal/layoutbench/benchmark.go) rotates
and reverses process order over ten trials. Each process records its first
layout, warms up for eight cycles and measures 128 cycles. Pool by operation
for exploration only. This gives 10 first layouts, 1,280 clean calls and
2,560 samples per paired edit or resize on each fixture. Some clean calls
fall below clock resolution. Check clean work with traversal and measurement
counters before setting a time budget.

## Initial measurements

On 2026-12-16 all five configurations passed both geometry checks on each
host. Values are microseconds. The first column of timings gives the tree's
first layout p50. Each warm column gives p50 / p99. The first-layout sample
is too small to estimate its tail.

| Host | Control | Tree first | Tree leaf | Wrap leaf | Wrap resize |
| --- | --- | ---: | ---: | ---: | ---: |
| Linux | Taffy unrounded | 1210.2 | 4.2 / 7.3 | 17.9 / 33.9 | 22.7 / 40.6 |
| Linux | Taffy 1× | 1461.6 | 207.9 / 224.8 | 26.5 / 46.7 | 31.2 / 53.5 |
| Linux | Starlight 1× | 1438.8 | 302.6 / 326.3 | 45.6 / 54.1 | 45.7 / 55.5 |
| Linux | Yoga 1× | 1787.4 | 136.7 / 147.3 | 57.6 / 67.2 | 57.7 / 67.5 |
| Linux | FlexView with frames | 21458.3 | 5.7 / 5.8 | 161.3 / 174.2 | 157.6 / 180.5 |
| macOS | Taffy unrounded | 1275.7 | 4.3 / 5.9 | 20.3 / 25.7 | 25.7 / 32.6 |
| macOS | Taffy 1× | 1364.3 | 62.6 / 70.3 | 22.8 / 30.0 | 28.2 / 36.3 |
| macOS | Starlight 1× | 1116.3 | 154.6 / 164.2 | 41.6 / 50.3 | 42.0 / 49.9 |
| macOS | Yoga 1× | 1551.2 | 78.7 / 88.4 | 53.4 / 62.5 | 53.4 / 62.3 |
| macOS | FlexView with frames | 29349.6 | 7.1 / 7.3 | 221.6 / 233.7 | 217.3 / 229.5 |

| Host | Local tools | Collider run |
| --- | --- | --- |
| Core i9-13900KF, Ubuntu | Clang 21, Rust 1.94.0 | `20261216T221130.000Z-1881004417` |
| M2 Ultra, macOS | Xcode 27.3, Rust 1.100.1 | `20261216T221133.584Z-1562552466` |

Use the unrounded Taffy row on each host as the initial p50 and p99
target for Swift logical layout. A sparse edit should touch only its
dependency path. The change in Taffy timing with rounding enabled makes
a full-tree pixel alignment pass especially important to avoid. Measure
the cost of aligning changed edges at publication separately. Preserve
the existing Swift sparse-edit cost including frame assignment when
integrating the solver. Prioritize first layout and wrap reflow for
end-to-end improvement.

These development runs used shared desktops with normal background
applications. They establish working targets. The [layout plan](native-layout-plan.md#comparative-layout-benchmarks)
requires matched noise trials, independent pairs and fixed practical
thresholds before drawing comparative conclusions. Repeat after changes
to pins, fixtures, tools or hardware. Intrinsic text, grid, allocation
and retained memory, full provider delivery and application workloads
remain open.
