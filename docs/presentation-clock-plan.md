# Presentation clock plan

Status: active. Phases 1 through 4 are complete; Phase 5 is next.

## Invariant

Every frame Nucleus produces is aimed at a presentation the platform names,
and everything in the frame is sampled at that presentation's time.

- **One time base per platform.** Every presentation time, animation begin
  time, input timestamp, and deadline is nanoseconds on the platform's
  presentation clock: `CLOCK_MONOTONIC` on Linux and Android, the host time
  base of `CACurrentMediaTime` on macOS. A host's "now" reads the same clock.
- **One clock per presented surface, and one per output.** Each surface an
  application or the shell presents, and each output the compositor drives,
  has a `PresentationClock`. Work arms it; when it ticks it delivers a
  `FrameTarget`: the presentation the frame aims at, the deadline by which
  the frame must be submitted to make it, and the refresh interval, absent
  under variable refresh. A clock with nothing armed fires nothing.
- **The platform supplies every target.** The compositor's output clock
  reads DRM page flips and the mode's timings. A Wayland surface's clock
  ticks on `wl_surface.frame` and places its target on the grid
  `wp_presentation` feedback reports. macOS uses the display link's target
  timestamp, and Android its `Choreographer` frame timeline. A host timer or
  an assumed refresh interval never stands in for any of them.
- **Animations are functions of presentation time.** A running animation's
  presented value depends only on its parameters, its begin time, and the
  target it is evaluated at, so each presented surface evaluates it at its own
  target. An animation begins at the target of the frame that commits it.
- **A frame has one order.** For a scene: input that arrived since its last
  frame, coalesced; frame callbacks; main-actor animations; layout; then one
  publication stamped with the frame's target.
- **No thread waits for the display.** A host renders a surface only when it
  has work and its clock has ticked since its last present, so a surface the
  platform stops showing stops rendering while its process keeps serving
  input, signals, and its connection.
- **The compositor's contracts to clients.**
  - It completes a surface's frame callbacks each time an output that shows
    the surface presents, and withholds them from a surface it shows nowhere.
  - Presentation feedback is exact to content. It reports the presentation of
    the commit a frame sampled, with the kernel's flip time, sequence, and
    refresh (zero under variable refresh), and is discarded for a commit no
    frame showed.
  - A commit made before an output's repaint deadline appears at that
    output's next presentation.

## State today

- **Two clocks, one of them invented.** Layer animations take their begin
  time from `SwiftDisplayLinkSource`, which returns monotonic now plus a fixed
  16.67 ms on every host. They are then ticked at the host's frame time. On
  macOS that frame time is the display link's `targetTimestamp`, which is on
  a different time base. The compositor's retained-store animations tick at
  monotonic now, while its window springs and close fades sample the output's
  predicted vblank.
- **One sample per process.** Each host ticks its one `RetainedTreeStore`
  once per render pass and bakes values into layer overrides.
  - A window client renders every due surface at the earliest due surface's
    time.
  - macOS keeps the store's time moving forward across windows whose display
    links fire out of step.
  - The compositor's window springs keep state per window, not per output,
    so with two outputs due the last output's time wins.
  - Springs integrate numerically from one store-wide previous time, so they
    cannot be evaluated at two times.
- **Window-client targets are guessed.** The committed client extrapolates
  from the interval between frame callbacks.
- **The compositor repaints late.** An idle output that takes damage composes
  at its predicted vblank, not before it, so the frame lands a refresh later.
  - The output's refresh comes only from the mode's nominal rate.
  - Prediction extrapolates one flip timestamp.
  - `DisplayLink` carries unused deadline, request, and source APIs.
  - `SubmittedOutputFrame.targetPresentationNs` is never read.
  - Feedback sends flags 0.
- **Android paces by frame start.** `Choreographer`'s frame time is the vsync
  that starts the frame, not its presentation. Its loop re-posts every frame
  whether or not there is work. Its `NucleusPresentationFrameRelay` has no
  requester.
- **Input is not frame-aligned.** The shell dispatches every pointer motion
  as it is read, and `wl_pointer.frame` is ignored.
- **No pacing protocols for third-party clients.** The compositor registers
  `wp_presentation` but not `wp_fifo_v1` or `wp_commit_timing_v1`.

