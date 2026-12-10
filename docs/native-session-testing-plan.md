# Native session testing plan

Status: active. Phase 1 is complete and Phase 2 is next.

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
- **Device selection:** the compositor opens one DRM device, chosen by
  `--drm-device` or discovered, and renders on that device's GPU. libinput
  binds `seat0` (`InputLibinput.create(seatName:)` defaults it). The session
  opens devices through libseat.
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
- **PRIME:** NVIDIA's GBM refuses a linear buffer flagged for scanout, but
  allocates `GBM_BO_USE_LINEAR` buffers. Such a buffer imports into vkms,
  commits, and writes back with the exact pixels committed. The writeback
  out-fence did not report signaled within the probe's two-second poll even
  though the pixels were written; Phase 2 settles the fence.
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

The compositor separates the device it displays on from the GPU it renders
on, and binds the seat it is given:

- **Configuration:** `SessionConfiguration` gains a render device beside the
  display device, and a seat name. `nucleus session` takes `--render-device`
  and `--seat`.
- **Defaults:** without them, the display device renders itself and the seat
  is `seat0`, as today.
- **Two devices:** when they differ, the output owner:
  - allocates each output's scanout buffers on the render GPU, from the
    modifiers both devices accept (linear at least);
  - exports them as DMA-BUFs;
  - imports them into the display device for its atomic commits.

  This is the PRIME path a laptop's integrated panel on a discrete GPU needs
  anyway; vkms is its first user.
- **Seat:** libinput binds the configured seat. On a seat other than
  `seat0`, the session opens its devices through libseat's `noop` backend:
  the udev rule grants them, and the first opener of the card is its master.
- **Failing clearly:** a display device that can't import the render GPU's
  buffers fails bring-up with a typed error naming both devices.

Gate:
- the `gpu-drm` lane renders on the GPU and presents on a vkms device, and a
  writeback capture of the committed frame matches the rendered one;
- a uinput key press on the test seat reaches a fixture client;
- the user's own desktop sees neither the key press nor the vkms output.

## Phase 3: Observe the session through the control socket

The control protocol serves what a window manager's own tools serve, so a
test, `nucleus msg`, and any user script read the same state:

- **`windows`:** for each window:
  - its ID, app ID, title, and process;
  - its model frame, its output, and its workspace;
  - its focus, minimized, and fullscreen state.
- **`frames`:** for each output:
  - the latest presentation's sequence, time, and refresh;
  - whether the flip was hardware-timestamped or a scanout bypass;
  - the count of missed deadlines since the output appeared.
- **`watch`:** a stream of events, each tagged with the presentation sequence
  that shows it:
  - window mapped, closed, moved, resized, and focused;
  - motion started and settled;
  - output added and removed;
  - frame presented, at the rate a request asks.

  A test waits on these events and never sleeps on wall-clock guesses.
- **`capture`:** an output's pixels, through one of two sources:
  - the composited frame, through the same path `ext-image-copy-capture`
    serves;
  - the display controller's writeback, where the device has a writeback
    connector. The output owner attaches it to its next commit, so the capture
    proves what was scanned out, plane offload included. It is a production
    diagnostic, the evidence the color plan's display-pipeline phases cite.

`nucleus msg` prints each as text and JSON. The request and response types
stay in `NucleusControlProtocol`, shared by both ends; a test decodes them
directly.

Gate: `nucleus msg windows`, `frames`, `watch`, and `capture` work against a
`collider run` session, and protocol tests cover each request, its
authorization, and a slow `watch` reader. A reader that falls behind is
disconnected with an error, never allowed to stall the compositor.

## Phase 4: The KMS lane and its harness

The `session-kms` lane runs `NucleusSessionTests` against the runtime
`collider run` assembles.

