# Presentation clock plan

Status: active. Phase 1 is next.

## Invariant

Every presented surface has one presentation clock, and the platform that
displays the surface supplies it: `wl_surface.frame` on Wayland, the view's
`CADisplayLink` on macOS, and `Choreographer` on Android. A host renders a
surface only when the surface has work and its clock has fired since its last
present. No host thread waits for the display inside a platform present call,
so a surface the platform stops showing stops rendering while its process
keeps serving input, signals, and its connection.

A frame's predicted presentation time comes from the platform's presentation
feedback: `wp_presentation` on Wayland, the display link's target timestamp,
the `Choreographer` frame time. A host-side timer never stands in for it.

The compositor completes a surface's frame callbacks each time an output that
shows the surface presents, whether or not that frame sampled new content from
it, and withholds them from a surface it shows nowhere. Presentation feedback
stays exact-content: it reports the presentation of the commit a frame sampled
and is discarded for a commit no frame showed.

## State today

- **Clients pace by timer.** The Linux application host
  (`NucleusLinuxHost.renderFrameIfDue`) and the shell
  (`ShellHost+FrameLoop.renderFrameIfDue`) each render every surface at a
  deadline that advances by the fastest output's refresh interval, with a
  16.67 ms fallback (`NucleusWindowClientPresentationTiming`,
  `NucleusWindowClientRenderEngine.presentationIntervalNanoseconds`). One
  `renderFrame` call renders every presenter. No client requests
  `wl_surface.frame` or `wp_presentation` feedback.
- **Clients present FIFO on the main actor.** `SwapchainPresenter` hardcodes
  `VK_PRESENT_MODE_FIFO_KHR`. NVIDIA's Wayland WSI blocks `vkQueuePresentKHR`
  inside libwayland until the compositor completes the previous frame's
  callback, so a client the compositor withholds callbacks from blocks its
  main thread. Its signalfd, input, and display then go unserved; the Linux
  host presentation test reproduced this as an application that ignored
  SIGTERM.
- **The compositor ties frame callbacks to sampled content.** Callbacks attach
  to a commit (`SurfacePresentationState`) and complete only when a KMS
  submission that sampled that commit presents. Composite submissions report
  as sampled only the surfaces whose new buffer the frame acquired
  (`FrameDriver.lastFrameAcquiredSurfaceIDs`). A visible surface that commits
  a frame request without a new buffer waits until it attaches one, and an
  unsampled commit's callbacks carry forward with no bound.
- **An unused frame source.** `NucleusDesktopWindow` conforms to
  `NucleusPresentationFrameSource`, whose `requestPresentationFrame` requests a
  callback and commits at once, which cannot precede a swapchain present's
  commit. No production code calls it; only Android creates a
  `NucleusPresentationFrameRelay`. The runtime architecture document describes
  a `NucleusAnimationFrameClock` that does not exist.
- **The compositor's present mode is inert.** `SessionConfiguration.presentMode`
  reaches `MailboxQueue(policy:)` in the DRM output, and no code reads the
  policy.
- **No pacing protocols for third-party clients.** The compositor registers
  `wp_presentation` but not `wp_fifo_v1` or `wp_commit_timing_v1`, so a Mesa or
  NVIDIA FIFO client throttles on frame callbacks and blocks while hidden.
- **macOS already conforms.** Each window has its own `CADisplayLink`, paused
  with no work or while hidden, and renders at its target timestamp. Android
  paces by `Choreographer`.

## Phase 1 — Complete frame callbacks by visibility

Separate the two contracts `SurfacePresentationState` merges.

- **Frame callbacks follow visibility.** When an output presents a frame, the
  compositor completes the pending frame callbacks of every surface that frame
  showed on that output, whatever commit's content it showed. "Showed" is the
  scene feeder's membership for that frame: the surface was mapped, placed on
  the output, on a visible workspace, not minimized, and not wholly covered by
  opaque content above it. While a session lock is active, only lock surfaces
  are shown. A surface shown on no output keeps its callbacks until a frame
  shows it again. A callback completes with the presented frame's timestamp.
- **A callback request is frame demand.** A commit that adds a frame callback
  to a shown surface requests a frame from each output that shows it, damage
  or not, so a client waiting on its callback never waits on an unrelated
  redraw.
