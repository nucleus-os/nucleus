# Display composition

Status: active. Phase 1 is open. Output queries distinguish accepted and
displayed paths. The trace counts the [import work](../../graphics/render-benchmarking.md#client-imports)
behind each client attachment, and one timed run on the physical
display recorded the client pool under background load. Phase 2 is
complete: each client buffer keeps its imports, one recorder image and
its KMS framebuffer while it lives, and allocation feedback follows
lasting facts. Its checks on a driver that scans out client buffers
stay open in [hardware qualification](compositor-hardware-qualification.md#display-composition-scenarios).
Phase 3 is complete: windows keep their content when a Graphite
context is replaced on a healthy device and when the render device is
lost and replaced in the same process, also locked, during unplug and
with storage the replacement cannot import. A device that stops without
a loss ends the compositor, and the session starts it again. Every
failure is injected; a real device loss stays open in [hardware qualification](compositor-hardware-qualification.md#display-composition-scenarios).
Finish each [hardware control](compositor-hardware-qualification.md#presentation-failure-cases)
before the phase here that changes its path.
Use the execution graph built in [render concurrency](../../graphics/render-concurrency-and-presentation-pipeline-plan.md)
Phase 4. Complete Phases 4 and 5
here during render Phase 6, and Phase 6 here during desktop concurrency
Phases 6 and 7.
The GPU that drives each output renders for it; a display without a GPU
of its own takes a copy. Nothing here composes on one GPU for another's
display.
The [execution order](../../README.md#compositor-responsiveness-and-display-correctness)
owns the sequence across plans.

## Invariant

For each output, present the authorized scene with the least work that
meets its deadline and preserves its pixels. Moving a hardware cursor
over an idle desktop should leave the render GPU asleep. Showing a volume
indicator over a game should keep the game on its plane when the display
can reproduce the result. Replacing the renderer should preserve the
windows of clients that have stopped drawing.

Use one [execution graph](../../graphics/incremental-scene-rendering-plan.md#phase-3--compile-the-target-execution-graph)
for display and authorized copies. Scene preparation identifies visible
contributors and their dependencies. The display owner decides which
planes it can commit together. The GPU owner realizes only the remaining
draws and copies. Never require a GPU submission just to carry an
acknowledgement. Preserve the [presentation contract](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
for independent Wayland clients, the shell and native applications.

| Required result | Work to consider |
| --- | --- |
| Unchanged image | Keep the front buffers. Service any outstanding copy or protocol obligation on its own evidence. |
| Cursor movement alone | Update the cursor plane under the [cursor arbitration rules](../desktop-concurrency-plan.md#phase-5--keep-the-cursor-responsive-during-rendering). |
| One visible opaque image | Scan out the image directly, including an eligible child that covers the output. |
| Several independently presentable images | Keep unchanged planes and update the affected ones in one atomic state. |
| A group needs GPU effects or blending | Compose the required group and place independent images on planes where profitable. |
| No safe or beneficial split | Compose the scene with normal damage repair and output conversion. |

Compare legal choices at equal quality. Include client allocation changes,
import and validation costs, memory traffic, deadline risk, power and
contention on other outputs. Keep a stable assignment when differences
fall within noise. Every optional optimization requires a measured gain
on the integrated workload under the [comparison rules](../../graphics/render-benchmarking.md#acceptance-and-reporting).
For each optional path record adoption, rejection or missing evidence
and the condition for reconsidering it. A phase can close with the
qualified control when an optimization fails or hardware is unavailable.
Keep unproven combinations off the production path. Remove experiments
and keep one production policy driven by capabilities.

Apply [storage eligibility](direct-scanout.md)
to existing and proposed planes before expanding eligibility. Carry its
storage and color rejection reasons through the execution graph. A
cached import cannot override either decision.

## Phase 1 — Measure the work behind each presentation

Moving the render and display owners does not wait for these [display measurements](../../graphics/render-benchmarking.md#compare-display-paths).
Freeze each control before the phase that changes its path. The client
pool and its imports precede Phase 2. Plane promotion, shared bandwidth
and link depth precede Phase 4, and idle power precedes Phase 5.

Trace a rotating client pool from buffer creation through attachment,
acquire, display, capture and final release. Separate the cost of probing
an import from repeating it. The [4K SHM comparison](../../graphics/render-benchmarking.md#resident-images-fresh-uploads-and-capture-at-4k)
measures a different path.

Establish the current [single-plane](direct-scanout.md) and composed
controls. Replay the [presentation failure cases](compositor-hardware-qualification.md#presentation-failure-cases)
before optimizing them and on each new path. Trace a game through a
volume change, video under subtitles, floating video over a static
desktop and a first drag after idle. Record the
actual surface tree and candidate rejection reason. A video flattened
into a client's image has no separate surface to promote. Use independent
RGB fixtures for each separable case.

Record the GPU that rendered and drove each connector. Include input
dispatch delays during continuous updates even when the output keeps its
mode.

### Explain the active display path

Extend [desktop observation](../../../desktop/compositor/Sources/RenderServerRuntime/DesktopObservation.swift)
and the [control protocol](../../../desktop/control/Sources/ControlProtocol/ControlObservation.swift).
Give `nucomp msg outputs` and [Settings](../shell/shell-settings-application-plan.md#phase-4--desktop-pages)
one snapshot per output generation. Show requested and active HDR, VRR
and link depth, render and display devices, transfer path, active color
conversion, plane assignment and the reason for composition. Distinguish
ineligibility, test failure, real rejection and a successful fallback.
Keep a bounded record of recent decisions without client titles or pixels.

Follow Umbriel's `src/output/direct_scanout.h` for immediate queries and
settled change notifications. Count accepted and actually presented
scene frames separately, including the direct subset of each. A rejected
proposal updates diagnostics only. Cursor-only commits have separate
counts. Preserve the last displayed path until a replacement flip.
Keep exact frame tracing available. Coalesce routine status changes,
avoid notifications for counter increments and never wake an idle
output to answer a query. Extend the same snapshot as new paths land.

**Gate.** Reconcile every displayed image with its actual sources,
submissions, copies and releases. Demonstrate that the trace distinguishes
zero composition from zero setup work. Hold a flip, reject a promotion,
show a brief popup and restore scanout between queries. Check the
observed path, counters and events against the trace. Freeze the timing,
power, storage, recovery and image tolerances of each path before the
phase that changes it. Keep unavailable
hardware cases open in [hardware qualification](compositor-hardware-qualification.md).

## Phase 2 — Keep imports for the lifetime of reusable storage

After the GPU and display owners separate, run the controls again.
The [client pool](../../../platforms/linux/window-client/Sources/WindowClientRender/WaylandBufferPresenter.swift)
reuses up to three buffers. Before this phase the [Vulkan importer](../../../backends/vulkan/Sources/RendererVulkan/VulkanRenderGPU.swift)
wrapped a new image on attachment and the [scanout renderer](../../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutRenderer.swift)
replaced its scanout reference. Follow the per-buffer ownership in
wlroots `render/vulkan/texture.c` and `backend/drm/fb.c`. Separate three
lifetimes.

1. The protocol owner assigns a stable identity to a validated allocation
   for the lifetime of that buffer object. Include the connection and
   object generation. Never infer identity from an fd number, surface,
   recycled wire ID or matching layout. Distinct objects can alias storage.
2. Each device owner keeps bounded imports for that identity, immutable
   layout, usage and device generation. Retain a successful creation probe
   where reusable. Preserve creation-time validation and errors. Compare
   eager and first-use creation of sampling views and KMS framebuffers.
   Defer work only when the first composite or copy still meets its budget.
3. Each attachment has fresh content, damage, color, acquire and release
   state. Reestablish external ownership, layout and visibility before
   sampling changed pixels. Invalidate derived images for the old content.
   Preserve [last-reader release](direct-scanout.md#buffer-lifetime-and-deferred-release)
   for every attachment even when its import stays resident.

Charge retained bytes, descriptors, handles and idle entries per client
and device. Evict idle imports first. On destruction prevent new lookups,
let accepted uses drain and close on the owning device. A cache hit grants
no right to read released pixels. Keep implicit-sync buffers composed.
Remember a proven incompatible import only for that allocation, usage
and device generation. Retry resource pressure and atomic rejection
independently of import compatibility.

**Achieved.** The protocol owner's buffer object is the identity, and
it names its connection. Two objects over one allocation import it
separately. The Vulkan device keeps each live buffer's sampling import
from its creation probe on. Attachments of one buffer share that import
and the one Graphite image wrapped over it, even while an earlier
attachment is still shown, so a client that commits the same buffer
again imports nothing. Graphite tracks the image's layout and queue
family in that image: each submission acquires it from the foreign
queue family and returns it in `GENERAL`. A capture destination keeps
its own import per buffer. A connection keeps at most sixteen idle
imports of each kind and the device sixty-four, so the count bounds the
descriptors and handles they hold. Bytes need no separate charge, since
the protocol owner holds every live buffer's planes either way. The DRM
display keeps one KMS framebuffer per buffer, made at its first offer,
and remembers only a refusal the buffer's layout caused. Pressure and
atomic rejection never mark a buffer. Once the client destroys a buffer
or disconnects and the last reader releases it, the renderer closes its
imports and framebuffer. Implicitly synchronized buffers are composed.

The [runtime architecture](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
and [direct scanout](direct-scanout.md#stage-2--client-buffer-retention-and-kms-import)
own these rules. Comparing eager and first-use creation needs a driver
that scans out client buffers, and stays open in
[hardware qualification](compositor-hardware-qualification.md#display-composition-scenarios).
A sampling view is the Graphite image itself and costs nothing to make
at the first attachment.

### Stabilize allocation feedback

Before this phase the [candidate list](../../../desktop/compositor/Sources/CompositorWaylandRuntime/ScanoutFacts.swift)
followed fullscreen roots, and a popup could remove a candidate. The
[protocol owner](../../../desktop/compositor/Sources/CompositorWaylandRuntime/Dmabuf.swift)
sends each changed scanout tranche immediately. The native pool's layout
includes the scanout flag and ordered modifier list, so a temporary change
can retire a usable pool and lose its warm imports.

The window pool correction owns compatibility across feedback changes.
This phase owns when the compositor sends those changes and how long
imports survive. Measure the corrected pool before choosing a delay.

Decide promotion every frame. First compare immediate feedback with
niri's stable same-device preference in `src/backend/tty.rs`. Prefer
layouts the primary plane accepts and the renderer can sample, followed
by overlay-only opportunities once Phase 4 qualifies them, then general
render layouts. Require a valid composition and copy path throughout.
Use the recorded fallback reason to distinguish a client allocation
that could benefit from a different layout from temporary occlusion.

Compare the stable policy with the 30-frame debounce in wlroots
`types/scene/wlr_scene.c` across refresh rates. Add a delay only where
it improves measured allocation churn without delaying useful promotion.
Select one bounded policy per surface and output generation. Avoid
extra frames or wakeups to advance it. Publish initial feedback promptly
and withdraw invalid capabilities immediately on device or topology
change. Keep a compatible pool when a preference change offers no gain.
Drain held buffers through their original release points.

**Achieved.** Feedback follows niri's stable preference. The topmost
fullscreen window's root is offered its output's scanout layouts while
it has no subsurface. A popup, a layer surface, a lock or motion blocks
promotion for that frame and leaves the feedback alone. Promotion is
still decided every frame. Each frame dispatch recomputes the
candidates and resends only a tranche that changed, so a new output,
changed planes or a lost device reach clients at the next dispatch, and
no extra frame or wakeup advances the policy. The stable candidate
changes only with lasting facts, so it has no transient for a debounce
to absorb. Recheck that on hardware that promotes client buffers.

**Gate.** Rotate three explicit-sync buffers with changing patterns, then
alternate direct scanout, composition and capture. Warm each required use
once. With a stable device and sufficient budget require zero further
Vulkan image creations, memory imports and KMS framebuffer creations for
those buffers. Check first use separately. Force eviction, aliasing,
surface reuse, disconnect, changed color, delayed readers on two outputs
and failed imports. Verify fresh pixels, bounded charges and exactly one
terminal outcome per use. Require no pool replacement for a brief popup
over a compatible configuration. Measure time to useful scanout after a
lasting change, CPU cost and input tails against Phase 1.

**Gate evidence.** The GPU lane on the RTX 4090, with Vulkan validation,
plays the display in [`ScanoutRendererTests`](../../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutRendererTests.swift).
Three fenced buffers, each repainted every round, went to the plane,
were refused and composed, then composed and captured into a fourth
buffer. After first use, nothing created a Vulkan image or framebuffer
or duplicated a descriptor. Every frame and capture held the new colors,
every attachment and copy ended once, and nothing stayed idle once the
client was gone. Further cases there cover eviction and a fresh import
afterward, two objects over one allocation, a reused surface name, a
buffer moved between surfaces, and a buffer attached again while shown
under a changed color space. [`DmabufImportTests`](../../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/DmabufImportTests.swift)
release a disconnected client's buffers after their last use and keep
the right content when an import fails,
[`DrmClientScanoutTests`](../../../desktop/compositor/Tests/CompositorRendererLinuxTests/DrmClientScanoutTests.swift)
remember only layout refusals on a virtual display device,
[`gpuDRM_stalledAndRejectedOutputsRecoverStableHandlePixels`](../../../desktop/compositor/Tests/CompositorRendererLinuxTests/ExternalImageDmaBufTests.swift)
covers delayed readers on two outputs, and a popup over a fullscreen
window [changes no feedback](../../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/FrameCallbackVisibilityTests.swift).
A [matched run](../../graphics/render-benchmarking.md#client-imports)
on the RTX 4090's 4K display compared both phases, each holding the
machine alone. Ten windows no longer imported 60% of their attachments
again: their import time fell by 86% and the compositor's CPU by 26%. A
first attachment fell from 108–658 µs to 11–54 µs. Both phases missed
the same frames with matching Wayland dispatch tails. Time to useful
scanout needs a driver that scans out client buffers and stays open in
[hardware qualification](compositor-hardware-qualification.md#display-composition-scenarios).

## Phase 3 — Restore idle windows after renderer loss

First replace an unusable [Graphite context](../../../backends/skia/Sources/Renderer/render/RenderCoreBringup.swift)
on a healthy device. Then handle loss of the render device while the
compositor process survives. Keep Wayland connections, transactions,
layout, focus, input and lock authority with their existing owners.
Keep independent displays presenting and unrelated clients responsive.
A compositor process exit still follows [session supervision](../../architecture/nucleus-runtime-architecture.md#session-processes).

**Before this phase.** [`RendererRecoveryTests`](../../../desktop/compositor/Tests/CompositorRendererLinuxTests/RendererRecoveryTests.swift)
shows an idle SHM window, an idle window whose client holds its DMA-BUF
and an animated window on the RTX 4090, then fails one frame's
insertion through the Graphite context's fault. The render core
replaces its context and drops every client texture and import with it.
The failed frame is not offered, and the copy it carried fails. In the
three frames that follow, both idle windows show black until their
clients commit again, while the animated window shows each new image.
The held attachment ends once, when its client lets go. A failed queue
submission reports the context usable, and nothing asks Skia whether
the device is lost, so a lost device keeps its renderer.

**Achieved.** A context replaced on a healthy device keeps every client
surface's import and uploaded texture, with its pixels and pending
acquire, and wraps each again for the replacement. The fixture fails the
context three times: every frame after each failure shows both idle
windows as their clients sent them and the animated window's newest
image, the held buffer is never imported again, the device's client
imports are the same after each cycle, the held attachment ends once
and validation reports nothing. A lost device is told apart from a
failed context: Skia's device-lost report, a submission that fails on a
lost context and a lost wait each stop the core once. The compositor's
renderer then replaces the device in the same core: a new device on the
same node, which must sample the same client layouts, takes over the
scene, the presenter imports every display buffer again from the memory
the display reads, so no framebuffer changes, and each client surface
shows again what it showed last. A held buffer is imported again with
its attachment, and an uploaded image is transferred again from the
staging the Wayland display still retains for it, so no client commits
again. Staging and the memory a display on another device reads belong
to no device: each device imports the memory it uses and keeps that
import, so a lost device goes with its imports while the memory stays,
and its replacement imports the same memory without a copy. The fixture
checks that no lost device but the one that painted its own held buffer
outlives its replacement's first frames. The fixture loses the device
three times, for an output whose display scans out the render buffers
and for one on another device that reads copies: each lost frame is not
offered and its copy fails, every frame afterward shows both idle
windows as their clients sent them and the animated window's newest
image, also in the memory the other device reads, the held buffer is
imported once per device, its attachment ends once when its client lets
go, and validation reports nothing on any device. A fourth loss within a
minute stops the renderer: the loss is reported once, nothing is
admitted afterward and the held buffer stays with the lost device until
teardown. Vulkan leaves memory exported from a lost device undefined;
the staging is host memory, which drivers keep across a reset, but the
fixture's loss leaves the device's memory intact, so a real loss remains
unshown. In a test session, a [Vulkan layer](../../../bindings/vulkan/Tests/VulkanDeviceLossLayer/VulkanDeviceLossLayer.c)
that only test sessions load makes the compositor's next queue
submission report its device lost on request. [`DeviceLossTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/DeviceLossTests.swift)
loses the running compositor's device three times within a minute, each
time in the frame that carries an animated window's next image, beside
an idle SHM window and an idle window whose client holds its DMA-BUF.
The same process replaces its device each time. Every window shows where
it was, the idle ones unchanged and the animated one's new image,
neither idle client hears an event, keyboard input reaches the focused
window, and the compositor's open files return to their count before the
first loss. The held image is released once, when its client attaches
the next. A screen copy asked for in the frame that loses the device
fails, and the copy asked for next shows both idle windows as their
clients sent them, with neither client hearing an event. A display
unplugged just before the frame that loses the device goes while the
device is replaced, the other display keeps every window as before, the
held image is not released, and the display that went shows again once
plugged in. A session the shell locked stays locked through a loss: the
first frame on the replacement device shows the lock screen as before,
no window shows through it, and neither window's client hears an event.
The test sessions' Vulkan instances also showed that a process must keep
one instance while it may open another device: each time its last one
goes the drivers unload, and NVIDIA's driver stops loading after about
ten cycles, so `GPUVulkan` opens every device on one instance for the
process's life. The layer also refuses, on request, to import the
DMA-BUF of images of one size, as a driver does that cannot take a
buffer. A held image the replacement device cannot import leaves the
screen: the renderer refuses it through its attachment, the protocol
owner drops the surface's content and gives the image back once, the
other windows keep theirs, the idle client hears nothing, and the
client's next image shows where the held one did. Shared memory cannot
become unavailable, since its snapshot outlives the device. The lock
holds through recovery by construction: while the session is locked the
scene holds only lock surfaces, so no frame on either device composes a
window, and the [lock gate](../../../desktop/compositor/Sources/CompositorWaylandRuntime/SessionLockGate.swift)
acknowledges the lock only once a frame composed under it has presented
on every output, so a frame lost during the transition acknowledges
nothing. Captures copy the composited frame, so a copy during recovery
fails or shows what the replacement device composed, the lock screen
while locked. A device that stops without reporting a loss is told
apart from a lost one. Work that goes unfinished for ten seconds stalls
the core: every copy and read fails and none is taken after them. A
renderer or display thread that spends ten seconds on one piece of work
is given up by the desktop, which watches both. Neither is replaced in
place, since no timeout finishes the work and nothing it uses can be
reused. The compositor disables the outputs if the display still
answers, disconnects its clients and ends its process without ending the
owner or running exit handlers that could call into the same driver, and
the session relaunches it. [`RenderStallTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/RenderStallTests.swift)
has the layer stop the device in the frame that carries a window's next
image, either with a submission that never returns or by reporting no
work finished. In the first case the renderer's thread is given up. In
the second the stalled core reports it while the thread still runs. Each
time the compositor never replaces its device, the session starts a new
one and a client of the new one shows its window.

1. Stop admission to the failed generation. Cancel unsubmitted work,
   invalidate dependent offers and quarantine accepted uses. Fail pending
   copies whose result is uncertain. Keep a known valid, authorized front
   image only while the display still owns it. Secure or disable every
   affected plane on lock, including during recovery.
2. Account for old uses on their original owner. Distinguish context
   failure, confirmed device loss and a missing completion. Require
   completion or documented device relinquishment before reuse. A timeout
   or new generation cannot discharge an old use. Bound recovery attempts
   and escalate an unresponsive owner through the existing supervisor.
3. Rebuild the narrowest failed owner. Reprobe a replacement device,
   renew its generation, renegotiate changed capabilities and invalidate
   dependent imports, histories, targets and timing estimates. Preserve
   unaffected device resources. Reject callbacks into replacement state.
4. Rebuild from the newest authorized revision. Replay retained visuals,
   upload owned [SHM snapshots](../wayland/swift-wayland-architecture.md#shm-snapshot-ownership)
   and reimport only valid, still-held DMA-BUF content with proven
   synchronization. Charge restoration sources within the normal budgets.
   Never reread released storage or keep an unbounded second framebuffer.
   If content cannot be recovered, cover the affected area safely, report
   the loss and accept a fresh commit. Preserve normal frame callback
   rules and discard feedback for content that never reached the display.
5. Repaint invalid targets completely, including shell surfaces, before
   resuming incremental repair. Resume capture only with valid authority
   and a confirmed source. A recovered output stays secure until its
   lock generation has presented or the output is disabled.

**Gate.** Inject each failure with an idle SHM window, a held DMA-BUF,
an animated window and a pending copy. Require matching recoverable
pixels without a client redraw or reconnect. Verify focus and input,
one release per use, bounded time to first correct frame and stable
resource counts over repeated cycles. Repeat locked, during unplug and
with unavailable storage. Distinguish fixture evidence from real device
loss. Repeat this gate for each new presentation path.

**Gate evidence.** On December 21, 2026 on the RTX 4090, the GPU lane,
with Vulkan validation, passed `RendererRecoveryTests` for a failed
context and a lost device, three times each. The virtual-display session
lane passed `DeviceLossTests` three times over and `RenderStallTests`
for both stalls. Two early runs found the compositor holding one more
DMA-BUF after the second loss of three, and no more after the third;
the 54 runs since held none, and the check now names the exporter and
size of any file it finds changed. Graphite's context fault and the test layer inject
every failure, and the fixtures check counts and order, never time. A
real loss, and what it leaves in the device's memory, stays open in
[hardware qualification](compositor-hardware-qualification.md#display-composition-scenarios).

## Phase 4 — Assign visible content to hardware planes

In render Phase 6, estimate composition cost from measured GPU operations
and material dependencies. Replace the fullscreen-root shortcut with the
ordered visible contributors for this output, as in the wlroots scene
pass. Start with one opaque image covering the output. A borderless
window or a child covering its parent can qualify. A hidden sibling
cannot disqualify it. Prove the crop, edges and every visible effect
before skipping composition. Preserve synchronized children as one
transaction. Then try one primary and one overlay, followed by multiple
planes and mixed GPU groups. Feed sustained opportunities to Phase 2.

The scheduler offers ordered candidates from the sampled revision.
The display owner publishes capabilities and arbitrates scarce planes
across its CRTCs. Bound candidate count, search time and atomic probes.
Check compatible CRTCs, stacking, source and destination rectangles,
crop, scale, rotation, format, modifier, alpha, synchronization, cursor,
writeback and shared bandwidth. Preserve the previous assignment when
possible. Reconsider it on capability, topology or content changes.
Return a generation-tagged assignment to preparation before binding the
remaining GPU work. Expire unused reservations at the target deadline.
If the latest safe start for full composition arrives first, commit to
that plan and discard late assignments. Never block the display reactor
on recording or wait for another output's flip to free an overlay.

Reuse the result of a deterministic failed plane test while its inputs
remain identical, following Smithay `src/backend/drm/compositor/mod.rs`.
Scope this to the device and output generations, framebuffer layout,
crop, placement, transform, blend, color, mode, cursor, VRR, writeback
and competing assignments on the device. Bound entries and expire on
any relevant change. Never cache a busy device, missing fence or memory
pressure as an incompatible assignment. Count avoided probes and retry
the same image after releasing a competing plane.

Prove equivalence to the [working-space blend](../../frameworks/ui/nucleus-ui-graphics-contract.md#color-gradients-and-compositing)
and [output transform](../../architecture/nucleus-runtime-architecture.md#output-color)
including range, precision, HDR, profile, night light and gamma. A plane
that can convert an opaque image may still blend translucency in the
wrong space. Keep clips, shadows, masks and backdrop reads together with
their dependencies wherever a split would change pixels. Use RGB for
direct client planes. [YCbCr sampling](../../graphics/gpu-driver-capability-adoption-plan.md#phase-5--multiplanar-ycbcr-client-buffers)
has its own consumer gate.

Extend the [tested atomic proposal](direct-scanout.md#stage-3--promotion-offer-and-answer)
to every assigned plane, including clearing obsolete planes. Reserve
time and resources for composition on rejection. Recheck
authority, generations and plane availability at commit. On rejection
retire any submitted GPU work and try a legal composition of the same
revision within the deadline. If it cannot fit, retain the last permitted
image, carry the damage forward, report the miss and retry the newest
eligible work. Never leave an old overlay visible on lock.
Track front and pending uses per plane through replacement. Attribute
feedback and zero-copy status to the actual content of each surface.

Keep refresh policy separate from plane assignment. Test whether a brief
overlay can preserve the fullscreen client's VRR cadence without starving
the overlay. Respect explicit disablement and qualify transitions back
to fixed refresh. For capture, reconstruct the authorized image from
the same source uses before display conversion. Charge that work to
capture. Preserve cursor mode and exclusion through promotion and removal.
Exercise exclusion with synthetic policy inputs here. The [portal and
picker](../screen-recording-plan.md#phase-5--share-picker-sharing-indicator-and-capture-exclusion)
exercise user choices later.

**Gate.** Replay [shared bandwidth contention](compositor-hardware-qualification.md#presentation-failure-cases)
while enabling a second display. niri leaves overlays off by default
after performance problems on its author's hardware. Require measured
benefit on Nucleus under contention, including frame intervals and
tail input latency, before selecting an overlay. On capable hardware
keep the game on its plane under a volume indicator. Require zero
full-output composition for the eligible pair
and zero presentation GPU submissions when both images are ready for
scanout. Verify the first and last overlay frames, game pacing and VRR,
subtitle changes, browser child promotion and floating video without
redrawing a static background. Exercise [fullscreen video and edge reveal](compositor-hardware-qualification.md#fullscreen-video-and-edge-reveal)
with a transient layer fixture. Keep eligible video on its plane when
the display can blend the layer correctly. Preserve playback timing and
HDR through composition when it cannot. Compare forced rejection, capture
and lock transitions with full composition under the hardware procedure.

## Phase 5 — Meet deadlines with automatic GPU clocks

Target responsive presentation without a privileged clock floor.
Keep idle outputs quiescent. Never submit dummy work, poll the GPU
or repaint unchanged content to maintain clocks. Preserve fence
deadlines. Schedule useful work per device across outputs as soon
as its dependencies and freshness limits allow.

Use the [automatic clock policy](../../architecture/nucleus-runtime-architecture.md#gpu-clocks)
throughout. Separate the cold cost of the first useful
submission from the time until sustained work fits a refresh.
Measure the effect of reducing full-output work, reusing resident
storage and submitting independent uploads earlier, one change at a
time. Distinguish cursor-only and direct frames from drag, scroll,
animation, fallback and copy work. Include motion without input.
Never poll or retain raw input for prediction.

Freeze a new automatic baseline for each renderer and placement. The
[physical output clock comparison](../../graphics/native-render-qualification.md#physical-output-clock-comparison)
records earlier policies. Do not pool those samples with new runs.
Measure first presentation, sustained cost and return to idle. Include
a feedback-paced client after idle, scheduled updates with advance
notice and immediate damage. Compare requests with and without input.
Measure driver waits during allocation, retirement and submission
through the [native compositor comparison](../../graphics/native-render-qualification.md#window-transitions-and-resource-churn).
Repeat [sustained updates without input](../../graphics/native-render-qualification.md#input-and-gpu-performance)
on each placement through return to idle. Correlate readiness with link
speed and clocks. A faster link can coincide with higher GPU clocks,
and a busy link can still run at full speed.

Start from the [sustained full-image failure](../../graphics/native-render-qualification.md#sustained-full-image-commits-on-automatic-clocks).
The driver lowers the link during continuous updates until the upload
alone outlasts a 120 Hz refresh. Faster drawing cannot recover it.
Starting each recorded upload at its frame request would have flipped
an estimated 32 of the 440 frames in the lowest clock state sooner.
Test selecting a target the measured cost can meet first. Require a
steady cadence and lower commit to flip in that state. Carry the changed
row and DMA-BUF results from render Phase 1. State the largest SHM
update each link speed can sustain and report what exceeds it as a limit.

**Gate.** Reduce energy beyond noise against the existing policy on a
supported device. Aim for idle render clocks during continuous hardware
cursor motion over static content. Require no additional first-frame
misses after idle, no regression during sustained work and prompt return
to idle. Removing the privileged service did not establish these limits.
Recalibrate deadlines and repeat the integrated native execution comparison.

## Phase 6 — Qualify the combined policy

Run [lifecycle qualification](../desktop-concurrency-plan.md#phase-6--prove-cancellation-revocation-and-shutdown)
after late sampling. Interrupt promotion, rejection, capture and recovery
at each irreversible step with full queues. Then run the [hardware matrix](compositor-hardware-qualification.md#display-composition-scenarios)
and [contention workloads](../../graphics/render-benchmarking.md#desktop-responsiveness)
with independent clients and the shell. Show an overlay over a game
while capturing a second output. Move the cursor, lock the session and
replace the render device during the workload.

**Gate.** Account for every visible change, omitted draw, rejected offer
and final release. Require bounded independent progress, secure coverage
and the Phase 1 performance limits. Record supported combinations,
negative results and outstanding physical evidence. Move proven rules
into [direct scanout](direct-scanout.md) and runtime architecture, update
downstream checks and retire this plan with its execution entries.