The [render concurrency plan](render-concurrency-and-presentation-pipeline-plan.md)
moves rendering and animation evaluation onto a render executor. This plan
fixes what time every frame is aimed at and what it samples; that plan fixes
which executor does the work. Its Phase 3 moves the clocks with render
authority, and its Phase 6 schedules preparation from the targets and
deadlines this plan defines.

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

## Phase 3 — The frame target contract on every host (complete)

`PresentationClock` and `FrameTarget` in `NucleusAppHostProtocols` replace
`DisplayLinkSource`, `SwiftDisplayLinkSource`, `NucleusPresentationFrameSource`,
`NucleusPresentationFrameRelay`, and `PresentationFrameTimestamp`.
`InMemoryDisplayLinkSource`, `PresentReport`, `PresentationTimestamp`,
`PresentationCapabilities`, the transaction's predicted presentation fields,
and `Context.queryDisplayLink()` are deleted.

- **The contract.** `arm()` requests one tick; a tick delivers a `FrameTarget`
  of presentation, deadline, and refresh interval, absent when unknown.
  `FrameTarget.immediate(now)` is a frame that presents when ready.
- **Wayland surfaces.** `NucleusSurfaceFrameClock` requests
  `wp_presentation` feedback, bound at version 3, for every present when the
  compositor announces `CLOCK_MONOTONIC`. `PresentationGrid` turns the
  latest feedback into the target: the first refresh after now on a fixed
  rate's grid; under `variable_rate`, the later of now and one fastest
  refresh after the last presentation; with no feedback or zero refresh, now.
  The target is read when the surface renders, so a late render never aims
  at a past refresh. The deadline is the target less one refresh. Feedback
  more than half a refresh past its target counts a missed frame.
- **macOS.** `MacDisplayLinkClock` wraps each window's `CADisplayLink`,
  ticking once per `arm()`, with `targetTimestamp` as the presentation and
  the interval since `timestamp` as the refresh.
- **Android.** The minimum API level is 33. `AndroidFrameLoop` posts
  `Choreographer.postVsyncCallback` only while armed, targeting the
  preferred frame timeline's expected presentation and deadline, with the
  refresh from consecutive timelines. Becoming eligible, input, a surface
  change, and an eventfd the renderer signals when off-main render work
  finishes arm it; a frame re-arms it only while the runtime reports more
  work.
- **Animation begin times.** Every lowered and implicit layer animation
  begins at the first presentation that evaluates it, which is the target
  of the frame that commits it on every host.
- **The compositor's feedback.** `wp_presentation` is advertised at
  version 3. Kernel flips report `vsync`, `hw_clock`, `hw_completion`, and
  `fixed_rate` or, under variable refresh, `variable_rate` with the mode's
  interval as the fastest refresh. A direct-scanout submission adds
  `zero_copy`. Version 2 feedback omits the rate flags.

Gate evidence: `PresentationGridTests` (fixed refresh, skipped refreshes and
buffer-less ticks, a refresh change, variable refresh, zero refresh,
out-of-order feedback), `MacDisplayLinkClockTests`, `AndroidFrameLoopTest`
(arming, re-arming only with work, removal), and
`presentationFeedbackFlagsFollowTheBoundVersion` pass.
`gpuDRM_framesSampleAtPresentationsOnTheFeedbackGrid` drives the fixture
compositor on a 16.67 ms grid on the RTX 4070 Ti and every sample after the
first feedback lands on it. `RenderHostFeedTests` covers begin times. The
Linux host, window-client, shell, compositor, render-server, UI, and
`gpu-drm` lanes, the macOS host, UI, render, and `apple-gpu` lanes, and
`android.host` and `android.project` pass.

## Phase 4 — Animations as functions of presentation time (complete)

Every animation evaluates as a pure function of its parameters, its begin
time, and a target time, and each presented surface evaluates the scene at its
own target.

- **Analytic springs.** `SpringMotion` is the closed-form damped oscillator
  with an initial velocity in all three damping regimes, with a settling
  duration computed once. The store-wide previous present time and the 50 ms
  step clamp are deleted.
- **Interruption keeps motion continuous.** A record that replaces a running
  one on its slot continues from the replaced animation's value and velocity
  at its own begin time.
