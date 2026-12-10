# Presentation clock plan

Status: active. Phases 1 through 6 are complete, and Phase 7 is next.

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
- **The window scene is model events.** A window has one frame. Layout
  changes are transactions, applied at an output's latch once every client
  they resize has drawn, and the scene author turns each model event into
  layer animations once, never re-authoring a window per frame.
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

## Phase 5 — One frame lifecycle for the compositor and every scene (complete)

This phase lands three parts together, because each depends on the others:

- each output's clock ticking at its repaint deadline, where the compositor
  latches client commits;
- the compositor's window scene, built on that latch from model events and
  layout transactions;
- the frame order of every client scene, with input aligned to frames.

It builds on the output owner the
[shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md#outputs) describes: each output's clock belongs to that owner, and the
scheduler tests drive the virtual backend. The parts land in the order below. The phase completes
when all three gates pass.

### Why the window scene is rebuilt

Seat runs on a 120 Hz monitor found that every window-motion defect was a
coordination defect between pieces of one state machine, never a rendering
defect.

- **The frame is stored five times:** `requestedFrame`, `committedFrame`,
  `WindowPolicyState`'s layout rect, `WindowPresentationActor`'s model rect,
  and a pending tile's target.
- **The motion is a state machine re-derived every frame.**
  `SceneFeeder.authorFrame` re-authors every window on every output's frame
  from:
  - a pending tile, and a tile motion with content-landed, dissolve-authored,
    dissolve-finished, rested, and settle-grace flags;
  - a snapshot transition enum with its own generations and retirement
    obligations;
  - configure slot generations and layout transition ids.
- **Seat-run defects:**
  - A minimized window kept drawing its last image, because the per-frame
    window order never detached it.
  - A tile waiting for its client requested no frames, so its deadline fired
    only when something else redrew. In profile `20261210T081624Z`, five of
    27 tiles drew two to four frames and then nothing for 280 to 500 ms.
  - The pre-tile snapshot was blown up to the new size.
  - Tiles under a titlebar always waited for the settle grace.
- **It does work the reference systems skip.** A move that keeps the
  window's size still captured a snapshot and waited for a client that had
  nothing to redraw.

The retained layer tree, the springs each output evaluates at its own target
(Phase 4), the renderer, and the one keyboard-focus owner stay. The layer
above them is replaced: how the window model becomes layer transactions.

### 5.1 The output clock and the latch

Each output's `PresentationClock` ticks at its repaint deadline, ahead of the
vblank it targets. The compositor latches client commits there.

- **The vblank grid.**
  - Period comes from the mode's timings: pixel clock over total pixels.
  - Phase comes from each page flip's kernel timestamp.
  - Under variable refresh, the earliest next presentation is the last flip
    plus the shortest interval the panel accepts.
- **The deadline.** Repaint deadline = target vblank − (measured composition
  cost + commit margin).
  - Cost is the decaying maximum of recent latch-to-flip-ready times.
  - The deadline is bounded below by one margin and above by one refresh.
  - An idle output that takes damage before the deadline presents at the
    next vblank.
- **The latch.** Client commits applied before the deadline appear in that
  frame; later commits wait for the next one.
- **Timers are ticks.** Work due at a time, such as a layout transaction's
  timeout (5.2), arms the clock of every output it affects for the first
  deadline at or after that time. It never waits for some other frame to
  happen.
- **The cursor moves on the input path.** Pointer motion that changes only
  the cursor commits the cursor plane alone, straight from the input event,
  without waiting for the output's repaint deadline. This is how macOS's
  WindowServer moves the hardware cursor.
  - Atomic KMS accepts one commit per CRTC in flight. While a flip is
    pending, the newest cursor position commits as soon as that flip
    completes, so cursor-only commits run at most once per refresh.
  - A software cursor, drawn into the composition, follows the deadline.
- **Dead code.** `DisplayLink` and the output redraw state machine are
  deleted. The clock records a flip a vblank or more after its target as a
  missed frame, so submissions no longer carry their target.

5.1 is complete. `PresentationClock` (in `NucleusCompositorServer`) is a
value type over explicit time: the grid, the deadline, the in-flight frame,
the cursor commit, and frame demand, with `.timer` as a demand reason.
`CursorPlane` is the server's seam to the backend's cursor plane; the DRM
backend commits cursor-only atomic flips without rotating the front buffer.
Input routing (`InputDispatch`) no longer needs a seat: `configureInput`
starts it, and libinput, synthetic input, and tests all feed it.
Gate evidence: `PresentationClockTests` covers the clock's arithmetic, and
`OutputClockTests` drives the session's scheduler over virtual outputs for
every case the gate lists. `gpuDRM_damageOnAnIdleOutputFlipsWithinTwoRefreshes`
measures the GPU's real composition cost on the RTX 4070 Ti and flips every
off-grid commit within two refreshes with no missed frames. The Linux
compositor, render-server, window-client, Linux host, shell, `gpu-drm`, and
`gpu-headless` lanes pass. The seat measurement remains with the seat checks.

### 5.2 The window scene

The compositor's window scene follows Core Animation's model:

- A window has one model frame and one visibility.
- A change to either is an event. The scene author turns events into layer
  animations, published as one transaction at the output's next frame.
- Nothing re-authors a window every frame.

**One frame per window.**
- `Window.frame` is the outer rect, chrome included.
  - Its origin is the window manager's placement.
  - Its size is the client's committed content plus chrome.
- Input, stacking, placement, output membership, and the window manager all
  read it.
- What the compositor has asked a client for lives only in that client's
  configure queue.
- Deleted: `requestedFrame`, `committedFrame`, `WindowPolicyState`'s layout
  rect, and `WindowPresentationActor`.

**Layout changes are transactions.** A window-manager action that changes
frames is one `WindowTransaction`: each window's new frame, and whether it
lands animated. This covers tile, maximize, fullscreen, restore, moving to a
space or an output, and a shell or foreign-toplevel request.
- **A size change waits for the client.** The window is configured, and its
  entry is ready either when the client commits a buffer acknowledging that
  configure, or 150 ms after the configure went out. It lands at the size the
  client chose. An Xwayland window is ready at its first commit after the
  `ConfigureNotify` at the new size.
- **A move never waits.** A window whose size is unchanged is ready at once.
  It configures the client only when its states change, and takes no
  snapshot.
- **Ready transactions apply atomically at a latch.** At an output's latch,
  every ready transaction applies: its windows' frames change in the same
  scene transaction. Two windows tiled side by side never show one moved and
  the other not.
- **A newer transaction replaces an older one's entry.** The window keeps
  one entry: the newest. It waits for the client's answer to the newest
  configure, and the old configure's answer only updates the content.
- **Deleted:** configure slot generations and layout transition ids. A
  configure serial maps to its transaction.

**The scene author consumes events.** `WindowSceneAuthor` takes:
- `opened`, `closed`, `minimized`, and `restored`;
- `frameChanged(to:animated:)`;
- `contentCommitted`;
- `order`;
- the chrome state.

Events between frames accumulate, and `flush()` at the frame publishes them
as one transaction. That is 5.3's one-transaction rule, applied to the
compositor.
- An animated frame change adds one tiling spring per geometric key path of
  each window layer:
  - It runs from the presented value, by Phase 4's retargeting rule.
  - Every layer of the window uses the same spring parameters and begin
    time, so the layers agree at every target.
- An immediate change removes the window's frame animations and sets the
  model.

**Content through a resize.** This is Windows DWM's snap and maximize
crossfade, with springs instead of fixed curves.
- Before a size-changing configure goes out, the author captures the
  window's current content. The GPU copy is recorded into the next
  submission, with no wait.
- When the transaction applies:
  - the frame springs from its presented rect to the new frame;
  - the live buffer scales by frame(t) over the new frame, and lands at
    identity;
  - the snapshot scales by frame(t) over the frame it was captured at, and
    dissolves into the live buffer on the same spring.
- A transaction applied at its timeout springs with the snapshot covering
  the window. When the client's buffer at the new size lands, it dissolves
  in.
- The titlebar band and its buttons spring their bounds on the frame's
  curve, so they stay crisp while the content scales.

**Minimize and restore.**
- Minimizing sets `minimized` at once:
  - input and keyboard focus leave the window;
  - the frontmost eligible application window takes focus;
  - the pointer is re-targeted where it rests.
- The scene scales and fades the window toward the rectangle the shell set
  with `zwlr_foreign_toplevel_handle_v1.set_rectangle`, else toward the
  bottom center of its output. It detaches the window when the animation
  completes.
- Restoring reattaches the window and runs the reverse.

**Open and close.**
- A window that maps fades in from transparent and scales up from 0.95 on
  the tiling spring.
- A window that closes leaves the model at once: no window-list entry, no
  focus, no input. Its scene becomes a departing scene:
  - the author keeps its layers over a snapshot of its last content;
  - it fades them out and scales them to 0.95;
  - it removes them when the animation completes.
- The window model has no closing state.
- A departing scene is removed at once when the session locks, when its
  output goes away, or at shutdown.

**Direct manipulation.**
- Starting an interactive move or resize removes the window's frame
  animations at their presented values. The frame then follows the pointer
  with no animation.
- Each step of an interactive resize is a transaction. The frame changes
  when the client's buffer at that size latches, so a drag never shows
  stretched content, as with AppKit's live resize.

**Queries read the model and the author.**
- Hit testing reads model frames front to back.
- Output membership and frame-callback visibility read each window's swept
  extent. The author keeps it while the window's animations run: the union
  of the frame the motion started from and its target.
- Direct-scanout eligibility asks the author whether the window is
  animating.

**Xwayland.** Managed X11 windows take the same transactions and animations
as Wayland windows. `applyGeometry` stops snapping the frame on every
`ConfigureNotify`.

**Deleted:**
- `WindowPresentationActor`, `TileMotion`, `PendingTileMotion`,
  `WindowTileCrossfade`, `WindowClosingFade`, `WindowPresentationTransition`,
  and `WindowTransitionRetirement`;
- `PresentationTiming`'s settle epsilon and grace;
- `SceneFeeder.authorFrame`, its transition bookkeeping, and its presented
  and pending window maps;
- `WindowLayoutTransition` and the author's per-frame layout entry point;
- every `seedPresentationActorToRect` call.

`SceneFeeder` reduces to translating driver and model events into author
events.

**Complete.** `Window.frame` with a `WindowFrameMotion` is the one frame;
the presentation actor, tile motion, crossfade, closing-fade, and transition
types, slot generations, and layout transition ids are deleted.
`WindowTransactions` in the Wayland runtime holds the entries;
`WaylandRuntime.latchScene(nowNs:)` applies the ready ones and flushes the
feeder once for the outputs composing, and a waiting entry arms every
output's clock for its timeout. `SceneFeeder` translates map, close,
minimize, restore, resize capture, content landing, and order into author
events, and publishes frame and layout changes at the flush.
`WindowSceneAuthor.applyLayout` remains the one layout entry: the flush
calls it per window, and it issues a transaction only when the layout, the
motion, or the snapshot overlay changed. Its transition is `.model`,
`.immediate`, or `.spring`. The author reads presented values from the
renderer's store, so a retarget, a departure, and direct manipulation start
from what shows. The shell's `set_rectangle` is recorded on the window and
aims the minimize animation. A step of an interactive resize waits for its
client with no timeout, so the window never shows content stretched off its
size; a commit answering an older step lands that step, so a client a
configure behind the pointer still resizes with it, and a client that
chooses its own size keeps the edges the step held in place.
Gate evidence: `WindowTransactionsTests` covers moves, resizes answered and
timed out, atomicity across windows, replacement, late and abandoned
content, Xwayland answers, cancellation, interactive steps waiting without a
timeout, a client behind the pointer landing the step it answered, and a
client's own size keeping the anchored edges. The scene tests cover the open
fade, minimize keeping the window in the order until its animation ends,
departures removed at their end, at session lock, and at shutdown, and the
author's springs against the real store. `WindowMotionTests` in the
`gpu-drm` lane tiles a real shm client on the RTX 4070 Ti: a same-size move
lands at the next frame with no client round trip and no snapshot, and
eases with a submitted frame at every refresh until it settles; a resize waits for the client's buffer, then eases while the
snapshot dissolves and is released; a resize the client does not answer
lands at its timeout and dissolves when the buffer comes; a press on the
titlebar mid-motion stops the window where it shows, and the drag then
moves the frame with the pointer at once; each step of an interactive
resize shows the client's content at its own size. Every Linux
compositor, render-server, window-client, Linux host, and shell lane passes,
with `gpu-drm` and `gpu-headless`. The first frame drawing a window opaque
after its open fade costs about 13 ms on that GPU, a first-use pipeline
compile that render-concurrency Phase 7 takes off the frame's path. How the
motion looks remains for the seat checks.

### 5.3 Client scenes and frame-aligned input

A scene's frame runs in one order on the main actor, when its clock ticks:

1. input delivered since its last frame;
2. frame callbacks, `View.requestFrames` and React's animation-frame
   callbacks, with the frame's target;
3. main-actor value animations;
4. layout;
5. one publication stamped with the frame's target.

The compositor's own frame runs the same order at each output's latch:
input, latched client commits, ready transactions, the window manager's
layout, then the scene author's flush and the render.

- **Input.** Continuous input is coalesced to the frame.
  - Pointer motion, scroll, and touch motion between frames reach the scene
    as one event carrying the coalesced history, as AppKit's coalesced
    events do.
  - Discrete events (keys, buttons, touch down and up, and gesture phases)
    are delivered at once and in order, after any motion before them.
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
- **Latency measurement.**
  - Each input event's timestamp travels with the publication it caused.
  - The presentation feedback of the first frame that shows it closes its
    latency.
  - This is the measurement Phase 3 of the
    [desktop foundations plan](nucleus-ui-desktop-foundations-plan.md)
    reports.

**Complete.** `WindowScene.runFrame(_:)` is the one frame entry every host
calls at its window's target: the input held since the last frame,
per-frame view callbacks, value animations, layout and display, and one
publication. `FrameTime` carries the target, the deadline, and the refresh
interval. A scene asks for its own frames through
`WindowScene.setFrameRequestHandler(_:)`: a view's mutation, layout, or
display invalidation, a window ordering in or out, a value animation or
frame callback, held input, and a layer commit each ask once, and work a
frame produces asks for none; the macOS host's per-run-loop publication
observer and the Wayland hosts' frame-per-dispatch are deleted. The scene's
layer `Context` paces its commits: between frames a commit or an implicit
mutation is held and asks for a frame, and the frame hands everything held
to the sink in commit order; a context the platform stops framing hands its
commits over at 64 held batches. Each app scene owns its UI and layer
contexts, so the Linux host runs each scene at its own window's target; the
shell's one scene spans its surfaces and runs at the earliest due one.
Hosts deliver input through `WindowScene.receiveInput(_:)`: continuous
input waits for the frame and merges into one event whose
`Event.coalescedEvents` holds the earlier samples, discrete input dispatches
at once after what is held, and continuous input arriving while no frame is
requested dispatches at once. On Wayland the seat groups each
`wl_pointer.frame` into one logical event first. The frame returns the
timestamps of the input it dispatched; the Wayland surface clock and the
macOS drawable's presented handler close each one's latency into an
`InputLatencyLog` at the presentation that shows it. Android has no
NucleusUI scene yet; the [Android render stack](android-render-stack-plan.md)
brings it up on this entry. The Linux app host's seat arrives with
[Linux app host](linux-app-host-plan.md) Phase 2 through the same
`receiveInput`.
Gate evidence: `SceneFrameTests` checks the frame's order, one frame
request for many commits and view changes and none from the frame's own
work, commits published at the frame, a burst of motion arriving as one
event with its history, a button splitting motion and arriving at once in
order, motion over an idle scene arriving at once, scroll changes summing,
and history relocating with its event. `PointerFrameTests` checks a
`wl_pointer.frame`'s scroll on both axes forming one scroll, its axis stops
one ending, and enter, motion, and buttons keeping their order, and that a
presentation closes the latency of the input it shows. Every NucleusUI,
app, render-host, embedder, window-client, shell, compositor, and Linux host
lane passes on Linux with `gpu-drm` and `gpu-headless`, and the macOS host,
UI, and app lanes pass with `apple-gpu`. A key press's latency measured end
to end through a seat lands with the Linux app host's input.

### Gate

**Output clock.** Deterministic scheduler tests with synthetic flips on the
virtual backend cover:
- fixed refresh;
- a mode change;
- variable refresh;
- a composition that overruns its deadline;
- two outputs at different rates;
- damage just before and just after a deadline;
- a timer tick with no other frame demand;
- cursor motion on an idle output, which commits the cursor plane at once;
- cursor motion while a flip is pending, which commits the newest position
  when the flip completes, once per refresh.

The `gpu-drm` lane and the seat checks measure damage-to-flip latency below
two refreshes on an idle output.

**Window scene.** These tests drive the router, the window manager, and the
scene author against the real retained store, on virtual outputs:
- **Moves.** A move that keeps its size springs at the next latch, with no
  snapshot and no configure wait, and presents a frame at every refresh
  until it rests.
- **Resizes.**
  - A resize springs at the latch after the client's buffer commits.
  - A client that never answers springs at its timeout tick, with no other
    frame demand.
  - The snapshot's scale starts at exactly 1, the live buffer lands at
    identity, and the snapshot dissolves when the buffer lands.
- **Atomicity.** Two windows tiled by one action change frame in the same
  published transaction.
- **Minimize.** Input and focus leave the window at once, and it detaches
  when its animation completes. Restore reattaches it.
- **Close.**
  - Closing removes the window from the model at once.
  - Its departing scene is removed when its animation completes, at session
    lock, at output removal, and at shutdown.
- **Direct manipulation.**
  - A drag removes the window's animations at their presented values.
  - An interactive resize never presents a buffer stretched off its size.
- **Xwayland.** An X11 window animates a tile.
- **Seat run.** In a `collider run --profile` session, the user checks:
  - tile, re-tile mid-motion, a move at the same size, and maximize;
  - minimize and restore, and close;
  - dragging a window across two monitors.

  The profile shows each motion presenting at every refresh for its
  duration.

**Client scenes.**
- **Order.** Frame-lifecycle tests on each host check the order of input,
  callbacks, animations, layout, and publication.
- **Coalescing.** A burst of pointer motion within one frame arrives as one
  event with its history. A button press between motions splits them.
- **Idle scenes.** Motion over an idle scene arrives without waiting for a
  frame.
- **One transaction.** Several commits between two frames publish one
  transaction.
- **Latency.** Latency reported for a key press runs from its timestamp to
  the feedback of the frame that shows it.

## Phase 6 — FIFO and commit timing (complete)

The compositor implements `wp_fifo_manager_v1` and
`wp_commit_timing_manager_v1` on the latch model of Phase 5.

- **Content updates.** Each commit captures one content update: its buffer
  and surface state, its role state (xdg geometry and the configure it
  acknowledges, layer-surface state, the Xwayland serial), its subsurface
  stack, and the cached updates of its synchronized children. An update
  applies whole, whenever it applies, so a queued update never reads state
  committed after it.
- **The queue.** A surface's updates apply in order. One that waits on the
  FIFO barrier or a commit timestamp holds itself and every update behind
  it; past sixteen held updates the oldest applies regardless.
- **Barriers.** An update with `set_barrier` sets the barrier when it
  applies. The barrier clears once the outputs composing at a latch have
  sampled a frame that shows the surface, so the update after it shows in
  the next frame and never replaces content no refresh showed. A surface
  shown nowhere clears its barrier once a second.
- **Timestamps.** A stamped update applies at the first latch whose frame,
  on an output showing the surface, aims at or after its timestamp less a
  quarter refresh, or between latches once the next frame such an output
  can make does. A surface shown nowhere applies it when its time comes.
- **Frame callbacks.** A frame composed after a callback's update applied
  takes the callback, and its presentation completes it; a frame composed
  before cannot, and a frame that never presents hands it on. A FIFO driver
  now gets its next tick only once the frame showing its last commit has
  presented.
- **Nucleus clients.** A window-client or Android present carries its
  frame's target through `VK_EXT_present_timing`, an optional device
  capability, presenting at the nearest refresh to the target. The Vulkan
  driver owns the surface's commits, so the client never creates its own
  `wp_commit_timer_v1`: the driver turns the target into the commit
  timestamp. A swapchain whose clock is not `CLOCK_MONOTONIC` calibrates
  its present-stage clock against it at each present. Each output logs
  whether it presents at its targets.
- **The boundary.** The
  [shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md)
  lists both protocols in the supported contract, and the production
  registry test advertises them.

Gate evidence:

- Conformance and hostile-client tests in `PresentationTimingTests` cover
  barriers held and released, each frame sampling the update its barrier
  admitted, a FIFO driver's frame committed after its predecessor presented
  showing in the next frame, a hidden surface's barrier clearing after a
  second, timestamps in the past, just past a refresh, in the future, and
  far in the future, a hidden surface's timestamp, the queue limit,
  destruction mid-queue, a parent carrying its child's update, and each
  protocol error. `FrameCallbackVisibilityTests` covers a frame composed
  before a callback's commit leaving it for the next, and a discarded frame
  returning the callbacks it took.
- On the RTX 4070 Ti (NVIDIA 620.73.04), every window-client surface logs
  that it presents at its target. NVIDIA reports only its present-stage
  clock, which the presenter calibrates. Each present reaches the
  compositor as an empty commit waiting on the barrier and a buffer commit
  that sets it, stamped 40 ns before the frame's target. The `gpu-drm` lane,
  including the grid-sampling tests, passes with FIFO and commit timing
  advertised.

## Phase 7 — The durable contract

- **Runtime architecture.** The
  [runtime architecture](nucleus-runtime-architecture.md) replaces its
  `NucleusAnimationFrameClock` section with the invariant of this plan.
- **macOS host plan.** The
  [macOS Metal app host plan](macos-metal-app-host-plan.md)'s note that "the
  compositor drives no frame callbacks" is corrected.
- **This plan.** It completes and leaves the execution order.

Gate: the documents describe the code as it stands.