- **Harness:** `NucleusSessionTestSupport` provides `TestSession`.
  - **Start:** it builds a configfs vkms device with the outputs a test asks
    for (one or two connectors, mode, refresh, writeback). It starts
    `nucleus session` on that device, the GPU's render node, and the test seat,
    in a private runtime directory.
  - **Ready:** it waits for the supervisor's `shellReady` milestone.
  - **Clients and input:** it creates a uinput keyboard and pointer. It
    launches clients (kitty and the fixture app) into the session's socket.
  - **Stop:** it removes the vkms device and the uinput devices, and stops the
    session.
  - **Failure output:** on a failure it prints the session's logs, the
    `window-transactions` trace, and the last `frames` report.
- **Environment:** the lane declares the vkms module, the test seat's udev
  rule, and `/dev/uinput` access. Collider's lane checks them before running
  and fails naming the missing piece and the `collider setup` step that adds
  it.
- **One-time setup:** `collider setup --install` runs
  `tools/session-testing/install` with `sudo`, after saying what each piece
  is:
  - `vkms` in `/etc/modules-load.d`, with `create_default_dev=0` so no device
    exists until a test builds one;
  - the test seat's udev rule;
  - the vkms helper, its unit template, and the polkit rule for that template.
- **Placement:** the lane runs where `gpu-drm` runs: it needs a GPU render
  node.

Gate: a `TestSession` starts and stops cleanly 20 times in a row, with no
vkms device, uinput device, or process left behind, including after a test
fails mid-session.

## Phase 5: The first KMS suites

Each suite asserts through `watch`, `frames`, and writeback captures:

- **Motion:** kitty tiles through the resizing and moving tiles. Every
  refresh's writeback shows kitty's tab bar along the eased frame's bottom
  edge, and no deadline is missed. Minimize and restore, close, and dragging
  mid-slide get the same checks.
- **Input:** a uinput key chord tiles and focuses windows, and typed text
  reaches the focused client. A pointer drag moves a window, and the hardware
  cursor plane follows the pointer in the writeback.
- **Outputs:** two vkms connectors at different refresh rates:
  - each output paces to its own refresh;
  - a window moving between them changes its preferred scale and its frame
    callbacks;
  - removing a connector through configfs while the session runs moves its
    windows to the remaining output.
- **Supervision:** killing the shell relaunches it, and the windows stay. A
  compositor that exits again within its window ends the session with the
  typed reason.
- **Color:** a wide-gamut client buffer and the night-light ramp, read back
  through writeback and through the plane color pipeline. These land with the
  [color management plan](color-management-plan.md)'s Phases 5 and 8 as
  their gates.

Gate: the suites pass on this workstation, and each one fails when the defect
it guards is put back. The two kitty escapes are re-introduced to prove it.

## Phase 6: The seat tier

`collider test session-seat.linux-x86_64` runs the KMS suites that make sense
on real hardware against the machine's own connectors and `seat0`. It also
runs the checks vkms cannot model:
- direct scanout of a fullscreen client;
- VRR pacing;
- an HDR link's metadata;
- a VT switch away and back;
- hotplug of a physical connector, where the user unplugs one on request.

- **Starting:** a session needs a VT and a logind session. Setup installs a
  `nucleus-test-session@.service` system unit with `PAMName=login` and
  `TTYPath=/dev/tty%i`, and a polkit rule letting the user start and stop
  that template only. The lane starts it on a free VT, switches to it, runs,
  stops it, and switches back.
- **Opt-in:** the lane takes over the display while it runs, so it never runs
  as part of a sweep. Collider runs it only when named, and only after
  confirming the user's desktop can be interrupted.
- **What it replaces:** it takes over the seat-only items of
  [Ubuntu developer machine checks](ubuntu-developer-machine-checks.md),
  which then retire.

Gate: the seat suites pass from this workstation's VT, and the developer
machine checks document is removed with its remaining items covered.

## Phase 7: Record the contract

The tiers, the harness's lifecycle rules, and the observation interfaces move
into [the runtime architecture](nucleus-runtime-architecture.md). The
compositor-testing guidance goes into [CI architecture](ci-architecture.md):
which tier a new behavior's test belongs in, and that an escape gets a test in
the lowest tier that reproduces it. This plan is then complete.