- **Evaluation per render target.** `RetainedTreeStore.evaluateAnimations(atPresentationNs:)`
  replaces `tick`. The window client evaluates each due surface at its own
  target, earliest first; the compositor evaluates and renders each output in
  turn at its own target; the macOS host evaluates at its display link's
  target. An animation completes once any evaluated target passes its end.
- **Two-axis fields stay whole.** When one axis of a position, bounds, anchor
  point, or scroll offset finishes, the other keeps its animated value; an
  axis no animation drives shows the model.
- **Queries read the model.** NucleusUI hit testing reads model frames; a
  scroll view in momentum hit-tests its presented offset.
- **The compositor's window motion is layer animation.** A tile move sets
  the window's model frame at once and `WindowSceneAuthor` adds one spring
  (mass 1, stiffness 676, damping 52) per geometric key path of the root,
  content, popup, titlebar, and crossfade overlay layers, all affine in the
  outer frame, so the layers stay consistent at every target. A close is a
  0.18 s smoothstep opacity fade. Their presentation completions report rest
  and the end of a fade back to the window model, which settles the tile on
  the client's buffer or after the grace period and retires the close. A
  direct manipulation ends a motion in flight. Input reads the model frame;
  output membership and frame-callback visibility read the extent every
  interrupted motion swept. `TileAnimation`, the per-frame spring sampling in
  `SceneFeeder`, and `Display.predictedPresentNs` are deleted.
- **Clips follow presented bounds.** A clip authored against a layer's model
  bounds scales its rect to the presented bounds and keeps its corner radii
  in points, as `CALayer.cornerRadius` does.

Gate evidence: `SpringMotionTests` match RK4 across damping ratios, keep an
interrupted spring's value and velocity continuous, render two targets a
half refresh apart, and keep a sibling axis on its curve when the other
finishes. `PresentationQueryTests` cover model and fling hit testing.
`WindowSceneMotionTests` run the scene author against the retained store: a
window spring evaluated for a 144 Hz and a 60 Hz output matches the closed
form at each output's target, a retarget continues from the presented frame
and supersedes the first motion, an immediate layout ends it, and a close
fades on smoothstep and reports its end. `gpuHeadless_anAnimatedFrameRendersItsEvaluatedValues`
renders a mid-flight window motion and a static scene authored at the
spring's closed-form values through the Vulkan frame driver with identical
pixels, and fails if clip radii scale with bounds. The Linux compositor,
render-server, window-client, Linux host, shell, UI, render, `gpu-drm`, and
`gpu-headless` lanes, the macOS render, UI, host, and `apple-gpu` lanes, and
`android.host` pass.

## Phase 5 — The frame lifecycle and frame-aligned input

A scene's frame runs in one order on the main actor, when its clock ticks:

1. input delivered since its last frame;
2. frame callbacks, `View.requestFrames` and React's animation-frame
   callbacks, with the frame's target;
3. main-actor value animations;
4. layout;
5. one publication stamped with the frame's target.

- **Input.** Continuous input is coalesced to the frame.
  - Pointer motion, scroll, and touch motion between frames reach the scene
    as one event carrying the coalesced history, as AppKit's coalesced
    events do. Discrete events — keys, buttons, touch down and up, and
    gesture phases — are delivered at once, in order, after any motion before
    them.
  - On Wayland, events within one `wl_pointer.frame` form one event.
  - A scene whose clock is not armed delivers coalesced motion at once, so
    input never waits on a hidden or idle surface.
- **One transaction per frame.** A scene publishes exactly one layer
  transaction per frame, as Core Animation flushes one implicit transaction
  per run-loop turn. Commits made between frames merge into it, and
  committing asks for a frame rather than publishing one.
- **One target per scene.** A scene with surfaces on several outputs runs
  its main-actor frame at the earliest due surface's target. Each surface
  still renders at its own target (Phase 4).
- **Latency measurement.** Each input event's timestamp travels with the
  publication it caused, and the presentation feedback of the first frame
  that shows it closes its latency. This is the measurement the
  [desktop foundations plan](nucleus-ui-desktop-foundations-plan.md)'s
  Phase 3 reports.

Gate:

- **Order.** Frame-lifecycle tests on each host check the order of input,
  callbacks, animations, layout, and publication.
