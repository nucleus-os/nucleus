# Display composition

Status: active. Measuring the current display paths in [render concurrency](../../graphics/render-concurrency-and-presentation-pipeline-plan.md)
Phase 1. Output queries distinguish accepted and displayed paths.
Finish the [hardware controls](compositor-hardware-qualification.md#presentation-failure-cases).
Complete Phases 2 and 3 here at the end of render Phase 3.
Use the execution graph built in render Phase 4. Complete Phases 4–6
here in render Phase 6 and Phase 7 in desktop concurrency Phases 6 and 7.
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

Extend render Phase 1 with the [display measurements](../../graphics/render-benchmarking.md#compare-display-paths).
Trace a rotating client pool from buffer creation through attachment,
acquire, display, capture and final release. Separate the cost of probing
an import from repeating it. The [4K SHM comparison](../../graphics/render-benchmarking.md#resident-images-fresh-uploads-and-capture-at-4k)
measures a different path.

Establish the current [single-plane](direct-scanout.md) and composed
controls. Replay the [presentation failure cases](compositor-hardware-qualification.md#presentation-failure-cases)
before optimizing them and on each new path. Trace a game through a
volume change, video under subtitles, floating video over a static
desktop, a forced PRIME copy and a first drag after idle. Record the
actual surface tree and candidate rejection reason. A video flattened
into a client's image has no separate surface to promote. Use independent
RGB fixtures for each separable case.

Establish a [same-GPU baseline](compositor-hardware-qualification.md#gpu-placement)
before forcing a split. Record which GPU rendered, which drove the
connector and where each buffer crossed devices. Include input dispatch
delays during continuous updates even when the output keeps its mode.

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
observed path, counters and events against the trace. Freeze timing,
power, storage, recovery and image tolerances before changing behavior. Keep unavailable
hardware cases open in [hardware qualification](compositor-hardware-qualification.md).

## Phase 2 — Keep imports for the lifetime of reusable storage

After the GPU and display owners separate, run the controls again.
The [client pool](../../../platforms/linux/window-client/Sources/WindowClientRender/WaylandBufferPresenter.swift)
reuses up to three buffers. Today the [Vulkan importer](../../../backends/vulkan/Sources/RendererVulkan/VulkanRenderGPU.swift)
wraps a new image on attachment and the [presenter](../../../desktop/compositor/Sources/CompositorRendererLinux/RendererClientBuffers.swift)
replaces its scanout reference. Follow the per-buffer ownership in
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

### Stabilize allocation feedback

Today the [candidate list](../../../desktop/compositor/Sources/CompositorWaylandRuntime/ScanoutFacts.swift)
follows fullscreen roots. A popup can remove a candidate. The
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

## Phase 3 — Restore idle windows after renderer loss

First replace an unusable [Graphite context](../../../backends/skia/Sources/Renderer/render/RenderCoreBringup.swift)
on a healthy device. Then handle loss of the render device while the
compositor process survives. Keep Wayland connections, transactions,
layout, focus, input and lock authority with their existing owners.
Keep independent displays presenting and unrelated clients responsive.
A compositor process exit still follows [session supervision](../../architecture/nucleus-runtime-architecture.md#session-processes).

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

Extend the [tested atomic proposal](direct-scanout.md#stage-3--promotion-trydirectscanout)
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

## Phase 5 — Avoid the cross-device copy where it pays

Prefer composition on the GPU driving each output when it supports the
scene and meets the deadline. Today [device discovery](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmDevice.swift)
chooses one pair at session startup and pairs a physical display with
its own GPU by default. Reevaluate placement when a connector moves
between GPUs. Respect explicit device selections. If a move changes
the renderer, apply Phase 3's resource and lifetime rules. Compare the
cost of importing client buffers locally with transferring the completed
output, including contention on the other GPU.

Keep the [qualified PRIME copy](../../graphics/swift-vulkan-bindings-plan.md#phase-5--prove-command-encoding-on-a-real-copy)
as the control. Today [output setup](../../../desktop/compositor/Sources/CompositorRendererLinux/RendererTopology.swift)
withholds direct scanout when render and display devices differ.
Evaluate the actual client allocation on the display device. Start with
one fullscreen image. Extend to Phase 4 assignments only after that passes.

Offer a scanout tranche for the display device only for explicit layouts
the plane accepts and the render device can sample for fallback and
capture. Prove actual import, fence transfer and atomic acceptance for
each candidate. Keep handles local to their device. Revoke stale feedback
on topology changes and avoid reallocating client pools for transient
overlay changes. Preserve independent display and copy retirement.

**Gate.** On a physical device pair compare local composition, the PRIME
copy and direct import for the same fullscreen workload. Require zero
compositor transfer copies and composition submissions when an eligible
uncaptured frame scans out directly. Measure remote reads, client
rendering, power and latency where observable. Reject a
route that shifts a greater cost elsewhere. Exercise a rejected modifier,
late fence, capture, return to composition, hot unplug and loss of either
device. Keep virtual KMS evidence separate from physical savings.

## Phase 6 — Meet deadlines with automatic GPU clocks

Target responsive presentation without a privileged clock floor.
Keep idle outputs quiescent. Never submit dummy work, poll the GPU
or repaint unchanged content to maintain clocks. Preserve fence
deadlines. Schedule useful work per device across outputs as soon
as its dependencies and freshness limits allow.

Compare automatic clocks with the [current lease](../../architecture/nucleus-runtime-architecture.md#gpu-clocks)
on the same renderer. Separate the cold cost of the first useful
submission from the time until sustained work fits a refresh.
Measure the effect of reducing full-output work, reusing resident
storage and submitting independent uploads earlier, one change at a
time. Distinguish cursor-only and direct frames from drag, scroll,
animation, fallback and copy work. Include motion without input.
Never poll or retain raw input for prediction.

Use the [physical output clock comparison](../../graphics/native-render-qualification.md#physical-output-clock-comparison)
as the baseline for wake from idle. Compare the [input lead sweep](../../graphics/native-render-qualification.md#input-lead-on-physical-output)
with actual animation commits. Measure first presentation separately
from sustained cost and measure added holds during ordinary window use.
Include a client paced by presentation feedback after idle. Check
[when the sustained trigger first qualifies](../../graphics/native-render-qualification.md#wake-and-target-selection)
against the first drop in GPU execution time. Include the
[repeated overrun trigger](../../graphics/native-render-qualification.md#sustained-composition-after-cold-gpu-misses)
and check its first-second power cost. Compare advance notice
of animation with redraws that have no advance signal. Use the
[scheduled updates and window transitions](../../graphics/native-render-qualification.md#advance-notice-after-idle)
to separate GPU execution from allocation stalls and early flips.
For the leased control keep animation demand at scene commit. [Deferring until submission](../../graphics/native-render-qualification.md#animation-demand-after-submission)
left the first frame late and increased long intervals in the physical
comparison. Keep immediate retirement. [Delaying texture release](../../graphics/native-render-qualification.md#delayed-release-of-completed-client-textures)
advanced the second closing flip but increased long intervals. Hold
clock policy fixed through the [native compositor comparison](../../graphics/native-render-qualification.md#window-transitions-and-resource-churn).
Compare the same stages separately under automatic clocks. Attribute
driver waits during allocation and retirement as well as submission.
Repeat [sustained updates without input](../../graphics/native-render-qualification.md#input-and-gpu-performance)
on each placement through lease expiry. Correlate readiness with link
speed and clocks. A faster link can coincide with higher GPU clocks,
and a busy link can still run at full speed.

**Gate.** Reduce energy beyond noise against the existing policy on a
supported device. Aim for idle render clocks during continuous hardware
cursor motion over static content. Require no additional first-frame
misses after idle, no regression during sustained work and prompt return
to idle. Keep the current policy while any gate remains open. Once
automatic operation qualifies across supported paths, remove the
lease client, privileged service and installation requirements together.
Recalibrate deadlines and repeat the integrated native execution comparison.

## Phase 7 — Qualify the combined policy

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
