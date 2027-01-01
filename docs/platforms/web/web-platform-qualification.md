# Web platform qualification

Use this record for the [Web plan](bitmeadow-web-platform-plan.md). Recheck
the sources on toolchain, ABI, bridge, browser, GPU or Skia changes. Keep
observations separate from acceptance. Full Swift controls, portable
frame preparation and the GPU-disabled recording host passed in Chromium.
The published WebGPU checks cover first-frame correctness on Chromium.
The separate [worker graphics check](#worker-graphics) covers threaded
submission and recovery with the production Graphite device bridge.
The [worker application](#worker-application) adds a real Swift window,
retained painting, GPUView, document events and a native pixel reference.
Broader browser services and display timing remain unqualified.

The [threaded SDK](#threaded-sdk-delivery) is the sole application
target for Web Phase 6. Historical single-thread results establish the
starting point. Serial compiler and recording fixtures below test portable
contracts only. They supply no evidence of worker rendering or SDK delivery.

## Browser runtime

Compare each full Swift consumer in pinned headless Chromium with its
native executable. Record the SDK, compiler, browser, loader, actual
imports and exports, memory and output. Run offline with a fresh profile,
unshared memory and GPU access disabled. Fail on a trap, an unexpected
import, an incomplete run or any output difference. Rebuild the comparison
alone when the browser or loader changes. Keep the runtime adapter separate
from application bindings. Exercise application launch and callback
lifetime separately in Web Phase 3.

Portable Swift imports the math overlay as `WasmLibc`. The
[diagnostic compiler invocation](../../../collider/internal/wasm/command.go)
selects `WasmLibc=WASILibc`. Use `WasmLibc=EmscriptenLibc` for the
Emscripten trial. This selects math declarations at compile time.
Inspect the linked runtime imports separately.

`collider test 'wasm-*'` executed all ten comparisons with Swift 6.4.3
and Chrome Headless Shell 159.0.8154.59. The eight Phase 1 consumers,
the [frame consumer](../../../integration-tests/wasm-frame/main.swift)
and the [returning application](#returning-application) matched Linux output. The [frame comparison](#portable-frame-preparation)
uses the same 14 runtime imports as Foundation. Capturing actor state in animation predicates
had pulled in executor checks and additional clock and polling imports.
Value captures and ordered completion collection removed those imports.
The same check caught the row-count reduction in
[ClientUpload](../../../frameworks/rendering/Sources/BitmeadowRendering/ClientUpload.swift).
Swift 6.4.3 emitted a MainActor executor reference in `transferBytes`.
The release concurrency archive then required clock and polling imports
and its Clock object failed to link against Emscripten. Internalizing
the modules at link time retained that dependency. Sum the row ranges
directly and keep the portable frame import check unchanged.

The [runner](../../../collider/internal/wasm/check/browser.go) uses a
private Bubblewrap sandbox because nested Chromium namespaces failed on
the Linux role. It mounts the pinned browser, system libraries, fonts
and generated page read-only and writes the profile to temporary memory.
Only the [comparison loader](../../../platforms/web/qualification/browser/consumer.js)
implements the SDK calls for this workload. It exposes no filesystem
or environment and forwards random bytes from the browser.

On Swift SDK or linker changes, inspect the linked import section again.
Trial removal of runtime dependencies with the same full Swift consumers.
Accept removal when every module instantiates with zero WASI imports and
no substitute WASI implementation, preserves diagnostics, hash seeding,
cancellation, ownership and task progress, and matches native results in
Chromium. Compare compressed size, startup, memory and frame costs before
adopting a different runtime. Keep the toolchain investigation independent
of WebGPU drawing.

## Shared rendering changes

For changes to the [shared renderer](../../graphics/rendering-architecture.md),
verify the [threaded application](#worker-application) in isolated
Chromium and run the applicable [threaded checks](#threaded-rendering-investigation).
Select additional checks by the changed contract.

1. Run the [portable frame comparison](#portable-frame-preparation) and
   [returning application](#returning-application). Require native agreement
   and the expected imports for each fixture. Extend the affected fixture
   when a new shared stage would otherwise go unexercised.
2. For changes to drawing, device lifetime or browser assembly, run the
   [browser checks](../../graphics/native-render-qualification.md#webgpu-composition-in-the-browser),
   which build an application with the [external SDK](#external-browser-sdk)
   and draw it in Chromium with WebGPU. Verify
   pixels on a fresh target and after resize. For lifetime changes, replace
   the target with work outstanding and verify recovery after device loss.
   A recording target alone cannot establish GPU behavior.
3. For scheduling or ownership changes, stall completion, publish newer
   state and suspend the page. Verify bounded pending work, event-loop
   progress while active and recovery to the latest eligible revision on
   resume. A late completion must release its own resources exactly once
   without advancing a replacement target.

Record the Collider runs, compiler and browser versions, exercised paths
and any missing evidence. Distinguish submission, queue completion and
observed presentation. Identify probe and application results separately.

**Shared glyph measurement, December 30, 2026 UTC.** The browser links
[shared drawing](../../../backends/skia/Sources/SkiaGraphiteBridge/Drawing.cpp)
with its own device bridge. Keep CPU raster surface creation with drawing.
The glyph coverage measurement needs it even when the device uses WebGPU.
Both application links failed in `20261230T151907.023Z-1538057703` when
only the native device bridge provided that function.

With Swift 6.4.4 and Chrome Headless Shell 159.0.8154.59,
`20261230T152305.743Z-330170429` passed the portable frame comparison,
returning application (cached), WebGPU rendering and GPU view checks.
These checks cover linking, frame preparation and browser pixels.
The [multi-page glyph comparisons](../../frameworks/ui/native-layout-qualification.md#fresh-scene-and-glyph-comparisons)
ran on native devices. After moving the constructors, the glyph pressure
and isolated text comparisons passed again on Metal
(`20261230T152314.221Z-2784841543`) and Vulkan
(`20261230T152309.385Z-1750591048`). Browser atlas pressure and
presentation timing remain unmeasured.

## Threaded rendering investigation

For [Web render concurrency](../../graphics/rendering-architecture.md#browser-execution), use
the same Swift source, browser, GPU, scene, scale and input for
controlled comparisons. Check serial preparation with deterministic
fixtures and native references. Exercise the threaded application under
normal load and with each owner stalled separately. Use a non-isolated
origin only to test rejection. Keep the real application as the
[browser acceptance surface](browser-graphite-qualification.md).

1. **Runtime.** Record compiler, Swift runtime, Emscripten and browser
   versions, response headers, `crossOriginIsolated`, worker startup,
   memory limits, imports and shared-memory declarations. Compare a C++
   pthread control with full Swift. Confirm distinct thread-local values,
   allocation on one thread and destruction on another, concurrent retain
   and release, and exactly one finalizer. Stress contended locks on
   workers and verify publication ordering. Grow memory and reacquire
   JavaScript views. Exercise repeated startup and shutdown without
   blocking the document event loop.
2. **Handoff.** Pass real revisions through the proposed executor boundary.
   Compare order, damage and resource identities with serial preparation.
   Use the [held-reader workload](../../graphics/render-benchmarking.md#held-revision-publication)
   to count detached pages, bytes copied and unique live storage including
   pending reclamation. Stall each owner separately. Check saturation,
   supersession, cancellation, late completion and owner-local destruction
   against the ledger of outstanding uses.
3. **Graphics.** Start with a worker WebGPU texture and blend control.
   Repeat with Graphite on the same worker and verify the adapter, actual
   submissions and reference pixels. Check ordered access to a shared GPU
   texture without staging pixels through the UI. Trace browser calls for
   synchronous main-thread proxies. Replace the canvas with work pending,
   lose the device and reject stale callbacks after reconstruction.
4. **Application.** Exercise focus, composition text, selection, accessibility
   updates, activation-sensitive clipboard operations, zoom, hide, resume
   and navigation. Compare semantic output and pixels at the same sampled
   time. Track event order and the age of geometry used for hit testing.
   Verify a stalled renderer does not block input dispatch.
5. **Progress.** Start a spring and a fling before a controlled UI stall.
   Distinguish worker callbacks, advancing animation samples, GPU submissions
   and completions. Check interruption after recovery and discard obsolete
   work. Compare ordinary and stalled input-to-submit latency, missed
   callbacks, queue depth, CPU and GPU cost, crossings, allocations and peak
   memory. Report visibility only when independently observed.
6. **Delivery.** Verify [isolation and worker policy](bitmeadow-web-platform-plan.md#web-deployment)
   on the application URL, nested links, CLI preview and check server.
   Assert one threaded artifact set, shared memory and actual worker
   submission. Remove each isolation header, block worker creation,
   deny worker WebGPU and fail initialization after canvas transfer.
   Check the visible diagnostic, resource cleanup and absence of any
   second renderer or duplicate application. Retry with a fresh canvas.
   Measure raw and compressed downloads by component, worker startup,
   first submission and steady-state memory including stacks and caches.

For each gate retain the Collider run identifiers, conditions, reference
and observed results, failure reproducer and decision. Define comparison
budgets before collecting paired runs. Keep elapsed-time comparisons in
benchmark evidence and exact semantic checks in correctness tests. Mark
unavailable observations explicitly and name the change needed to retry.

### Threaded runtime controls

Run on Linux x86_64. Select these Collider tasks explicitly. The Swift
probes reuse the application compiler and [pthread runtime](../../../collider/internal/websdk/sdk.go).
The C++ control requires neither.

```sh
collider plan web.threads.control web.threads.swift web.threads.snapshot
collider build web.threads.control web.threads.swift web.threads.snapshot \
  --output web.threads.control:record=.bitmeadow/control.json \
  --output web.threads.swift:record=.bitmeadow/swift.json \
  --output web.threads.snapshot:record=.bitmeadow/scenes.json
```

Check the run for executed versus reused tasks. The [runner](../../../platforms/web/qualification/threads/run.mjs)
serves the probe on loopback inside an offline network namespace with
`Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`. Require cross-origin isolation
and shared Wasm memory. Run twice across a page reload with GPU access
disabled. Use the timeout solely to detect a hang.

The [pthread control](../../../platforms/web/qualification/threads/probe.cpp)
starts a coordinator from the browser and two consumers from the
coordinator. Force contention with a barrier and a failed try-lock.
Grow the heap on a later browser turn while both consumers wait. Verify
both observe the new size, retain distinct thread-local values and free
storage allocated by the coordinator. Join the consumers on the coordinator
and poll its termination without blocking the document.

The [full Swift variant](../../../platforms/web/qualification/threads/Probe.swift)
hands a cancelled task to a single-slot task executor. Verify that its
body runs once on the coordinator and observes cancellation. Each consumer
performs 20,000 retain, read and release cycles on the same array owner.
The initial reference survives both joins. Releasing it on the coordinator
must run the finalizer exactly once.

The Swift probe also links Observation. Both consumers share a registrar
and track distinct keys. On each of 1,000 iterations per consumer, cancel
the will-set and did-set registration from the first callback and install
a one-shot observer there. Two mutations must produce exactly two
callbacks. Run the macro and unrelated-write control before sharing the
owner. Replacing a pthread mutex with an empty wasm32 lock invalidates
this check even if an uncontended run passes.

The original Linux x86_64 run used Swift snapshot 2026-12-11-a, runtime source
`85458febdc1f`, Emscripten `0c579737e35d` and Chrome Headless Shell
159.0.8154.59. With a 2 GiB maximum, both loads of each probe grew
from 16,777,216 to 20,185,088 bytes and completed 40,000
visits. Each module imported one shared memory. The C++ module measured
40,166 raw Wasm bytes with 15 function imports. Full Swift measured
2,914,316 bytes with 24 function imports. Its atomic count matched the
mutex-protected count and each load finalized one owner. These sizes
exclude JavaScript and measure the probes alone.

Build the threaded standard library with pthreads, single-threaded
concurrency disabled and Synchronization enabled. The pinned configuration
otherwise fails to import Synchronization. Pass pthread, atomics and
bulk-memory options through the Clang importer. The original runtime
control needed no patch. Observation now requires the change described
[below](#application-module-availability). The cancellation result covers an explicit executor with one job.
General Swift task scheduling, actor hops, suspension and browser callbacks
remain unverified. Emscripten warns about the cost of
growing shared memory for JavaScript access. This check measures no timing.

### Shared snapshot handoff

Use the [threaded controls](#threaded-runtime-controls) above. The
[handoff fixture](../../../platforms/web/qualification/threads/Snapshot.swift)
compiles the real RenderModel closure against the threaded SDK. Force one
worker to hold a Bitmeadow lock until the document has tried and declined
it. Count 40,000 protected mutations across two workers. Require the
portable frame fixture to retain single-owner locking. Verify that the
threaded application uses real pthread locks.
Selecting pthreads by importing Synchronization failed this control.
The portable SDK has that module but lacks pthread mutex functions.

Run the [held-reader control](../../graphics/render-benchmarking.md#held-revision-publication)
at both sizes. Transfer one retained Swift object through the
[pthread entry](../../../platforms/web/qualification/threads/snapshot.cpp).
Only that worker can release the transferred reference. Check order,
opacity, damage and paint and image identities between groups of 32 edits.
After 512 edits, require 15 detached layer slots and storage entries
proportional to changed pages. Fill three revision slots and replace the
image under its existing handle. The blocked edit must survive cancellation
and the original worker must still see the old image.

Require the release notification to permit revision 514 before the old
worker can exit. Close the publisher and consume the last revision on
a replacement worker in the small case and the original worker in the
large case. Check two finalizers, one wake, preserved content damage,
zero outstanding leases, no retained paint and zero remaining charges.
Only the worker waits. The document polls completion and processes at
most 128 release edges per drain turn.

Run `20261219T052731.900Z-3885842125` reused threaded runtime
`3457ad11f01f` and executed snapshot task `29fb128bd224` with the
compiler and browser above. Both page loads produced identical results.
Each scene detached 15 layer slots. Peak extra storage includes the
oldest reader and replacements during the 512 sparse edits.

| Layers | Baseline bytes | Peak extra bytes | Detached pages | Detached inline bytes | Final drain turns |
|---:|---:|---:|---:|---:|---:|
| 1,000 | 1,020,287 | 29,568 | 3 | 14,640 | 2 |
| 10,000 | 10,124,423 | 30,288 | 4 | 15,000 | 11 |

The probe measured 3,040,889 raw Wasm bytes. Shared linear memory grew
from 16,777,216 to 24,248,320 bytes. The table counts retained payload
and publication metadata separately from heap capacity. It measures no
GPU residency or frame latency. These controls use explicit pthread
entry points, cooperative shutdown and a polling browser harness.
General executor scheduling and forced teardown remain open.

### Worker graphics

Use hardware WebGPU on Linux x86_64. Run the [worker check](../../../collider/internal/webgraphics/graphics.go)
explicitly. It builds the pthread Skia archives with the same Emdawn port
as the application. It reads Swift annotations from the threaded SDK and
links the [device bridge](../../../platforms/web/Sources/WebRendering/GraphiteDevice.cpp)
without a Swift application. The external SDK always uses a worker.

```sh
collider plan web.threads.graphics
collider build web.threads.graphics --output web.threads.graphics:record=.bitmeadow/worker-graphics.json
```

Check that the hardware task executed before recording new evidence.
Use the CLI's isolated loopback server and a disposable Chrome profile.
The [document](../../../platforms/web/qualification/threads/graphics.js)
transfers each unused canvas through a MessagePort to an
[Emscripten pthread](../../../platforms/web/Sources/WebRendering/RenderThread.cpp).
Require shared Wasm memory and cross-origin isolation on both sides.

1. In a [worker animation callback](../../../platforms/web/qualification/threads/worker.js),
   clear an RGBA8 texture red. Blend blue at alpha 128 over the right half
   using WebGPU, then repeat with Graphite on the same device. Copy each
   result to the current canvas texture before yielding. Sample two interior
   pixels from the copy on the worker only. Expect opaque red and
   `[127, 0, 128, 255]` within one code value. Await queue completion and
   drain Graphite before accepting each frame.
2. Inject a hide message with a callback pending. Require cancellation,
   no new draw while hidden and correct pixels at the resumed size.
   Attach a replacement canvas with a submission outstanding, then destroy
   the device during another submission. Reject both stale results and
   require matching pixels after each replacement.
3. Trace Emscripten's JavaScript proxy function on the worker. Require
   one asynchronous bootstrap call and zero further calls through teardown.
   Revalidate this hook and the pthread lookup against new Emscripten pins.

Run `20270101T000118.496Z-4122785963` found two synchronous `fd_write`
calls from Skia logging failed maps during device loss. Routing the
platform log sink to the calling thread's console preserved diagnostics
and removed both calls. Run `20270101T000349.755Z-1110686126` passed
on Linux with headless Chrome 159.0.8154.58, NVIDIA Lovelace, driver
620.85.02, Emscripten 7.0.5 (`0c579737e35d`), Skia `b91e0874186d` and
Dawn `dfc836b2dea3`. Both 300×150 controls passed, followed by 120×48
after resume and 96×64 after each replacement. Six Graphite submissions
across two device generations left no outstanding work.

This check forces Vulkan and uses synthetic visibility and size messages.
It establishes worker correctness in that configuration. Check the real
document lifecycle, browser defaults, application integration, independent
progress and display timing separately.

### Worker application

On Linux x86_64, run the [application check](../../../collider/internal/webapp/worker.go)
and its native reference. Check the resolved keys and distinguish local
execution from reuse. Both tests require a hardware GPU.

```sh
collider plan web.threads.application
collider build web.threads.application --output web.threads.application:record=.bitmeadow/application.json
collider test gpu-drm.linux-x86_64 --filter gpuDRM_interactiveWindow
```

Compile the [shared panel](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/InteractionPanel.swift)
as an external Swift client with the same package boundary as a consumer.
Use the pthread runtime, Swift modules, C and C++ bridges, Skia and linker
throughout. Pthreads import memory. Export that same memory for
JavaScriptKit and enable its shared-memory string handling. Install the
JavaScript event loop on the document only. Trap attempts to invoke its
bindings from the render pthread. Run the [registrar checks](#threaded-runtime-controls)
on each runtime change.

1. Check [view observation](#application-module-availability) before
   painting. Compare the accessible button and editor with the
   [native scene](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/InteractionPixels.swift).
   Sample retained paint at (32, 32) and GPUView at (width − 32, 32).
   Expect opaque red and green, reversed after the press. Compare native
   BGRA with browser RGBA within one code value. An unchanged turn must
   acquire no canvas texture and submit nothing.
2. Pause the [worker](../../../platforms/web/qualification/threads/application-worker.js)
   inside composition at texture acquisition. The [document](../../../platforms/web/qualification/threads/client.js)
   must deliver a press, focus, selection and Unicode edit before it
   releases the worker. Deny a second publication until the first fence
   completes. Check the original pixels, then the edit and new pixels.
   Replace a selection through composition and paste. Repeat after a
   backing scale change, resize and resume.
3. Hold another paste and replace the Swift root during recording. Attach
   a fresh OffscreenCanvas with the old submission pending. Reject the old
   canvas result, replay its draw request and completion against the new
   frame and resolve the paste. Require a fresh empty editor, the initial colors and the
   new frame's credit intact. Destroy and replace the device. Check the
   recovered pixels, zero outstanding work and zero proxies after bootstrap.

Run `20270101T004354.765Z-1827171341` executed the Swift, snapshot,
graphics and application checks. The patched Swift probe measured
2,984,051 Wasm bytes. Both loads passed with 40,000 visits and 2,000
Observation callbacks per consumer per load.

Run `20270101T004628.430Z-2852193089` passed the native reference on
Linux Vulkan with an RTX 4090 and driver 620.85.02. The matching
application check in `20270101T004628.018Z-1446809046` used headless
Chromium 159 and NVIDIA Lovelace on Linux. Its Wasm imports
comprised 99 env, 23 JavaScriptKit, 26 BridgeJS and 10 WASI entries.
The document delivered the events before the recorder resumed. The
pointer at (232, 32) hit the moved button in the latest 416×160 geometry
after the 360×160 and 540×240 turns. That point missed the old bounds.
Eighteen submissions across two devices drained. The
superseded canvas result was rejected.

The browser exercises production event handlers with synthetic DOM
events, a controlled clipboard provider and explicit size and lifecycle
changes. A headless document without OS focus needs a focus event after
changing the active element. Real activation and permission prompts,
IME integration, browser zoom, navigation and display timing need
separate acceptance. This check uses a single outstanding revision.
The [packaged GPUView check](#threaded-sdk-delivery) exercises preparation
failure and retry through the owning view.

### Independent progress

Set budgets before the comparison. Use a 360×160 window with a spring
and a released finger scroll. Run three matched pairs, alternating order,
after warming the pipeline. Compare a free document with a 250 ms busy
turn after the same input. Keep the worker callback clock, publication,
GPU work and instrumentation identical. Use the physical display only
for measurements. Headless runs check order, pixels and ownership only.

For this small workload require the following in each measured trial.

* Hold at most one pending publication, one active scene and one GPU
  submission awaiting completion. Recover the latest eligible edit.
* Observe at least three distinct spring positions and scroll samples
  with completed submissions during the busy turn. The busy trial must
  retain at least half the completed frames of its free partner.
* Allow 100 ms from the triggering event to the first worker submission
  and 100 ms from the interruption after recovery to its submission.
  Charge synchronous encoding and the GPU queue span separately. Allow
  8 ms each at the 95th percentile and two CPU cores on average for the
  browser process tree, including the injected busy loop.
* Allow 5 s from navigation to the first submission, 256 MiB of shared
  Wasm capacity and 16 MiB of additional capacity after warmup.
  Record allocation requests, crossings and missed callback estimates.

These are regression limits for this fixture. A completion does not
establish when a physical pixel became visible.

Run the first check headless on hardware WebGPU. The second opens a
small temporary Chrome window on the active Wayland desktop. Verify the
[physical display](../../graphics/render-benchmarking.md#render-benchmarking)
and hardware timestamps before using its results. Collider runs the
measurement alone. A cached record repeats an earlier observation.

```sh
collider build web.threads.progress --output web.threads.progress:record=.bitmeadow/progress.json
collider build web.threads.measure --output web.threads.measure:record=.bitmeadow/web-measure.json
```

The [document](../../../platforms/web/qualification/threads/progress.js)
presses the motion panel's button and publishes once. After the first
completion it opens a shared gate. Either yield to the event loop or
stay in a synchronous turn. The [worker](../../../platforms/web/qualification/threads/progress-worker.js)
counts callbacks, submitted frames and completions separately. Count
only frames begun and completed inside the gate, including readback.
Locate the card on one row and hash a column of scrolling stripes.
Interrupt at x = 72 after recovery. Issue 64 more presses while that
frame owns the credit. Reject each extra publication and require x = 208
on the next one. An interrupted spring must never report completion.
The headless check also lets both motions finish and checks that the
spring completes once. No timing enters its result.

Measure navigation to the first submission. Sample 30 document callback
intervals, record ten 250 ms intervals on the static first frame, then
warm the motion path once. Compare three pairs in alternating order.
Measure input from synthetic dispatch to the worker's return from
submission. The second event starts after the stall. A blocked document
cannot dispatch new DOM input. Estimate skipped callback opportunities
from successive worker timestamps and the median document interval.
Bracket the drawing commands with WebGPU timestamps. That span includes
gaps in feeding the queue. The completion observation also covers probe
copies. Neither metric isolates GPU utilization.

**Linux x86_64, January 1, 2027 UTC.** Run `20270101T010839.172Z-2516000386`
executed both checks with client `b121d124f064`, Swift snapshot
2026-12-11-a, threaded runtime source `85458febdc1f`, Emscripten 7.0.5
and Chrome 159.0.8154.58. The RTX 4090 at `01:00.0` rendered and drove
the 3840×2160 HDMI display at 119.98 Hz with driver 620.85.02.
WebGPU reported NVIDIA Lovelace and the Chrome GPU process ran on that
device. Chrome logged a Wayland Vulkan surface warning even with default
backend selection. Hardware timestamps and canvas readbacks succeeded.
The CPU governor was powersave. GPU clocks were unchanged from the desktop
configuration, observed at P2 and 2535 MHz before launch. Clock locks
were unverified. A browser with video decode, terminal and development
tools shared the desktop. The one-minute load average was 2.15.

Every interval contained 30 callbacks, 30 submitted frames and 30
completions. Each showed 30 distinct spring positions and 29–30 scroll
samples. No callback gap suggested a missed interval at 8.335 ms.
Times below are milliseconds. Encoding, GPU span and submission to queue
completion are per-trial 95th percentiles.

| Pair | Document | Input | Interrupt | Encoding | GPU span | Completion | CPU cores |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Free | 7.505 | 3.760 | 0.445 | 1.180 | 1.240 | 0.36 |
| 1 | Busy | 7.305 | 2.770 | 0.510 | 1.442 | 1.395 | 1.43 |
| 2 | Busy | 7.330 | 4.375 | 0.435 | 0.983 | 0.965 | 1.39 |
| 2 | Free | 6.575 | 3.715 | 0.575 | 1.442 | 1.660 | 0.99 |
| 3 | Free | 7.335 | 3.620 | 0.440 | 1.245 | 1.465 | 0.28 |
| 3 | Busy | 0.955 | 3.795 | 0.510 | 1.442 | 1.440 | 1.51 |

Startup took 417 ms. Shared Wasm capacity stayed at 16 MiB after warmup.
This excludes browser and GPU memory. Each trial recorded 1,344 worker
import calls and 7,149 worker allocation requests in 32 draws through
interruption. The document made 1,081–1,108 requests through recovery.
Counts cover wrapped malloc, calloc and realloc calls. One frame at a
time drained all 233 submissions, including warmup and recovery.

The first default-backend run `20270101T010216.866Z-155354725` exceeded
the two-core limit on the fourth trial with the document free (2.04).
CPU estimates sum the disposable Chrome tree's user and system ticks
from Linux procfs at 10 ms resolution. The sampling interval straddles
the gate. Separate fresh-profile activity with the fixed static interval
above. Its sixth sample reached 1.51 cores in `20270101T010628.558Z-2630674836`
and 1.71 in the final run without motion. Both warmed comparisons passed
the original limits with no baseline subtraction.

Run `20270101T010557.188Z-2846551673` also passed the application and
worker graphics controls. Run `20270101T010639.854Z-1960066300` passed
browser rendering, GPUView, runtime graph and frame execution and reused
the portable Wasm, render model, frame planning and UI records.

## Portable frame preparation

Run `collider test wasm-frame.linux-x86_64` and export the
`test.wasm-frame.linux-x86_64:record` output. The [fixture](../../../integration-tests/wasm-frame/main.swift)
links the production planner and rendering contracts with recorded text
metrics. It needs no platform font service or device. Loading the entire
text service pulled in the actor executor through isolated cleanup.
Keeping line geometry and glyph positions separate preserved native
cleanup and the runtime import boundary.

Run `20270101T000708.287Z-2585057864` matched the Linux reference with
Swift 6.4.4 and Chromium 159.0.8154.59. The reactor exported memory,
`_initialize`, `submitFrame` and `completeFrame` with 23 initial pages.
Use the nonisolated array identity helper for both snapshot buffers and
binding pages. An actor-isolated buffer closure in `SnapshotStorage.bindings`
introduced an executor check and the rejected `clock_res_get` import.
Check the following workload again when selecting a drawing backend.

- Compile the four-layer revision through the production publication
  owner. Hold the first plan, skip one publication and verify the new
  paint opacity and unchanged client contributions. Keep the application
  actor out of this fixture. Linking the actor-owned tree store pulled
  in `clock_res_get`. The independent publication and compiler passed the
  original import filter and matched native output in Chromium 159.
- Reject invalid spans, strides, alignments and overflowing offsets.
  Normalize BGRA with alpha and verify the default output encoding and
  sRGB transfer. Evaluate opacity halfway through a linear animation.
- Append each root with the production `UInt32.max` sentinel. Direct
  conversion to `Int` trapped in Chromium and passed on 64-bit Linux.
  Clamp to the target integer range before bounding by collection size.
  Project at scale two. Layers 1 and 3 sample
  surface 7 with visible widths 16 and 8. Layer 2 uses paint 7 between
  them. Exclude the offscreen surface. Redraw all 50 by 20 pixels on
  the next identical revision when the target preserves nothing.
- Produce a 16 by 12 extended-range image. Use the same image for
  source and destination-in coverage, multiply a rectangle over it
  and draw recorded text with source-over at glyph origins (2, 10)
  and (11, 10). The text and image handles share a number.
- Fail acquisition before submission. Fill the only slot, replace its
  target, then retire the discarded submission after returning to the
  browser. An early completion releases nothing. The matching completion
  releases surface 7 once across both appearances, even on a duplicate
  callback. No physical display time is available.

This compares semantic results and lifetime. The renderer must
also compare pixels, GPU completion, resource pressure and device loss.

## Swift and Collider

The Phase 1 standalone measurements below are historical controls.
Use the browser runtime above for current portability evidence.

The [Swift 6.4.3 SDK instructions](https://www.swift.org/documentation/articles/wasm-getting-started.html)
identify `swift-6.4.3-RELEASE_wasm`. Streaming the [published archive](https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz)
through SHA-256 matched `5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12`.
The full SDK includes `wasm32-unknown-wasip1`, Swift, Foundation,
Synchronization and a static concurrency runtime. The compiler reports
32-bit pointers. Module presence does not establish API completeness,
threading, executor progress, C++ compatibility or browser startup.
Use the matching full language toolchain for parity.

Run `collider build wasm.input` for the cross-build alone. Run
`collider test wasm-input.linux-x86_64` for the comparison. Capture the
binary, execution record and canonical inputs together with

```sh
collider build test.wasm-input.linux-x86_64 --results inputs.json \
  --output wasm.input:wasm=input.wasm \
  --output test.wasm-input.linux-x86_64:record=record.json
```

The Linux builder used [Swift 6.4.3 and its SDK](../../../collider/toolchain/toolchain-inputs.json),
Swift 6 mode, `-O`, static Swift libraries and wasm-ld with section
garbage collection. The SDK supplies the target Clang builtins as well
as Swift resources. The [consumer](../../../integration-tests/wasm-input/main.swift)
(Git blob `52af8ec3603e2c85fbee20dfbd44975e6679ed4c`) imported the separately
compiled BitmeadowInput module. Linux x86_64 and WasmKit printed identical
digit positions, unknown keys and UTF-8 payloads. The consumer checked
out-of-range digits at both integer extremes and rejected converting
`UInt32.max` to a signed 32-bit Int on Wasm.

The command exports `_start` and `memory`. One unshared 32-bit memory
starts at 20 pages with no declared maximum. The record lists target
features and all 14 `wasi_snapshot_preview1` function imports. The
[import check](../../../collider/internal/wasm/check/inspect.go) rejects
additional functions, foreign modules and imported memory. WasmKit ran
without directory grants even though the Swift runtime imports `path_open`.
Recheck each requirement before admitting another import. Qualify the
browser loader independently, including unresolved import diagnostics
and operation without general filesystem or socket access.

### Geometry comparison

Run `collider test wasm-geometry.linux-x86_64 wasm-input.linux-x86_64`.
Capture the same slots as above with `geometry` in place of `input`.
The [geometry client](../../../integration-tests/wasm-geometry/main.swift)
(Git blob `991b339ddcdcc97e1c8773c583d7296e20dee9b9`) passed against
BitmeadowGeometry on Linux and in WasmKit. The Swift SDK's WASILibc provides
sine and cosine. The rotation and composed transform agreed within
`1e-12`. The same signed rectangles, empty insets, nonfinite inputs and
half-open boundaries passed. An area of 8,589,934,590 square units
converted exactly to native Int and failed checked conversion to wasm32 Int.

The 7,195,989-byte Wasm command had SHA-256
`8560890d463b13852030fbc10b446c37dcbde56acb066ba9260f8439b52ac25b`.
It required the same imports, exports, features and memory limits as the
input command. Sharing the recipe changed the input task keys but preserved
the previous input binary byte for byte. A warm run reused both command
and comparison pairs and the four native products. Keep each fixture's
sources out of the other's keys.

### Time comparison

Run `collider test wasm-time.linux-x86_64`. The [time consumer](../../../integration-tests/wasm-time/main.swift)
(Git blob `246d191431b5e17f88fe3e65c8c926921f28fca1`) uses the same package
identity on both targets to exercise package-only arithmetic. Linux and
WasmKit agreed on fractional nanoseconds, half ties, invalid readings,
the last representable durations and overflow in both multiplication
and addition. A rounded Double representation of `UInt64.max` is already
out of range. Check the bound before converting.

The first Linux link exposed a dependency on libm from general floating
point rounding. Truncation and rounding a positive fractional remainder
of at least one half up need no such dependency. The 7,177,269-byte
command (SHA-256 `04d15c503f6d007a4cd9f30fbddb5724859bda7b3849114ef6cb9c6bd05311ac`)
had the same import, export, feature and memory record as geometry. It
does not request a host clock. The input and geometry binaries retained
their recorded digests.

### Paint payload comparison

Run `collider test wasm-paint.linux-x86_64`. The [paint consumer](../../../integration-tests/wasm-paint/main.swift)
imports BitmeadowGraphics. The original trial (Git blob
`7d63d6e26ed5b33f51e9d6465e16aabd02e37105`) used BitmeadowTypes
with its BitmeadowGeometry and BitmeadowInput dependencies. WASILibc
supplies the power function used by color conversion. Linux and WasmKit
decoded an extended-range color, path and scalar at a nonzero offset.
They rejected truncated ranges, impossible counts, unknown verbs and
paths consuming too many or too few points. A failed append left the
existing bytes intact.

Use synthetic headers to check sizes without allocating large buffers.
Both accepted 2,147,483,644 bytes. Only Linux accepted 2,147,483,648
and 4,294,967,292. Both rejected a length of 4,294,967,296. The
7,434,675-byte command (SHA-256 `bc72d3f11703629ab4e0d9d6b934395205263c6a3b90a7f823b58ac6e522d5b9`)
started at 21 pages with the same imports, exports and features as input.

### Synchronization and diagnostics

Run `collider test wasm-synchronization.linux-x86_64 wasm-diagnostics.linux-x86_64`.
On Linux and WasmKit the [lock consumer](../../../integration-tests/wasm-synchronization/main.swift)
rejected nested access without running its body, threw during the next
borrow and recovered the expected value. The [external logging client](../../../integration-tests/wasm-diagnostics/main.swift)
truncated a multibyte message at a scalar boundary, replaced its receiver
inside delivery, logged recursively and released the original capture
before the next call. Cancelling a stale registration preserved the new
one. A final call without a Wasm receiver produced no output. Keep native
descriptor redirection and contention tests alongside these comparisons.

### Resource disposal

Run `collider test wasm-resources.linux-x86_64`. The [resource client](../../../integration-tests/wasm-resources/main.swift)
used a counted handle with no descriptor, thread or external runtime.
Linux and WasmKit observed no owner after failed acquisition, zero
releases after transfer, one after explicit disposal and a second when
a later borrow threw. Check the counts before process exit.

### Headless Foundation

Run `collider test wasm-foundation.linux-x86_64` and
`collider test HeadlessFoundationTests` on each applicable native role.
The [external client](../../../integration-tests/public-source-contracts/Sources/FoundationClient/FoundationClient.swift)
imports only BitmeadowFoundation. It checks a rectangle inset and logs
through a bounded receiver before cancelling the registration. Linux
and WasmKit emitted the same line. The same client ran on macOS. The
Wasm command consumes separate client, Foundation, geometry, diagnostics
and synchronization objects, without a host, UI, graphics SDK or driver.
With Swift 6.4.3 the 7,207,397-byte command (SHA-256
`82a9a269a899b83d94f87f094330792e6d5b17a6afcb61ef550f8aacaca56281`)
started at 20 pages with no maximum. It retained the input client's
14 WASI imports and exported only memory and `_start`.

### Foundation witnesses

| Witness | Required trial |
| --- | --- |
| [OwnedHandle](../../../frameworks/foundation/Sources/ResourceOwnership/OwnedHandle.swift) | Check failed acquisition, transfer, cancellation and exactly-once disposal before the runtime exits. |
| [PhysicalKey](../../../frameworks/foundation/Sources/BitmeadowInput/PhysicalKey.swift) | Use the same source and data on native and Wasm. Check digit positions, unknown keys and text payloads without any native key table. |
| [Geometry](../../../frameworks/foundation/Sources/BitmeadowGeometry/Geometry.swift) | Check WASILibc rotation against native math, finite values, signed offsets, large extents, overflow and tolerances. |
| [Time](../../../frameworks/foundation/Sources/TimeConversion/Nanoseconds.swift) | Compare elapsed durations and finite second readings with explicit rounding. Keep origin selection and time acquisition in the caller. |
| [Paint payload](../../../frameworks/graphics/Sources/BitmeadowGraphics/PaintPayload.swift) | Reject unrepresentable counts, alignment overflow and out-of-bounds ranges before reserving storage or indexing bytes. |
| [Lock](../../../frameworks/foundation/Sources/BitmeadowSynchronization/Lock.swift) | Exercise single-owner access and nested callback attempts without pthread or blocking waits. Keep native contention and sanitizer tests. A no-op lock cannot prove isolation. |
| [Diagnostics](../../../frameworks/foundation/Sources/BitmeadowDiagnostics/BitmeadowLogger.swift) | Capture bounded records with a supplied sink and a missing sink. Keep descriptor writes and closing authority in their adapter. |
| [Application launch](../../../frameworks/application/Sources/BitmeadowApp/PlatformAppHost.swift) | Return from startup, drive callbacks, cancel pending work and detach. Check scene lifetime after `host.run()` returns and distinguish explicit teardown from process exit. |

## Build and reuse

At [`a52ee2a5`](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49231934170)
a separate Linux checkout reproduced all 26 published outputs byte for
byte. Nine module tasks each produced a Swift module and object, and
eight commands linked the consumers. Repeat after publication with

```sh
collider build 'wasm.module.*' wasm.input wasm.geometry wasm.time wasm.paint \
  wasm.synchronization wasm.diagnostics wasm.resources wasm.foundation --reproduce
```

With separate Wasm module and object products, two local stores agreed
on keys and output digests for all twenty tasks in the four comparisons.
The warm repeat reused all twenty. Change the paint client alone to
exercise linking and execution while preserving the framework products.

At [`91c32108`](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49225015113),
`collider build 'wasm.module.*' wasm.input wasm.geometry wasm.time wasm.paint --reproduce`
on a separate Linux checkout reproduced the published Swift modules and
object files for all four owners and all four linked Wasm executables
byte for byte.

After [hosted execution](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49218347941)
at `f009eb3e`, `collider build wasm.input wasm.geometry wasm.time --reproduce`
on the separate Linux checkout reproduced all three published binaries
with the digests recorded here.

The initial plan preserved all 1,247 existing keys and added two Linux
tests job tasks. A fresh isolated store executed the Linux framework
compile and link, cross-build and comparison. A warm repeat reused all
four. Independent stores produced identical 7,192,238-byte commands
(SHA-256 `e98abeafbb5abc59775bdc371c55a0e62c6ab3cadbf11a44742acc99b1ed6708`)
and identical records. Disable incremental LLVM code generation on clean
builds to remove the path-dependent hash. A control link without section
garbage collection produced 7,578,140 bytes and the check rejected
`clock_res_get` before execution. Repeat this comparison when changing
link policy.

[Hosted CI](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49215831589)
passed the comparison with the declared Linux toolchain. After publication,
`collider build wasm.input --reproduce` on a separate Linux checkout
matched the hosted binary byte for byte. The native libraries on that
machine differed from the declared packages, so the local native
comparison used its own key. Repeat binary reproduction independently
of native toolchain matching.

Use a clean store, then a warm repeat. Compare actual keys, interfaces,
linked payloads, imports, executed actions and pass records. Exercise an
unavailable SDK, a wrong checksum and disallowed native imports. Check
offline replay and clean checkout reproducibility. Never treat a missing
runner, skipped execution or software-only adapter as hardware evidence.

| Single change | Required effect | Reusable controls |
| --- | --- | --- |
| Wasm SDK or target feature | Rebuild affected target modules and relink | Host tools and native products |
| Browser loader or DOM adapter body | Repackage or rebuild the adapter and rerun host tests | Independent Wasm consumer and shared Swift compiles |
| WGSL binding layout | Regenerate dependent shaders, validate bindings and rerun draws | Unrelated UI and native shaders with different sources |
| Browser engine version | Rerun its environment-dependent tests | Identical application bytes and compiler results |
| Linux evdev translation | Revalidate Linux input | Portable Wasm, browser mapping, Mac host and UI compilation |

Report uncompressed and transferred sizes of code, runtime, fonts, assets
and loader separately. Record cold and warm initialization, input response,
frame interval distribution, missed opportunities, JS crossings and bytes
copied, peak linear memory, GPU allocations, queue depth and retained
handles after repeated detach. Fix the device, adapter, browser build,
origin policy, viewport, scale, power mode and workload. Establish a
baseline before optimizing and investigate regressions at equal quality.

## Browser bindings

The [JavaScriptKit 0.64.0 manifest](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/Package.swift)
provides JS interop and event-loop products. Its macro dependency
introduces host SwiftSyntax work. Account for that work separately from
the target runtime. The [BridgeJS documentation](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/README.md)
marks the plugin experimental. Track generated Swift, JS, tool inputs
and runtime compatibility in Collider if selected.

[WebAPIKit 0.2.0](https://github.com/swiftwasm/WebAPIKit/blob/0.2.0/Package.swift)
declares JavaScriptKit from 0.29.0 up to the next major and uses Swift 5
language mode. Its [DOM bindings](https://github.com/swiftwasm/WebAPIKit/blob/0.2.0/Sources/DOM/Generated.swift)
include frame requests, listeners, keyboard and composition events and
selection. Its [WebGPU bindings](https://github.com/swiftwasm/WebAPIKit/blob/0.2.0/Sources/WebGPU/Generated.swift)
include adapter requests, async pipeline creation and current textures.
The WebGPU target also pulls in DOM, WebAudio, WebAnimations and WebGL1.
Run the [comparison](../../../collider/internal/wasm/check/dom_test.go)
on Linux from `collider/`. Set either variable alone to isolate a trial.

```sh
BITMEADOW_DOM_CHECK=1 BITMEADOW_HISTORY_CHECK=1 collider --go-tool test -v -timeout 10m -count=1 ./internal/wasm/check
```

On 2026-12-14 the Swift 6 [probe](../../../platforms/web/qualification/fixtures/dom/Probe.swift)
used the application's pinned runtime. Collider acquired verified archives
before isolated compilation. The typed build added JavaScriptBigIntSupport
and WebAPIKit's ECMAScript, WebAPIBase and DOM in their declared language
modes. Neither build needed SwiftSyntax or a macro plugin.

| Binding | Raw linked Wasm bytes | JavaScriptKit calls per warm batch | Clicks delivered across two dispatches |
| --- | ---: | ---: | ---: |
| JavaScriptKit 0.64.0 | 8,391,457 | 96 | 1 |
| With WebAPIKit DOM 0.2.0 | 65,334,447 | 97 | 2 |

Each batch checks a missing method and a thrown selector error through
JavaScriptKit, a null query, a button listener and frame cancellation.
The [driver](../../../platforms/web/qualification/fixtures/dom/probe.js) counts
calls into the JS import table on the second run. These are probe costs,
not application frame counts. Both variants reached the next animation
callback without firing the cancelled callback.

Keep JavaScriptKit and browser-owned listener handles. WebAPIKit wrapped
the same Swift closure separately for add and remove. Dispatch after
removal still invoked it. The typed binary also required 17 extra SDK
descriptor and path imports starting with `fd_fdstat_set_flags`. Only the
diagnostic driver supplied throwing imports. None ran. A successful
comparison records this failure of the typed candidate. Reopen on
binding or generator changes when removal suppresses the second click,
callback retention returns to baseline, imports fit the audited host
and the linked cost justifies adoption. Qualify WebGPU separately.

## Returning application

Run `collider test wasm-app.linux-x86_64`. The [app comparison](../../../integration-tests/wasm-app/main.swift)
builds the same `@main` App declaration for Linux and Chromium. The
fixture provides the App entry and an InMemoryAppHost in each assembly.
It imports BitmeadowApp and BitmeadowUI directly. Public Bitmeadow umbrella
launch and a deployable host remain separate work.

The [browser driver](../../../platforms/web/qualification/browser/application.js)
compiles the reactor asynchronously through the shared loader, connects
SwiftRuntime, calls `_initialize` once and invokes the compiler's
`__main_argc_argv` through `bridge.main()`. Swift installs
[JavaScriptEventLoop](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/Sources/JavaScriptEventLoop/JavaScriptEventLoop.swift)
with a four-millisecond yield interval before starting the scene.
Application startup returns to JS. Neither host drains a nested queue.

The original reactor reached the next timer turn with an unfinished
paste. With the executor installed, a suspended ordinary main-actor
paste resumed and produced `newé` on both targets. An explicit task
executor still exercises independent cancellation of a late image fetch.
Keep these checks distinct.

1. Require coalesced demand at launch. Cancel the animation ticket,
   background the scene and yield through a timer. Resume with a new
   ticket, restore key status and resize from 180 to 224 points. Check
   focused input, frame timestamp, visible publication, semantic focus
   and denial of a cut without data loss.
2. Start a paste and marked text, then disconnect during the read.
   Remove the JS callback by identity, release its one-shot Swift
   closure and resume the continuation once. Verify the old session
   retires, composition ends and stale semantic actions fail.
3. Reuse the scene number and start a new read. Deliver the cancelled
   image and old read after reuse. Grow unshared Wasm memory by one page
   with the new read pending. Check the previous buffer is detached,
   deliver UTF-8 text through a promise and reject a duplicate reply.
   Record a second animation frame and verify the updated accessibility
   value. Require an empty callback table at shutdown.

On 2026-12-14 full Swift 6.4.3 and Chrome Headless Shell 159.0.8154.59
matched native Linux with GPU access disabled. Sixteen fresh profiles
passed with the same app bytes. A 60-second virtual clock budget
occasionally expired before the first animation callback. The app gets
300 seconds of virtual time within the unchanged real process deadline.
Declare UTF-8 before the inline script. Without it Chrome decoded the
non-ASCII reply as two characters.

The [binding task](../../../collider/internal/wasm/bindings/kit.go)
builds the dynamic API and event loop from JavaScriptKit 0.64.0 with
their C modules and matching 45,006-byte runtime. The linked Wasm measured
14,080,071 bytes. It imports 17 SDK functions, 26 JavaScriptKit functions
and 35 BridgeJS intrinsics. As in [upstream assembly](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/Plugins/PackageToJS/Templates/instantiate.js),
any use of the latter traps in this configuration. No macro plugin or
SwiftSyntax build runs. Any blocking poll fails the comparison.

For the browser-only checks, use the same instance.

1. Suspend the primary root. Mount another scene with the same scene
   number in a same-origin iframe. Exercise persisted hide and restore
   while frozen. Remeasure focus, scale and border-box width on resume.
   Remove the element, reuse its slot and send input to both elements.
   Require only the new listener to run. Navigate the iframe and verify
   exactly one retirement per mount. The two peer publications supplement
   the two native comparisons. This target records visibility without pixels.
2. Cancel before provider registration, reenter Swift synchronously from
   JS and catch promise rejection. Resume 256 promises in 16 main-actor
   batches with an explicit timer yield per batch. Require keyboard input
   from an unrelated timer before completion. This tests cooperative work
   under load. Arbitrary Swift code can still monopolize the thread.

The opt-in [history trial](../../../platforms/web/qualification/browser/history.mjs)
uses Node and installed Chrome under `/opt/google/chrome` in a disposable
headless profile with GPU disabled and private loopback only. Navigate to
another page and call `history.back()`. Require persisted pagehide and
pageshow, a hidden document, suspension, renewed frame demand and the
original reactor completing paste. Reject a second launch. Chrome 159
restored the scene. A ticket sometimes ran before navigation, leaving
no damage on return. Invalidate on persisted pageshow even in that case.
The pinned headless shell exercises scripted transitions on every run.
Clipboard permissions and provider replies remain simulated in the
recording host. Check actual clipboard behavior in the external application.

An isolated cache executed all ten comparisons. BitmeadowUI retained
`cbc7577e0194` and the frame retained `110126b846d8`. The binding build
`6ba3960513c3` reused the same runtime bytes. Application `9f602810b86b`
ran as comparison `aef6fa25d705`.

## Host and services

Repeat the [returning application](#returning-application) for lifecycle
or executor changes. Compare a small direct import at the hot boundary
when bridge costs warrant it. Record retained objects and data movement.
Use [animation callbacks](https://developer.mozilla.org/en-US/docs/Web/API/Window/requestAnimationFrame)
with delayed and missing turns. Keep the GPU-disabled control for callback
ordering. Exercise the real host with isolation and [shared memory](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/SharedArrayBuffer).
Grow memory while each owner holds a view. Reacquire views on both sides
and check bounds against the new memory size. Do not rely on old shared
buffers detaching.

Replay hidden, resumed, detached and restored pages. Include a stale
callback after reuse of a root ID, memory growth during transfer, pending
permissions on detach and cancellation before provider registration.
Check that late results release storage without mutating the new root.
Bound the work per turn and verify an unrelated input still progresses.

## Rendering decision

The [Web Phase 4 investigation](browser-graphite-qualification.md)
established single-module Graphite drawing, queue ordering and recovery
with full Swift. Keep the zero-WASI gate open until generated glue and
the portable suite pass the import audit.

At [Skia 8545bf8a](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/)
the [CanvasKit build](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/modules/canvaskit/compile.sh)
selects Graphite and Dawn for WebGPU and disables Ganesh.
[Its link settings](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/modules/canvaskit/BUILD.gn)
use Emscripten `USE_WEBGPU` and Asyncify.
[The Dawn pipeline](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnGraphicsPipeline.cpp)
lowers SkSL to WGSL. [Queue submission](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnQueueManager.cpp)
has a distinct Emscripten completion path. Audit every reachable wait,
including [busy waits](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnAsyncWait.cpp),
pipeline creation, readback, loss and destruction.

The [Bitmeadow prebuilt](../../../collider/internal/skia/prebuilt.go)
disables Dawn. Its [current bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
uses native targets and synchronization. [Native Dawn](https://dawn.googlesource.com/dawn/+/refs/heads/main/README.md)
and [Emdawnwebgpu](https://dawn.googlesource.com/dawn/+/refs/heads/main/src/emdawnwebgpu/pkg/README.md)
provide distinct routes to WebGPU. Verify the exact Emscripten port,
header revision and API used by the pin. A current port cannot be
assumed interchangeable with the CanvasKit recipe.

Use the [normal browser acceptance procedure](browser-graphite-qualification.md#normal-browser-acceptance).
Verify the actual adapter when diagnosing rendering failures. Report
unavailable WebGPU without asking users to change browser settings.

## Browser build products

On Linux resolve the build tasks by exact name. Set
`BITMEADOW_WEB_SWIFT_ARCHIVE` to select a local digest-checked Swift
source archive when needed. Inspect the first
plan, then repeat the plan after building to verify reuse.

```sh
collider plan web.distribution
collider build web.distribution
collider plan web.distribution
```

The [SDK](../../../collider/internal/websdk/sdk.go) builds the full Swift
standard library for Emscripten under fixed sandbox paths and packages
the resolved Clang resources. Two local builds across a formatting
change produced the same SDK tar digest beginning `2dfb58131d61`.
The [bindings](../../../collider/internal/webkitbindings/kit.go) consume
the SDK and compiler tree digests and provide the matched executor, objects, modules,
C headers, import declarations and JavaScriptKit runtime. Keep the
WASI comparison independent. The [port](../../../collider/internal/webport/port.go)
owns the Emdawn archive and device-loss patch.

The [compiler](../../../collider/internal/webcompiler/compiler.go)
stages the pinned host tools once. Mount the tree read-only in each
browser compilation, including the runtime and JavaScriptKit. The runtime
uses the same Clang, archiver and ranlib. Check that only the compiler
producer extracts the Swift snapshot. The host leases one immutable
Emscripten installation by archive digest. Each link gets a private writable Emscripten
sysroot and the same fixed sandbox paths. The recipes key the Node
executable by digest and check the SDK fallback font against
its pinned digest. Acquisition precedes offline compilation.

| Product | Reuse boundary |
| --- | --- |
| [web.skia](../../../collider/internal/webskia/skia.go) | Graphite, SkParagraph, shaper and dependency archives with matching headers and Roboto. Include the libpng prebuilt configuration header. |
| [web.frameworks](../../../collider/internal/webframework/tasks.go) | One ordered portable closure of Swift modules, objects and native bridges. A framework source edit rebuilds the closure. |
| web.host | Swift application host and document module. No Skia or fixture inputs. |
| [web.renderer](../../../collider/internal/webrender/render.go) | Shared drawing and text objects, Swift macro plugin and adapted importer headers. |
| [web.distribution](../../../collider/internal/webapp/distribution.go) | Generic application assembly, toolchain requirements and runtime for the external Web SDK. |

Select the distribution explicitly. The package consumes the SDK,
renderer and application host. Browser portability checks and native
targets remain independent. Compare the warm plan and resolved keys after
a recipe change. An unchanged SDK tree should leave JavaScriptKit reusable.

## Browser application host

The [application entry](../../../platforms/web/Package/main.js)
starts [WebHost](../../../platforms/web/Sources/WebHost/WebAppHost.swift)
with the JavaScriptKit runtime and a single document root. The Swift
scene owns input and semantic state independently of the drawing device.
The document transfers a fresh canvas on device replacement. The
[worker](../../../platforms/web/Runtime/renderer.js) configures the surface
and its [Graphite session](../../../platforms/web/Runtime/graphite.js)
owns submission limits, asynchronous completion and device retirement.
A late callback cannot publish into a replacement scene.

Phase 5 demonstrated editing, keyboard navigation, virtual lists,
scrolling, image loading, clipboard use and persistence in Chromium.
Human screen reader use on ordinary page load, mobile keyboards, contrast,
secure editing and native equivalence remain open. Orca 51 announced
focus and list updates after direct landmark navigation but ignored the
first editor focus during automatic reading. Repeat real application use
with speech enabled before claiming support.

## Chromium Find

On Linux, Chromium's Find bar counted mounted semantic text and
reading-order projections. The observed results explain why an application
must implement its own reveal and highlight behavior for virtual content.

| Chrome 159.0.8154.58 on Linux | Matches | Reveal | Canvas highlight |
| --- | ---: | --- | --- |
| Canvas only | 0 | None | None |
| Mounted semantic text | 4 | Scrolled the DOM section 315 px | None |
| Reading order including unmounted text | 5 | Scrolled to 320 px without mounting the missing paragraph | None |

Both projections found the split styled match and the independent root.
Neither exposed the synthetic secure sentinel. Forward traversal wrapped
and reverse traversal returned to the previous match. After resize, edit
and removal the displayed totals stayed at four and five in these
captures. While Find owned focus, page selection was empty. Escape
returned focus to the section with the match selected, or to the original
button on canvas alone. Keep the browser shortcut alongside the
application search for reveal and highlights. Reopen this decision
if supported APIs expose a live active range or canvas highlighting.

## External browser SDK

Build the Web SDK on Linux x86_64 with the [browser build prerequisites](#browser-build-products).
Protected CI builds `web.distribution` for `sdk.package.web`. On ABI changes
trace the resolved graph from this archive through every Wasm object and
the final link. Require one pthread runtime, a matching worker bootstrap
and no dependency on an unshared application build. Check worker asset
digests and packaging as part of the same archive selection.
The package compiles the host and Graphite entry points once.
It consumes the browser compiler, Swift SDK, JavaScriptKit, Emdawn, Skia,
frameworks, host, drawing objects and browser runtime. Application sources,
recording entry points and the fixture pages stay outside the package.

[WebApplication](../../../platforms/web/Sources/WebApplication/ApplicationScene.swift)
binds the installed scene to [WebRendering](../../../platforms/web/Sources/WebRendering/WindowRenderer.swift).
Deliver input through the document binding independently of presentation.
Keep dependency patches for [Skia](../../../platforms/web/patches/emdawn.patch)
and [Emdawn](../../../platforms/web/patches/device-loss.patch) with the browser port.

Check how the finished package selects itself.

```sh
work=$(mktemp -d)
collider plan web.distribution
collider build web.distribution --output "web.distribution:tree=$work/sdk.tar"
mkdir "$work/sdk"
tar xf "$work/sdk.tar" -C "$work/sdk"
export BITMEADOW_WEB_PACKAGE="$work/sdk"
cd collider
collider --go-tool test -count=1 ./internal/webapp -run '^Test(WebDependencyMismatch|WebArchiveSelection)$'
```

The [selection checks](../../../collider/internal/webapp/distribution_test.go)
lock a temporary project to the artifact. Require rejection of conflicting
versions, conflicting revisions and a substituted archive before the
builder runs.

The Swift compiler and linker see read-only SDK mounts and client files
without a checkout or network. Export `web.distribution:archive` and
`web.distribution:descriptor`. Compare the compressed SHA-256 with the
descriptor.

Run applications directly using the [samples repository](https://github.com/bitmeadowhq/samples).
That repository owns application source, SDK pins, build instructions and
serving. Use the Bitmeadow CLI for preview and headless inspection.

### Threaded SDK delivery

Stage a single archive and its descriptor. Build the [external client](../../../integration-tests/browser/Startup/Sources/Startup/Client.swift)
with the CLI builder, a temporary SwiftPM lock and only the descriptor
in the SDK checkout. Run on Linux x86_64 with Chromium and WebGPU.

```sh
collider build web.distribution sdk.package.web \
  --output web.distribution:archive=.bitmeadow/BitmeadowWeb-wasm32.tar.gz \
  --output web.distribution:descriptor=.bitmeadow/BitmeadowWeb.json
collider build web.threads.control web.threads.swift web.threads.snapshot \
  web.threads.graphics web.threads.application web.threads.progress
collider test rendering.web.linux-x86_64 gpu-view.web.linux-x86_64
cd collider
BITMEADOW_WEB_ARCHIVE="$PWD/../.bitmeadow/BitmeadowWeb-wasm32.tar.gz" \
  collider --go-tool test -count=1 ./internal/bitmeadowrun -run '^TestThreadedDelivery$'
```

The [delivery check](../../../collider/internal/bitmeadowrun/webdelivery_test.go)
passed loopback PNG capture and a nested HTTPS navigation. Trust the
temporary server key only in the disposable browser. Check Swift
Observation and a 64-bit atomic, one application launch, one live worker
and shared Wasm memory. Simulate a background tab during worker startup.
The startup deadline must stop while hidden and restart on return.
Remove COOP and COEP separately. Both failures
must explain isolation before launch. Supply a bad Wasm integrity digest,
block worker construction, deny worker WebGPU and refuse context creation
after canvas transfer in separate attempts. Each showed a diagnostic,
left no live worker or application and succeeded once on a fresh canvas
after clearing the fault. These are local hosting checks.

Runs `20270101T011358.674Z-1102235878` and `20270101T011657.329Z-2119401786`
built the pthread runtime with the Observation patch, libraries and
bridges. The runtime controls passed in `20270101T012904.905Z-651492300`.
Run `20270101T013703.843Z-675101193` staged the archive and SDK package
and passed the graphics, application and progress controls. Archive
SHA-256 `dd3c1b646b48a11f840703d52d95e0d7ccdb289aa91c0de2a28937d864a0296d`
matched the descriptor. The selection checks rejected substituted bytes
and conflicting pins. The pinned compiler warned about isolation in
`_deinitOnExecutor` and Emscripten warned about the JavaScript cost of
growing shared memory.

Run `20270101T012155.528Z-285246982` first failed readback on an expired
canvas texture. Copy the submitted texture inside the worker callback.
The invalid WGSL case in `20270101T012412.254Z-1618350089` then exposed
a bind before validation. Yield the worker until the error scopes settle
and return the failure to the matching view. Both packaged browser suites
passed in `20270101T013851.519Z-1273427728`, including invalid shaders,
retry and device replacement. Use document turns between worker frames
for headless progress checks. Keep timing on a physical display.

Run `collider build web.threads.startup --output web.threads.startup:record=.bitmeadow/startup.json`
separately on an active display. The [startup probe](../../../integration-tests/browser/startup.js)
uses the same static client and measures from navigation. Run
`20270101T013818.712Z-3547694466` used the final staged archive,
a fresh Wayland Chrome 159.0.8154.58 profile on loopback and the
display-connected RTX 4090 with driver 620.85.02 at 3840×2160 and
119.98 Hz. Chrome warned about Wayland and Vulkan but acquired hardware
WebGPU. Another browser and developer tools shared the machine. One-minute
load was 1.88 before launch. The CPU governor was powersave. GPU clocks
read 2535 MHz in P2 before launch. Clock locking was unverified.
This is one observation, with no comparison threshold.

| Event | ms from navigation |
| --- | ---: |
| Worker script prepared | 141.13 |
| Worker entry | 152.47 |
| Worker Wasm instance | 155.54 |
| First canvas submission | 442.92 |
| Queue completion | 478.79 |
| Document revealed | 480.04 |

The worker and document share the same script. Compress each original
asset once with the browser's gzip stream after the measurement.

| Asset | Bytes | Gzip bytes |
| --- | ---: | ---: |
| site.js | 132,261 | 42,264 |
| app.wasm | 17,701,418 | 6,424,570 |

One second after completion shared Wasm capacity including stacks was
16,777,216 bytes. Graphite reported 598,444 budgeted context bytes and
4,282,368 recorder bytes. These counters omit browser and GPU process
totals. Live Wasm allocations, network latency and physical presentation
need separate instrumentation.

### Retained controls

For a scroll interaction, use a viewport shorter than the document and
test both line and pixel wheel events over a scrollable view. At each
edge, send several more outward deltas. The first inward delta must move
the document. Let the automatic indicator fade, then scroll again.
Require continued presentation and input delivery.

The browser host projects the scene cursor onto its current canvas.
Check Counter's button, field and draggable cursor area in sequence,
then send a pointer exit. Require CSS `pointer`, `text`, `grab` and
`default` respectively. Exercise the press with a real browser pointer
so capture is active. Check `grabbing` during the drag and `grab` on
release. A drag that begins on the lens in Landscape must move the lens
without scrolling. Outside it, a mouse drag must leave the document in
place and a touch drag must scroll a short viewport.

The shared-lock candidate built Counter for Linux and Wasm from the
same SwiftPM manifest and lock. A disposable SDK commit carrying
`BitmeadowWeb.json` produced the same site through the development CLI.
Changing the descriptor in the checkout did not override the Git object.
The CLI rejected a substituted download. The builder rejected mismatched
versions and revisions. Headless Chrome 159 with Vulkan ANGLE on the
RTX 4090 passed cold load, reload, counter input, resize and secure
text redaction. Substituting the Wasm file kept input unavailable and
reported an integrity error. Physical presentation, public release
selection and the full equivalence matrix remain open.

Both native hosts passed the UI tests with tracking enabled. Build the
same UI sources for Wasm and verify the [browser runtime and client](#application-module-availability)
together.

Collider run `20261219T052731.900Z-3885842125` resolved Web distribution
`254eff2af4d1`, portable frame `a459a9155c63` and returning application
`2cb7b1828f78`. The external counter built from that archive and its pinned
native dependency. The Web compiler used the December 11, 2026 Swift
development snapshot and native used Swift 6.4.4.

Headless Chrome 159.0.8154.58 with Vulkan ANGLE and WebGPU enabled
reported an RTX 4090 renderer and a non-fallback NVIDIA adapter.
The headless page capture returned transparent pixels. To check drawing,
queue a test-only copy of the current RGBA8 canvas texture after submission
and before expiry. Map the buffer asynchronously. The 180 by 48 button
and 240 by 48 field contained 137 and 85 distinct values. Each region's
pixel checksum repeated when resizing from 520 by 340 to 736 by 490.
Both changed after clicking the counter and the semantic title advanced
from Count 0 to Count 1. This verifies GPU texture contents. Normal
desktop presentation remains a separate check.

For the pressure control, instrument the packaged application in a
disposable browser profile. Return false from `_prepareUIFrame` for four
animation turns during resize and count `getCurrentTexture` calls. The
count stayed at two through all four refusals. Restoring the real function
produced the same resized pixels and allowed the next click. This forces
the host response. The [lifetime tests](../../graphics/render-benchmarking.md#held-revision-publication)
exercise actual credit exhaustion and release in Swift.

### Application module availability

The SDK 0.0.5 `BitmeadowWeb.json` selects the archive whose SHA-256 begins
`2bfe3d273d67`. Its `sdk/emscripten` contains the Swift runtime and
concurrency modules. Neither Swift Foundation nor Observation is present.
Foundation shim headers alone do not provide a Swift module.
The separate [Swift 6.4.4 WASI input](../../../collider/toolchain/toolchain-inputs.json)
contains both modules and static libraries for `wasm32-unknown-wasip1`.
The browser uses `wasm32-unknown-emscripten`. Keep the runtimes separate.
The [headless Foundation client](#headless-foundation) exercises
`BitmeadowFoundation`, a Bitmeadow product.

The [SDK recipe](../../../collider/internal/websdk/sdk.go) builds Swift
revision `85458febdc1f1fd3eb5b7e2aa6116ed7f41a0b4f`. In those sources
`SWIFT_ENABLE_EXPERIMENTAL_OBSERVATION` defaults to false. The recipe
enables it explicitly. The pinned wasm32 lock and unlock functions have
empty bodies. The [threaded patch](../../../platforms/web/patches/observation-pthreads.patch)
adds an EmscriptenLibc dependency and uses pthread mutexes for the
registrar's lifetime. Review the patch on every Swift update. Remove it
when upstream supplies working locks and the [two-consumer check](#threaded-runtime-controls)
passes without it.

Keep live observed UI models on the document owner. Stage
the module and archive in the [distribution](../../../collider/internal/webapp/distribution.go),
link `swiftObservation` in the [application](../../../collider/internal/webapp/link.go)
and verify the compiler's `ObservationMacros` plugin with a real consumer.
A missing or unsafe implementation blocks application integration.

Require Swift Synchronization and `SWIFT_THREADING_PACKAGE=pthreads`,
`SWIFT_STDLIB_SINGLE_THREADED_CONCURRENCY=OFF`, atomics, bulk memory and
the `BITMEADOW_WASM_PTHREADS` [lock implementation](../../../frameworks/foundation/Sources/BitmeadowSynchronization/Lock.swift)
throughout the application. Verify contention on workers and nonblocking
access on the document thread. Module availability alone proves neither
the ABI nor the locking behavior.

Use a client outside the package with the same source on each target.
Check import, compilation, final link and execution separately. Record
the compiler, runtime, module selection and new browser imports. A probe
that conditionally omits the operation cannot establish support.

1. Build a sample that uses `@Observable` against the SDK and draw it on
   a machine with hardware WebGPU. Before
   first paint have it check an unrelated write, two tracked writes
   with re-registration, a mutation after detachment and release of the
   model and view. Check the 32-bit atomic update count and both failed
   and successful 64-bit compare-exchange across the 32-bit boundary.
   BitmeadowUI owns invalidation and detach. Force pending property updates
   before the first paint to verify the external API synchronously.
   The [native tests](../../../frameworks/ui/Tests/UITests/RetainedObservationTests.swift)
   separately exercise the package-only helper and queued cancellation.
2. Exercise Foundation data and JSON round trips with Unicode and malformed
   input. Check URL construction and a packaged text resource independently.
   Record any unsupported operations and the change in delivered bytes.
   File access, persistent storage and browser permissions need their own
   host checks.
3. Prefer the matching upstream modules when supported. Keep browser
   persistence behind an application adapter. Recheck after a compiler or
   runtime change before proposing an alternative tracking implementation.

The December 11 development snapshot built the Emscripten runtime twice
with the same archive digest prefix `2a56873fbb10`. The packaged client
passed in headless Chromium with software WebGPU in Collider run
`20261224T003907.536Z-641382306`. The same source built on Linux with its
SwiftPM pin. The main-actor model delivers synchronous invalidation before
the mutation. Counter reads the new value after the write and registers
again. This first Observation check ran without Swift Foundation or
Synchronization.

Compare the delivered `app.wasm` with `WebAssembly.Module.imports` and
Node 25.8.1's default gzip settings. All three builds have the same 138
imports by module, name and kind. The first two rows include all SDK
changes since 0.0.5. The last two isolate the client change.

| SDK and Counter source | Wasm bytes | Gzip bytes |
| --- | ---: | ---: |
| 0.0.5, Counter at `6aac0f297` | 13,606,524 | 5,381,981 |
| Web distribution `1fd611f10a42`, same Counter | 13,971,278 | 5,529,109 |
| Same distribution, observable Counter with lifecycle checks | 13,979,635 | 5,532,621 |

For the Synchronization check, build the same Counter source against
both distributions before changing the client. Then repeat with the
atomic checks. Inspect the Wasm memory section as well as imports.
All three applications defined one unshared memory and had the same
138 imports with no pthread functions. The staged atomic client passed
in headless Chromium over localhost without cross-origin isolation
in Collider run `20261224T020219.457Z-2259311734`.
The same source built against the pinned native SwiftPM dependency on
Linux. These checks cover single-threaded execution only.

| SDK and Counter source | Wasm bytes | Gzip bytes |
| --- | ---: | ---: |
| Web distribution `fb141da11a58`, Counter at `350bc57e0` | 13,982,109 | 5,532,997 |
| Web distribution `4dafca58fff3` with Synchronization, same Counter | 13,994,096 | 5,538,630 |
| Same distribution, Counter with atomic checks | 13,994,334 | 5,538,054 |

### Browser compiler version

The installed Swift, 6.4.4, reads manifests. The browser compiler stays the
December 11, 2026 development snapshot. On 2026-12-19 the runtime was
configured from the 6.4.4 release's compiler and sources. It stopped at the
first C++ files, which found no Emscripten system headers. That release has
no `EmscriptenLibc` module, no Emscripten cases in the concurrency clocks and
executors, and no importer search paths for it, which are in the compiler
itself. All of them are on Swift's `release/6.5.x` branch. Replace the
snapshot with the first release that has them and repeat the browser checks.

### Web 0.9.0 preview 2

The [experimental archive](https://github.com/bitmeadowhq/bitmeadow/releases/tag/web-0.9.0-preview.2)
selects the same SwiftPM dependency as preview 1. Only this Web slice
provides the new effects at that pin. On 2026-12-16 Collider reused six
tool and library inputs and rebuilt frameworks, host, renderer and
distribution. The tar contained 123,357,184 bytes. The gzip contained
33,001,168 bytes with SHA-256
`7ea5cd2b2cb9109e5be101a1d0ebf9378ca428b7a22d1ce8ff6808d10dea245f`.
The published archive reproduced the external effects application byte
for byte. Chrome on Wayland displayed the application at normal settings.
The original comparison covered 18 interaction states and four native
raster references. Forced device loss preserved the paused image.
These results apply to the preview only.

## Application and delivery

[Protected qualification](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50971840797)
and [delivery](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50976242067)
passed at `5f89679b0`. The public Linux CLI v0.0.2 built Pelagia,
Orbit Studio, Field Notes and Landscape from SDK 0.0.2 at `98de23c38036`.
All four first-frame captures showed the expected scenes in headless
Chrome 159 on the RTX 4090 with Vulkan ANGLE. Field Notes still showed
its initial restoration status. Test persistence separately.

From a resolved sample, exercise the published CLI's
`doctor`, `build` and `run` commands with `--platform web` and the same
verified archive. Check the preview's loopback binding, MIME types,
cache policy, [isolation headers](bitmeadow-web-platform-plan.md#web-deployment)
and cancellation. Set `BITMEADOW_WEB_CHECK_SITE` to the
absolute built site path and run `collider --go-tool test -count=1
./internal/bitmeadowrun` from `collider/` on a hardware WebGPU host.
Verify a nonuniform canvas PNG and propagation of a startup error.
The first-frame check covers canvas output only. Inspect accessibility
and browser composition separately.

Use an identical source digest with only `import Bitmeadow`. Compare logical
layout, focus, key and text traces, undo, scroll, pointer cancellation,
selection, accessibility action results and final pixels. Cover combining
characters, surrogate pairs, RTL, IME cancellation, mobile keyboard
resizing, clipboard denial and user activation expiry. Verify tab order,
focus return, live updates and secure field redaction through the browser
accessibility tree and a real screen reader. Check text zoom, reduced
motion, contrast and keyboard-only operation.

Record named browser and OS versions across Chromium, WebKit and Gecko.
Record unsupported configurations explicitly. Establish a supported
matrix from measured results. Separate automated headless, real-device
GPU and human assistive-technology checks. Test the published artifact
on a clean origin with no checkout or private dependency, including
missing or cached assets, restrictive policy, startup cancellation and
unavailable WebGPU. Publish only the combinations that passed.

## Public application documents

Proposed checks for [Web search and discovery](web-search-discovery-plan.md).
First-frame evidence above does not qualify document delivery.

| Exercise | Required observation |
| --- | --- |
| Request a nested mixer URL without JS, then with a preview client | HTTP 200, identical public title, useful description, canonical link and ordinary links. An invented URL and missing Wasm return 404. |
| Load with JS, then remove isolation, block the worker, disable WebGPU or corrupt an asset | A verified threaded build opens the mixer directly. Failure preserves readable HTML, reports the problem and never activates unverified code or a second runtime. |
| Change a color, inspect About, return, resize and navigate history | Preserve the live choice across panel use. Check keyboard and screen reader order, IME input and one announcement per control. Test history against the selected example. |
| Switch builds with an old tab open, then roll back | Verify nested asset URLs, CSP, digests, compression and old asset availability. Neither release mixes artifacts. |

Record initial and rendered HTML, accessible names, browser and build,
transfer sizes and any failures. Compare startup through first accepted
edit against the standalone build on a physical display. Use headless
checks for correctness only.
