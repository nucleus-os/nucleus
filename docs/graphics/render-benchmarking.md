# Render benchmarking

Measure anything the GPU influences with the physical display active on
the GPU driving it: benchmarks, profiles, traces, frame pacing and
latency. Record the output mode, render and scanout devices, clock policy
and background load. Report a measurement as outstanding while that
display is unavailable.

Headless and virtual runs judge correctness only. They may use a timeout,
step a fake clock or check order. They never pass, fail or report on how
long GPU work took or how smoothly frames arrived. A virtual display takes
[another path](../architecture/bitmeadow-runtime-architecture.md#devices-and-seats):
every frame is copied to a second device, and a timer stands in for its
refresh. Never use a virtual timing to choose a policy or accept a change.

Every timing comes from a machine that runs nothing else while it
measures. No hosted runner is one, so [no hosted job measures](../collider/ci-architecture.md#jobs).
Hosted jobs build the benchmark programs. A measuring machine fetches
them and executes only the measurement.

Native performance work is closed. This document keeps the procedure,
the maintained checks, the last headline figures and the rules learned.
Repository history holds the experiment records.

## Procedure

The Linux records come from an i9-13900KF and an RTX 4090 that renders
for and scans out a 3840 × 2160 display at a fixed 120 Hz. The Mac
records come from an M2 Ultra driving 5120 × 2880 at 120 Hz. Record the
output mode, both devices, driver, kernel, clock policy, observed GPU
clocks, open applications, other builds, load average, build kind,
tracing flags and trace loss. Keep automatic clocks and keep other
builds off the host. Time optimized builds without sanitizers. Measure
the smallest workload that settles the decision. [Web measurements](../platforms/web/web-platform-qualification.md#independent-progress)
use browser frame opportunities and observed GPU completion. Never
combine them with KMS timestamps or infer scanout latency from a
callback.

| Lane or command | Runs | Reports |
| --- | --- | --- |
| `collider build 'benchmark.*'` | Every benchmark lane | Each lane's results archive |
| `collider build benchmark.core.linux-x86_64` | [`HeadlessBenchmarks`](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks): release CPU workloads for publication, scenes and storage | `HeadlessBenchmarks/report.json` with `phaseTimings.<phase>.samplesNanoseconds` |
| `collider build benchmark.publication-phases.linux-x86_64` | The arranged publication cases with probes | Disjoint `ui_*` intervals, allocation requests, staged bytes and cache capacity |
| `collider build benchmark.wayland.linux-x86_64` | [`WaylandBenchmarks`](../../desktop/compositor/Benchmarks/WaylandBenchmarks): the protocol and storage driver | `WaylandBenchmarks/distribution.json` and one `timing.json` per series |
| `collider build benchmark.shm.linux-x86_64` | [`WaylandShmProbe`](../../bindings/wayland/Benchmarks/WaylandShmProbe/Probe.swift): 4K destination reuse | `WaylandShmProbe/shared.csv` |
| `collider test session-seat.linux-x86_64 --filter <test>` | The session on the physical display. It takes over the display, so it asks first | Timed rows in the run log, checked against the output counters |
| `collider test session-kms.linux-x86_64 --filter <test>` | The same tests on virtual KMS | Pixels, order and counts. No times |
| `collider test gpu-drm.linux-x86_64 --filter <test>` | Offscreen GPU checks | Pixels, delivery order and memory release |
| `collider run --trace`, `collider run --profile` | An application under a system trace, or in a Tracy build | KMS submission and page flips, or CPU zones |

Add `--repeat <n>` to repeat a filtered test, and the trace flags of the
[recording contract](#recording-contract). Export records below
`.bitmeadow/` and never check them in.

```sh
lane=benchmark.core.linux-x86_64
BITMEADOW_BENCHMARK_RUN=base-a taskset --cpu-list 6 collider build "$lane" \
  --results .bitmeadow/base-a.json --output "$lane:results=.bitmeadow/base-a.tar"
```

`--results` writes the task inputs and `--output` a named product: a
lane's `results`, or the `tree` of a benchmark executable. Collider
reuses a recorded result for identical inputs, so give each observation
a fresh `BITMEADOW_BENCHMARK_RUN` label and check the run record before
counting a trial. The records pin the core lanes to CPU 6 and the
Wayland lanes to CPU 2. A measurement fails unless every run of a
workload has the same structure and checksum and every count is within
its budget.

To compare builds, run control and candidate from a worktree at each
revision, in alternating order, with the same inputs, clock policy,
presentation path, CPU, toolchain and libraries. Then apply
[acceptance and reporting](#acceptance-and-reporting). A lead over
another desktop needs the [competitive benchmarking plan](../desktop/desktop-competitive-benchmarking-plan.md).
[Native render qualification](native-render-qualification.md) separates
changes in graph structure from changes in GPU encoding.

### Recording contract

The physical output watch judges the result. Start with a release run
without a profiler. Keep the workload, input, observer and display fixed.
Distinguish the first response after idle from sustained work.

| Question | Recording | Evidence |
| --- | --- | --- |
| Did the image meet its target? | Physical fixture without capture flags | Clock verdict, path and ready time per primary, checked against the output counters |
| What ran or waited on the host? | `--trace --trace-markers=false` | Perfetto scheduling, DRM, fence and display events without Bitmeadow markers or compositor GPU timers |
| Which work led to this submission? | `--trace` | The [frame inspector](#frame-inspector), application and kernel events and aggregate GPU duration |
| What did each GPU pass cost? | Add `--trace-passes` | Vulkan timestamp queries change the command stream. Compare against a separate aggregate trace |
| Did a stack or GPU state explain a stall? | Add `--trace-stacks` or `--trace-gpu-state` separately | Samples perturb the work. Keep them out of deadline comparisons |
| Where does an owner spend CPU time? | `collider run --profile` | Tracy zones, threads and frame ranges in a separate build |
| Did the encoder produce the expected pixels? | RenderDoc capture of the deterministic frame | Actual draws, attachments, blend state, copies and contents |
| What limited GPU execution? | Separate Nsight GPU Trace of the same workload | Execution, synchronization and counters on the physical GPU. A replay gives no live scheduling evidence |

Record only the sources that answer the question. Verify trace loss and
missing rows. Keep untraced and traced samples separate. Use a host lane
for application events: an isolated Linux test root lacks the host's
trace marker. Reconstruct causal edges from identities, never from
timestamp proximity. Reject ambiguous joins and incomplete pass sets.

### Frame inspector

Record release sessions with one workload per trace. Keep each run's
logs, plan, toolchain and driver beside its trace. Load
[the inspector](../../tools/frame-inspector.sql) once per session.

```sh
collider test session-seat.linux-x86_64 --trace --filter nativeFrameResponse
trace_processor server unix --name frames --daemonize "$trace"
trace_processor query --remote frames -f tools/frame-inspector.sql
trace_processor query --remote frames "SELECT * FROM bitmeadow_response($input,$latest,$surface)"
```

| View | Answers |
| --- | --- |
| `bitmeadow_response(input, latest, surface)`, `bitmeadow_client(client, handler, commit)` | Which commit and flip answered an input, and the client publication behind it. Times are monotonic ns from the native response log. Pass zero for an unknown surface |
| `bitmeadow_attempts`, `bitmeadow_claims` | Every attempt to show a scene revision, by process, `renderer` and `attempt`. Only `submitted = once` joins other reports by `context` and `serial`. Never count `unresolved` as a success |
| `bitmeadow_frames`, `bitmeadow_views`, `bitmeadow_stages`, `bitmeadow_gpu`, `bitmeadow_transfers` | One submission's stages, damage, draws, passes, retained-group reads and writes and GPU time. Join by `upid`, output, generation and submission, and a request's three intervals by `frame_request` |
| `bitmeadow_commit_audit`, `bitmeadow_image_audit` | Commits, accepts, completions, flips and discards: a shown frame counts `1, 1, 1, 1, 0`. Independent image records, where only status 1 supplies `projected_ns` |
| `bitmeadow_feedback`, `bitmeadow_refresh`, `bitmeadow_events` | Display delay and desktop handoff per offer, DRM frame completions and cursor-only events. Only `receipt_only=1` marks feedback excluded from latency |
| `bitmeadow_deadlines`, `bitmeadow_render_controls`, `bitmeadow_render_fences` | The first boundary past the target, and the acceptance, readiness, budget and fences of composed frames |
| `bitmeadow_transition(output, generation, first, last, count)` | The frames of one window transition, to compare with the run log |
| `bitmeadow_surface_receipts`, `bitmeadow_compositions` | An application's buffer use, surface commit and presentation feedback, and every reported composition |
| `bitmeadow_passes`, `bitmeadow_pass_reports`, `bitmeadow_attachments`, `bitmeadow_handoffs` | Vulkan passes under `--trace-passes`, the sets excluded from them, their destinations and the handoff of painted images |
| `bitmeadow_imports`, `bitmeadow_capture_imports` | Creations, reuses and duplicated descriptors per client DMA-BUF attachment and capture |
| `bitmeadow_dispatch_cost`, `bitmeadow_request_spans`, `bitmeadow_service_waits` | Dispatch scheduling. Use it only with full scheduler coverage |

Inspect the visual and the checked pixel before accepting a match. More
than one changed commit in the interval is unresolved. Check dropped
events, unmatched submissions, discarded frames and signed margins before
computing tails. Cursor updates and rejected attempts consume IDs, so
gaps in submission numbers do not establish frame loss.

### Desktop responsiveness

Use this procedure for changes to the desktop's [owners and handoffs](../architecture/bitmeadow-runtime-architecture.md#owners-and-handoffs)
and the [shared renderer](rendering-architecture.md). Follow an input
through a displayed frame. An independent client changes a known pixel
pattern in response to a numbered input. Record each stage from the
kernel sample through client commit, latch, publication, recording, GPU
completion, atomic acceptance, page flip and client feedback, with its
surface, output, generation and sequence. A later unrelated frame cannot
close the sample. Count every offered input, including those with no
response. Report kernel input to flip apart from input to light, which
needs a calibrated external sensor and a reported uncertainty. Verify
pixels in matched runs, outside the timed ones. Run the shipped session
through its [normal interfaces](../architecture/bitmeadow-runtime-architecture.md#session-testing)
and inject stalls only in fixtures. Repeat each overload through
recovery.

| Controlled condition | Required observation |
| --- | --- |
| UI actor busy for 500 ms | A published spring and fling keep moving. No user callback runs off its owner. Resume delivers each completion once |
| Compositor policy stalled | Authorized output work and kernel events progress. No invented focus, lock acknowledgement or client commit appears |
| Recording stopped | Input and protocol service continue. Display events and eligible cursor-plane moves progress |
| GPU completion held | No premature reuse or feedback. Unrelated ready devices progress. A dependent output keeps the last permitted image |
| One flip withheld | Other outputs keep their cadence. The stalled CRTC accumulates bounded state and resumes with current content |
| X reply and file jobs held | A native foreground client continues. Worker and retained-result caps hold through delay and cancellation |
| Protocol burst and churn | Healthy connections rotate while another floods, stops reading or withholds acknowledgements. Measure per-source service gaps |
| CPU workers saturated | Control and input keep reserved service under the qualified CPU allocation |
| External CPU and GPU contention | Client and compositor progress, scheduling delay, deadline loss, power and thermal state |
| Scene replacement | Thousands of one-leaf revisions, then full invalidations, with bounded copied payload, live bytes, retirement backlog and presentation age |
| Lock or device loss | Each handoff interrupted, including after kernel acceptance. Old uses drain, stale generations are rejected and secure coverage precedes lock acknowledgement |
| Idle after saturation | Accepted work drains, caches and descriptors return to baseline, and idle wakeups are measured |

### Acceptance and reporting

| Step | Rule |
| --- | --- |
| Fix | The runtime, hardware, CPU allowance, display modes, render and display devices, driver, workload, offered rate, warmup, duration, tracing policy and seeds. Record scheduler hints and observed GPU clocks. Run race, ownership and memory checks separately |
| Allowance | Capture at least ten matched same-build pairs before a migration. The allowance per metric is the nonnegative nearest-rank 95th percentile of the ten relative regressions: `1 − second / first` for throughput, `second / first − 1` for durations. Alternate run order for at least ten matched candidate pairs. Keep the original baseline and the immediate predecessor |
| Report | p50, p95, p99, maximum, sample count and misses per workload, output and path. A p99.9 needs 100,000 samples per population. Never pool a slow output with a fast one. Keep raw observations, dropped work and censored waits |
| Supported load | No additional deadline misses, no missed eligible service rounds, and median paired regressions within allowance for p99 input delivery, input to presentation, actor occupancy, prepared-frame age and foreground throughput. Set service and memory ceilings before testing |
| Forced stalls | Declare the affected resources and allowed degradation first. Require exact lifetime and security behavior, bounded queues, progress on independent work and recovery without stale state. Never count an omitted frame as a met deadline |

Store raw measurements and build inputs as Collider artifacts. Link a
summary with its limitations and decision from the owning document.
Hardware claims use the [seat record](../desktop/compositor/compositor-hardware-qualification.md).

## Maintained benchmarks and checks

### Window frame timing

Run the [graphical application launch for each host](application-render-qualification.md)
and the seat lane with `--filter ApplicationSceneTests/windowFrameTiming`.
The [card](../../integration-tests/rendering/Sources/RendererScenes/MovingScene.swift)
moves for 250 measured steps. Require every step timed, shown and
retired. Compare the nearest-rank p99 of callback to submit with one
period on a fixed display, and with an explicit 8.333333 ms budget on a
variable one. `ResponseTests/nativeFrameResponse` checks clicks on Linux:
each shell shows the expected pixels for all 23, and the median excludes
the deliberately delayed second click.

### Application and shell traces

Extend [desktop responsiveness](#desktop-responsiveness) with a native
application and a Swift shell fixture, and with NitroUI when available.
Join client commit and feedback to the compositor's commit order and
output outcome. Repeat with no shell, an independent shell and the
installed shell. Record memory, wakeups and energy beside latency.

| Fixture | Vary independently and verify |
| --- | --- |
| Stable tree and dense bar | Unrelated nodes and fanout at fixed edits. Visited, copied, compiled and drawn elements, shaped runs and uploaded bytes |
| Opposite corners and translucent panel | A clock, caret and content inside and outside the filter footprint. Damaged, sampled, repaired and written pixels |
| Launcher and notification stack | Result count, viewport, scroll reversal and bursts. First interactive frame, missed targets, preparation waste and retained resources |
| Continuous control | A 500 ms UI stall during an admitted interaction and a delayed, rejected service reply. Presented samples, cancellation and final semantic state |
| Overview and mixed outputs | Reversed motion with live clients, a scale change, a removed output and a replaced surface. Chrome, hit targets, capture and completion |
| Fullscreen and overlay | Eligible direct presentation, composition when required and prompt return, also with sharing and an active second output |

### List scrolling

[`ListScrollingTests`](../../integration-tests/session/Tests/SessionIntegrationTests/ListScrollingTests.swift)
scrolls 10,000 rows of text, icons and images in a window that fills the
display. A virtual touchpad replays the same drag, fling, reversal and
jump on every run. Virtual runs check row identity, counts, final offset
and pixels. Trace one case at a time on the physical display, as in
`--trace --filter ListScrollingTests/fixedText`. `StoppedApplicationTests`
repeats the motion with the application stopped. Name the first late
stage of every missed frame. Row building and layout belong to the
[layout qualification](../frameworks/ui/native-layout-qualification.md).
Exclude the last 300 ms of a glide, which moves under a pixel a refresh.

### Physical window transition control

Run each fixture once untraced and once traced before collecting pairs.
Match every `Transition frame` row to the output counters and to
`bitmeadow_transition`. Only the original fixed grid scores a deadline.

| Fixture | Filter | Covers and must show |
| --- | --- | --- |
| [Open and close](../../integration-tests/session/Tests/SessionIntegrationTests/WaylandDeliveryTests.swift) | `windowTransitionsAfterIdle` | 480×300 windows on fresh connections over a 4K background, each after eight idle seconds. Opening feedback matches the first flip |
| Resident drag | `residentDragAfterIdle`; virtual `residentDragPreservesContent` | 30 moves of four units at 16 ms after idle. Cursor-only flips split from compositions. The first response after idle stays apart from sustained work |
| [Drag over a retained stack](../../integration-tests/session/Tests/SessionIntegrationTests/WindowTurnoverTests.swift) | `residentDrag` with `--trace-passes --trace-gpu-state` | Translucent and opaque windows over a panel, over still windows and along a title bar. Frames split by `group_read_pixels` and `group_write_pixels` |
| Resize and turnover | `resizeAndTurnoverAfterIdle`; virtual `replacementKeepsTheNewContentAndRevealsTheBackground` | Grow, shrink, a stepped sweep and client replacement, each replacing the SHM pool. Misses inside the steps count apart from mapping and removal |
| [Driver stall](../../integration-tests/session/Tests/SessionIntegrationTests/DriverStallTests.swift) | `DriverStallTests` | A key, a reply and a frame while two clients repaint 4K images and staging is allocated and freed. 25 samples with the load and 25 without meet the [service budgets](../desktop/desktop-handoff-qualification.md#service-budgets) |

### Publication and scene benchmarks

Run `benchmark.core.linux-x86_64` twice on an idle host. These are CPU
controls with at least 101 samples per arranged case: ranks 51 and 100
give p50 and p99. Release medians repeat within 2% and p99 within 10%.
Investigate publication above the slower baseline by 5% at p50 or 15% at
p99.

| Workload | Covers | Must show |
| --- | --- | --- |
| `publication/leaf-lines` | Fanout 1 to 128, 256 updates per phase | The last origin after each phase and the final width after resize |
| `publication/view-lifetime-512` | Creation, first use of each facility, layout, detachment and release of 512 views | 512 members and immediate release through a weak first view |
| [`resource/view-passes`](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/ResourceBenchmarks.swift) | Model writes through layout and drawing of 256 cells | Two property updates on the row, two layout and drawing calls per cell |
| `publication/sibling-translations`, [accept-siblings](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/SiblingAcceptanceBenchmarks.swift) | Resize, wrap, reorder and rotation with zero, four and all frame reads | Six commits, no new or removed layers, no clean commit, zero layers after teardown |
| `publication/arranged-*`, [batch and batch-accept](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/PublicationBatchBenchmarks.swift) | One widened child with suffixes of 1, 32 and 256, in memory and applied to a live render tree, through rejection and retry | Stable layer identity, one snapshot for the resize, one translation per following sibling, nothing on a clean pass, empty storage after teardown |
| [`partial-scene`, scene compilation](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/RenderModelBenchmarks.swift) | 128 visible roots among 1,000 to 100,000 layers; a leaf edit against a parent translation | Two compiled layers, one visible rebinding and zero registry reads per step; eight changed IDs and 15 slots on the detached leaf page |
| Sparse transaction validation | `one_leaf` and `reparent` at 1,000 and 10,000 layers | Identical visit and probe ceilings |
| [Publication pixels](../../integration-tests/gpu-view/Support/GPUViewTestSupport/PublicationPixels.swift) | `collider test gpu-drm.linux-x86_64 --filter publicationMatchesAFreshScene`, and `apple-gpu.GPUViewportTests.macos-arm64` | Every byte equals a scene built at the final state, on Vulkan and Metal |
| [Plan replay](../../frameworks/rendering/Tests/FramePlanningTests/CompiledSceneTests.swift) | `collider test FramePlanningTests.linux-x86_64 RendererTests.linux-x86_64 RenderModelTests.linux-x86_64` | Geometry, order, resource identities and damage equal fresh evaluation |
| [Paced acceptance](../../frameworks/ui/Tests/UITests/ViewPublicationAuthorityTests.swift) | Rejected and dropped window transactions | Completions fail once, and the next changed recording repaints the whole backing |

### Held revision publication

Select the two `held-publication` rows and `held-paint-1920` in
`benchmark.core.linux-x86_64`. The first pair holds the initial scene and
the latest reader through 512 opacity edits in 1,000 and 10,000 layers.
Require 512 changed identities, an unmodified initial reader and
consecutive delta bases. The [paint control](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/RenderModelBenchmarks.swift)
replaces 120 of 1,920 registered paintings for 250 updates. Require
30,000 changes, no detached stable layer slots and at most 129 new ledger
entries per step. The [snapshot lifetime tests](../../frameworks/rendering/Tests/RenderModelTests/SnapshotStorageTests.swift)
in `RenderModelTests.linux-x86_64` hold the sole revision through 256
edits and check that the last reader returns all charges.

### Display work

| Check | Procedure and required result |
| --- | --- |
| Window motion cadence | Tile opaque and translucent kitty windows across halves and corners. Report the longest interval during motion, skipped refreshes and intervals relative to the output period from presentation feedback. The [pixel checks](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/KittyWindowMotionTests.swift) keep timing out of their criteria |
| Pacing output | The [pacing fixture](../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/SurfacePacingTests.swift) spans 60 and 144 Hz outputs. Reject oscillation and dependence on loop order. Retaining two thirds of the largest logical area switches at 61 units outward and 39 on return in either order |
| Display paths | Record the unmodified path, change one decision per comparison and repeat the winner without overrides. Report the fraction of eligible frames promoted and of displayed frames needing no compositor GPU submission. Label width × height × bytes × rate as nominal payload |
| Client imports | `collider test session-seat.linux-x86_64 --trace --filter ClientImportTests`. Count a buffer's first use as cold, and read `frame.created`, `frame.reused` and `frame.duplicates` per attachment in `bitmeadow_imports` |
| Frame copies and live scheduling | `--trace --filter 'aRecordingHoldsEveryFrameKittyTilesThrough\|inputPresentationAndCapture'`. A recording of every frame costs the output no refresh. Correctness tests use bounded waits and injected times in `PresentationGridTests`, never wall-clock budgets |

### Wayland protocol measurements

The Swift server is the production baseline. The comparison with
libwayland-server is closed. Investigate a reproducible stall, missed
deadline or resource regression on the Swift server with the affected
workload. Run `benchmark.wayland.linux-x86_64` into a fresh directory
below `.bitmeadow/wayland-reference/` and keep the executable tree, task
inputs and results together. The driver runs the production handlers on
one pinned thread against one socketpair client. Its batches are sync,
32-region churn, input, descriptors, 16 registries, SHM import and
screencopy, at 640 × 360, 800 × 600 and 3840 × 2160. Each metric is the
median of three trial values. Every trial verifies responses and pixels
and returns descriptor and surface counts to baseline. Retain every
sample. `benchmark.shm.linux-x86_64` needs two physical cores.

### Wayland session delivery

Run the [external peer](../../integration-tests/session/Tests/SessionIntegrationTests/WaylandDeliveryTests.swift)
against the shipped session on the physical display.

| Case | Filter | Must show |
| --- | --- | --- |
| Delivery and 4K commit phases | `'WaylandDeliveryTests\|commitPhasesOnTheOwnDisplay' --repeat 3` | Key to `wl_keyboard.key`, commit to presentation feedback and capture to `ready`, with deadline misses counted apart from latency |
| Client file isolation | `--trace --filter aProfileReaderCannotHoldForegroundDelivery` | A 32 MiB profile read on a second connection holds no foreground key, presentation or capture |
| Combined load | `--trace --filter 'XwaylandStalls\|inputPresentationAndCapture\|aProfileReaderCannotHoldForegroundDelivery'` | Foreground delivery through a stopped X server, a blocked reader, connection churn and request bursts |
| Resident and fresh 4K | `--trace --repeat 3 --filter residentAndFresh4K` | Equal pixels for resident and fresh presentations at each opacity, and each timestamp joined to a unique flip |
| Full-output misses | `--filter commitPhasesOnTheOwnDisplay` | A miss is a presentation more than half a refresh after its target. Compare target minus ready apart from target minus commit |

## Current results

Each figure is the latest record of its workload, from a release build
on automatic clocks. Physical figures are single runs beside ordinary
desktop applications. The window timing records name no build kind.

| Window timing, December 29, 2026 | Host and display | Result |
| --- | --- | --- |
| Linux session, callback to submit | RTX 4090, 3840 × 2160 at 120 Hz | 0.58 / 0.81 / 1.37 ms as median / p99 / longest. 250 of 250 steps shown and retired. Refresh gaps unknown |
| Niri, graphical launch | The same display | p99 1.36 ms. No missed refresh |
| Mac, graphical launch | M2 Ultra, 5120 × 2880 at 120 Hz | p99 3.46 ms. 249 refresh gaps unknown |
| Click to presentation | Both hosts | Linux: median 9.74 ms to estimated presentation with the fixture shell and 8.30 ms with the installed shell, all 23 effects shown. Mac: one local click reached a drawable in 39.96 ms |

| Seat session, RTX 4090 at 3840 × 2160 and 120 Hz | Date | Result, ms as median / p95 / longest |
| --- | --- | --- |
| Open and close, composition start to display commit | December 21, 2026 | 0.58 / 2.42 / 9.28. Ready after target in 9 of 669 frames |
| Resize and replace, the same interval | December 20, 2026 | 0.71 / 1.48 / 1.80. Ready after target in 4 of 138 |
| Drag, the same interval | December 20, 2026 | 0.58 / 0.73 / 1.05. Ready after target in 0 of 61 |
| Small window, key to flip | December 21, 2026 | 5.58 / 11.83 / 12.47 alone, 7.32 / 11.86 / 12.26 beside busy clients |
| 4K commit phases, misses per 1,000 commits without and with a key | December 29, 2026 | 20 and 23 for whole SHM images, 4 and 4 for changed rows, 11 and 11 for GPU images |
| Driver stall under load, traced, median / p99 / longest | December 20, 2026 | Key delivery 0.20 / 0.38 / 0.47. Commit to flip 18.75 / 30.99 / 32.75. 302 of 1,367 deadlines missed, and 0 of 500 without the load |
| Drag along a title bar with a retained image, 960×600 | December 28, 2026 | 335 µs of GPU time over new pixels and 248 µs over held ones, at 210 MHz |
| List scrolling, refreshes without new content of 148 per case | December 23, 2026 | 3, 2, 1, 2 and 9 while fingers move. A glide holds 10 to 16, nearly all in its last 300 ms |
| Client imports, ten native windows of 1,200 frames, machine held alone | December 21, 2026 | 12,072 warm imports at 9 µs median, 20 cold at 11 µs. 128 ms of import work in all. 2 frames missed |
| Client imports, a new 4K GPU image on each of 240 commits | December 21, 2026 | 12 µs median per import, 3.0 ms in all. No frame missed |

| CPU workload, i9-13900KF, release lane | Date | Result |
| --- | --- | --- |
| Publication with application, last of 256 and of 1,024 | Not recorded | 14.6 / 28.0 and 17.5 / 24.7 µs as p50 / p99 |
| Whole edit: contiguous 128, feed of 96, resize of 85 in 341 | Not recorded | 283.2 / 311.7, 474.2 / 511.0 and 401.7 / 441.5 µs |
| Whole edit with all reads: widen first of 256, wrap 256 | Not recorded | 558.3 / 595.0 and 529.2 / 559.4 µs |
| 512 plain cells: construct, first scheduler pass, release | Not recorded | 35.5 / 39.9, 62.2 / 70.1 and 67.5 / 73.1 µs |
| View passes: settle, writes through drawing, clean | Not recorded | 401.6 / 421.8, 155.1 / 167.1 and 0.219 / 0.280 µs |
| Partial scene, 128 warm updates at 1,000 / 10,000 / 100,000 layers | January 1, 2027 | Compile 0.121 / 0.131 / 0.136 ms, plan 0.355 / 0.357 / 0.362 ms, select 0.022 / 0.023 / 0.023 ms |
| Held paint, per update | December 31, 2026 | Ingest 14.7 µs, publish 81.2 µs, replace 0.87 µs, reclaim 44.2 µs, 95,440 extra bytes |
| Held opacity at 1,000 / 10,000 layers | December 31, 2026 | Publish 2.07 / 2.91 µs, reclaim 1.43 / 1.81 µs per edit |
| Scene compilation at 1,000 / 10,000 children | December 18, 2026 | Cold 1.35 / 15.21 ms. Index update 3.15 to 7.49 µs. Emission from the index 2.36 ms and 25.1 to 25.5 ms |

| Wayland batch, exchanges per second, CPU 2, release, undated | Library reference | Swift server | Swift, one table lifetime per connection, shortened driver |
| --- | ---: | ---: | ---: |
| Sync | 424,044 | 214,617 | 221,909 |
| Churn | 26,690 | 15,736 | 18,747 |
| Input | 238,964 | 102,344 | 107,716 |
| Descriptors | 231,849 | 78,584 | 81,181 |
| Registries, which advertise different bytes per server | 60,733 | 22,920 | 24,933 |
| SHM import with the isolated reader, 800 × 600 | 14,952 | 11,912 | — |
| SHM import with the isolated reader, 3840 × 2160 | 752 | 724 | — |

## Rules learned

| Rule | Reason |
| --- | --- |
| One run on each side sets no noise allowance | Every physical comparison here is such a pair. At 25 samples p99 is the maximum, and same-build pairs moved dispatch p99 by 206% |
| Hold the machine | A parallel track's virtual displays made the seat compositor probe its connectors for up to about 110 ms, and that pair was discarded |
| Keep traced and untraced samples apart | Two drag windows held 43,898 compositor print events for 60 submissions, and pass timing changes the command stream |
| Compare GPU times only at equal clocks | One session moved between 210 and 2535 MHz, and the first drags after a session starts run at boost |
| Join by identity, never by time | Taking the last flip reported 107.145 ms for a response the matched commit put at 7.152 ms |
| Never rank latency across endpoints | Presentation feedback, completion and receipt differ, and stock NVIDIA reports completion only. Light at the viewer needs an external sensor |
| Keep cold samples, first iterations and outliers | Allocator state carried a stall through one whole iteration and none of the next two |
| Give the renderer and the display their own threads | A frame handoff costs a few hundredths of a millisecond. Under the driver stall key delivery p99 fell from 8.36 to 0.41 ms. Retained imports with renderer recovery cost nothing measured |
| Keep an image of a retained stack once it spares a frame a million drawn pixels beyond its copy, and count each repeated filter step as a million more | Adding to the image costs a pass of 25 to 40 µs, a million pixels about 21 µs and a filter step 28 to 31 µs at the idle clock |
| Keep each client buffer's import for its lifetime and charge idle imports per client | Ten windows stopped importing 60% of their attachments again. Import time fell 86% and compositor CPU 26% |
| Free staging between frames | Storage peaks and misses match idle-only freeing within one run's spread. Reopen if a late frame follows a free |
| Describe accessibility rows around the viewport, after the frame | Describing all 10,000 rows held the list to one frame every 100 ms |
| Draw a waiting frame for the refresh it can still reach, and keep the turn until the touchpad's next report | Stale frame times caused 102 of 114 held refreshes |
| Observe in property updates alone, and check a view's conformance on its first property pass | Writes through layout and drawing of 256 cells fell from 715.7 to 156.1 µs. Registering every subclass cost 450 µs per 512 views in that pass, and checking at initialization 12 µs more construction |
| Stage translations in the ordered traversal, validate each node once and keep absolute frames | For 256 siblings staged bytes fell from 594,080 to 231,056 and allocation requests from 1,359 to 20. A retained offset range adds proof and expansion work |
| Planning and painting selection stay flat as a scene grows | With 128 visible roots they vary by under 0.01 ms from 1,000 to 100,000 layers. Publication still grows |
| Keep the Swift Wayland server | It trails the archived library in every non-pixel batch, which supports the choice without establishing parity |
| Read SHM off the actor into two reusable destinations | Fresh 4K arrays faulted 8,099 pages on every other read: 10.6 ms against 4.2 ms |
| Upload SHM as native BGRA and read only damaged rows | Headless, conversion cost 1.76 ms per 4K image, and sparse reads saved 3.9 to 4.8 ms in all 360 pairs |
| Keep one ordered transfer stream per connection | Three striped readers cut elapsed time from 4.08 to 2.31 ms, raised CPU from 4.00 to 6.40 ms and gave writes nothing |

## Open and unmeasured

Performance work resumes after an independent application built on the
published SDK supplies real workloads. Until then these stay unmeasured.

| Area | Never measured |
| --- | --- |
| Noise | Ten matched same-build pairs for any physical workload |
| Session delivery | The physical baseline. Its reference distributions are virtual, and the 4K one is provisional |
| Presentation | Refresh gaps of the Linux session and the Mac, and input to light on every host |
| Ownership | Resize, drag and a matched rerun of the key and commit workloads after renderer recovery |
| Window transitions | Changed pixels matched to the first two displayed responses, scale and opacity on resident content, and eviction with old readers through idle |
| Display work | Frame copies, window motion cadence and every display path comparison, including plane promotion, VRR cursor motion, idle power and energy |
| Retention limit | Integrated GPUs, half-float compositions, sustained boost, and how often real desktops qualify |
| List scrolling | A browser and a terminal, the held refreshes in the first 50 ms of a gesture, and the waits behind a rare 8.7 ms main-thread sleep and 5 ms atomic commits |
| Application and desktop | The Swift shell's own mutations. Cold and warm paint, text, path, image burst and backdrop workloads with cache misses and memory peaks. The whole desktop under combined CPU and GPU contention, with power and thermal state |
| CPU publication | The cause of occasional multi-millisecond stalls. Partial scenes with dynamic images, filters and changing roots. Held revisions under late-sibling search, deep edits and a stalled renderer |
| Wayland server | Memory under sustained connection churn, and the cause of one empty descriptor reply that never recurred |
