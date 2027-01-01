# Native layout qualification

Compare engines only on traces that produce the same geometry. Keep the
cost of a logical solve separate from pixel alignment and from applying
frames to live views. Judge a frame by its work counts first, then by
the whole interval from mutation to presentation on the physical
display its GPU drives.

This document holds the maintained checks, latest results, rules and
open questions for native layout, text reflow, resize, publication and
Mac presentation. The native performance effort is closed. Experiment
records live in repository history. [Open and unmeasured](#open-and-unmeasured)
states when the work resumes. Renderer cost belongs to the [native](../../graphics/native-render-qualification.md)
and [application](../../graphics/application-render-qualification.md)
render qualifications and to [render benchmarking](../../graphics/render-benchmarking.md).

## Maintained checks

Run each lane on the machine that owns it. Coordinate display use
before a lane that takes the seat and pass `--interrupt-desktop`.
Physical lanes run at a fixed refresh rate under ordinary desktop load,
with automatic clocks, no profiler and no competing build. Offscreen
and virtual lanes judge correctness only.

### Run the controls

The layout lanes compare BitmeadowUI with Taffy, Starlight and Yoga and
need Bun, Cargo and Rust. On macOS omit the affinity.

- Run with no other build or measurement in progress and discard a
  trial that overlaps one. Use a fresh `BITMEADOW_LAYOUT_RUN` label: a
  cache hit repeats a prior observation. Pin one performance core and
  record it. The Linux results use CPU 6.
- The [reference recipes](../../../collider/internal/layoutbench/reference/reference.go)
  build [Taffy 0.17.0](../../../integration-tests/layout/taffy/Cargo.lock)
  and the two providers at the [NitroUI 0.6.1 platform pin](../nitro-ui/nitro-ui-upstream-compatibility-plan.md#phase-1--reproduce-the-dependency-set).
- Every cross-engine timing lane requires the [binding check](../../../collider/internal/layoutbench/reference/bindings.go).
- Export CSVs with `--output` below `.bitmeadow`. Never overwrite the
  [frozen targets](#swift-solver-targets).

| Comparison | Lane | Report |
| --- | --- | --- |
| Live | `benchmark.layout.$host` | `layout.retained.$host` |
| Solver | `benchmark.layout-solve.$host` | `layout.solve.$host` |
| Same views | `benchmark.layout-views.$host` | `layout.views.$host` |
| All three and the diagnostic replay | — | `layout.opportunities.$host` |

Build a report with `taskset --cpu-list 6 collider build "$report"
--results "$out-run.json" --output "$lane:summary=$out-summary.json"`,
adding the lane's `samples` and `memory` and the report's `scorecard`.
For a repeat, set `BITMEADOW_LAYOUT_REPEAT` to the first summary.

### Workloads and timing

Cover the five operations of the [NitroUI benchmark](https://nitro-ui.com/docs/layout-engine#starlight-and-yoga-benchmarks)
and the five of the [original comparison](https://github.com/margelo/nitro-ui/pull/623)
as native reconstructions. The live driver runs these 15 [fixtures](../../../collider/internal/layoutbench/fixture.go)
in 71 combinations.

| Fixture | Work per cycle |
| --- | --- |
| `feed32` | Mount 32 rows, 193 nodes. Update row 17, update all 32 in one batch, remove the feed. |
| `tree341` | Mount four levels. Widen the last leaf, resize the root from 1,024 to 768 points, remove the tree. |
| `tree`, `cold` | Mount 5,461 nodes and widen the last leaf as a separate first edit. `tree` continues with a clean call and two opposite width edits. `cold` tears down in a fresh process. |
| `wrap` | Mount 256 squares of side 16. Clean call, double and restore the first width, narrow the viewport from 256 to 240 points and restore it. |
| `bar`, `window` | Move the last of 48 status items to the front, detach and reinsert it. Recycle the last of 24 visible rows at the front with a new intrinsic height. |
| `words`, `shaped` | Change the first of 96 word advances, narrow the line from 320 to 224 points, restore both, run a clean pass. `shaped` uses real labels and the [shaping callback](../../../integration-tests/layout/shaping/shape.cpp). |
| `tracks`, `spans` | Auto-place 32 rows across a max-content column and two fractional tracks. Change one intrinsic contribution, resize, restore. `spans` adds a flex row across both fractional tracks. |
| `siblings4`, `siblings256` | Widen and restore the first child, then the last. The first moves every later sibling. The last moves none. |
| `limits`, `percentages` | Resize three clamped 100-point items from 316 to 256 to 376 and back. Resize nested 25% and 75% shares from 320 to 448 and back. |

**Geometry.** Before timing, replay two cycles of each fixture and check
every delivered parent-local rectangle against independent integer
calculations. Fail on missing, stale or extra frames. Linux also
requires the [Chromium replay](../../../integration-tests/layout/browser/geometry.js),
`layout-reference.chromium.linux-x86_64`. Keep the [negative controls](../../../collider/internal/layoutbench/fixture_test.go).

**Timing.** The `native` interval runs from construction or the first
mutation through frame delivery, or through release of the whole tree.
Live `native` delivers to real views and the references write retained
frame storage: report that with the score. The [runner](../../../collider/internal/layoutbench/benchmark.go)
rotates order across 20 trials, one fresh process each, and `cold`
groups 15 launches per trial. Count allocations in a separate process
with the [allocation probe](../../../integration-tests/rendering/Benchmarks/BenchmarkMetricsC/AllocationProbe.c).

### Swift solver targets

The [frozen targets](../../../integration-tests/layout/Reference/targets.csv)
record median, p99 and same-build allowance for 38 operations on both
hosts: unrounded Taffy `solve` for logical layout, its `native` series
for removal and the Swift `native` series for the live budget.

Subtract the reference trial median from the matching Swift trial
median and bootstrap the median difference over the 20 matched trials.
Classify a difference only if the whole 95% interval clears the largest
of 5%, both same-build allowances and the frozen allowance. A repeated
win needs the same operation to win twice. Collect [independent candidate pairs](native-layout-plan.md#comparative-layout-benchmarks)
before calling a gain. The retired standalone drivers missed the
unrounded Taffy targets on both hosts.

### Solver comparison inside BitmeadowUI

The `layout-solve` configuration adds only `-DLAYOUT_SOLVE` to the
ranked build. `RetainedSolve` stamps the end of logical placement and
of frame assignment. The [reader](../../../collider/internal/layoutbench/benchmark.go)
rejects extra passes, missing placement on dirty operations and any
delivery on clean calls or removal. Use the [solver card](../../../collider/internal/layoutreport/scorecard.go)
for 33 common and six grid operations. Rank removals under `native`.

### Reference engines on the same views

In validation executables only, `LAYOUT_SUBSTITUTION` runs the same
BitmeadowUI hierarchy, callbacks, scheduling and teardown with one engine
at a time. Charge each reference for building and synchronizing its
tree, crossing the language boundary and finding changed views. Before
timing, compare each delivery with a fresh native hierarchy.

### Live view workloads

The [additional workloads](../../../collider/internal/layoutbench/workloads.go)
attribute work in the retained host and carry no ranking. Build
`benchmark.layout-workloads.$host` under the live run's affinity, with
`layout.diagnose.$host` for attribution. Keep nested stretch at 16 and
64 levels as controls: 64-level launches cluster near 8.4 and 9.3 ms.

### Replay and attribution

The [diagnostic replay](../../../collider/internal/layoutbench/diagnostics.go)
compares release, counter, phase-clock and split results. Instrumented
times locate work and never rank it.

- Require all 15 geometry traces and the 153-line change record. Reject
  missing invalidation, omitted deliveries and stale attachments even
  when geometry matches. Check the 931 live steps against fresh views.
- Compare one flush with a fresh tree in the same final state, and
  again with a size query between edits. Check a query during
  construction, a detached branch and a transfer between roots.
- `layout.replay.$host` shapes 96 labels and one paragraph on mount and
  nothing on a clean pass.
- Run the [generated trees](../../../frameworks/ui/Tests/UITests/GeneratedLayoutTests.swift)
  for any change to a container and [`ViewLinkTests`](../../../frameworks/ui/Tests/UITests/ViewLinkTests.swift)
  on every toolchain change. Keep `sanitize.address.core-view-links` and
  `core-layout-lifetime` for changes to teardown or recursion.

### Application layout comparison

The UI suites compare layout behavior with AppKit and reproduce the
arrangements of the public samples, [UI Basics](https://github.com/bitmeadowhq/samples/tree/ed43e65/ui-basics)
among them, without the samples checkout.

- The [application cases](../../../frameworks/ui/Tests/UITests/LayoutTests.swift)
  cover the stretching default and a short button offered 744 points.
- The [Mac stack comparison](../../../platforms/macos/Tests/MacHostTests/MacStackLayoutTests.swift)
  matches all four [stack distributions](bitmeadow-ui-api-contract.md#layout-model)
  to `NSStackView`. Check the size AppKit actually offers first.
- The [membership and interaction tests](../../../frameworks/ui/Tests/UITests/AccessibilityTests.swift)
  change the siblings of a field under Japanese composition. Identity,
  focus, marked text, selection and scroll offset survive.
- All 409 generated histories match a fresh solve after every edit. The
  [custom container tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
  check skipped callbacks and delivery order.
- The shell's [bar](../../../desktop/shell/Tests/ShellProductTests/BarViewTests.swift)
  and [shortcut](../../../desktop/shell/Tests/ShellProductTests/ShortcutGuideTests.swift)
  tests hold a centered widget and a [shared action edge](../../desktop/shell/shell-architecture.md#shortcut-alignment).

### Public module boundaries

Check the [public authoring client](../../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift)
and [browser fixture](../../../integration-tests/wasm-app/main.swift)
on Linux through `import Bitmeadow`. Build `test.UITests.$host`,
`test.wasm-app.$host`, `test.PublicSourceContractTests.$host` and
`sdk.release-check.$host`. Use the [baseline procedure](../../architecture/system-architecture-qualification.md#baseline-review)
for any public change.

### Module and consumer checks

Run [Collider's invalidation matrix](../../collider/collider-build-qualification.md#invalidation-matrix)
before and after a module change. An internal solver edit rebuilds
BitmeadowUI and relinks its clients. A reference engine or report edit
reruns only its comparisons. An application using `Bitmeadow` holds one
solver and no reference engine or NitroUI. Run the [application lifetime cases](../../architecture/system-architecture-qualification.md#application-lifetime-and-native-layout)
and the [browser replay](../../platforms/web/web-platform-qualification.md#browser-application-host),
and verify [staged consumers](../../collider/collider-build-qualification.md#native-sdk-delivery).

### Mutation to presentation

Check the [structural contract](bitmeadow-ui-api-contract.md#structural-performance-contract)
across layout, publication and rendering in one Swift application. The
[list](../../../integration-tests/rendering/Sources/MutationScenes/MutationList.swift)
sits under glass in a fullscreen [window](../../../integration-tests/rendering/Sources/RendererScenes/MutationWindow.swift).
After 18 warmup edits it repeats a same-size text edit, a wrap or unwrap
and a four-point translation 120 times each and ends with an unchanged
turn. Small has four rows beside 100 static tiles, Large 10,000 tiles
and Rows ten rows. Plain removes the glass. Motion runs 360 moves.

| Lane | Filter | Must show |
| --- | --- | --- |
| `gpu-drm.linux-x86_64`, `apple-gpu.GPUViewportTests.macos-arm64` | `mutationMatchesFreshScene` | Six successive states per case match independent geometry and a cold 2× redraw byte for byte. A rejected edit leaves revision and paint count intact. Layers and paint registrations return to baseline. |
| `session-kms.linux-x86_64` | `mutationStaysOnOneOutput` | Edits on one of two virtual outputs cause no frame attempt and no presentation on the other. |
| `session-seat.linux-x86_64`, `mac-display.macos-arm64` | `ApplicationSceneTests/mutationToPresentation`, `windowFrameTiming` | Every edit reaches submission, retirement and an attributed presentation. Work per edit matches [retained frame results](#retained-frame-results). |

**Gate.** At fixed impact, unrelated content adds no work proportional
to its size in any stage. A translation reuses drawing. A clean turn
publishes nothing. Teardown returns resources to baseline.

Take percentiles of whole intervals from the Swift mutation to the
first attributed presentation. Keep discards out of latency. On the Mac
check `launch=workspace`. Repeat with mixed roots in [native layout Phase 6](native-layout-plan.md#phase-6--qualify-mixed-roots-and-incremental-work).

### Large table updates

`ApplicationSceneTests/aTableChanges` runs the [1,920-label table](../../../integration-tests/rendering/Sources/MutationScenes/LabelTable.swift)
on both physical lanes. After 97 warmup steps it changes 120, 240 or
360 labels on each of 250 steps while a marker moves along the bottom.
Require 250 retired submissions with zero full plans, full view
snapshots, new registrations, label repaints and glyph misses. Report
callback to submission against the display period separately. Run
`mutationToPresentation` and `scrollAfterIdle` in the same launch.

### Fresh scene and glyph comparisons

Run `--filter GPUViewTests` in `apple-gpu.GPUViewportTests.macos-arm64`,
with Metal API and GPU validation, and in `gpu-drm.linux-x86_64`. Both
use [TablePixels](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift).

- **Table.** At 1×, 1.5× and 2× each of 250 warmed steps matches an
  independently published scene with isolated text byte for byte. The
  live side keeps its plan, creates no registration, repaints no label
  and misses no glyph.
- **Glyphs.** `glyphsMatchIsolatedText` compares mixed scripts,
  ligatures, emoji and truncated, wrapped and aligned cells with freshly
  painted labels at eleven scales from 1× to 4×. Metal alone may differ
  by one byte at 3.5× and six at 4× in the wrapped Arabic cells.
- **Residency.** `glyphResidency` cycles eight variants of twenty labels
  at 2×. Require no label repaints and no misses on the second cycle.

### Resize replay

Run `--filter 'resize(Table|Publication)'` in the same two GPU lanes.
`resizeTable` compares a retained table at every step with a new table
that has its own UI context, registries and output history, at 1×,
1.5× and 2×, on a fixed target and on one that follows the requested
size. After the first step require zero paragraphs, recordings,
registrations and paint bytes. An exact repeat submits nothing.
`resizePublication` holds the first reader while all 1,920 cells move
and resize. Each publication changes exactly 1,920 identities with no
new view snapshot or registration. The [width tests](../../../frameworks/ui/Tests/UITests/TextWidthSpanTests.swift)
compare reflow with fresh layouts across widths and break modes.

### Resize render cost profile

`resizeRender` cycles the warmed table through five fitting widths from
1,900 to 2,560 points at 2×, ten warmup and 80 measured steps, on a
target that follows each size and on a fixed one. Run `collider test
deployed-gpu-drm.linux-x86_64 --filter gpuDRM_resizeRender`. To count
instructions, run that lane's program under Callgrind 3.27.1 around
`TablePixels.measured` and divide `LinuxRenderer.render`, less the
completion poll that spins only under Callgrind, by 80. The Mac GPU
lane builds without cross-module optimization: compare it only with
the matching Linux lane.

### Resize on the display

On `mac-display.macos-arm64`, `resizeCost` grows and shrinks the table
in 80 steps of 4 × 3 points at 50, 25 and 16 ms spacing, then enters
and exits fullscreen. AppKit coalesces sizes, so count submissions.
`denseResize` captures one animated size change: require intermediate
images and stable, aligned endpoints independently. `windowTransitions`,
`interruptedTransitions` and `liveResize` check reversal and alignment.
Reject an unattended run with no drag events. On the Linux seat lane,
`resizeAndTurnoverAfterIdle` matches every size change to a flip.

### Resuming after idle

`ApplicationSceneTests/scrollAfterIdle` runs on both physical lanes.
After warmup the app requests no frames for at least two seconds. Each
of 720 steps then moves a 24-row list one point. Require 720 retired
submissions without duplicates or discards. With `--repeat 3`, read
`over_half_period` and `longest_run` for the [backlog](#where-a-backlogged-scroll-waits)
and keep that check descriptive. On the Mac lane, `metalResume` and
`editAfterIdle` use an [AppKit control](../../../integration-tests/mac-host/Fixtures/MacHostFixtureApp/DisplayControl.swift)
with no scene processing. An edit after a rest is recorded `untimed`.

### Linux frame wake and main turn

Run `collider test session-seat.linux-x86_64 --filter aTableChanges
--trace --interrupt-desktop`. Add `--trace-markers=false` for a
kernel-only control and `--trace-stacks` for attribution, reading
proportions and not times. A turn runs from the first main-thread run
after sleep before `bitmeadow.window_scene.publish` through the first
sleep after `bitmeadow.accessibility.publish`. Query
`GetRegisteredEvents` on the fixture's session bus before motion.

## Current results

Studio is the M2 Ultra at 5120 × 2880 backing and 120 Hz. Air is the M5
MacBook Air on its own 60 Hz panel. Linux is the i9-13900KF with the
RTX 4090 at 3840 × 2160 and 120 Hz. Mac display figures use the SDK
build and Linux seat figures the deployed build, on the physical
display. Linux presentation times are compositor estimates. A figure
comes from one launch or a few under ordinary load.

### Layout performance

Layout optimization closed on December 29, 2026. The former targets of
30/36 same-view leads and a lead on every live operation were unmet and
retired. Use the scorecard and the [frozen budgets](#swift-solver-targets)
as regression controls for native layout and the NitroUI provider.

### Linux scorecard

Linux x86_64, Swift 6.4.4, CPU 6, deployed build, December 29, 2026.
Each triple gives wins / losses / unresolved against all controls.

| Comparison | First | Repeat | Repeated wins |
| --- | ---: | ---: | ---: |
| Live common | 22 / 7 / 7 | 21 / 6 / 9 | 21/36 |
| Live grid | 6 / 0 / 0 | 6 / 0 / 0 | 6/6 |
| Same views common | 28 / 0 / 8 | 27 / 0 / 9 | 26/36 |
| Same views grid | 4 / 0 / 2 | 4 / 0 / 2 | 4/6 |
| Solver common | 27 / 2 / 4 | 24 / 2 / 7 | 24/33 |
| Solver grid | 6 / 0 / 0 | 6 / 0 / 0 | 6/6 |

All 38 frozen budgets passed both percentiles twice. The median live
p50 ratio to the fastest reference is 0.552× and 0.553×. The six live
mounts and removals lose twice. A 5,461-view tree mounts in 4,281 and
4,055 µs at p50 and leaves in 750 and 745 µs.

### Retained frame results

Both hosts, December 29, 2026. The list passes the structural scaling
check. Each cell gives Small / Large / Rows. The counts are equal on
Linux and the Mac and hold from 100 unrelated tiles to 10,000.

| Edit | Visits | Lowered | Copies | Comparisons | Candidates | Drawn |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Text | 6 / 6 / 6 | 1 / 1 / 1 | 16 / 16 / 16 | 2 / 2 / 2 | 28 / 24 / 18 | 8 / 8 / 14 |
| Wrap | 12 / 12 / 24 | 4 / 4 / 10 | 64 / 64 / 160 | 8 / 8 / 20 | 28 / 24 / 18 | 8 / 8 / 14 |
| Move | 4 / 4 / 4 | 1 / 1 / 1 | 12 / 8 / 2 | 2 / 2 / 2 | 27 / 23 / 17 | 2 / 2 / 2 |

### Native frame headroom

Callback to submission at p99 in ms, December 31, 2026, one launch per
display, against investigative targets of 1 / 2 / 3 ms.

| Host | Motion move | Large text | Rows wrap |
| --- | ---: | ---: | ---: |
| Studio | 1.99 | 2.87 | 3.85 |
| Air | 1.04 | 1.63 | 2.51 |
| Linux | 0.87 | 1.39 | 1.70 |

Studio misses all three, Air the first, Linux none. On January 1, 2027
all 360 submissions of each list case showed on each machine. Median
edit to presentation for the small text and wrapping edits was 15.66
and 15.68 ms on Studio, 32.87 and 32.86 ms on Air and 9.41 and 9.40 ms
on Linux.

### Table edits on the display

January 1, 2027, `aTableChanges`, the latest launch per host. Each
showed 250 of 250 edits with zero plan rebuilds, glyph misses or
repaints. Times are ms from the display callback at median / p99.

| Host | Submission | Presentation |
| --- | ---: | ---: |
| Studio | 3.28 / 4.72 | 15.83 / 16.08 |
| Air | 5.64 / 7.48 | 32.84 / 32.91 |
| Linux, table alone | 2.48 / 4.16 | 9.49 / 9.69 |

An earlier set of launches that day timed the 360-label edits at a
median 4.43, 7.02 and 3.41 ms on Studio, Air and Linux.

### Text reflow on the UI thread

Linux, January 1, 2027, one launch per build. Elapsed UI ms from frame
assignment through acceptance for 1,920 truncating labels, no rendering.

| Step | UI test build | Deployed build |
| --- | ---: | ---: |
| Forward steps that each create 1,920 cuts | 17.4–21.7 | 10.9–17.7 |
| Every label takes an existing drawing, no registration | 7.1–8.4 | 4.4–5.4 |
| Existing cuts, up to 1,920 registrations | 7.8–10.3 | 4.9–6.4 |
| Alternating two widths 40 times, median | 5.6–7.0 | 3.1–3.7 |

In the UI test build the median forward step takes 2.66 to 2.72 ms on
Linux and 3.16 to 3.17 ms on Studio. A table of 192 wrapping three-line
sentences reflows in 0.63 to 0.66 ms at the median on both.

### Resize and fullscreen

Studio, January 1, 2027, `resizeCost`, three launches. Render is the
median from render entry to submission. The clock is process cycles
over process CPU time.

| Series | Instructions, billions | Clock, GHz | Render, ms |
| --- | ---: | ---: | ---: |
| 80 sizes 50 ms apart | 6.96–6.97 | 1.74–1.76 | 5.72–5.79 |
| 25 ms apart | 7.00–7.08 | 2.51–2.55 | 4.30–4.37 |
| 16 ms apart | 6.76–6.81 | 2.94–2.98 | 3.42–3.52 |
| Fullscreen entry | 4.67–5.19 | 3.21–3.24 | 3.44–3.50 |
| Fullscreen exit | 5.09–5.19 | 3.02–3.08 | 3.56–3.58 |

The fullscreen series meet the 4 ms render goal at the median. The Air
took 3.23 and 3.15 ms over 30 entry and 31 exit sizes. The same day on
Studio, three launches presented each size in its window's transaction:

| Fullscreen transition | Entry | Exit |
| --- | ---: | ---: |
| Sizes from AppKit / images presented | 47–48 / 47–48 | 53–54 / 54–55 |
| Images one refresh apart | 103 of 140 | 133 of 160 |
| Size to present, median | 7.0–7.3 ms | 6.7–7.0 ms |

One of 86 entry captures showed the corner mark scaled by more than a
pixel, in height alone. The Air at 60 Hz presented 117 of 122 intervals
one refresh apart. On Linux the deployed `resizeRender` replay takes
38.44 million render instructions per frame on a following target,
inside the 35 to 40 million goal, and 62.54 million on a fixed one.

### Incremental accessibility on the Linux display

Linux seat lane under a Perfetto trace, January 1, 2027, one launch of
`aTableChanges`, no registered event listener.

| Measure | Figure |
| --- | ---: |
| Main turn, median / p99 | 3.487 / 8.035 ms |
| Main-thread CPU per step | 3.397 ms |
| Accessibility tree, median | 0.901 ms |
| Bridge, median: tree, projection and delivery | 2.168 ms |
| Callback wake to UI, median / p99 | 0.369 / 1.089 ms |

Main-thread CPU per step fell 44% with incremental publication. For
120, 240 or 360 changed labels the tree visits 123, 243 or 363 entries
and the service generates 240, 480 or 720 events.

## Rules learned

### Measurement

- Gate on work counts. Plan rebuilds, snapshots, registrations, repaints
  and glyph misses repeat exactly. One launch settles no tail.
- Judge UI-thread deadlines in the deployed lane or on a physical lane.
  The deployed build takes 0.55 to 0.75 of the UI test build's time.
- Measure a Mac application launched by `NSWorkspace`. A child of the
  test runner inherits Utility scheduling and spent 6.22 against
  4.64 ms of process CPU per edit.
- A presentation time of zero is not a lost frame. macOS reports none
  for the first drawables after a rest and scans them out all the same.
  Never read a delay from the first frame that reports a time.
- Display cadence cannot detect a frame shown a refresh late. Compare
  each drawable time with its own display link target.
- Keep capture, profilers and probes out of timed runs. ScreenCaptureKit
  moved a drawable's response from about 16 to 33 ms. The probes behind
  the diagnostic figures were temporary.
- Subtract stages per frame before taking percentiles. Never sum phase
  medians or subtract independent percentiles.

### Mac core placement

- Judge Mac CPU cost by instructions and callback-to-submit time.
  Process CPU time and core share follow the clocks the system picks.
- Clocks follow cadence. The same resize instructions take 1.7 times as
  long 50 ms apart. Judge a render goal at the display's rate.
- A shorter path can lower the clocks instead of the latency. Cheaper
  scroll damage cut instructions from 10.10 to 8.54 million per step
  while process CPU stayed at 3.94 ms.
- Never compare builds by time without checking that their launches ran
  in the same state. A rare launch runs 98% on performance cores,
  submits sooner and shows a refresh later.
- Keep the thread layout, scheduling policy and activity. A higher Metal
  thread QoS and a `latencyCritical` activity gave no presentation gain.
- Declare a hot generic type's user beside the type, so the compiler
  specializes it, and replace key paths into GPU-generic types with
  closures. Metadata lookups took 282 µs of a 2,002 µs render edit.

### Where a backlogged scroll waits

- The display link fixes two periods: the deadline is the next refresh
  after the callback and the target the one after. A frame that meets
  the deadline shows 8.4 ms after it, whenever it started.
- After a rest a window can stay one refresh late on every frame while
  delivering one frame per refresh. The queue then waits for the
  display to release a surface. One unused callback ends the state. Of
  eight Studio launches one showed its first 134 timed frames of 716
  late and one showed two.
- Keep the drawable wait, the single composition submission and
  production scheduling. A limit on pending presentation callbacks
  fails, because a callback can be late while the display is on time.
- Keep the display link for isolated edits. An event-driven first frame
  submitted 4.13 ms earlier and reached the display 0.015 ms earlier.
- Keep the window opaque. On December 30, 2026 a move showed after a
  median 15.70 ms on Studio and 32.80 ms on Air, and after 24.80 and
  49.88 ms in the same window at 0.85 alpha.
- Keep one display-only Metal layer per window. Rotating IOSurfaces
  saved composition work but lost presentation evidence and raised the
  process energy counter from 125 to 269 mJ.
- Present every moving size inside its window's transaction. A separate
  present scaled the corner mark by up to 27%. The cost is the UI turn
  plus rendering in series, 6.7 ms of a 120 Hz refresh here. A stepped
  animation presented fewer images and live-resize tracking for every
  size spread frames up to 150 ms apart. Both were removed.

### Reusing Metal memory during resize

Keep exact texture dimensions and reuse the backing allocation after
retirement through a [private heap](../../../backends/metal/Sources/PaintingMetal/CompositionMemory.swift).
A fresh 5120 × 2880 texture costs 1,471 µs in its residency commit and
one from a reusable heap 2 µs. Median submission during Studio
fullscreen entry fell from 1.127 to 0.110 ms. Lifetime peak footprint
moved from 617 to 623 MiB on Studio and from 356 to 383 MiB on Air.

### Layout engine

- One noncopyable tree stays at one address and is lent to view code.
  It returns to its store around each measurement callback, and edits
  made there wait for the end of the pass.
- A property pays a runtime exclusivity check when one access can
  enclose another. Edit children outside their property and inspect
  the optimized program for `swift_beginAccess`.
- State that few views have lives in one object made on first use. A
  View fell from 960 to 624 bytes and every mount and removal by 10 to
  15%. Only `ViewPropertyUpdating` views register for observation.
- `ViewLink` replaces `weak` for links every view carries and saves one
  allocation per view. Store `weak` in it if `swift_tryRetain` changes.
- Each node keeps the answer it was placed with, its latest answer and
  the last answer to each other kind of question.
- A parent that derives frames from row and column alone calls
  `setIntrinsicSizeDependency(on:enabled:)` with `false`, so a leaf
  invalidates measurement and paint without scheduling layout.
- A view releases its children from its own `deinit` and past a fixed
  depth in a loop. A chain of 4,096 exhausted an unoptimized stack.

### Publication, planning and drawing

- Leave publication as it is. No single cost reaches 1 ms for 1,920
  labels in the deployed build. Exclusivity checks at 23% and retain
  and release at 20% are spread over some forty functions.
- Keep paint ownership in the publisher and read recordings during
  traversal. A recording read later can pair with the wrong revision.
- Publish one frozen record per changed ID and share bindings, so only
  changed bindings take new identities.
- Retain a plan through changes in sharing and across output edges. A
  single culled draw once rebuilt the plan on all 250 steps.
- Compare covers by repeated span. A 16-rectangle limit joined changes
  across columns and redrew most of the scene.
- Keep streaming draw records, 16-byte glyph instances and the bounded
  merge of interleaved labels. Add no spatial index.
- On Metal, blur steps share one compute encoder and a one-layout label
  draws into page memory. Ordered Graphite recordings stay off: they
  refuse every insertion after a discarded recording.
- Skip the ring of prepared glyphs and application-owned prepared
  text. Both saved too little for their state. Keep the label API.

### Text and labels

- A single line keeps its natural layout at every width that neither
  truncates nor wraps it, and its anchor places the ink. Main-thread
  CPU per narrow resize step fell from 28.3 to 6.58 ms.
- Truncated and wrapped text asks its layout lazily whether each whole
  width gives the same lines. Eager ranges raised first publication.
- The label history holds at most 4,096 natural lines and 16,384 layout
  objects and reclaims the oldest line when full.
- Record local ink on a 1/256 point grid and group touching ink within
  a slot. The atlas admits up to three pages on demand.

### Linux main turn

- Keep incremental accessibility publication and the existing clock
  wake. A direct wake added coordination without a delivery gain.
- The callback reaches the edit through wakeups that sum to 210 µs at
  the median. Change no priority, clock, pacing or core placement.
- A main turn past about 8.0 ms holds the next callback.

## Open and unmeasured

Performance work resumes after an independent application built on the
published SDK supplies real workloads. Until then these stay open.

- **Attended checks.** Nobody has watched a transition, a drag or a
  dense resize on the Studio at 120 Hz, or truncated and wrapped text
  on any display. Live accessibility during motion is unchecked.
- **Exit stretch during fullscreen.** Exit captures come back empty
  from 126 to 557 ms, so nothing measures scaling during exit.
- **Memory.** Peak bytes of the label history and held frames, and GPU
  memory bandwidth, whose counters need a positive control.
- **Energy.** Sustained and system-wide energy on the Macs and any
  energy on Linux. The process counter follows core placement.
- **Idle behaviour.** How often and why the first swap after a rest
  slips, the return to idle and latency from timestamped input.
- **Modest hardware.** A 60 Hz machine with integrated graphics.
- **SDK-build UI times.** No test reaches the publisher through the
  SDK's build policy. The Air has no reflow figures.
- **Misses and scanout.** Neither host supplies refresh sequence gaps.
  Linux has no measured scanout time or GPU interval.
- **Synchronized cuts.** A step that creates every cut at once overruns
  8.33 ms on every host. Timing with aligned labels is unmeasured.
- **Unexplained tails.** One Studio scroll frame waited 23 ms off the
  CPU. One Linux table launch showed a two-refresh interval.
- **Layout.** The macOS comparison at the closing revision, numerical
  tuning, a cross-host pass and mixed Swift and React roots.