- **Coalescing.** A burst of pointer motion within one frame arrives as one
  event with its history. A button press between motions splits them.
- **Idle scenes.** Motion over an idle scene arrives without waiting for a
  frame.
- **One transaction.** Several commits between two frames publish one
  transaction.
- **Latency.** Latency reported for a key press runs from its timestamp to the
  feedback of the frame that shows it.

## Phase 6 — The compositor's output clock and repaint deadline

This phase follows the
[output topology ownership plan](output-topology-ownership-plan.md): the
clock belongs to the output's owner, and its scheduler tests drive that
plan's virtual backend.

Each output's `PresentationClock` ticks at its repaint deadline, ahead of the
vblank it targets, and the compositor latches client commits there.

- **The vblank grid.**
  - Period comes from the mode's timings: pixel clock over total pixels.
  - Phase comes from each page flip's kernel timestamp.
  - Under variable refresh, the earliest next presentation is the last flip
    plus the shortest interval the panel accepts.
- **The deadline.** Repaint deadline = target vblank − (measured
  composition cost + commit margin).
  - Cost is the decaying maximum of recent latch-to-flip-ready times.
  - The deadline is bounded below by one margin and above by one refresh.
  - An idle output that takes damage before the deadline presents at the next
    vblank.
- **The latch.** Client commits applied before the deadline appear in that
  frame. Later commits wait for the next one.
- **The cursor moves on the input path.** Pointer motion that changes only
  the cursor commits the cursor plane alone, straight from the input event,
  as macOS's WindowServer moves the hardware cursor, without waiting for the
  output's repaint deadline.
  - Atomic KMS accepts one commit per CRTC in flight. While a flip is
    pending, the newest cursor position commits as soon as that flip
    completes, so cursor-only commits run at most once per refresh.
  - A software cursor, drawn into the composition, follows the deadline.
- **Dead code.** `DisplayLink`'s unused deadline, request, source, and
  deferred states are deleted. `SubmittedOutputFrame.targetPresentationNs` is
  read: a flip after its target records a missed frame for the output.

Gate:

- **Scheduler tests.** Deterministic tests with synthetic flips cover:
  - fixed refresh;
  - a mode change;
  - variable refresh;
  - a composition that overruns its deadline;
  - two outputs at different rates;
  - damage just before and just after a deadline;
  - cursor motion on an idle output, which commits the cursor plane at once;
  - cursor motion while a flip is pending, which commits the newest position
    when the flip completes, once per refresh.
- **Latency on hardware.** The `gpu-drm` lane and the seat checks measure
  damage-to-flip latency below two refreshes on an idle output.

## Phase 7 — FIFO and commit timing

The compositor implements `wp_fifo_manager_v1` and
`wp_commit_timing_manager_v1` on the latch model of Phase 6.

- **Third-party clients.**
  - A commit carrying `wait_barrier` waits until a presentation of an output
    that shows the surface clears the barrier, and once a second while the
    surface is shown nowhere.
  - A commit with `set_timestamp` applies at the first refresh at or after
    its timestamp on an output that shows it.
  - Queued commits apply in order, within the protocol's per-surface limits.
- **Nucleus clients.** A window-client present carries `set_timestamp` with
  its frame's target when the compositor offers commit timing. A frame
  finished early then waits for the presentation its animations were sampled
  for.
- **The boundary.** The
  [shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md)
  moves both protocols into the supported contract, and the production
  registry test changes with it.

Gate: conformance and hostile-client tests covering:

- barriers held and released by presentation;
- a hidden surface's barrier clearing at the fallback rate;
- timestamps in the past, future, and far future;
- queue limits;
- destruction mid-queue;
- a Nucleus client's early frame presenting at its target.

## Phase 8 — The durable contract

- **Runtime architecture.** The
  [runtime architecture](nucleus-runtime-architecture.md) replaces its
  `NucleusAnimationFrameClock` section with the invariant of this plan.
- **macOS host plan.** The
  [macOS Metal app host plan](macos-metal-app-host-plan.md)'s note that "the
  compositor drives no frame callbacks" is corrected.
- **This plan.** It completes and leaves the execution order.

Gate: the documents describe the code as it stands.
