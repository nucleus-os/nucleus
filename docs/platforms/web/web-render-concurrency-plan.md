# Web render concurrency

Status: active. Phases 1–5 passed in isolated Chromium. Phase 6 qualifies
the threaded archive. The current SDK still draws on the document thread. Completing
this plan is required for [Web Phase 6](bitmeadow-web-platform-plan.md#phase-6--deliver-the-web-sdk).

## Invariant

Ship one Web execution model. Full Swift uses Emscripten pthreads and
shared Wasm memory in a cross-origin-isolated document. A dedicated
render worker advances published animations while the UI is busy.
Use the same scene representation and incremental compiler as the
[native render owners](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation).
One execution model keeps ownership, recovery and testing consistent.
Remove the document renderer at cutover. Offer no alternate archive,
build switch, startup selector or single-thread fallback.

## Ownership

Keep DOM access, user activation, input, accessibility and mutable Swift
UI state on the document thread. Transfer the canvas before acquiring a
context. The [render worker](../../graphics/rendering-architecture.md#browser-execution)
owns its animation callbacks, Graphite, Emdawn handles, the WebGPU
device, queue and canvas context. Shared linear memory gives no authority
to use another worker's JavaScript objects. Keep pixels on the GPU between
passes. Never proxy individual draw calls or block the document thread.

```mermaid
flowchart LR
    A["Document, input and Swift UI"] -->|Bounded immutable revisions| B["Render worker and OffscreenCanvas"]
    B -->|Outcomes and returned capacity| A
```

## Decision order

Run the phases in order using the [threaded checks](web-platform-qualification.md#threaded-rendering-investigation).
Record the first failed gate, a minimal reproducer, affected contracts and
the condition for retry. A reproducible blocker stops dependent phases.
Native delivery remains independent. Keep portable ABI and recording
fixtures as focused correctness tests. Use recorded pre-migration results
for comparisons without maintaining a second application path.

## Phase 1 — Establish the threaded toolchain

Complete. The [threaded runtime controls](web-platform-qualification.md#threaded-runtime-controls)
passed in Chromium with the pinned compiler and a separate pthread build
of full Swift. Workers exercised thread-local storage, mutex contention,
cross-thread allocation and release, concurrent ARC, shared heap growth
and shutdown across two loads. A Swift job observed cancellation on an
explicit worker executor. The current SDK still uses unshared memory.

## Phase 2 — Transfer immutable revisions

Complete. The [shared snapshot checks](web-platform-qualification.md#shared-snapshot-handoff)
passed across two isolated Chromium loads. A pthread read real immutable
revisions while the document retained the scene owner. The publication
owner recovered capacity after cancellation before joining the worker.
Replacing the worker and closing the publisher both preserved the final
eligible edit. Sharing a Swift object required no transport fields on the
snapshot. Reclamation finished in bounded batches on the document owner.

Preserve the explicit pthread ABI, single-owner mutation, asynchronous
credit return and owner-local retirement of the native owners. The document
must be able to decline a busy lock and yield. Keep the retirement owner
alive until all readers have returned their leases. These checks cover
cooperative cancellation at a checkpoint. They give no guarantee that
abruptly terminating a worker will run finalizers or release GPU uses.

## Phase 3 — Establish worker graphics

Complete. The [hardware check](web-platform-qualification.md#worker-graphics)
passed on a real Emscripten pthread. WebGPU and Graphite drew matching
reference pixels through a transferred OffscreenCanvas. A worker animation
callback acquired, encoded and submitted each frame before yielding.
The worker handled synthetic visibility and size changes, retired the old
canvas with work pending and recovered from explicit device destruction.
Skia logs now stay on the calling thread. The trace recorded no Emscripten
JavaScript proxies during drawing or recovery.

Keep this control independent of Swift application startup. Recheck the
pthread bootstrap and proxy trace when changing Emscripten. Actual DOM
lifecycle events and interaction belong to Phase 4.

## Phase 4 — Integrate a NucleusUI application

Complete for the [worker application](web-platform-qualification.md#worker-application).
The pthread runtime passed [Observation and synchronization](web-platform-qualification.md#application-module-availability)
with a patch for the pinned wasm32 registrar. A shared Swift panel ran
on Linux Vulkan and in isolated Chromium. The worker composed retained
painting and GPUView on its device. The document retained clipboard,
accessibility and lifecycle ownership. Focus and text events reached
Swift while recording was paused.
The panel matched the native controls through resize and root replacement.
Retired work could neither consume a new publication nor return its credit.

Keep this check independent of the SDK package until Phase 6. It uses
controlled browser events. Qualify actual user activation and failure
delivery with the SDK.

## Phase 5 — Measure independent progress

Complete. The [worker](../../graphics/rendering-architecture.md#browser-execution)
sampled a published spring and scroll on its own callback clock. In the
[physical comparison](web-platform-qualification.md#independent-progress)
each of three 250 ms document stalls contained 30 completed frames,
matching its free partner. Startup, input, memory and CPU and GPU costs
met the fixture budgets. One outstanding frame bounded submission.
After interruption the next publication included the last of 64 edits.
Separate completion checks retired both motions without waiting for a
new input event.

## Phase 6 — Qualify the threaded SDK

Stage one archive with one pthread ABI across Swift, native bridges,
Graphite, the application link and worker assets. Move the Web
builder, CLI preview, check harness and CI consumers to it together.
Retire the unshared application runtime, its packaging and its test
matrix. Keep the [runtime probes](web-platform-qualification.md#threaded-runtime-controls)
as regression tests against the same threaded runtime.

**Gate.** Build an external consumer without a checkout. Verify the
[deployment contract](bitmeadow-web-platform-plan.md#web-deployment)
on loopback and HTTPS. Exercise the [delivery failures](web-platform-qualification.md#threaded-rendering-investigation)
and verify exactly one application launch on success. Return the
qualified archive to Web Phase 6 for application and distribution checks.
A failed gate blocks delivery until corrected.
