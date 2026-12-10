# Presentation clock plan

Status: active. Phases 1 and 2 are complete; Phase 3 is next.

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

- **Client prediction is a stand-in.** A window-client surface predicts its
  next presentation from the interval between its last two frame callbacks
  (`NucleusSurfaceFrameClock.predictedPresentation`). No client requests
  `wp_presentation` feedback.
- **One frame source remains for Android.** `NucleusPresentationFrameSource`
  and its `NucleusPresentationFrameRelay` serve only Android's
  `Choreographer`. The runtime architecture document describes a
  `NucleusAnimationFrameClock` that does not exist.
- **No pacing protocols for third-party clients.** The compositor registers
  `wp_presentation` but not `wp_fifo_v1` or `wp_commit_timing_v1`, so a Mesa or
  NVIDIA FIFO client throttles on frame callbacks and blocks while hidden.
- **macOS already conforms.** Each window has its own `CADisplayLink`, paused
  with no work or while hidden, and renders at its target timestamp. Android
  paces by `Choreographer`.

## Phase 1 — Complete frame callbacks by visibility (complete)

The compositor keeps the two contracts apart.

- **Frame callbacks follow visibility.** A surface's callbacks wait on the
  surface itself (`SurfacePresentationState`), not on a commit. When a KMS
  submission is accepted, the compositor freezes the surfaces its frame shows
  on that output (`SceneFeeder.shownRootSurfaceIDs`), and that frame's
  presentation completes their callbacks with its timestamp, whatever
  content it sampled.
  - A window surface is shown when it was authored into the frame, its
    presented rect overlaps the output, and no fullscreen window above it
    covers it.
  - Authoring already excludes unmapped, minimized and hidden-workspace
    windows, and while locked, everything but lock surfaces.
- **Subsurfaces and popups are shown with their root window surface**
  (`WlCompositor.rootSurface(of:)`).
- **A callback request is frame demand.** A commit that adds callbacks asks
  every output its root has entered for a frame.
- **Presentation feedback is unchanged and exact.** `presented` goes to the
  sampled commit; `discarded` goes to a superseded or discarded one.
- **The inert present mode is gone.** Deleted:
  - `SessionConfiguration.presentMode` and `SessionPresentMode` (their byte
    is reserved);
  - the `--present-mode` flag of the supervisor, the session launcher and
    `collider run`;
  - `RendererPresentPolicy`;
  - `DrmFrameQueue.swift` entire: its mailbox queue, rendered-frame queue and
    in-flight timing were never written by production code.

Gate evidence: `FrameCallbackVisibilityTests` in the Wayland runtime lane. An
output presents and:

- a buffer-less frame request queues a redraw only on the output showing the
  surface, and completes on that output's next presentation;
- a hidden-workspace, minimized, fullscreen-covered, or non-lock-while-locked
  surface gets no `done` until it is shown again;
- a subsurface's callback completes with its root;
- a frame sampling older content completes the callback while feedback waits
  for its own commit.

The `NucleusCompositor*`, `NucleusWindowClient*`, `NucleusLinuxHost*`,
`NucleusLinuxSession*` and `NucleusRenderServer*` lanes pass.

## Phase 2 — Pace window-client surfaces by their frame callbacks (complete)

Every surface the window client presents renders by its own
`wl_surface.frame` callbacks.

- **The clock.** Each surface has a `NucleusSurfaceFrameClock`. The render
  engine creates it with the surface's swapchain presenter and installs it as
  the presenter's `SwapchainFrameClock`.
  - **Due** until the surface presents; the presenter accepts no frame while
    the clock is not due.
  - **Armed** when the presenter is about to call `vkQueuePresentKHR`: the
    clock queues a frame request on the surface's pending state without
    committing, so the present's own commit carries it.
  - **Due again** when the callback completes.
  - A failed present disarms the clock.
- **Why it lives in the renderer.** Arming at the present call keeps the
  callback bound to exactly the presented frame. No surface type gains API:
  `NucleusDesktopWindow` loses `requestPresentationFrame`,
  `cancelPresentationFrame` and its `NucleusPresentationFrameSource`
  conformance. FIFO stays the present mode, and a present never waits in the
  driver for an earlier callback.
- **Work continues past a frame through ticks.** An animation in its delay
  presents nothing, so nothing would arm its clock. When a host hands the
  engine continuing work and none of that work's surfaces presented, the
  first due one calls `requestTick()`: a frame request and a commit that
  attaches nothing. Since Phase 1 the compositor completes it on its next
  presentation that shows the surface.
- **The loops wait only on descriptors and the shell's own timers.**
  - `NucleusLinuxHost` renders each scene that has work and whose window is
    due, and ticks each scene that still animates.
  - The shell renders when it has work and any surface is due, and ticks while
    its one scene animates.
  - `renderDueSurfaces(presentTimeNs:ticking:)` replaces
    `renderFrame(presentTimeNs:)`. The store ticks once per render pass, at the
    earliest predicted presentation among due surfaces.
  - Deleted: `NucleusWindowClientPresentationTiming`,
    `NucleusWindowClientFrameDecision`, `presentationIntervalNanoseconds`, the
    16.67 ms fallback, `outputRefreshMillihertz`, `setRefreshMillihertz` and
    the shell's per-surface refresh plumbing.
- **Fixed along the way.** The compositor dropped an xdg toplevel's title and
  application ID when the client set them before its first commit, which is
  when clients do. Naming a toplevel now creates its window
  (`XdgToplevelNamingTests`).

Gate evidence: on the RTX 4070 Ti, `LinuxHostPresentationTests` in
`collider test gpu-drm.linux-x86_64` passes four tests.

- **Withheld callbacks.** After the window is shown, the fixture withholds
  callbacks for 500 ms. The application renders at most the one frame its last
  callback allowed, then exits with status 0 on SIGTERM. The signal arrives
  through the same reactor wait as its Wayland events. Under the old timer it
  rendered about 30 frames in that time.
- **Paced callbacks.** Presenting every 16.67 ms for a second, the animating
  application renders no more frames than there were presentations, plus one,
  and at least half as many.
- **A hidden window.** A two-window application keeps rendering one window
  while the compositor minimizes the other, which renders at most once more.
- **Lanes.** The `NucleusShell*`, `NucleusWindowClient*`, `NucleusLinuxHost*`,
  `NucleusRendererVulkan*`, and `NucleusCompositor*` lanes pass, and
  `android.host` builds.
- **Not covered.** The shell has no presentation harness. It shares the engine
  and clocks the hidden-window test covers, and its seat behavior is part of
  the [Ubuntu developer machine checks](ubuntu-developer-machine-checks.md).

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
