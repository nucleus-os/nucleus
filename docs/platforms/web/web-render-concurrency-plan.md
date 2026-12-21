# Web render concurrency

Status: active. Phases 1 and 2 passed in Chromium. Worker graphics follow
[render Phase 3](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#phase-3--separate-rendering-gpu-submission-and-display-ownership),
which is complete.
The [Web platform plan](nucleus-web-platform-plan.md) owns baseline SDK
delivery independently. Threaded SDK delivery remains open.

## Invariant

Keep one full Swift application model, scene representation and incremental
compiler. The [single-threaded browser path](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#browser-execution-with-full-swift-wasm)
must work without cross-origin isolation. For isolated deployments, test
whether sharing Wasm memory lets a render worker keep an animation moving
while application code is busy, at acceptable startup, memory and input cost.
Only browser assembly selects the execution model.

Keep mutable scene state on the UI executor. Publish immutable revisions
through a bounded handoff. Keep Graphite, Emdawn handles, the WebGPU
device, queue and canvas context on the render worker. Shared linear
memory gives no authority to use another worker's JavaScript objects.
Keep pixels on the GPU between passes. Never send individual drawing
commands through JavaScript or block the browser main thread.

## Candidate topologies

Test A first. It preserves the existing document and UI integration.
Compare B when main-thread contention remains material. Count the extra
input and accessibility handoffs and verify operations that require user
activation before selecting B.

```mermaid
flowchart TB
    subgraph A["A · UI on the browser main thread"]
        A1["Document, input and Swift UI"] -->|Immutable revision| A2["Render worker"]
        A2 -->|Outcomes and returned capacity| A1
    end
    subgraph B["B · UI on a separate worker"]
        B1["Document and input"] <-->|Events and semantic updates| B2["Swift UI worker"]
        B2 -->|Immutable revision| B3["Render worker"]
        B3 -->|Outcomes and returned capacity| B2
    end
```

## Decision order

Run the phases in order using the [threaded checks](web-platform-qualification.md#threaded-rendering-investigation).
Here, **render Phase** refers to the [shared rendering roadmap](../../graphics/render-concurrency-and-presentation-pipeline-plan.md).
Record the first failed gate, a minimal reproducer, affected contracts and
the condition for retry. A reproducible blocker stops dependent phases.
Record which checks it precludes. An unattempted experiment supplies no
evidence of incompatibility.

Before freezing render Phase 3 executor contracts, review the runtime
and handoff findings from Phases 1 and 2 below. An earlier demonstrated
blocker can satisfy that review. Native execution can proceed without a
working threaded browser build. Keep worker graphics and SDK selection
outside the native gate.

## Phase 1 — Establish the threaded toolchain

Complete. The [threaded runtime controls](web-platform-qualification.md#threaded-runtime-controls)
passed in Chromium with the pinned compiler and a separate pthread build
of full Swift. Workers exercised thread-local storage, mutex contention,
cross-thread allocation and release, concurrent ARC, shared heap growth
and shutdown across two loads. A Swift job observed cancellation on an
explicit worker executor. The ordinary SDK retains unshared memory.

## Phase 2 — Transfer immutable revisions

Complete. The [shared snapshot checks](web-platform-qualification.md#shared-snapshot-handoff)
passed across two isolated Chromium loads. A pthread read real immutable
revisions while the document retained the scene owner. The publication
owner recovered capacity after cancellation before joining the worker.
Replacing the worker and closing the publisher both preserved the final
eligible edit. Sharing a Swift object required no transport fields on the
snapshot. Reclamation finished in bounded batches on the document owner.

Preserve the explicit pthread ABI, single-owner mutation, asynchronous
credit return and owner-local retirement in render Phase 3. The document
must be able to decline a busy lock and yield. Keep the retirement owner
alive until all readers have returned their leases. These checks cover
cooperative cancellation at a checkpoint. They give no guarantee that
abruptly terminating a worker will run finalizers or release GPU uses.

## Phase 3 — Establish worker graphics

Proceed alongside render Phase 3. Transfer an unused canvas to the worker
as an OffscreenCanvas. Initialize Graphite and Emdawn there against the
browser's WebGPU implementation. Deliver worker animation callbacks,
resize and visibility changes without synchronous calls back to the UI.
Acquire, encode and submit in the same drawing turn.

**Gate.** Verify real GPU drawing, asynchronous completion, canvas
replacement and device recovery. Distinguish worker API availability
from binding or renderer failures. Retry with a changed browser, binding
or backend when the failing control passes.

## Phase 4 — Integrate a NucleusUI application

After render Phase 3, run the same application source and assets on the
baseline and candidate. Reuse the shared executor contracts. Keep document
focus, text input, clipboard, accessibility and lifecycle with the host.
Test topology A and record whether the evidence warrants B.

**Gate.** Require equivalent interaction, semantics and pixels through
resize, detach and restoration. Verify that a stalled recorder leaves
document events serviceable. Revisit the topology if crossings or lost
browser capabilities prevent equivalence.

## Phase 5 — Measure independent progress

After render Phase 4 integrate bounded preparation. Exercise animation
and momentum after render Phase 5, overload after Phase 6 and eligible
late input after Phase 7. Preserve browser callback timing throughout.

**Gate.** Compare both modes under the same UI stalls and normal load.
Require useful progress on already published work, bounded queues and
equivalent recovery. Separate gains during a stall from ordinary input
latency and memory costs. Revisit after profiling identifies a removable
cost if the benefit does not justify the overhead.

## Phase 6 — Decide SDK delivery

Only advance a qualified candidate. Compare baseline-only, threaded-only
for controlled deployments and automatic selection from separate builds.
Check isolation, shared memory, worker graphics and deployment policy
before committing the visible canvas. Exercise failed startup after
transfer with a fresh canvas and no duplicate application initialization.
Keep failed startup distinct from device loss in a running application.

**Gate.** Verify an external consumer without a Nucleus checkout, record
which assets each configuration downloads and qualify the baseline on an
ordinary origin. Publish requirements and recovery behavior before enabling
selection. Reopen on deployment or toolchain changes if delivery costs
outweigh the measured benefit.

## Outcomes

Adopt shared memory for qualifying deployments only after all gates pass.
Otherwise keep the baseline. If shared Swift ownership fails, isolate
worker graphics in a standalone single-threaded worker with its own Wasm
memory. If that control succeeds, investigate independent Wasm instances
with bounded semantic batches and explicit resource lifetimes. A whole
application worker can isolate the document from application work but
cannot isolate rendering from a stalled UI on that same worker. Both
alternatives need worker graphics. If that fails, retain main-thread
drawing until the failing control changes.
