# Native session testing plan

Status: complete. Its rules live in
[the runtime architecture](nucleus-runtime-architecture.md#session-testing)
and [CI architecture](ci-architecture.md#session-testing).

## Invariant

The desktop is tested as it ships. A session test starts `nucleus session`
with the compositor, shell, and supervisor executables the runtime assembles,
drives a kernel KMS device and libinput devices through the kernel, and
observes the session only through interfaces the product serves anyway: the
control socket, Wayland capture, and presentation feedback. Every session test
is a Swift test in a Collider lane, under the sandbox and keys every other
test runs under. There is no test-only build, no test-only protocol, and no
hook inside the compositor that a shipped session lacks.

Three tiers divide the work by what each can prove:

| Tier | Runs | Proves | Where |
|---|---|---|---|
| Fixture | The desktop in-process over the virtual output backend, in virtual time | Protocol, scene, transaction, and motion behavior, deterministically | Every Linux lane, hosted |
| KMS | `nucleus session` on vkms connectors, rendering on a GPU, with uinput devices on a test seat | The executables, supervision, DRM atomic commits and flip timing, PRIME, libinput, and every pixel the display controller scans out | Machines with a GPU render node |
| Seat | `nucleus session` on the machine's own connectors and `seat0`, from a free VT | Real scanout, cursor and overlay planes, VRR, HDR links, hotplug, VT switching | Opt-in qualification on a maintainer's machine |

The fixture tier stays the bulk of the suite. A behavior gets a KMS test when
the fixture cannot reach it, or when a defect escaped the fixture; the seat tier
holds only what vkms cannot model.

## State today

- **Fixture tier:** `NucleusLinuxHostIntegrationTests` and the compositor
  suites run the desktop over the virtual output backend
  (`NucleusRenderServerTestSupport`). The `gpu-drm` lane renders on the GPU
  and launches the real kitty against the in-process compositor's socket.
  Nothing tests the session executables, the DRM presenter's commits, or
  libinput.
- **Escapes:** kitty's resize-tile freeze (bf48f2a6) and its texture snap
  (f21481bc) reached a seat session first. The fixture reproduced both once a
  test drew a feature the defect displaced, so they were in its reach. But only
  the seat session showed they existed.
- **Device selection:** the session names a display device, a render device,
  and a seat (`--display-device`, `--render-device`, `--seat`), or discovers
  them. The compositor renders on the render device's GPU and presents on
  the display device, copying each frame across when they differ (Phase 2).
  libinput binds the named seat, and the session opens devices through
  libseat.
- **Observation:** the control protocol (`ipc/control-protocol`) serves
  version, actions, configuration, outputs, and bindings. It cannot list
  windows, report presented frames, or stream events.
- **This machine:** kernel 7.3 ships vkms with configfs devices and the
  `enable_writeback`, `enable_overlay`, `enable_cursor`, and
  `enable_plane_pipeline` parameters. The user's `input` group can write
  `/dev/uinput`. Vulkan offers two NVIDIA GPUs and llvmpipe.
- **Hosted runners:** `modprobe vkms` succeeds on `ubuntu-26.04` and adds a
  root-only primary node; lavapipe failed the `gpu-drm` lane's Vulkan contract
  ([hosted CI plan](hosted-ci-plan.md), Phase 1).

## Phase 1: Probe the KMS tier's platform

Complete. Probes in C over libdrm, GBM, uinput, and libinput, on this
workstation (kernel 7.3, two NVIDIA GPUs, GNOME on `seat0` with GDM, niri on
another VT), established:

- **Devices:** a configfs vkms device carries a writeback connector per CRTC,
  primary, cursor, and overlay planes, and PRIME import. Each connector offers
  34 modes from 1024×768 to 4096×2160, at 60 Hz and 56 Hz; the module's
  `enable_plane_pipeline` exposes the plane color pipeline.
- **Building them takes root:** configfs makes every item root-owned, whoever
  owns the parent directory. Setup therefore installs
  `tools/session-testing`:
  - a root-owned helper, `/usr/local/libexec/nucleus-vkms-device`;
  - its `nucleus-vkms@.service` template, where `nucleus-vkms@N` builds
    `nucleus-test-N` with N connectors and stopping it removes the device;
  - a polkit rule letting the developer start and stop that template and
    nothing else.

  A test builds and removes devices with `systemctl start` and
  `systemctl stop`, with no password.
- **PRIME:** NVIDIA's GBM allocates `GBM_BO_USE_LINEAR` buffers, alone or
  with `GBM_BO_USE_SCANOUT`, and refuses `GBM_BO_USE_RENDERING` with linear.
  A linear buffer imports into vkms, commits, and writes back with the exact
  pixels committed. The writeback out-fence signals once vkms finishes
  composing the capture, after the flip (Phase 2).
- **DRM master without logind:** the first process to open the vkms card
  becomes master, so the session needs no logind session on the test seat.
  The seat backend is libseat's `noop` backend over the udev-granted nodes.
- **The test seat:** `72-nucleus-test-seat.rules` assigns vkms cards and
  `nucleus-test-*` input devices `ID_SEAT=seat-nucleus-test` and gives the
  developer the card. It runs after systemd's `71-seat.rules` and takes back
  the `seat` and `master-of-seat` tags that file adds. With them, logind
  created the seat and GDM started a greeter on it that took DRM master.
  Without them:
  - logind lists only `seat0`;
  - mutter shows only the machine's own monitors;
  - a `seat0` libinput context leaves a `nucleus-test-keyboard` uinput device
    out, and a context assigned `seat-nucleus-test` reports it.
- **Other compositors:** smithay's `UdevBackend` filtered by `ID_SEAT` only in
  its initial scan and added hotplugged cards from any seat, so niri tried to
  add each test card. With the seat check applied to hotplug, niri ignores
  them. The fix is a local smithay branch on the developer's machine, not part
  of Nucleus.
- **Hosted runners:** lavapipe exports DMA-BUFs with explicit modifiers but has
  no `VK_EXT_physical_device_drm`. The renderer's device contract requires that
  extension to match the Vulkan device to a DRM render node. The KMS lane needs
  a GPU and runs where `gpu-drm` runs.

## Phase 2: Choose the display device, render device, and seat by name

Complete. The compositor separates the device it displays on from the GPU it
renders on, and binds the seat it is given:

- **Configuration:** `SessionConfiguration` carries a display device, a
  render device, and a seat. `nucleus session` and `collider run` take
  `--display-device`, `--render-device`, and `--seat`. Without them the
  display device is discovered, its own GPU renders, and the seat is `seat0`.
  On another seat the session environment sets `LIBSEAT_BACKEND=noop`.
- **One GPU, two devices:** the renderer always opens the GPU's render node.
  The presenter owns the display device's primary node and its GBM device. A
  display device on the render GPU (`DrmDeviceLifetime.rendersOn`) scans out
  the renderer's buffers directly, as before.
- **Across devices:** NVIDIA's Vulkan renders no linear image, and NVIDIA
  can't import vkms's memory. So each output's frame is copied once:
  - the GPU renders into its own tiled image, which the Graphite submission
    leaves as a transfer source;
  - `DmaBufImageCopy` copies it into a linear `ExportedDmaBufImage` in
    host-cached system memory and releases it to the foreign queue;
  - the display device imports that DMA-BUF through PRIME, and the commit
    waits on the copy's sync file.

  System memory matters: vkms composes on the CPU, and reading the same
  frame from NVIDIA's video memory made each writeback take 2.3–2.5 s against
  about 150 ms from system memory.
- **Formats:** a plane on another device scans out linear, and the copy's
  source keeps the GPU's own render modifiers
  (`ScanoutFormat.copySourceModifiers`).
- **Seat:** libinput binds the configured seat; on the test seat the
  session's devices open through libseat's `noop` backend.
- **Failing clearly:** bring-up throws `OutputBackendBringUpFailure`. A
  display device without PRIME import, or a renderer with no linear copy
  destination, fails with an error naming both devices.
- **Writeback:** `DRMScanoutPresenter.captureNextScannedOutFrame` binds the
  device's writeback connector to the output's CRTC and attaches a capture
  buffer to its next commit. The capture completes from `handleDrmEvents`
  once vkms signals its out-fence, never blocking a frame.
- **Lanes:** a lane's `VirtualDisplay` count makes Collider start
  `nucleus-vkms@N.service` for its runs and remove the device after them. The
  lane gets `NUCLEUS_TEST_DRM_DISPLAY_NODE`, `NUCLEUS_TEST_SEAT`, and
  `LIBSEAT_BACKEND=noop`. `gpu-drm` uses one connector. Every lane on the
  test seat holds it, so Collider runs them one at a time.
- **Keyboard focus, fixed on the way:** a seat activation or return from
  another VT cleared keyboard focus, so no window had the keyboard until
  clicked. A `wl_keyboard` bound while its client's window held focus never
  got `enter`, so a keyboard plugged in after login typed nowhere. The key
  window now stays key across VT switches, its client seeing one leave and
  one fresh enter, and a newly bound keyboard enters the focused surface.

Gate evidence, on the RTX 4070 Ti:
- `VirtualDisplayTests` renders on the GPU and presents on vkms, and the
  writeback capture of the committed frame matches it pixel for pixel, with
  Vulkan validation on and no errors;
- `TestSeatInputTests` strikes a key on a `nucleus-test-keyboard` uinput
  device; it reaches a fixture client through libseat and libinput on
  `seat-nucleus-test`;
- the keyboard and the vkms card both belong to `seat-nucleus-test` in
  udev's database, so `seat0`'s desktop reads neither;
- `KeyboardFocusTests` cover a keyboard bound under focus, a VT round trip,
  and the seat's first activation.

## Phase 3: Observe the session through the control socket

Complete. The control protocol serves what a window manager's own tools serve,
so a test, `nucleus msg`, and any user script read the same state. The request
and response types live once in `NucleusControlProtocol`, and the supervisor
and compositor exchange those same `ControlRequest` and `ControlResponse`
values over their channel, keyed by request ID, so many requests are in
flight at once. The separate owner-control vocabulary is deleted.

- **`windows`:** for each window, back to front:
  - its ID, app ID, title, and client process (from the Wayland client's
    socket credentials);
  - its model frame (where it rests, which input targets), its output, and
    its workspace;
  - whether it is focused, minimized, maximized, fullscreen, or animating.
- **`frames`:** for each output:
  - the latest presentation's sequence and time, and the refresh interval;
  - whether that flip was variable-refresh and whether it scanned a client
    buffer out directly (DRM timestamps are always the hardware's);
  - the frames presented, the deadlines missed, and the GPU pipelines
    compiled while composing, since the output appeared;
  - for each presentation, how its frame was composed: the repaint deadline,
    when composition started, when the scene was latched, when the frame was
    committed and was ready, and the pipelines it compiled.
- **`watch`:** a stream of events:
  - window mapped, closed, moved, resized, and focused;
  - motion started and settled;
  - output added and removed;
  - frame presented, at most at the rate the request asks, per output.

  The stream answers `watching` once the compositor confirmed the
  subscription that includes it, so every event after that reaches the
  watcher and a test can act the moment it is told. A window reports
  `animating` from its mapping until its opening settles, so a window at rest
  is on screen. A model change waits for the next presentation on its window's output (on
  any output when it has none) and carries that presentation, so a reader can
  capture the frame showing it. A change no frame shows is released untagged
  once every output is idle. The compositor drains model changes every loop
  turn, so input and control actions reach watchers on the turn that made
  them. Its sends never block: when the supervisor's channel is full the
  compositor drops the batch, says so, and every stream ends with
  `watchOverflow`. The supervisor ends a watcher that falls behind with
  `watchOverflow`, sent once its socket drains, and ends every stream with
  `ownerRestarted` when the compositor is replaced.
- **`capture`:** an output's pixels in a sealed memfd, from one of two
  sources:
  - `composited`: the frame the output composes next, through the readback
    that serves `ext-image-copy-capture`, so it shows the desktop as it was
    when asked;
  - `writeback`: what the display controller scans out of the next frame,
    plane offload included, through Phase 2's presenter capture. The
    compositor's reactor waits on the writeback's out-fence.

  vkms composes a writeback on the CPU in about 150 ms, so a test captures a
  settled frame through writeback and checks motion frame by frame through
  `frames`, `watch`, and the composited capture.
- **Authorization:** the socket's owner-only directory and same-user peer
  check cover every request; only replacing the configuration takes the
  shell's elevated capability.
- **`nucleus msg`:** `windows`, `frames`, and `outputs` print text or `--json`;
  `watch [--frames N] [--json]` streams events until the session ends the
  stream; `capture <output> <file> [--source composited|writeback]` writes a
  PPM.

Gate evidence:
- `NucleusLinuxSessionTests` runs the real supervisor and `nucleus msg`
  against the fixture compositor: every request routes and answers, a
  capture's memfd arrives intact and `nucleus msg capture` writes it as PPM,
  a watch streams, and a watcher that stops reading is ended with
  `watchOverflow` while the session keeps answering other clients.
- `DesktopObservationTests` maps a real client's window on the desktop over
  the virtual backend: the window is listed with its process, its mapping
  event carries the presentation that showed it, and closing it reports the
  window closed.
- Against a running session, Phase 4's `session-kms` lane exercises every
  request on vkms.

## Phase 4: The KMS lane and its harness

Complete. The `session-kms` lane runs `NucleusSessionTests` against the
release runtime `collider run` assembles, which the lane extracts and names in
`NUCLEUS_TEST_SESSION_RUNTIME`.

- **Harness:** `NucleusSessionTestSupport` provides `TestSession`, and
  `TestSeatInputDevice`, the uinput keyboard and pointer the GPU lane's input
  test also uses.
  - **Start:** `TestSession.run(connectors:)` builds the vkms device with that
    many connectors through `nucleus-vkms@N.service`, then a keyboard and a
    pointer, before the session starts: a sandboxed lane hears no udev
    announcement of a device added later, so libinput and the compositor must
    find them when they enumerate. It starts `nucleus session` on that device,
    the GPU's render node, and the test seat, with a private
    `XDG_RUNTIME_DIR`, home, and state root, and waits for the `shellReady`
    milestone.
  - **Observe:** a test holds the session's `ControlClient`.
  - **Stop:** whether the body returns or throws, it sends the supervisor
    SIGTERM, then checks that no process carrying the session's ID survives,
    removes the vkms device, and releases the input devices. A survivor or a
    remaining device fails the test.
  - **Failure output:** the session's log, which carries the compositor's
    `window-transactions` trace, and the last `frames` report.
- **Environment:** a lane that builds virtual displays or runs a session
  first checks for vkms, the test seat's udev rule, the vkms unit and helper,
  and a writable `/dev/uinput`, and fails naming the missing piece and
  `collider setup --install`.
- **One-time setup:** `collider setup --install` says what the test seat is
  and runs `tools/session-testing/install` with `sudo`.
- **Placement:** the lane runs where `gpu-drm` runs: it needs a GPU render
  node.

Gate evidence: on the RTX 4070 Ti workstation, a session starts, presents on
its vkms connector, and stops cleanly 20 times in a row (42 s), and a test
that throws mid-session leaves no vkms device, input device, or process. A
two-connector session answers `outputs`, `windows`, and `frames`, returns a
composited and a writeback capture of an output, and streams presented
frames through `watch`, which is also Phase 3's evidence against a running
session. A writeback capture asks the output for the frame it rides, since an
idle output makes no commit.

## Phase 5: The first KMS suites

Complete. `NucleusSessionTests` asserts through `watch`, `frames`, and
captures:

- **Motion:** kitty tiles through resizing and moving tiles, and each tile
  presents at every refresh with at most one skip, no missed run of two, and
  no pipeline compiled mid-motion. Composited captures through the motion
  show kitty's tab bar along the eased frame's bottom edge; writeback checks
  only settled frames, since a vkms writeback holds the display's commits for
  over 100 ms. Minimize and restore (`nucleus msg minimize-window` and
  `activate-window`), close, and a drag that catches a sliding window get the
  same pacing checks; the drag stops the slide where it is shown and the
  window follows the pointer from there.
- **Input:** a uinput key chord tiles the focused window and a click focuses
  another; typed text reaches the focused kitty; a titlebar drag moves the
  window. An idle output presents nothing, and the hardware cursor plane
  sits under the pointer in the writeback.
- **Outputs:** two connectors, one at a custom 75 Hz mode and scale 2:
  - each output runs its configured mode and paces to its refresh, and an
    output with nothing new presents nothing;
  - a window dragged across takes the second output's scale and its frame
    callbacks;
  - unplugging a connector moves its windows onto the remaining output's
    work area.
- **Supervision:** killing the shell relaunches it and kitty's window stays;
  a compositor that exits again within its relaunch window ends the session
  with the typed reason.
- **Color** moves to the [color management plan](color-management-plan.md),
  whose Phases 5 and 8 add its suites as their gates.

Gate evidence: the whole lane passes on the RTX 4070 Ti workstation. With its
defect put back, each suite fails: the resize-tile freeze (an armed frame
held for a later timer) fails the motion pacing test with four tiles
stalling; the texture snap (the model transform composed under the animated
one) fails the travel test; a minimize that skips its animation fails with
one frame presented and kitty still on screen; a cursor plane placed at the
wrong height fails the input suite's writeback check; and a supervisor that
does not relaunch the shell fails the supervision suite. The outputs suite
landed with the idle-output skip and the unplug migration it guards, and
fails without either.

## Phase 6: The seat tier

`collider test session-seat.linux-x86_64` runs a session on the machine's
own GPU, connectors, and `seat0`, from a VT with a logind session, as a user
logging in at a VT would.

- **Starting:** setup installs a `nucleus-test-session@.service` system
  template with `PAMName=login` and `TTYPath=/dev/tty%i`, running as the
  user. Its launcher runs the session the harness wrote for that VT, from a
  directory the user owns and only the user can write. The polkit rule lets
  the user start and stop that template only. The harness picks a VT no
  session holds, starts the unit, activates its logind session, creates the
  input devices once the session is active, and on the way out removes them,
  stops the unit, and activates the session that was active before. Collider
  does the last two again after the lane, so a test that dies leaves the
  user's desktop in front.
- **Input:** uinput devices named `nucleus-seat-test-*`, which the test
  seat's rule leaves on `seat0`. They exist only while the test session is
  active, so the desktop's libinput, suspended while its session is
  inactive, never reads them, and each event they send first checks that
  the session's VT is in front: when another is, the device removes itself
  unsent and the test fails rather than typing into the desktop. Every test
  device, on either tier, is removed before it sends anything unless udev
  recorded it on the seat it was made for, and no test keyboard carries a
  key the machine acts on outside a session (SysRq, power, sleep, wake-up,
  screen lock, suspend).
- **Opt-in:** the lane takes over the display while it runs. Collider never
  matches it with a pattern, only by its exact name, and runs it only after
  the user confirms at the terminal or passes `--interrupt-desktop`. A run
  confirmed at the terminal is attended, which the hotplug check needs.
- **Tiers:** each test or suite declares its tier with `.kmsTier` or
  `.seatTier`, and one that declares neither runs on both; both lanes run
  the whole suite. The seat tier runs only what needs real hardware, so it
  holds the display for minutes, not the length of the KMS lane: the seat
  suite, supervision, and the motion pacing checks, plain and blurred, at
  the display's own resolution and refresh. It measures through frame
  reports only: a capture at 4K stalls the compositor for 40 to 100 ms, so
  checks that read pixels stay in the KMS tier, at 1024×768. The seat suite
  adds what vkms cannot model:
  - a VT switch away and back: the session stops presenting while away,
    presents again on return, and the key window keeps its focus;
  - each output's attach line names its scanout format and each slot's
    modifier, chosen from the primary plane and the render-target table;
  - a fullscreen kitty allocates from its surface's scanout tranche and
    scans out directly, and its output reports it;
  - on a VRR-capable connector, a fullscreen client presenting below the
    panel's maximum rate is presented at its own cadence;
  - attended only: hotplug of a physical connector the user unplugs and
    plugs back in on request, shown as a notification in the session.
- **Into the KMS tier:** the developer machine checks that need no real
  display move to the KMS suites: the session's process tree under the
  supervisor, `nucleus session --validate` launched by the session, the
  isolated session bus against a parent-bus singleton, and the shell's
  surfaces idle once settled and responsive on one output while another
  switches workspaces.
- **Blur:** a KMS suite shows a translucent kitty asking for its background
  blurred over a wallpaper of two-pixel black and white stripes, which the
  harness writes at the output's size. Behind kitty's content neighboring
  pixels differ by no more than the material's noise; beside it they differ
  by most of the range; and after a tile the blur has moved with the window.
  The seat tier's pacing check runs the same kitty through the tiles.
- **HDR:** an HDR link's metadata joins the seat suite with the
  [color management plan](color-management-plan.md)'s Phase 7, as its gate.

Gate: the seat suites pass from this workstation's VT, and the developer
machine checks document is removed with its remaining items covered.

Gate evidence: the seat lane passes its ten tests from this workstation's VT
in under a minute on an RTX 4070 Ti driving a 4K 120 Hz VRR monitor: a VT
switch away and back, each output's scanout format and modifiers, direct
scanout of a fullscreen kitty, VRR at a slow client's cadence, a VT login's
session in its delegated unit on its logind session, both supervision
tests, and kitty plain and blurred presenting at every refresh through
moves and resizes. The developer machine checks document is removed: the
seat and KMS suites cover its checks, `collider run` from a VT closed the
frameworks plan's, and a fullscreen Nucleus application's scanout is an open check in the
[runtime architecture](nucleus-runtime-architecture.md#verification-boundary).

## Phase 7: Motion judged frame by frame

Complete. The motion suites sampled the screen every 20 ms or so, which a
one-frame defect slips between: the flash of kitty's texture at its end
position as a tile began was seen on the seat and never failed a test. Now
each tile of `kittyTravelsWithItsFrameThroughMovesAndResizes`, on both tiers,
is recorded with the [screen capture plan](screen-recording-plan.md)'s
recordings from the frame before it until it settles, and `MotionJudge`
judges every frame between the motion's start and settle presentations:

- each frame shows kitty's content, with its tab bar along the content's
  bottom edge;
- one spring drives the window's frame, so every edge that moves is at the
  same progress from start to end, within a tenth or three pixels;
- progress never falls back below the furthest it reached, nor below the end
  once the spring overshot it, beyond a settle tolerance: a frame that shows
  the content at its end before the slide gets there breaks this;
- frame numbers run without a gap, so no frame of the motion went
  unrecorded, and at least one frame shows the content between its start and
  end.

A failing tile keeps its recording under the temporary directory's
`nucleus-session-recordings`: `frames.bgra`, `timeline.json` with each
failing frame's problems beside it, `contact.ppm` of the frames around the
first failure, and `recording.mp4` from `ffmpeg`, which the Linux role
installs.

Gate evidence: `MotionJudgeTests` passes a slide that eases in and settles
with an overshoot, and fails one frame at its end before the slide reaches
it, edges at different progress, a lost frame, and a frame without content.
On the KMS tier and on the seat tier at 3840×2160 and 120 Hz, every frame of
kitty's six tiles passes. Its recordings start with each tile, after the
judging of the last let the GPU clock down; on the seat tier the first frames
of each such tile take 30 to 50 ms of GPU time with the copy, so this test
judges what frames show, and the recording gate and pacing tests, which tile
back to back, judge pacing. Phase 8's traces explain that cost.

## Phase 8: System traces

Complete. Nucleus writes its trace points as atrace markers to tracefs's
`trace_marker` when `NUCLEUS_TRACE_MARKERS=1`: the `Trace` facade's zones,
integer plots, messages, and frame ranges become begin and end, counter,
instant, and async markers, in every build, at one atomic load each when
off. Real-valued plots stay Tracy's, since atrace counters are integers;
the renderer's and loop's timings are nanosecond counters. Skia's own trace
points (Graphite's snaps, resource preparation, and pipeline creation)
reach the same markers through an `SkEventTracer` the bridge installs when
markers are on. Perfetto's `traced_probes` records them as ftrace print
events beside the kernel's scheduling, DRM vblank, dma-fence, and CPU
events, on one clock. No Perfetto SDK, producer thread, or shared memory
enters a Nucleus process.

`collider test LANE --trace` and `collider run --trace` record the trace
under `.nucleus/traces`; a traced lane never reuses a passing record.
`tools/system-tracing/install` sets the machine up once, as root.

A trace carries the GPU's side as well:

- **GPU work.** Each composite pass is a slice on its process's GPU track,
  ending at its render fence's kernel signal time and lasting the GPU time
  Graphite measured. `Trace.interval` writes such a finished interval as a
  marker of Nucleus's own, which Collider, finishing the trace, turns into
  a track event slice on the trace's boot clock and places ahead of the
  recorded packets, since the trace processor sorts within a sliding
  window.
- **GPU state.** On an NVIDIA GPU, Collider samples the clocks, performance
  state, utilization, power, temperature, and clock-event reasons every
  20 ms with `nvidia-smi`, as counter tracks. It names only the GPU the
  traced work renders on.
- **Call stacks.** `traced_perf`, which the installer takes from Perfetto's
  pinned release since the distribution does not package it, samples the
  call stacks of the session's processes and kitty at 1 kHz of CPU time,
  kernel frames included.

Gate evidence: a traced seat run of kitty tiling at 4K and 120 Hz named the
cause of each of its six missed refreshes, and both causes are fixed:

- Two early frames, 37 and 12 ms, waited on Graphite compiling pipelines for
  the shell's surfaces, which render in the compositor's preferred color
  description and so sample through a color conversion the warm-up never
  drew. The warm-up now catalogs client buffers in a declared SDR color
  space, and snaps one recording per source image: the single recording had
  been outgrowing what the warm-up recorder could allocate and silently
  dropping draws.
- Four frames each missed one refresh while the compositor's GPU work waited
  on kitty's still-rendering buffer: a commit applied when it arrived, not
  when its buffer was ready. A content update now waits in its surface's
  queue until its acquire point or its DMA-BUF's implicit fences signal.

The rerun compiled no pipeline in any frame and presented every refresh.
The GPU counters then explained the slow GPU work that remained: the first
composites after the session sat idle ran at the idle performance state,
P8 at 210 MHz against a 2850 MHz peak, and took 73 to 94 ms each, as did a
recording's first copies after the GPU sat idle. Keeping the GPU's clocks
up across motion is open in the
[render concurrency and presentation pipeline plan](render-concurrency-and-presentation-pipeline-plan.md).

## Phase 9: Record the contract

Complete. The tiers, device and seat selection, the test-seat installation,
the harness's lifecycle and safety rules, observation, frame-by-frame motion
judging, and system traces live in
[the runtime architecture](nucleus-runtime-architecture.md#session-testing).
Which tier a test belongs in, where each tier runs, and that an escape gets a
test in the lowest tier that reproduces it live in
[CI architecture](ci-architecture.md#session-testing).