- **Presentation feedback stays exact.** `wp_presentation_feedback` keeps its
  current rule: `presented` for the commit a submission sampled, `discarded`
  when a newer commit supersedes it or a submission is discarded.
- **Subsurfaces follow their root.** A subsurface is shown when its root is
  shown and its own geometry intersects the output; its callbacks complete with
  the root's frame.
- **Delete the inert present mode.** Remove `SessionConfiguration.presentMode`,
  `SessionPresentMode`, the supervisor's `--present-mode` flag,
  `RendererPresentPolicy`, and `MailboxQueue`'s policy. The DRM output presents
  each frame at the next vblank, which is what it does today.
  [Render benchmarking](render-benchmarking.md) drops the experimental mode.
- Delete the stale comment above unrelated code at `WlCompositor.swift`
  ("Complete frame callbacks on every live surface").

Gate: Wayland runtime tests in which an output presents:

- A shown surface that commits a frame request without a new buffer receives
  `done` on the next presentation, and that request alone schedules it.
- A surface on a hidden workspace, a minimized surface, a surface covered by
  an opaque window, and a non-lock surface while locked receive no `done`.
  Each receives it on the first presentation after it is shown again.
- A subsurface's callbacks complete with its root's frame.
- Presentation feedback for an unsampled commit is still discarded, and for a
  sampled one still presented.
- The `NucleusCompositor*` lanes pass.

## Phase 2 — Pace window-client surfaces by their frame callbacks

Each surface the window client presents has a `SurfaceFrameClock`: the Linux
application host's scene windows, and the shell's layer, lock, and popup
surfaces. The clock has three states:

- **Due:** the surface may render. A surface is due after its first configure.
- **Armed:** a frame was presented with a frame request and awaits `done`.
- **Done:** the callback arrived. The surface is due again, and renders on the
  next loop turn only if it has work.

To render a surface, the host adds a `wl_surface.frame` request to the
surface's pending state *without committing*, then records and presents the
frame. The commit that `vkQueuePresentKHR` makes carries the request, so the
callback belongs to exactly the presented frame. A surface renders at most once
per callback. A FIFO present therefore never waits in the driver for an earlier
frame's callback, and FIFO stays the client present mode.

- **API.** `NucleusDesktopWindow`, `NucleusDesktopLayerSurface`,
  `NucleusDesktopSessionLockSurface`, and `NucleusDesktopPopup` gain `armFrameCallback(_:)`, which queues the
  request on pending state and runs its completion once, on the main actor,
  with the callback's timestamp. `requestPresentationFrame` and
  `cancelPresentationFrame` are deleted, along with `NucleusDesktopWindow`'s
  `NucleusPresentationFrameSource` conformance.
- **Renderer.** `NucleusWindowClientRenderEngine.renderFrame(presentTimeNs:)`,
  which renders every presenter, becomes `render(surfaces:at:)`, which renders
  only the due surfaces it is given. The store ticks once per loop turn, at the
  earliest predicted presentation among the surfaces rendering.
- **Loops.** `NucleusLinuxHost` and the shell's frame loop wait in the reactor
  on the display, render wake, and signal descriptors, plus the shell's own
  timers: key repeat, tooltips, and the clock. There is no presentation
  deadline. A turn renders the surfaces that are due and have work.
  `NucleusWindowClientPresentationTiming`, `NucleusWindowClientFrameDecision`,
  `presentationIntervalNanoseconds`, the 16.67 ms fallback,
  `outputRefreshMillihertz`, and `setRefreshMillihertz` are deleted.
- **Animation demand** marks a surface as having work; it does not create a
  clock. An animating surface renders once per callback, at the rate the
  compositor presents it, and stops while hidden.
- **The swapchain's present-fence wait** on image reuse stays. It is bounded
  by the acquire that already returned the image, never by the display.
  Teardown and recreation waits move off the main actor with the render
  executor in the [render concurrency plan](render-concurrency-and-presentation-pipeline-plan.md).

The [Linux application host plan](linux-app-host-plan.md)'s presentation
test drives this through the compositor fixture.

Gate:

- **Withheld callbacks.** A `gpuDRM_` test whose compositor fixture presents an
  application's window once and then withholds callbacks sees the application
  render no further frame, still answer input, and exit with status 0 on
  SIGTERM.
- **Paced callbacks.** A fixture that presents every 16 ms sees one frame per
  presentation while an animation runs and none once it settles.
- **The shell.** A shell surface on a hidden output renders no frames and the
  shell keeps serving its other surfaces.
- `collider test gpu-drm.linux-x86_64` and the shell lanes pass.

## Phase 3 — Predict presentation from presentation feedback

Each presented frame requests `wp_presentation` feedback. A surface's
`SurfaceFramePredictor` keeps its last presented timestamp, the refresh
interval and VRR flag from feedback, and the output that presented it. Its
predicted presentation time for the next frame is the first refresh boundary
after now plus the surface's measured render time. Before the first feedback it
uses the refresh of the output the surface entered, from `wl_output`'s current
mode. A discarded feedback keeps the prior estimate; a VRR presentation
predicts at the earliest accepted time. Animations sample at the predicted
time, and the input-latency measurement planned in the
[desktop foundations plan](nucleus-ui-desktop-foundations-plan.md) reads the
same feedback.

Gate:

- **Predictor tests** over feedback sequences: fixed refresh, a refresh change
  when the surface moves outputs, VRR, discarded frames, and missed refreshes.
- **Animation timing.** An integration test in which the fixture compositor
  presents at known timestamps sees animation samples taken at those
  timestamps.

## Phase 4 — Serve FIFO and commit timing to third-party clients

The compositor implements `wp_fifo_manager_v1` and
`wp_commit_timing_manager_v1`, so third-party Vulkan and EGL clients that
present FIFO or at a target time stop throttling on frame callbacks.

- **FIFO.** A commit carrying `wait_barrier` stays in the surface's queue until
  the barrier a previous `set_barrier` placed clears. A barrier clears when an
  output that shows the surface presents. For a surface shown nowhere, it
  clears once per second, so a hidden FIFO client stays live without rendering
  at the display's rate.
- **Commit timing.** A commit with `set_timestamp` applies at the first output
  refresh at or after its timestamp on an output that shows the surface. A
  hidden surface applies it at that time.
- Queued commits apply in order. A surface's queue is bounded by the
  protocol's per-surface limits, and a client that exceeds them receives the
  protocol error.

The [shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md)
moves both protocols from "not registered" to the supported protocol
contract, and the production registry test changes with it.

Gate: conformance and hostile-client tests for both protocols, covering:

- barriers held and released by presentation;
- a hidden surface's barrier clearing at the fallback rate;
- timestamps in the past, future, and far future;
- queue limits;
- destruction mid-queue.

## Phase 5 — One presentation clock contract on every host

`PresentationClock` replaces `NucleusPresentationFrameSource` and
`NucleusPresentationFrameRelay` as the host-side contract. It is a `package`
protocol in `NucleusAppHostProtocols`.

- **What it does.** Each presented surface has a clock. `arm()` requests the
  next tick, and a tick delivers the predicted presentation time.
- **Implementations.** The Linux host's clock is `SurfaceFrameClock` with
  `SurfaceFramePredictor`. The macOS host's is the window's `CADisplayLink`,
  with `targetTimestamp`. Android's is `Choreographer`, with the frame time
  plus the refresh period.
- **Consumers.** The scene controllers on all three hosts arm and consume
  their clocks the same way, and React's animation-frame callbacks under the
  [NitroUI platform plan](nitro-ui-platform-plan.md) tick from them.
- **Documents.**
  - The [runtime architecture](nucleus-runtime-architecture.md) replaces its
    `NucleusAnimationFrameClock` section with this contract.
  - The [render concurrency plan](render-concurrency-and-presentation-pipeline-plan.md)'s
    Phase 6 names it as the platform frame source its deadlines derive from.
  - The [macOS Metal app host plan](macos-metal-app-host-plan.md)'s stale note
    that "the compositor drives no frame callbacks" is corrected.

Gate:

- `PresentationClock` tests on each host's implementation.
- The macOS, Linux, and Android host lanes pass with the old frame source and
  relay deleted.
- Durable rules move into the runtime architecture document and this plan
  completes.
