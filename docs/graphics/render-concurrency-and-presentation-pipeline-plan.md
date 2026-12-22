# Render concurrency and presentation pipeline

Status: active. Phases 2 and 3 are complete. The [frame inspector](render-benchmarking.md#frame-inspector)
connects native responses and 4K presentation to the renderer. The
[request and outcome contract](#frame-requests-and-replies) is
in place, and the compositor's [renderer](#the-render-owner) and
[display](#the-display-owner) each run on a thread of their own. The
[runs on each side of both moves](render-benchmarking.md#across-the-ownership-move)
cost the same, a busy renderer no longer delays input, and
[renderer recovery](render-benchmarking.md#across-renderer-recovery)
cost the separated owners nothing measured. Application stages
[3A](#3a--freeze-text-replay) through [3E](#3e--move-macos-presentation)
are complete, and [stage 3F](#3f--move-android-presentation) runs on
the Android render looper. The [stage 3G](#3g--qualify-application-owners-together)
automated stall checks passed on Linux, macOS, Windows under Proton and
the Android guest. Hardware qualification remains open in [application render qualification](application-render-qualification.md).
[Desktop concurrency](../desktop/desktop-concurrency-plan.md)
Phase 3 is complete. Recheck the [service budgets](../desktop/desktop-handoff-qualification.md#service-budgets)
as each owner moves.
Pause after Phase 3 for desktop input and cursor work. Resume through Phase 7
before desktop qualification. Phases 8 and 9 follow the native Swift
[Android changing-scene checks](../platforms/android/android-render-stack-plan.md#phase-4--qualify-changing-scenes).

## Invariant

Use the [rendering](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
contracts for revisions, frame plans, leases and presentation. Change
executor assignments without moving backend handles into policy or scene
models. Keep one completion authority for each lease across every path.
Use the ownership map by responsibility when earlier phases move files.

Scene authority publishes immutable revisions. Render scheduling chooses the
work useful for each presentation target. The GPU owner serializes device work.
The display owner controls the physical presentation. Each can make progress
without calling another owner synchronously. Preserve the
[desktop handoff rules](../desktop/desktop-concurrency-plan.md#phase-2--establish-bounded-handoffs-and-executor-rules)
and [presentation contract](../architecture/nucleus-runtime-architecture.md#presentation-clocks).

Keep one unclaimed scene revision and bounded per-output work. A newer
revision can supersede preparation. A submitted buffer stays alive through
every GPU, scanout and copy use. Give each native encoder and Graphite
recorder one owner. Use the [native execution plan](native-render-execution-plan.md)
to decide which operations the device owner encodes directly.
Keep mutable trees, native handles and C++ RAII values on their owner.
Use immutable Sendable values, typed capabilities and owned synchronization
transfers between them. More CPU concurrency cannot justify extra GPU
submissions or latency.

The native stages below have independent scheduling and display evidence.
In the [Web host](../platforms/web/nucleus-web-platform-plan.md#phase-3--return-control-to-the-host)
the same responsibilities can share a single executor. Bound the work
per callback and return control without waiting for another turn. Test
coalescing, stale targets and suspension with no worker or presentation
feedback. Measure browser submission, completion and missed opportunities
separately from native display latency.

## Current constraint

On the Linux compositor's displays, planning, recording and submission run
on the [render owner's thread](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation),
and atomic commits, flips and modesets on the display owner's.
`RetainedTreeStore`, `DRMOutputBackend` and connector enumeration stay on
the main actor, whose loop dispatches Wayland, input and policy. It
schedules every frame, so a busy desktop asks for the next one late.
`RenderCore.planFrame` plans from an
adopted publication before target acquisition. `FrameDriver.renderFrame`
resolves producers before calculating damage, then composes, snaps and
submits one output's frame at a time, so a CPU-heavy frame delays the next
output's. Applications, virtual outputs, macOS and Android still plan and
record on their main actor.

Preserve [structural resource lifetime](../architecture/nucleus-runtime-architecture.md#resource-lifetime)
as ownership moves. A parent outlives its children and final native disposal
runs on its owner. Use the same scheduling model on the neutral render core
with platform-specific presentation adapters.

## Target ownership on Linux

[Phase 2](#phase-2--publish-an-immutable-render-snapshot) builds the
[compiled scene](incremental-scene-rendering-plan.md#example--moving-a-toggle-thumb)
on the current executor. [Phase 3](#phase-3--separate-rendering-gpu-submission-and-display-ownership)
moves that work and the CPU side of GPU submission off the main actor.
The arrows show handoffs for a composed frame. Each owner can service
other work while it awaits a result.

```mermaid
flowchart TD
    Scene["Main actor · input, policy and scene transactions"]
    Render["Render executor · scheduling, compilation and serial recording"]
    GPU["GPU hardware · command execution"]
    Display["Display owner · DRM events, cursor and atomic commits"]
    Scene -->|Immutable revision| Render
    Display -->|Output target| Scene
    Display -->|Deadline and available capacity| Render
    Render -->|Commands| GPU
    GPU -->|Completion| Render
    Render -->|Image and synchronization| Display
    Display -->|Presentation outcome| Scene
    Display -->|Scanout retirement| Render
```

The render executor owns Graphite and serializes queue access per render
device. Each DRM device has a separate event loop so a slow recording
cannot delay a page flip or hardware cursor update. Phase 4 adds parallel
CPU preparation. Phase 5 moves animation sampling and scroll momentum.
Phase 8 adds parallel recording only if measurements justify it.

## Overlapping frames

One possible [presentation sequence](#present-one-frame) for two composed
frames follows. Columns show event order. Their widths imply no duration
or required queue depth.

```text
Time moves right   1          2          3          4          5          6
Scene owner        Publish A  Publish B
Render executor               Submit A   Submit B
GPU                                      Finish A   Run B      Finish B
Display owner                 Accept A              Show A     Accept B   Show B
Scanout                                             Read A     Read A     Retire A
```

The GPU can finish B while the display still reads A. The display owner
waits for A's fence itself and commits A once it signals, so a commit of
the cursor plane alone is never held behind the GPU, and gives the fence
the vblank A aims at as its deadline. Kernel acceptance obliges the owner
to keep A alive.
The page flip confirms when A actually appears. The flip to B ends A's
scanout use on that output. If a capture still reads A, its completion
must arrive before the buffer can be reused. Direct scanout can skip
the compositor's GPU submission altogether.

## Browser execution with full Swift Wasm

The browser owns the event loop and physical presentation. The
[Web host](../platforms/web/nucleus-web-platform-plan.md#phase-3--return-control-to-the-host)
runs the scene and render owners on one thread in the baseline. GPU work
can continue after the callback returns. A long Swift or Graphite call
can still delay input and the next animation callback.

```mermaid
flowchart TD
    Browser["Browser event loop"]
    subgraph Turn["One animation callback on the browser main thread"]
        Scene["Swift · sample time and publish a revision"]
        Plan["Swift · prepare visible work and destination repair"]
        Draw["Skia Graphite · record drawing"]
        Submit["Emdawnwebgpu · submit through browser WebGPU"]
        Scene --> Plan --> Draw --> Submit
    end
    Browser -->|requestAnimationFrame timestamp| Scene
    Submit -->|Return without waiting| Browser
    Submit -->|Commands| Queue["Browser GPU queue"]
    Queue -->|Asynchronous completion| Browser
    Queue -->|Canvas output| Compositor["Browser compositor"]
```

Acquire the current canvas texture late and submit before yielding. In
the [toggle example](incremental-scene-rendering-plan.md#example--moving-a-toggle-thumb),
the thumb can be the only changed visual while the canvas needs every
pixel. Redraw the destination or use a bounded, application-owned
intermediate. Never carry the current canvas texture into another turn.
Queue completion provides evidence for resource retirement. Only the
browser knows whether it displayed that frame unless it supplies separate
presentation evidence.

### Web applicability by render concurrency phase

These numbers follow this plan and describe the required baseline.
The [threaded Web topologies](../platforms/web/web-render-concurrency-plan.md#candidate-topologies)
investigate moving the render owner to a worker with shared Wasm memory.
Keep the
[single-threaded Web checks](../platforms/web/web-platform-qualification.md#shared-rendering-changes)
as a gate at each transition that changes shared rendering.

| Phase | Browser requirement |
|---|---|
| 1. Evidence | Measure callback work, submission and completion separately. Leave physical display latency unknown. |
| 2. Publication | Share immutable revisions, incremental compilation and retained visuals. Bound retained storage in Wasm memory. |
| 3. Ownership | Preserve distinct responsibilities on one executor. Return to the host without waiting for a worker, fence or promise. |
| 4. Preparation | Keep preparation usable serially. Validate target identity after resize or replacement and repair fresh destinations. |
| 5. Animation | Evaluate shared animation and momentum rules at callback time. The baseline cannot advance them during a blocked main thread. |
| 6. Scheduling | Coalesce requests, bound work in flight and resume without replaying missed callbacks. Leave the submission deadline unknown. |
| 7. Late input | Sample eligible, ordered input available in the current turn. Never pump the event loop to obtain newer input. |
| 8. Recording | Keep serial recording available. Qualify workers and shared memory separately before relying on either for an optimization. |
| 9. API | Verify the same application source against the browser SDK. Keep native display handles and threading assumptions out of shared contracts. |

## Phase 1 — Establish complete frame-stage evidence

Use the [baseline audit](render-benchmarking.md#render-ownership-baseline) to distinguish
workload coverage from frozen acceptance limits. Measure each baseline on
the executor and production rendering path that the change replaces.

Freeze only what moving an owner can change:

- Window transitions and turnover.
- Input and Wayland response under render load.
- Sustained commits in each clock state.

They are frozen on the [last build](render-benchmarking.md#render-ownership-baseline)
whose owners all share the main actor and [compared](render-benchmarking.md#across-the-ownership-move)
with the first build whose owners do not. That last build carries the
[Phase 3 contract](#frame-requests-and-replies),
which changed the dispatch path these runs measure. The window transition
control [cost the same](render-benchmarking.md#across-the-request-contract)
on each side of that contract. Its main run loop [waits for events itself](native-render-qualification.md#reactor-resume-after-idle).
Earlier builds passed them through worker threads, which skipped
refreshes at random.

Every other baseline freezes before the phase that changes it. Drawing,
paint and shell workloads precede Phase 4. Client promotion and idle
power precede [display composition](../desktop/compositor/display-composition-plan.md)
Phases 4 and 5 in that order. [Native execution Phase 1](native-render-execution-plan.md#phase-1--attribute-the-existing-frame)
and [display composition Phase 1](../desktop/compositor/display-composition-plan.md#phase-1--measure-the-work-behind-each-presentation)
own those controls. Preserve the same scene and workload identities
through the later encoder and display comparisons.

The [physical window controls](render-benchmarking.md#physical-window-transition-control)
cover open, disconnect, client-driven resize and replacement. Virtual
KMS checks settled resize pixels and a held recording slot across
replacement. The [automatic clock control](native-render-qualification.md#automatic-clocks-during-resize-and-replacement)
isolates cold GPU execution from clock service waits. A
[full-output copy](native-render-qualification.md#full-output-copy-without-the-color-shader)
still missed every cold resize deadline. Measure per-slot repair and
the transfer separately from color conversion. The [resident drag](render-benchmarking.md#resident-window-drag)
isolates translation without new uploads. Keep [scale, opacity and eviction](native-render-qualification.md#window-transitions-and-resource-churn),
per-frame pixel references and same-build allowances open.

[Sustained full-image commits](native-render-qualification.md#sustained-full-image-commits-on-automatic-clocks)
miss their refresh on the physical output once the driver lowers its
clocks, with or without input. At the lowest link speed the upload alone
outlasts a refresh, so Phase 3 cannot recover these frames by moving
owners. A DMA-BUF client and a client that changes a few rows [hold their refresh](native-render-qualification.md#changed-rows-and-images-the-gpu-drew)
in the lowest clock state, so the failure is limited to large SHM
uploads. Compare the same clock state before and after the move. Carry
the failure into [display composition Phase 5](../desktop/compositor/display-composition-plan.md#phase-5--meet-deadlines-with-automatic-gpu-clocks).
It does not justify a clock floor.

Establish the [application and shell traces](render-benchmarking.md#application-and-shell-traces)
with native fixtures. Freeze the workload inputs, image references and
allowances before Phase 4 changes the renderer. Add React spans when the runtime
exists. Keep the compositor baseline reproducible without a shell.
Deliver the trace inspector here. Inject a long UI callback, a cold pipeline
and a delayed buffer release independently. Require the trace to identify
the affected owner and the first displayed response in each case. Extend
the inspector with graph dependencies and damage decisions in Phase 4 and
the actual input sample and grant outcome in Phase 7.

Keep the existing frame telemetry for tree snapshot, plan construction,
resource-summary construction, resolution, accumulator preparation, damage,
composition, blit, snap, submission, and presentation correlation.
Deliver the accepted composition's sample with its output result. The DRM
backend correlates it with submission and presentation. A direct scanout,
rejection or idle turn produces no composition sample. Keep no shared
history for applications or virtual displays to drain. Add the
missing measurements for animation tick, producer cache-hit and cache-miss
costs by producer kind, runtime-effect compilation, image-upload adoption,
render-executor queue depth, prepared-frame age, superseded work, deadline
margin, frames in flight, and time the compositor loop spends dispatching one
render request.

Define a deterministic benchmark scene set covering a large retained tree,
paint-heavy invalidation, text and path rasterization, backdrop dependencies,
client-surface composition, image-decode bursts, animation, and two independent
outputs. Extend the render benchmark contract to record CPU stage distributions,
GPU duration, commit-to-render latency, submit-to-pageflip latency, missed
deadlines, input/Wayland dispatch stalls, and memory high-water marks. Preserve
the existing direct-scanout baseline so an architectural change cannot make a
scanout-only pass perform composition work.

Apply the [desktop measurement protocol](render-benchmarking.md#desktop-responsiveness)
after isolation work. Vary total retained nodes independently of changed
nodes. Include cursor-only motion, a one-window drag, one dirty leaf in
a large stable tree, full invalidation, output replacement and the copy
into a display without a GPU. Attribute cost to queue wait, computation,
allocation, lock contention, scheduler delay or external waits. Include
cold and warm runs.

Use [Wayland delivery](render-benchmarking.md#wayland-session-delivery)
as a simultaneous foreground probe. Measure input to handler, handler to
snapshot, snapshot to submit and submit to presentation separately. Also
trace the longest interval ready input waits for the compositor actor.
Report p50, p95, p99 and worst case per output and workload. Pair ten or
more same-build trials on fixed hardware to freeze each workload's noise
allowance before the phase that changes it. Retain raw samples, dropped frames, CPU time
and peak memory. Compare matched candidate pairs at Phases 3, 4, 6, 7, 8 and 9.

Gate this phase with focused telemetry and benchmark tests plus the applicable
`collider test 'gpu-headless.*' 'gpu-drm.*'` selections. Record the three
ownership baselines in the render benchmarking contract before judging
what a moved owner costs.

## Phase 2 — Publish an immutable render snapshot

Complete on the current executor. The [publication owner](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
hands the renderer an immutable, checked Sendable revision. It includes
presentation state, output roots, lock authority, damage and the changes
since the previous publication. Paged layers and ordered children share
unchanged branches. A compiled scene can rebuild from a complete revision
after skipping updates or losing its caches.

The compiler and output preparations retain the same lease. Publication
charges shared pages, retained visual content, coverage indexes and
restoration sources once. Private UI slots stay with the producer.
A blocked publisher keeps the latest changes and damage. Last readers
return credit to the owner for incremental reclamation. GPU retirement,
client buffer uses and output acknowledgement remain independent.

The [held-reader control](render-benchmarking.md#held-revision-publication)
checks sparse edits at two sizes. Lifetime tests cover deep reparenting,
a stalled reader, replacement under an unchanged image handle, device loss
and release in small batches. Renderer and planning tests compare pixels
and damage against a fresh walk. Output ledger and Wayland checks cover
binding changes, lock transitions and stale completions.

Keep the authority checks when moving ownership. Revalidate lock and
device generations before submission and capture. Only the matching output
binding and revision can retire damage. Carry forward unpresented work
and resolve every feedback, completion, buffer use and release fence once.
Track sampled surfaces separately from acquire waits, including SHM.
Retire shared buffers after the last output, capture or submission use.

## Phase 3 — Separate rendering, GPU submission and display ownership

The request and outcome contract is in place. The [renderer](#the-render-owner)
and the [display](#the-display-owner) each run on their own thread, and each
of them and the desktop goes on while another is stopped. Neither the desktop
nor the display waits in the GPU's driver for a [busy renderer](render-benchmarking.md#driver-stall).
The [executor comparison](render-benchmarking.md#across-the-ownership-move) is
frozen. Staging retires [between frames](../desktop/wayland/swift-wayland-architecture.md#returning-memory),
and [beside idle-only retirement](render-benchmarking.md#staging-between-frames)
it added no late frame. Display composition Phase 2 keeps each client
buffer's imports while it lives. Its Phase 3 keeps every window through
a replaced context or a lost device in the same process, and gives up a
device that stops without a loss. The [application stages](#platform-clocks-and-application-connections)
moved presentation off the UI thread on Linux, macOS, Windows and
Android.

**Gate evidence.** On `e9f33a65e` the compositor passed the GPU,
virtual-display session, Wayland and sanitizer lanes, with repeated
device-loss and stall cycles, and hosted CI passed every role. The
3G stall checks passed on every application host. On the physical
display, open and close and native clicks [cost the same as the separated owners or less](render-benchmarking.md#across-renderer-recovery),
and the key and commit workloads stayed within a day's spread of them.
The phase closed without resize, drag or a matched rerun of those
workloads.

### Frame requests and replies

The [desktop](../../desktop/compositor/Sources/RenderServerRuntime/Desktop.swift)
sends one immutable request per target and settles it by its reply, under
the [presentation contract](../architecture/nucleus-runtime-architecture.md#frame-requests).
The [request tests](../../desktop/compositor/Tests/RenderServerRuntimeTests/FrameRequestTests.swift)
run real Wayland clients over virtual outputs and deliver the backend's
reports late:

- Two outputs answer out of order, each after a newer commit.
- A mode change or replug replaces the binding first.
- The session locks before the acceptance, or between it and the flip.
- The outcome is unchanged, blocked, rejected, failed or direct.
- The pointer moves between the request and its reply.
- No room remains to publish the scene.

Each callback and feedback resolves once. Deliberately settling with the
current lock, the current revision or any reply fails these tests. On
December 19, 2026 the virtual KMS lanes passed on the RTX 4090. [Physical transitions](render-benchmarking.md#across-the-request-contract)
cost the same on each side of the change.

A virtual 4K trace shows 503 of 1,042 requests finding nothing new, and 504
of 1,045 before the contract. Each is the first request after a flip.
Attribute that demand before Phase 4 changes scheduling.

The renderer holds no scene. The desktop [publishes](../architecture/nucleus-runtime-architecture.md#cursor-topology-and-publication)
for each frame request and window copy and settles the tree from the
replies. The render owner takes publications in the order they were made.

Each request carries its cursor, its color adjustment and its scanout
candidate. Client images reach the renderer in one order with the requests,
so a frame shows every image sent before it and none sent after. The render
owner's thread keeps that single order.

The desktop asks for the [display's planes](../../desktop/compositor/Sources/CompositorServer/DisplayPlanes.swift)
under the same contract. A cursor moved without a frame is answered later.
Whether a plane can show a cursor and which buffer layouts scan out follow
from what the desktop already heard of the output.

The desktop answers clients from the render device's fixed facts and owns
[client synchronization](../architecture/nucleus-runtime-architecture.md#compositor-ownership)
itself. It names client surfaces, snapshots and copies, and every request
reaches the renderer without an answer. The renderer takes requests in the
order made and [reports each outcome later](../architecture/nucleus-runtime-architecture.md#compositor-ownership),
also one it knows at once. The [desktop's side of the service](../../desktop/compositor/Sources/CompositorRenderRuntime/DesktopRenderService.swift)
keeps who asked and hears the answers in the desktop's turn.

Staging for client copies follows the same contract. The Wayland display
[asks for it](../desktop/wayland/swift-wayland-architecture.md#memory-for-a-snapshot)
and a commit that waits for the grant holds only its own transaction. No
call to the [render service](../../desktop/compositor/Sources/CompositorServer/CompositorRenderService.swift)
waits for the renderer.

The render core and its GPU backends name no actor.
[Whoever creates a core owns it](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
on any thread. A [GPU test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RenderOwnerTests.swift)
blocks the main actor while another thread brings a renderer up, shows a
client image that a third thread filled, takes a snapshot and releases
everything. On December 20, 2026 it passed on the RTX 4090.

The core [settles a frame](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
by its display's answer, which can come after the call that offered it. A
[GPU test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ExternalImageDmaBufTests.swift)
holds the answer while the scene changes, another output draws and copies
wait, then accepts, refuses or detaches. On December 20, 2026 it passed on
the RTX 4090.

The compositor's DRM presentation is [split at that answer](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
One half draws into its buffers and offers each frame. The other commits
it and reports the flip. Neither calls the other. A
[test of the drawing half](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutRendererTests.swift)
plays the display. It refuses a client's buffer, takes the composed frame
and keeps a buffer on screen after its client leaves. On December 20, 2026
it passed on the RTX 4090.

An [output change](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
crosses the halves as requests. The renderer makes an output's buffers and
draws the first one black, and the desktop runs until each answer.
[Topology tests](../../desktop/compositor/Tests/RenderServerRuntimeTests/OutputTopologyTests.swift)
hold an answer while another output shows frames, displays are plugged in,
a display tool edits, the configuration reloads and the session pauses.
Tests, modesets and retirements are requests to the display. The desktop
reads the connectors itself.

Both halves count the display device's [buffer handles](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmClientScanout.swift)
in one locked table. A [test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DrmClientScanoutTests.swift)
imports and releases one buffer from two threads. It fails when an import
is counted outside the lock. On December 20, 2026 it passed on the RTX 4090.

The display commits a frame, answers for it and reports its flip
[without the renderer](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
Each message names the request and binding it belongs to, and the reply
names the copies the frame took. The [tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/VirtualDisplayTests.swift)
replace a binding while its frame is drawn and hold a copy until the
display takes its frame. On December 20, 2026 the DRM lane passed on the
RTX 4090.

### The render owner

The compositor's renderer lives on [a thread of its own](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
from bring-up to the release of its device. It draws, imports, uploads,
copies and collects what the GPU finished there. Requests and publications
share one order, and answers wake the desktop. The desktop runs until each
answer, also during bring-up, an output change and shutdown. A trace of a
virtual session on December 20, 2026 shows every drawing, import, upload
and snapshot on that thread and none on the desktop's.

The [thread's tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/OwnerThreadTests.swift)
check the order of posted and awaited work, that nothing a request held
outlives it, how an idle thread wakes, that an ended thread finishes and
goes, that answers wait for a turn, and that every request is answered
once, also by a thread that ended. The [readiness tests](../../desktop/compositor/Tests/CompositorRenderRuntimeTests/OutputReadinessTests.swift)
let an output turn ready before the reply that says it could not take a
frame. On December 20, 2026 the DRM lane and the virtual sessions passed on
the RTX 4090 with the renderer on its thread. The thread's tests and the
[snapshot storage tests](../../bindings/wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
also run under the thread sanitizer.

The same thread allocates, reads and [frees the staging](../desktop/wayland/swift-wayland-architecture.md#returning-memory)
of client images. In a virtual session's trace on December 20, 2026 every
release ran there, at shutdown too, where the main actor had spent up to
41 ms on the last ones.

The [stall tests](../../integration-tests/session/Tests/SessionIntegrationTests/OwnerStallTests.swift)
stop one thread of the shipped compositor, asleep between two events, while
a client draws on two outputs. With the renderer stopped, the key struck,
the client's request and the flip of the frame already accepted all arrive
before the thread goes on, and no further frame does. Drawing then resumes
on both outputs. Stopping the desktop's thread instead delivers none of them
and fails the test. On December 20, 2026 it passed on the RTX 4090.

### The display owner

Each of the compositor's DRM display devices lives on [a thread of its own](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
from bring-up to shutdown. One device holding its frame holds up none of
another's. It commits frames and cursors, takes the page
flips, applies modesets and disables its outputs there. It sleeps on the
device itself and the fences of the frames it waits to commit, so
[no other thread passes its events on](native-render-qualification.md#reactor-resume-after-idle).
The main actor's reactor registers neither the device nor a fence. A frame
goes from the renderer to the display and its answer back without the
desktop. The desktop asks for one commit per output at a time and knows
each output from the answers it heard.

A pause and a shutdown ask the display to disable its outputs after their
last flips. The desktop runs until it did, and a shutdown waits a bounded
time. The main actor releases the device after both threads ended.

The evidence of December 20, 2026 is from virtual displays on the RTX 4090:

- With the desktop's thread stopped, the frames it had asked for on two
  outputs are drawn and flip. The [test](../../integration-tests/session/Tests/SessionIntegrationTests/OwnerStallTests.swift)
  reads the kernel's time of each flip. It fails when the display's thread
  stops along with the desktop's, as it did while they shared one.
- With the display's thread stopped, keys and client requests are served.
- [One output waits for its flip](../../desktop/compositor/Tests/CompositorRendererLinuxTests/VirtualDisplayTests.swift)
  while the display accepts another output's frame.
- A change waits for the frame asked for before it, and a pause for the last
  flip. The outputs attach again afterwards.

### Move each owner

Keep the [stall tests](#the-display-owner) passing and independent of GPU
speed. Measure service tails on physical outputs against the frozen
workload separately.

A renderer stopped between frames holds no driver lock, so those tests alone
cannot prove independence. Destroying staging on a worker of its own
[overlapped an upload](native-render-qualification.md#staging-destruction-at-output-idle)
with lock waits on the main thread. The [driver stall](render-benchmarking.md#driver-stall)
keeps the render owner allocating, filling and freeing staging and images,
for one client whose commit needs new staging and one that reuses a slot.
On the display GPU that work overlaps input, Wayland requests and atomic
commits, and neither the desktop nor the display sleeps in the driver for it.
Keys arrive within 1 ms, where the shared thread took up to 11 ms. No lock
shared with the render owner limits a commit. Run it again when an owner
gains driver work, and keep service within the
[service budgets](../desktop/desktop-handoff-qualification.md#service-budgets).

The [Web handoff review](../platforms/web/web-render-concurrency-plan.md#phase-2--transfer-immutable-revisions)
passed on full Swift Wasm. Keep the immutable snapshot independent of
worker transport. Return publication credit asynchronously after unlocking,
allow cancellation at explicit checkpoints and drain outstanding leases
on their owner after publication stops. Never require the document to
wait for a worker. Host assembly selects the runtime and executor.

[Swift Vulkan Phase 4](swift-vulkan-bindings-plan.md#phase-4--separate-handle-ownership-from-in-flight-use)
established typed ownership, device generations and independent submission
lifetimes before any owner moved. Repeat the
[retirement checks](swift-vulkan-qualification.md#ownership-and-retirement)
on the render owner's thread. Keep command selection constant across this
comparison.

Use one GPU owner per render device for encoders, the Graphite context,
imported images, cache registries, queue submission and GPU retirement.
Give the owner one submission ledger independent of the recording API. The
desktop still schedules each frame and the render owner records serially.
Phase 6 moves scheduling. Keep its decisions independent of mutable GPU
state. Phase 4 hands pure preparation to bounded workers. Phase 8 decides
where independent recording pays for itself.

The same owner allocates and frees the staging that client copiers fill, in
one order with the uploads that read it. The Wayland owner keeps the
charges and requests each slot, bounds granted, idle and retiring storage
by bytes and slots, and waits for none of it. Its [snapshot cache](../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift)
hands slots back one at a time [between frames](../desktop/wayland/swift-wayland-architecture.md#returning-memory):
when the longest recent free ends before any output's next frame can
start, or at once when credit is short.

Each DRM display device has one owner with its own wait. Compare wakeup
cost, cursor and input tails, CPU and idle power against the baseline.
Require independent flip service during recording and keep one production
topology. A shared queue behind a blocked recorder cannot satisfy that gate.

The display owner controls the DRM event stream, plane resources,
framebuffer and GEM lifetimes, pending atomic requests, page flips and
scanout retirement. The output clocks stay with the desktop until Phase 6
moves scheduling. The compositor retains seat authorization, layout policy,
Wayland resources and transaction decisions. Keep hotplug discovery and
topology policy there too. It names each new binding, and the display
refuses what names another. Publish the applied layout only after
successful reconciliation. A rejected modeset leaves the
previous coherent configuration or a reported device-loss transition.
Preserve the [configuration transaction](../desktop/compositor/shell-agnostic-compositor-architecture.md#outputs)
through a pending flip. Only its owner can publish the result and
complete the originating request. Retry shared-resource conflicts
without serializing unrelated frame preparation.

### Present one frame

1. The display owner issues an output target with device, topology and
   output generation, available credit and submission deadline. A clock
   stays armed for outstanding work and sleeps once quiescent. Feed targets
   to scene and render owners without waiting for their replies.
2. The scene actor publishes complete eligible transactions at the latch.
   Preserve synchronized subsurfaces, configure and buffer pairing, FIFO,
   commit timers and acquire readiness. Until Phase 5 moves animation,
   advance animation on the scene owner at each applicable target.
3. The renderer returns a presentation offer identifying the scene, actual
   sampled content, damage, synchronization and scanout or composition
   resources. Use typed handles to owned allocations. A direct frame skips
   composition and can bypass GPU submission entirely. A copy adds a
   separate GPU use. For a display without a GPU, track the render image,
   its copy and the display import separately.
4. The display owner validates authorization and generations immediately
   before commit. Serialize cursor, primary and overlay planes, writeback,
   VRR and modeset changes on the same CRTC. Keep topology changes coherent
   across CRTCs. Report rejection, acceptance and actual presentation
   separately. An accepted commit is irrevocable for lifetime accounting.
5. Retire each use on its evidence. A GPU completion cannot retire the
   displayed front buffer. A flip cannot retire an unfinished copy. Return
   release only when all uses end. Discard invalid feedback without losing
   completion credit. Preserve a pending use through pause or replacement
   until the device has relinquished it.

Give each offer exactly one terminal outcome. Recheck lock and device
generations across CPU preparation, GPU submission and atomic acceptance.
A revocation observed after kernel acceptance must drain or supersede
that frame securely before lock acknowledgement. Retain independent
control and retirement capacity even when normal queues are saturated.

Carry slot reservations, attachment identities, per-appearance source
commits and the tested atomic proposal across the handoff. Keep one
explicit outcome per target. A blocked target retains its wakeup,
and callback-only demand uses its clock without a presentation offer.
Preserve the [presentation invariants](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
under out-of-order completions. Replay the [failure cases](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
with each owner paused separately before enabling import reuse.

Make owner-thread checks explicit at the Swift/C++ façade in debug and
sanitizer configurations. Every Graphite recorder and every C++ RAII value is
created, used, and destroyed by its declared owner. Vulkan queue access is
serialized by the render executor. Replaced callbacks and captured Swift
values are released outside seam locks. Shutdown stops publication, drains or
cancels outstanding requests, waits for GPU retirement, destroys child GPU
resources, then destroys the Graphite context and Vulkan owners.

### Platform clocks and application connections

An armed surface can present already published work while its UI actor
is busy. Run 3A through 3G in order. Use the
[application handoff contract](../architecture/nucleus-runtime-architecture.md#application-frame-handoffs)
to review every route before moving its owner. Run the corresponding
[qualification checks](application-render-qualification.md) at each stage.

#### 3A — Freeze text replay

Complete. Painting fills mutable glyph caches, so the
[text registry](../../backends/skia/Sources/TextBackendNative/TextRegistry.cpp)
records an immutable picture before publishing the layout. Linux and macOS
UI tests held a borrow across release and matched foreground pixels against
an independently colored paragraph. Preserve that evidence when introducing
concurrent recording in 3D.

#### 3B — Move Linux connection ownership

Complete. One [connection reactor](../../bindings/wayland/Sources/WaylandClientDispatch/Support/NativeClient.swift)
owns the display, registry, native proxies and generated callbacks for
each application or shell connection. The [desktop adapter](../../platforms/linux/window-client/Sources/NucleusWindowClientWayland/NucleusDesktopConnection.swift)
and both UI reactors consume bounded deliveries. The compositor's server
dispatch retains its owner. [Stage 3D](#3d--move-linux-application-rendering)
routes frame events to the application renderer.

**Gate.** The scripted peer advertised a global and received its bind and
three pongs with the UI actor held. Only the owner polls the display.
Client tests exercise thread and actor assertions, queue saturation,
reentrant delivery, release of unobserved rights and child proxies,
and disconnect with a read outstanding. The [Linux checks](application-render-qualification.md#linux-connection-and-transactions)
passed under ThreadSanitizer for the client, against three libwayland
versions for loopback, and on virtual displays for the application and shell.

#### 3C — Order surface transactions and outcomes

Complete. The connection checks the surface generation and configure
authority before emitting any request in a batch. The matching commit
orders acknowledgement, pending state, callback and feedback requests,
explicit synchronization, attachment and damage. Synchronized children
retain their ordering. Each use tracks submission, feedback and release
independently. The [native client](../desktop/wayland/swift-native-wayland-client-plan.md)
preserves these semantics.

**Gate passed.** The [scripted peer and outcome tests](application-render-qualification.md#linux-connection-and-transactions)
verified wire order, rejection without partial requests and independent
terminal outcomes across replacement. A second window committed while
the first awaited a configure decision and again while its result queue
was full.

#### 3D — Move Linux application rendering

Complete. The [render owner](../../platforms/linux/window-client/Sources/WindowClientRender/RenderOwner.swift)
selects frames, records, submits and retires GPU work for the standalone
host and shell. The connection sends callback, feedback and release
identities directly to rendering. The UI actor owns text queries, scene
callbacks and publication. Each admitted frame keeps its original
`FrameTarget`. A retained animation sample can reach the display while
the UI actor is busy. Phase 5 extends the operations available to sample.

**Gate passed.** The [Linux fixture](application-render-qualification.md#evidence)
held recording and retirement independently for a toplevel and a shell
layer. Both serviced input and sync, committed retained frames without
another UI turn and recovered the newest revision. The standalone process
and virtual shell session passed their integration checks. Both hosts
await GPU teardown asynchronously before exit.

#### 3E — Move macOS presentation

Complete. The UI publishes immutable snapshots before the render
thread samples them, keeping mutable scene state on the main actor. The [render run loop](../../platforms/macos/Sources/MacPresentation/MacRenderExecutor.swift)
owns Graphite, Metal and each window's [display link](../../platforms/macos/Sources/MacPresentation/MetalLayerPresenter.swift).
[AppKit](../../platforms/macos/Sources/MacHost/MacSceneView.swift) controls
geometry and visibility. Attachment generations fence ticks, range
changes and drawable submission. Completion serials survive detach.

**Gate.** The Mac Studio submitted and retired successive animation
samples from one publication with the next UI response withheld.
[Offscreen checks](application-render-qualification.md) covered ordered
targets, changes of screen parameters, resize, pause and teardown.
Physical window migration and live-resize appearance remain manual checks.

#### 3F — Move Android presentation

The [disposable Android guest](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
established a signed APK and Vulkan baseline before the clock moved.
The [render looper](../../platforms/android/gradle/nucleus/src/main/kotlin/dev/nucleus/android/AndroidRenderLoop.kt)
owns Choreographer, the wake descriptor and an independent JNI arena.
The [device owner](../../platforms/android/Sources/AndroidCore/AndroidRenderOwner.swift)
leases the window and publication together and handles typed render outcomes.
The guest checked touch-driven Swift scene replacement, matching preferred
timelines, injected post-submit failure, pause, resume and process restart.
The [physical checks](../platforms/android/android-swift-java-qualification.md#physical-presentation)
cover the Pixel 7 Pro at 120 Hz.

**Gate.** Verify the preferred timeline reaches rendering and any UI
frame unchanged. Exercise attach, detach, replacement and device loss
with callbacks and GPU work outstanding. The signed guest repeated the
replacement and submission rejection checks with the
[native Swift Android host](../platforms/android/android-render-stack-plan.md#phase-1--host-native-swift-applications)
on the UI looper.

#### 3G — Qualify application owners together

The [application qualification](application-render-qualification.md)
held recording and retirement independently. Linux serviced input and
sync for both Wayland roles. macOS rearmed the output during each hold,
retired every marker and showed a newer revision on a replacement layer.
Windows resized during recording and processed close requests before
retirement under Proton. The Android guest handled input in both holds
and recovered from a rejected submission.

The Windows and Android fixtures reconciled swapchain acquisitions,
submission fences and presentation fences by use through teardown.
The Android guest checked retained animation completion and scrolling
in native Swift views across resume and replacement. A retained sample
advanced during suspended UI delivery. Burst edits converged after
recording and retirement holds. The Pixel repeated device recovery,
resize and retirement under Vulkan synchronization validation.
Record unsupported cases and outstanding hardware evidence explicitly.
Repeat the affected cases when a later host integration changes a route.

### Phase 3 gate

Require [3G](#3g--qualify-application-owners-together) and the compositor
checks below before Phase 4. The compositor sequence can proceed while
the application hosts migrate.

Gate this phase with renderer lifecycle, resource retirement, output pause and
resume, capture, Android surface attach and detach, and compositor thread-
sanitizer tests. Exercise repeated bring-up and shutdown and device-loss failure
paths. Use Collider's runtime, GPU and Android lanes for the affected hosts.

For the compositor, require page-flip processing, owner-local retirement and cursor service
while the UI actor or recording is stalled. Test one GPU driving two
outputs, and a virtual display taking its copies. Exercise
rejection before commit, accepted commit followed by unplug and late
completion after replacement. Verify no duplicate reactor registration
or synchronous return path. Require no device memory allocation, release
or drain on the main actor. Preserve the frozen executor comparison.

Staging retires between frames. On the physical display the
[comparison with idle-only retirement](render-benchmarking.md#staging-between-frames)
ran the driver stall, which resizes continuously under a full budget, and
the turnover fixture. Storage peaked at the same budget, and no late
frame followed a free. Frees between frames cost more than at idle in
the turnover run; that record names when to reopen the policy.

[Display composition](../desktop/compositor/display-composition-plan.md)
Phase 2 separated reusable imports from commit uses and
[compared them](render-benchmarking.md#client-imports) against the
separated owners. Its Phase 3 replaces the renderer while clients
remain connected, keeps idle windows from held sources and drops
unavailable content safely, and [cost the separated owners nothing measured](render-benchmarking.md#across-renderer-recovery).
That build is the baseline for desktop concurrency Phases 4 and 5.

## Phase 4 — Schedule outputs independently and split frame stages

Each GPU that shows a display has its own render owner and each display
device its own display owner, which [join and leave with the displays](../architecture/nucleus-runtime-architecture.md#devices-and-seats).
The graph schedules each GPU's outputs on that GPU's owner, and a graph
starts and ends with its owner.

First complete [Swift Vulkan Phase 5](swift-vulkan-bindings-plan.md#phase-5--prove-command-encoding-on-a-real-copy)
on the existing copy into a display without a GPU and refresh the
measurement control.

Complete [incremental rendering](incremental-scene-rendering-plan.md)
Phases 2 and 3 here, then [native execution Phase 2](native-render-execution-plan.md#phase-2--give-nucleus-control-of-execution)
and [visual primitives](visual-primitives-and-materials-plan.md) Phase 2.
Derive the ordered operations from the required execution graph.
Keep resource versions and destination repair distinct from scene damage.

Replace the monolithic frame call with three explicit contracts:

1. `PreparedFrame` is an immutable CPU result containing scene and resource
   revisions, output identity, ordered contributors and operations,
   resource summary, display candidates, authorized copies, damage,
   target time, deadline and cancellation identity.
   Include the dependencies needed to compose the same sample if a
   proposed assignment fails.
2. Plan against the display owner's published capabilities and credit.
   Carry the proposed assignment and its generation through preparation.
   The GPU owner binds only required passes to physical resources and
   encodes them without consulting scene authority. Preserve the current
   single-primary eligibility until display composition Phase 4.
3. Attach synchronization to each actual use. An offer can include GPU
   results, direct images or both. Send a plane-only offer directly to
   the display owner. It validates the whole assignment and returns
   acceptance or rejection separately from the eventual flip. Keep
   copy completion distinct even when the GPU can submit a copy with
   composition. Preserve the minimum command-buffer set and return a
   revision-bearing presentation token.

Move tree walking, geometry lowering, occlusion culling, layer signatures,
resource-summary construction, and damage planning into the pure preparation
stage. Preparation never allocates a Graphite surface, resolves a Vulkan
semaphore, or calls back into mutable resource ownership. A prepared frame that
has not entered recording is discarded when its scene, output topology,
resource, lock, or device generation becomes stale.

Preserve backdrop ordering as an explicit dependency in the prepared operation
stream. A backdrop samples the accumulator prefix before it and therefore forms
a recording partition boundary; it is never reordered or independently
composited. Direct images bypass presentation recording while retaining
the same revision, deadline, synchronization and acknowledgement contracts.

Gate this phase with deterministic equivalence tests between the current plan
semantics and `PreparedFrame`, stale-work cancellation tests, backdrop and
vibrancy ordering tests, direct-scanout tests, multi-output tests, and pixel
comparisons for representative scenes.

### Independent presentation targets

Share one immutable revision across outputs. Sample it at each output's
own target. Never make a faster output wait for a global frame boundary.
Keep scene publication separate from per-output progress. Until Phase 5
retain the scene owner's animation sampling at the appropriate targets.
Give each output distinct prepared-frame state,
recording ownership, deadline, frames-in-flight ledger, accepted layer
snapshots, and presentation acknowledgement. Serialize only the device-global
operations that require it: shared-resource mutation, context insertion, Vulkan
queue submission, and retirement.

One output's target acquisition failure, flip-pending state, capture request,
or retirement cannot block unrelated ready outputs. Shared client surfaces and
producer textures carry explicit read dependencies and device submission
serials so their lifetime is not inferred from the order in which output loops
happen to execute.

Use the bounded CPU pool for independent pure preparation. Keep a limited
share for the next urgent target. Choose runnable work by remaining margin
after measured cost, with deterministic tie breaking and starvation bounds.
Serialize device operations only on the owning device. A cross-output
transaction carries one logical revision, with separate presentation
outcomes on displays that cannot physically flip together. Keep damage
for a skipped output until it presents the required revision.
Keep the surface's chosen pacing output stable across preparation and
submission reordering. Report timing from one output that displayed the
commit. Retire readers on every output independently.

Gate this phase with mixed-refresh multi-output rendering, output hotplug,
session pause and resume, lock transitions, shared-surface replacement,
simultaneous capture, direct scanout on one output with composition on another,
and device retirement. The two-output benchmark must demonstrate overlapping
CPU preparation while preserving deterministic queue and pageflip accounting
on a machine with spare parallel capacity. With one available CPU require
bounded service. Include a 60 Hz and 144 Hz pair and a 240 Hz target in
virtual time, then repeat on available mixed-refresh hardware. Report
shared-GPU saturation separately from cross-output CPU blocking.

Complete [Swift Vulkan Phase 6](swift-vulkan-bindings-plan.md#phase-6--supply-the-native-drawing-commands)
on the batched fixture. Close this phase with [native execution Phase 3](native-render-execution-plan.md#phase-3--isolate-the-native-compositor-opportunity).
Measure the compositor on the prepared graph before changing animation
sampling or deadline policy. Carry the evidence into Phase 6.

## Phase 5 — Animate and scroll on the render executor

Compile presentation relationships into a typed acyclic graph. Admit
bounded interpolation, arithmetic, clamps, springs and mappings from
scroll or transition progress to transforms, opacity, geometry, clips
and material parameters. Reject cycles, invalid values and excessive work
at publication. Evaluate changed dependencies once per target. Keep arbitrary
callbacks, layout, reflow, recognizer decisions and semantic mutations on
their owners. Reduced motion resolves the graph and its obligations together.

Keep a window's single animated root frame and its dependent chrome.
Exercise dock displacement, dismissing one notification while its neighbors
move, a sticky header and an interrupted panel transition in native fixtures.
Require no per-sample UI transaction, reshaping or unrelated paint replay.
Verify the sampled values, their velocities and one terminal outcome across
replacement, removal and independent output clocks.

Animations and scroll physics advance on the render executor, so they keep
moving while the main actor is busy, as Core Animation's render server and a
browser's compositor thread move them. React renders on the main actor under
the [NitroUI platform plan](../frameworks/nitro-ui/nitro-ui-platform-plan.md), so this is what keeps
an application's motion smooth while it renders.

- **Animations evaluate on the render executor.** An animation is intent, as
  the [runtime architecture](../architecture/nucleus-runtime-architecture.md#presentation-clocks)
  defines it: its property, its from and to values, its curve or analytic
  spring, and its begin time, evaluated at each surface's target. The
  snapshot carries that intent, and the render executor evaluates it. The
  main actor's views hold model values, as Core Animation's model layers do.
  Completion, and the presented value and velocity of an interrupted
  animation, return as revision-bearing messages applied on the main actor.
- **Momentum is presentation state.** Input that drags or wheels a scroll view
  reaches it through the main actor, which publishes the new offset and
  velocity. Deceleration, bounce, and snapping then run on the render
  executor, which reports the settled offset back. A drag that interrupts
  momentum starts from the presented offset.
- **Scroll-linked effects follow the presented offset.** Sticky headers and
  transforms bound to a scroll offset evaluate on the render executor.
- **Interaction follows presented state.** Publish immutable, revisioned
  geometry with the frame outcome. Hit test against the latest confirmed
  visible geometry for the target output. Apply current focus, lock and
  revocation rules before targeting a surface. A hidden or destroyed target
  cannot regain input through an old snapshot. Reconcile interrupted
  animations with the last presented position and velocity.
  Replace the [current destination-based rule](../desktop/compositor/shell-agnostic-compositor-architecture.md)
  for pointer targeting in this phase. Keep layout, configure and protocol
  geometry on the model. Preserve active capture and immediate exclusion
  on minimize or removal. Test clicks at the old, visible and destination
  positions during reversal and delayed feedback. Update the architecture
  and input qualification together when the change lands.
- **Completion capacity.** During a UI stall keep the latest presented
  geometry per output and bound pending animation results by admitted
  animations. Retire display and GPU uses locally. Preserve every required
  callback with its own reservation. Never manufacture a Wayland frame
  callback for a scene tick without an eligible client update.
- **Native hosts.** The compositor, the macOS and Linux application hosts, and
  Android present this way.

Gate: with the main actor blocked for 500 ms by a synthetic task, a running
spring animation and a fling's deceleration keep presenting at the display's
rate with no missed deadline, and their completions arrive once the main
actor resumes; a drag that interrupts momentum begins from the presented
offset; a sticky header holds its position during momentum; pixel tests match
the same animations evaluated before this phase. Run the applicable
runtime and GPU headless lanes in Collider.

## Phase 6 — Add deadline-driven scheduling and bounded back pressure

Apply [frame scheduling Phase 4](frame-scheduling-and-presentation-plan.md#phase-4--bound-gpu-work)
here. Use measured pipeline cost for internal predictions. Missing platform
deadlines cannot disqualify an application frame.

Complete [residency and scheduling](incremental-scene-rendering-plan.md)
Phase 4, then [materials](visual-primitives-and-materials-plan.md) Phase 3.
Select operations in [native execution Phase 4](native-render-execution-plan.md#phase-4--qualify-production-desktop-composition)
on those workloads. Hold the encoder fixed through [display composition](../desktop/compositor/display-composition-plan.md)
Phase 4. Qualify plane assignment and calibrate the following policy on
the resulting paths.

Every output presentation request carries its clock's `FrameTarget` (the
target presentation, submission deadline, and refresh interval or variable
refresh) and its allowed frames in flight. The presentation clocks of the
[runtime architecture](../architecture/nucleus-runtime-architecture.md#presentation-clocks) define those targets and the
compositor's repaint deadline. This phase schedules the render
executor's stages against them: preparation starts early enough to meet the
deadline using measured stage costs, and submission latency stays bounded to
one or two frames as the presentation policy declares.

Calculate the latest useful preparation start by subtracting measured
preparation, recording, queue delay and a safety margin from the submission
deadline. Use a separate estimate per output and path, including the copy
into a display without a GPU and capture. Track prediction error. Define a
bounded cold-start estimate, reset stale samples after a mode or device
change and avoid counting the same margin twice. Respect a
variable-refresh target's actual window. Finish speculative work only if
it cannot delay a more urgent eligible frame. Preserve the existing commit
latch even if preparation starts earlier. Incorporate a newly eligible
commit by invalidating affected work at the latch. Never silently advance
the client cutoff.

Coalesce unpublished snapshots and reject obsolete prepared frames. When work
cannot meet its deadline, prefer the newest semantically complete frame and
preserve the last accepted output contents; do not build a queue of stale
frames. Back pressure is per output so one flip-pending or slow output does not
block preparation and submission for another ready output. Queue ordering,
client acquire synchronization, resource retirement, and presentation
acknowledgement remain device-authoritative.

Target first response and sustained cadence with automatic GPU clocks.
Measure the cold GPU cost of useful work separately from contention
under the current [clock policy](../architecture/nucleus-runtime-architecture.md#gpu-clocks).
Include atomic validation, rejection and the cost of switching to composition
in the latest safe start. Keep fence deadlines. After calibrating each path,
complete [display composition Phase 5](../desktop/compositor/display-composition-plan.md#phase-5--meet-deadlines-with-automatic-gpu-clocks)
and close native execution Phase 4 with the integrated comparison.

Gate this phase with deterministic scheduler tests for fixed refresh, variable
refresh, flip-pending outputs, deadline misses, bursty commits, continuous
animation, and two outputs with different refresh rates. Benchmark evidence
must show bounded prepared-frame age and queue depth and no regression in
commit-to-present or input/Wayland dispatch latency.

Before admitting late updates, require zero extra missed deadlines and
no regression outside the Phase 1 allowances for p99 input latency, actor
occupancy and commit-to-present latency. Exercise sustained overload too.
Report dropped revisions separately, verify visible progress on the healthy
output and return to idle without replaying obsolete frames. Update the
runtime ownership and clock contracts now. Remove replaced synchronous
entry points in the phase that moves each caller.

## Phase 7 — Sample eligible interaction state near submission

Extend Phase 5's UI-driven drag path to continuous native interaction after
gesture arbitration. Focus, capture, constraints, permitted axes, scroll
chaining and semantic actions stay with the interaction owner. Grant a
specific property and bounded input sequence to presentation. Route accepted
samples directly from the existing input owner. Serialize begin, takeover,
end and cancellation. Return the consumed sequence and presented value to
the model so delayed UI delivery cannot apply movement twice.

Prove a window drag, a scroll viewport and a slider with a delayed or
rejected service response. Keep service intents ordered and reconcile
feedback to the authoritative value. Predict upcoming viewport coverage
and cancel obsolete preparation on reversal. At an unprepared edge or a
layout-dependent resize, hold the last valid coverage and request a new
revision. Revoke immediately on lost capture, detach or generation change.
During a 500 ms UI stall, measure continuous response within the grant
separately from new gestures and decisions that require the UI owner.

For minimize and restore, exercise the existing taskbar destination and
compositor-owned motion. Reverse midway, remove the destination and exit
the shell. Require completion without a shell response. Justify any new
cross-surface timing contract with a measured mismatch and an independent
shell consumer before changing the protocol.

Measure the gap between input arrival, preparation and the last point
where a change can affect the intended frame. Start with a translated
window drag and an independent scroll offset. Keep hardware cursor updates
on the display owner. Freeze the latest useful sampling deadline from the
remaining recording, submission and display cost. Never delay a ready
frame just to wait for input.

The scene owner grants a bounded update for a named property, revision,
interaction sequence, clip and motion envelope. Only authorized samples
from the same seat, surface, output, scale, topology and lock generation
qualify. Apply the newest eligible sample once before its first dependent
operation is recorded. Record the sequence actually presented. Never
rewrite submitted commands or replay accumulated deltas. A sample arriving
after the cutoff belongs to the next eligible frame.

Prove the original plan covers the union of old and new bounds, exposed
background, clip and damage. Invalidate the shortcut if occlusion, sampling,
backdrop blur, shadows, input geometry, buffer selection, capture policy or
plane assignment can change beyond the prepared coverage. For an image
that bypasses drawing, freeze its sample before the first dependent copy
or atomic validation. Keep the committed geometry and copy identical
where they refer to the same visible content. Include filter dependencies
and admitted storage in the coverage proof. Keep window content and
chrome together. Unsupported changes follow normal scene
publication. Security invalidations always take precedence over reuse.

**Gate.** Compare an eligible update with an independent full render at
the same sample. Check pixels, damage, capture, hit targets and feedback
across reversals, crossed deadlines, focus loss and generation changes.
Retain late sampling only for cases with a measured input-to-presentation
gain above noise and no additional misses. Document rejected cases and
remove experimental paths. Complete [desktop qualification](../desktop/desktop-concurrency-plan.md)
before moving to pixel alignment. Resume at Phase 8 after the Android
render stack.

## Phase 8 — Record independent producer work concurrently

Complete [native execution Phase 5](native-render-execution-plan.md#phase-5--extend-proven-operations-to-application-rendering)
first. Compare eliminating recording through persistent geometry and GPU
property tables with parallel recording. Reprofile the remaining producers
on each backend. A gain in native composition alone cannot justify more
recorders.

Add a bounded Graphite recording pool only after the stage evidence identifies
producer recording as material. Create one Graphite recorder per worker and
confine it to that worker. Independent paint-layer cache misses, shadow masks,
and other offscreen producer jobs record against immutable inputs; completed
recordings return to the render executor for ordered insertion. The Graphite
context and device queue remain owned by the render executor.

Configure Graphite's supported worker executor for pipeline compilation and
other internal work. Move runtime-effect and pipeline precompilation off the
deadline-critical recording path where Graphite's API permits it.
Recheck the historical first-opaque-frame stall against the
[pipeline warm-up contract](../architecture/nucleus-runtime-architecture.md#gpu-pipelines).
Separate a cold compiler miss from recording overhead before adding
workers. If there is no material gain, record the evidence, retain the
single recorder and proceed to Phase 9. Require no extra late frame at
the fade boundary. Establish explicit cache and memory budgets for every
recorder so concurrency cannot multiply transient GPU memory without a bound.

Do not share one recorder across threads. Do not split ordered accumulator
composition at arbitrary operation counts. Parallel work joins before any
operation that samples a preceding render result, before final scanout
composition, and before ordered submission. Retain a serial fast path for a
small amount of producer work so scheduling overhead does not dominate simple
frames.

Gate this phase with recorder ownership assertions, deterministic recording
order tests, cache replacement and retirement tests, backdrop dependency tests,
device-loss and cancellation tests, thread-sanitizer coverage, GPU pixel tests,
and memory-pressure benchmarks. Keep concurrency only where benchmark evidence
improves the CPU-bound scenes without regressing simple or GPU-bound scenes.

## Phase 9 — Consolidate the public rendering API and durable contract

Verify the native hosts use the asynchronous render boundary under load, including
the qualified Android scene. Recheck handoff costs after parallel recording
and multi-output preparation. Keep first-party cross-module declarations `package` unless an
external supported product consumes them. Keep C++ and Vulkan types behind the
render-owner boundary; host-facing values are opaque handles, scalars, and
immutable Swift value types.

Move the durable executor, snapshot, scheduling, frames-in-flight, native
encoder, Graphite recorder, synchronization and shutdown invariants into
runtime architecture. Close the native execution plan and retain its
[qualification record](native-render-qualification.md). Update render benchmarking with the final
accepted baselines and qualification procedure. Re-audit the Android render
stack, screen recording, direct scanout, shell, and compositor plans against the
new API and rewrite or remove stale phases before continuing their work.

Gate the final state with focused component tests and the protected-main full
verification graph. Confirm through telemetry and sanitizer evidence that the
compositor loop performs no GPU recording, queue submission, GPU wait, or
renderer teardown; recorder workers never share a recorder; prepared work and
frames in flight remain bounded; and every presented completion names the exact
scene and resource revisions it acknowledges. Repeat the
[desktop responsiveness matrix](render-benchmarking.md#desktop-responsiveness)
including slow consumers, UI stalls, saturation and mixed outputs. Publish
the final scheduling and worker budgets. Mark this plan complete and
remove its remaining execution entries.
